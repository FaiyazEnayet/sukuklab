"""
Portfolio-level sukuk ladder.

The position layer in `portfolio.jl` aggregates dated receipts and
values the whole portfolio, but it does not say where the money
sits: which maturity years carry the principal, which issuers
dominate, and on which dates profit and principal actually
arrive. This file adds that view. A `LadderHolding` names one
long `Position` with a holding identifier and an issuer, and
`portfolio_ladder` turns a set of them into one reconciled
report: a row per holding, maturity buckets by calendar year, a
cash-flow calendar splitting every receipt into profit and
principal, annual receipt totals, and concentration by issuer
and by maturity bucket. Every view is built from the same
per-holding receipts and values, so the bucket sums, the
calendar sums and the portfolio totals agree by construction,
and the tests check that agreement against independent
per-holding arithmetic rather than trusting it.
"""

"""
    LadderHolding(id, issuer, position)
    LadderHolding(id, issuer, terms, quantity, settlement, currency; clean_quote=nothing)

One named long holding for the portfolio ladder: a holding
identifier `id`, the `issuer` whose paper it is, and the
`Position` behind it. The second form builds the position from
its parts.

The identifier and issuer must be non-blank strings and are
stored trimmed. The quantity must be positive: a ladder reports
shares of a long portfolio, and a short position would make
bucket and issuer shares read as concentrations they are not.
Short positions remain available in the position layer itself.
The face, dates and currency rules are those of `SukukTerms`
and `Position`, so a non-positive face, a maturity on or before
issue, a settlement outside the instrument's life and a malformed
currency code are all refused where they are stated.
"""
struct LadderHolding
    id::String
    issuer::String
    position::Position

    function LadderHolding(id, issuer, position::Position)
        id = _checked_label(id, "holding id")
        issuer = join(split(_checked_label(issuer, "issuer")), " ")
        position.quantity > 0 ||
            throw(ArgumentError("ladder holding $id must be long: " *
                                "quantity $(position.quantity) is " *
                                "not positive"))
        return new(id, issuer, position)
    end
end

function LadderHolding(id, issuer, terms::SukukTerms, quantity,
                       settlement::Date, currency;
                       clean_quote=nothing)
    return LadderHolding(id, issuer,
                         Position(terms, quantity, settlement,
                                  currency; clean_quote=clean_quote))
end

"""
    LadderRow(...)

One holding's line in the ladder, in the base currency: its
identifier, issuer, contractual maturity and maturity bucket
year, its own currency, the contractual face held (`face`,
quantity times face per certificate, converted), the principal
still to be received (`principal_outstanding`, which equals
`face` for a bullet holding and the face share of the remaining
installments for an amortizing one), the full value and its
share of the portfolio, the holding's own yield to maturity at
the ladder's compounding frequency, its modified duration and
convexity at that yield, and its remaining profit, principal
and total receipts after settlement.
"""
struct LadderRow
    id::String
    issuer::String
    maturity::Date
    bucket_year::Int
    currency::String
    face::Float64
    principal_outstanding::Float64
    full_value::Float64
    share::Float64
    ytm::Float64
    modified_duration::Float64
    convexity::Float64
    remaining_profit::Float64
    remaining_principal::Float64
    remaining_total::Float64
end

"""
    MaturityBucket(...)

One calendar year of the maturity ladder. Buckets run
contiguously from the earliest to the latest maturity year, so
a year in which nothing matures appears with zero counts and
amounts: the gap is part of the ladder. `weighted_yield` is the
full-value-weighted average yield of the holdings maturing in
that year, and is `nothing` for an empty bucket rather than a
fabricated zero. The receipt fields are the remaining profit,
principal and total of the holdings maturing in that year, over
all their payment dates, so the buckets sum to the portfolio
receipt totals. The bucket year is the year of contractual
maturity; under a business-day adjustment the final payment can
fall in a neighbouring calendar year, and the cash-flow
calendar, which is dated by payment date, is where that shows.
"""
struct MaturityBucket
    year::Int
    holding_count::Int
    face::Float64
    principal_outstanding::Float64
    full_value::Float64
    share::Float64
    face_share::Float64
    weighted_yield::Union{Nothing,Float64}
    remaining_profit::Float64
    remaining_principal::Float64
    remaining_total::Float64
end

"""
    CalendarEntry(...)

One payment date of the cash-flow calendar, in the base
currency: the profit, principal and total received on that
date across every holding, the running cumulative total and
its share of all remaining receipts, and how many holdings pay
on that date. Dates are payment dates after any business-day
adjustment declared on the terms, and receipts dated on or
before settlement are excluded, as they belong to the seller.
"""
struct CalendarEntry
    date::Date
    profit::Float64
    principal::Float64
    total::Float64
    cumulative_total::Float64
    cumulative_share::Float64
    holding_count::Int
end

"""
    AnnualCashFlow(year, profit, principal, total)

Receipts grouped by the calendar year of their payment date.
Years run contiguously from the first to the last payment
year, with zero rows for years in which nothing is received.
"""
struct AnnualCashFlow
    year::Int
    profit::Float64
    principal::Float64
    total::Float64
end

"""
    ConcentrationEntry(...)

One group's weight in the portfolio: its label (an issuer name
or a maturity year), how many holdings it contains, its face
and full value in the base currency, and each amount's share
of the portfolio total.
"""
struct ConcentrationEntry
    label::String
    holding_count::Int
    face::Float64
    face_share::Float64
    full_value::Float64
    share::Float64
end

"""
    Concentration(entries, hhi, effective_count, largest_label, largest_share)

Concentration of the portfolio across one grouping, by full
value. Entries are sorted by share, largest first. `hhi` is
the sum of squared shares, between 0 and 1, and
`effective_count` is its reciprocal: the number of equal-sized
groups with the same concentration. A single group gives an
HHI of 1 and an effective count of 1.
"""
struct Concentration
    entries::Vector{ConcentrationEntry}
    hhi::Float64
    effective_count::Float64
    largest_label::String
    largest_share::Float64
end

"""
    PortfolioLadder(...)

The reconciled ladder report for one portfolio at one
settlement date, all amounts in `base_currency`. It carries
the per-holding `rows` in input order, the maturity `buckets`
by year, the dated cash-flow `calendar`, the `annual` receipt
totals by payment year, and concentration by issuer and by
maturity bucket.

The totals are the sums every view reconciles to: contractual
face held, principal still to be received, full value, and
remaining profit, principal and total receipts. Two yields are
reported and kept distinct, as in the position layer:
`portfolio_yield` is the internal rate of return of the
aggregate receipts (`portfolio_irr`), while `average_yield`
is the full-value-weighted average of the individual yields.
Both use the nominal annual compounding frequency
`yield_compounding`. `weighted_modified_duration` and
`weighted_convexity` are full-value-weighted averages of the
per-holding measures at their own yields.

`weighted_average_maturity` is the face-weighted average time
to contractual maturity and `weighted_average_life` is the
principal-weighted average time to principal receipt, both in
Actual/365 years from settlement. They differ exactly where
principal arrives before maturity, on amortizing holdings.
`next_payment_date` and `final_payment_date` bound the
calendar.
"""
struct PortfolioLadder
    settlement::Date
    base_currency::String
    yield_compounding::Int
    rows::Vector{LadderRow}
    buckets::Vector{MaturityBucket}
    calendar::Vector{CalendarEntry}
    annual::Vector{AnnualCashFlow}
    issuer_concentration::Concentration
    bucket_concentration::Concentration
    total_face::Float64
    total_principal_outstanding::Float64
    total_full_value::Float64
    total_profit::Float64
    total_principal::Float64
    total_receipts::Float64
    portfolio_yield::Float64
    average_yield::Float64
    weighted_modified_duration::Float64
    weighted_convexity::Float64
    weighted_average_maturity::Float64
    weighted_average_life::Float64
    next_payment_date::Date
    final_payment_date::Date
end

# Remaining receipts of one position split into profit and
# principal, per the position's quantity, in its own currency.
# The split follows the schedule `payment_schedule` produces,
# amount for amount: a bullet payment is all profit except the
# final one, whose principal part is the face. An amortizing
# installment is not contractually split, because the deferred
# sale price is one amount; the ladder allocates each equal
# installment pro rata between face and total profit, so every
# installment carries face / n of principal and the remaining
# principal is the face share of the remaining installments.
# That allocation is a reporting convention, stated here, and
# it keeps the principal receipts summing to the principal
# outstanding under either shape.
function _split_remaining(position::Position)
    terms = position.terms
    schedule = payment_schedule(terms)
    n = length(schedule)
    split = Tuple{Date,Float64,Float64}[]
    for (i, cf) in enumerate(schedule)
        cf.date > position.settlement || continue
        principal = if terms.amortizing
            terms.face / n
        elseif i == n
            terms.face
        else
            0.0
        end
        push!(split, (cf.date,
                      position.quantity * (cf.amount - principal),
                      position.quantity * principal))
    end
    return split
end

function _concentration(entries::Vector{ConcentrationEntry})
    ordered = sort(entries; by=e -> (-e.share, e.label))
    hhi = sum(e.share^2 for e in ordered)
    return Concentration(ordered, hhi, 1 / hhi,
                         ordered[1].label, ordered[1].share)
end

function _portfolio_ladder(holdings::Vector{LadderHolding},
                           own_value::Function;
                           m::Int=2, base_currency=nothing,
                           fx::Vector{FxConversion}=FxConversion[])
    isempty(holdings) &&
        throw(ArgumentError("no ladder holdings given"))
    m < 1 && throw(ArgumentError("m must be a positive integer"))
    ids = [h.id for h in holdings]
    length(unique(ids)) == length(ids) ||
        throw(ArgumentError("duplicate holding id in ladder: " *
                            "each holding id must be stated once"))
    positions = [h.position for h in holdings]
    settlement, base, factors = _portfolio_frame(positions;
                                                 base_currency=base_currency,
                                                 fx=fx)

    # Per-holding facts first, in the base currency, so every
    # view below is a regrouping of the same numbers.
    facts = []
    calendar_totals = Dict{Date,Vector{Float64}}()
    calendar_payers = Dict{Date,Set{String}}()
    for (holding, factor) in zip(holdings, factors)
        position = holding.position
        split = _split_remaining(position)
        isempty(split) &&
            throw(ArgumentError("holding $(holding.id) has no " *
                                "receipts after settlement " *
                                "$settlement: its final payment " *
                                "date has already passed"))
        value = own_value(position)
        (isfinite(value) && value > 0) ||
            throw(ArgumentError("holding $(holding.id) has no " *
                                "positive finite full value"))
        cashflows = position_cashflows(position)
        ytm = ytm_from_price(cashflows, value, settlement; m=m)
        isfinite(ytm) ||
            throw(ArgumentError("holding $(holding.id) has no " *
                                "finite yield at its full value"))
        profit = factor * sum(s[2] for s in split)
        principal = factor * sum(s[3] for s in split)
        for (date, p, q) in split
            totals = get!(calendar_totals, date, [0.0, 0.0])
            totals[1] += factor * p
            totals[2] += factor * q
            push!(get!(calendar_payers, date, Set{String}()),
                  holding.id)
        end
        push!(facts, (holding=holding,
                      face=factor * position.quantity *
                           position.terms.face,
                      full_value=factor * value,
                      ytm=ytm,
                      modified_duration=modified_duration(cashflows,
                                                          ytm,
                                                          settlement;
                                                          m=m),
                      convexity=convexity(cashflows, ytm, settlement;
                                          m=m),
                      profit=profit, principal=principal))
    end

    total_face = sum(f.face for f in facts)
    total_value = sum(f.full_value for f in facts)
    total_profit = sum(f.profit for f in facts)
    total_principal = sum(f.principal for f in facts)
    total_receipts = total_profit + total_principal
    for (label, total) in (("face", total_face),
                           ("full value", total_value),
                           ("receipts", total_receipts))
        (isfinite(total) && total > 0) ||
            throw(ArgumentError("portfolio $label total is not " *
                                "positive and finite"))
    end

    rows = [LadderRow(f.holding.id, f.holding.issuer,
                      f.holding.position.terms.maturity,
                      year(f.holding.position.terms.maturity),
                      f.holding.position.currency,
                      f.face, f.principal, f.full_value,
                      f.full_value / total_value, f.ytm,
                      f.modified_duration, f.convexity,
                      f.profit, f.principal, f.profit + f.principal)
            for f in facts]

    bucket_years = (minimum(r.bucket_year for r in rows):
                    maximum(r.bucket_year for r in rows))
    buckets = MaturityBucket[]
    for y in bucket_years
        members = filter(r -> r.bucket_year == y, rows)
        value = sum(r.full_value for r in members; init=0.0)
        push!(buckets, MaturityBucket(
            y, length(members),
            sum(r.face for r in members; init=0.0),
            sum(r.principal_outstanding for r in members; init=0.0),
            value, value / total_value,
            sum(r.face for r in members; init=0.0) / total_face,
            isempty(members) ? nothing :
                sum(r.full_value * r.ytm for r in members) / value,
            sum(r.remaining_profit for r in members; init=0.0),
            sum(r.remaining_principal for r in members; init=0.0),
            sum(r.remaining_total for r in members; init=0.0)))
    end

    calendar = CalendarEntry[]
    cumulative = 0.0
    for date in sort!(collect(keys(calendar_totals)))
        profit, principal = calendar_totals[date]
        cumulative += profit + principal
        push!(calendar, CalendarEntry(date, profit, principal,
                                      profit + principal, cumulative,
                                      cumulative / total_receipts,
                                      length(calendar_payers[date])))
    end

    annual = AnnualCashFlow[]
    for y in (year(calendar[1].date):year(calendar[end].date))
        entries = filter(e -> year(e.date) == y, calendar)
        push!(annual, AnnualCashFlow(
            y, sum(e.profit for e in entries; init=0.0),
            sum(e.principal for e in entries; init=0.0),
            sum(e.total for e in entries; init=0.0)))
    end

    # Issuers group case-insensitively with internal whitespace
    # collapsed, so one issuer stated two ways is one group; the
    # first stated spelling is the label.
    issuer_groups = Dict{String,Vector{LadderRow}}()
    issuer_labels = Dict{String,String}()
    for row in rows
        key = lowercase(row.issuer)
        push!(get!(issuer_groups, key, LadderRow[]), row)
        get!(issuer_labels, key, row.issuer)
    end
    issuer_entries = [ConcentrationEntry(
                          issuer_labels[key], length(members),
                          sum(r.face for r in members),
                          sum(r.face for r in members) / total_face,
                          sum(r.full_value for r in members),
                          sum(r.full_value for r in members) /
                              total_value)
                      for (key, members) in issuer_groups]
    bucket_entries = [ConcentrationEntry(string(b.year),
                                         b.holding_count, b.face,
                                         b.face_share, b.full_value,
                                         b.share)
                      for b in buckets if b.holding_count > 0]

    portfolio_yield = portfolio_irr(positions, total_value; m=m,
                                    base_currency=base_currency, fx=fx)
    isfinite(portfolio_yield) ||
        throw(ArgumentError("portfolio has no finite yield at " *
                            "its full value"))
    weighted_average_maturity =
        sum(r.face * yearfrac(settlement, r.maturity, :actual_365)
            for r in rows) / total_face
    weighted_average_life =
        sum(e.principal * yearfrac(settlement, e.date, :actual_365)
            for e in calendar) / total_principal

    return PortfolioLadder(settlement, base, m, rows, buckets,
                           calendar, annual,
                           _concentration(issuer_entries),
                           _concentration(bucket_entries),
                           total_face, total_principal, total_value,
                           total_profit, total_principal,
                           total_receipts, portfolio_yield,
                           sum(r.share * r.ytm for r in rows),
                           sum(r.share * r.modified_duration
                               for r in rows),
                           sum(r.share * r.convexity for r in rows),
                           weighted_average_maturity,
                           weighted_average_life,
                           calendar[1].date, calendar[end].date)
end

"""
    portfolio_ladder(holdings, ctx; m=2, base_currency=nothing, fx=FxConversion[])
    portfolio_ladder(holdings; m=2, base_currency=nothing, fx=FxConversion[])

Build the portfolio ladder for `holdings`, a vector of
`LadderHolding`. With a valuation context every holding is
repriced in full under `ctx`, whose settlement must be the
portfolio settlement; without one, each holding is valued from
its clean quote plus accrued profit, and a holding with no
quote is rejected. Either way the valuation reuses the
single-instrument pricing of the position layer, and the
per-holding yields, durations and convexities are computed
from each holding's own remaining receipts at its full value.

All holdings must share one settlement date and have distinct
identifiers. Amounts are reported in the base currency, the
first holding's currency unless `base_currency` is given, and
holdings in another currency enter only through a sourced
`FxConversion` dated at settlement, exactly as in
`aggregate_cashflows`: currencies are never mixed silently,
and a duplicated conversion pair is refused rather than
resolved by list order. `m` is the nominal annual compounding
frequency for every yield in the report.
"""
function portfolio_ladder(holdings::Vector{LadderHolding},
                          ctx::ValuationContext;
                          m::Int=2, base_currency=nothing,
                          fx::Vector{FxConversion}=FxConversion[])
    return _portfolio_ladder(holdings,
                             p -> position_full_value(p, ctx);
                             m=m, base_currency=base_currency, fx=fx)
end

function portfolio_ladder(holdings::Vector{LadderHolding};
                          m::Int=2, base_currency=nothing,
                          fx::Vector{FxConversion}=FxConversion[])
    return _portfolio_ladder(holdings, position_full_value;
                             m=m, base_currency=base_currency, fx=fx)
end
