"""
Cash-flow modeling for fixed-profit-rate sukuk.

A sukuk certificate represents ownership in an underlying arrangement
and pays periodic profit distributions plus principal at maturity.
Two common mechanics are modeled here:

- Ijara (lease-based): the SPV owns an asset and leases it to the
  obligor. Certificate holders receive periodic rental distributions
  and the principal when the asset is repurchased at maturity. The
  cash-flow shape is a bullet: coupons each period, face at the end.
- Murabaha (deferred sale): the SPV buys an asset and sells it to the
  obligor at cost plus an agreed profit, payable later. With a bullet
  structure the shape matches ijara. With installments, the deferred
  sale price (cost plus total profit) is split into equal payments.

The `structure` field records which mechanic a schedule follows. It
changes nothing about the arithmetic beyond the payment shape.
"""

using Dates

# Strict scalar and label checks shared by the foundational
# constructors. A Bool is a Real in Julia and float(true) is 1.0,
# so without an explicit refusal a flag passed where a face value
# or a quantity belongs would silently become the number one.
# The same refusal covers text in a numeric field and a blank
# label in a name field: malformed terms are rejected where they
# are stated, never coerced into a plausible instrument.
function _checked_float(value, label)
    (value isa Real && !(value isa Bool)) ||
        throw(ArgumentError("$label must be a real number"))
    return float(value)
end

function _checked_label(value, label)
    value isa AbstractString ||
        throw(ArgumentError("$label must be a string"))
    text = strip(String(value))
    isempty(text) &&
        throw(ArgumentError("$label must not be blank"))
    return text
end

"""
    CashFlow(date, amount)

A single dated cash flow. The amount must be finite: a NaN or
infinite amount is refused at construction, so it can never enter
a schedule, a price or a calibration. The sign is left to the
caller, because a negative flow is meaningful in some contexts
and refused in others; each consumer states its own rule, as
`bootstrap` does when it requires positive payments.
"""
struct CashFlow
    date::Date
    amount::Float64

    function CashFlow(date::Date, amount::Real)
        amount = _checked_float(amount, "cash flow amount")
        isfinite(amount) ||
            throw(ArgumentError("cash flow amount must be finite"))
        return new(date, amount)
    end
end

"""
    SukukTerms(name, face, profit_rate, issue, maturity, freq, structure; amortizing=false, adjustment=:unadjusted)

Terms of a fixed-profit-rate sukuk. `profit_rate` is the annual rate
as a decimal, `freq` the number of distributions per year (1, 2, 3,
4, 6 or 12), `structure` a label such as "ijara", "murabaha" or
"wakala". With `amortizing=true` the deferred sale price is paid in
equal installments (murabaha-style); otherwise the structure is a
bullet with principal at maturity.

`adjustment` declares the business-day convention for payment dates:
`:unadjusted` (the default; payment dates are the contractual grid
dates), `:following`, `:modified_following` or `:preceding`.
Adjustments are weekend-only; no holiday calendar is modeled, and a
convention applies only when the terms declare it. The face must
be positive and finite and the profit rate non-negative and
finite: non-finite terms are refused at construction rather than
building an instrument whose schedule and prices are all NaN.
"""
struct SukukTerms
    name::String
    face::Float64
    profit_rate::Float64
    issue::Date
    maturity::Date
    freq::Int
    structure::String
    amortizing::Bool
    adjustment::Symbol

    function SukukTerms(name, face, profit_rate, issue, maturity, freq,
                        structure; amortizing=false, adjustment=:unadjusted)
        name = _checked_label(name, "name")
        structure = _checked_label(structure, "structure")
        face = _checked_float(face, "face")
        profit_rate = _checked_float(profit_rate, "profit_rate")
        (issue isa Date && maturity isa Date) ||
            throw(ArgumentError("issue and maturity must be dates"))
        (freq isa Integer && !(freq isa Bool)) ||
            throw(ArgumentError("freq must be a whole number of " *
                                "distributions per year"))
        amortizing isa Bool ||
            throw(ArgumentError("amortizing must be true or false"))
        (isfinite(face) && face > 0) ||
            throw(ArgumentError("face must be positive and finite"))
        (isfinite(profit_rate) && profit_rate >= 0) ||
            throw(ArgumentError("profit_rate must be non-negative " *
                                "and finite"))
        maturity <= issue && throw(ArgumentError("maturity must be after issue"))
        freq in (1, 2, 3, 4, 6, 12) ||
            throw(ArgumentError("freq must divide 12 (1, 2, 3, 4, 6 or 12)"))
        adjustment in (:unadjusted, :following, :modified_following,
                       :preceding) ||
            throw(ArgumentError("unknown business-day adjustment: $adjustment"))
        return new(name, face, profit_rate, issue, maturity,
                   Int(freq), structure, amortizing, adjustment)
    end
end

"""
    DayCount

Day-count conventions for year fractions. `Thirty360` is the US
30/360 bond basis; `Actual365` divides the actual day count by 365.
The symbols `:thirty_360` and `:actual_365` name the same conventions
and are accepted anywhere a `DayCount` is.
"""
@enum DayCount Thirty360 Actual365

function DayCount(s::Symbol)
    s === :thirty_360 && return Thirty360
    s === :actual_365 && return Actual365
    throw(ArgumentError("unknown day-count convention: $s"))
end

# US 30/360 bond basis: a 31st counts as the 30th; the second date's
# 31st counts as the 30th only when the (adjusted) first date is the
# 30th or 31st; a first date on the last day of February counts as
# the 30th, and a second date on the last day of February counts as
# the 30th only when the first date is also the last day of February.
function _yearfrac_thirty_360(d1::Date, d2::Date)
    y1, m1, dd1 = year(d1), month(d1), day(d1)
    y2, m2, dd2 = year(d2), month(d2), day(d2)
    feb_end_1 = m1 == 2 && dd1 == daysinmonth(d1)
    feb_end_2 = m2 == 2 && dd2 == daysinmonth(d2)
    dd1 = (dd1 == 31 || feb_end_1) ? 30 : dd1
    dd2 = ((dd2 == 31 && dd1 >= 30) || (feb_end_2 && feb_end_1)) ? 30 : dd2
    return ((y2 - y1) * 360 + (m2 - m1) * 30 + (dd2 - dd1)) / 360
end

"""
    yearfrac(d1, d2, daycount)

Year fraction between dates under the given day-count convention
(a `DayCount`, or the symbols `:thirty_360` / `:actual_365`).
"""
function yearfrac(d1::Date, d2::Date, daycount::DayCount)
    d2 >= d1 || throw(ArgumentError("d2 must not precede d1"))
    if daycount === Thirty360
        return _yearfrac_thirty_360(d1, d2)
    else
        return Dates.value(d2 - d1) / 365
    end
end

yearfrac(d1::Date, d2::Date, daycount::Symbol) =
    yearfrac(d1, d2, DayCount(daycount))

"""
    is_end_of_month(d)

True when `d` is the last day of its month. A schedule anchored on
an end-of-month issue date stays on month ends: every generated
period date is an end-of-month date.
"""
is_end_of_month(d::Date) = day(d) == daysinmonth(d)

"""
    adjust_date(d, adjustment)

Payment date for a contractual grid date `d` under a business-day
convention declared on the terms. Weekend-only: `:following` moves
a Saturday or Sunday to the next Monday, `:preceding` to the
previous Friday, and `:modified_following` follows unless that
would cross into the next month, in which case it precedes.
"""
function adjust_date(d::Date, adjustment::Symbol)
    adjustment === :unadjusted && return d
    wd = dayofweek(d)
    if adjustment === :following
        return wd == Saturday ? d + Day(2) : wd == Sunday ? d + Day(1) : d
    elseif adjustment === :preceding
        return wd == Saturday ? d - Day(1) : wd == Sunday ? d - Day(2) : d
    elseif adjustment === :modified_following
        f = adjust_date(d, :following)
        return month(f) == month(d) ? f : adjust_date(d, :preceding)
    end
    throw(ArgumentError("unknown business-day adjustment: $adjustment"))
end

"""
    DistributionPeriod(start, finish, date, regular)

One period of a distribution schedule. `start` and `finish` are the
unadjusted contractual boundaries (the previous period's finish, or
the issue date, and the grid date or the maturity date); `date` is
the payment date after any business-day adjustment declared on the
terms. `regular` is true when the period spans exactly one grid
step; a shorter final period is an irregular stub.
"""
struct DistributionPeriod
    start::Date
    finish::Date
    date::Date
    regular::Bool
end

"""
    distribution_periods(terms) -> Vector{DistributionPeriod}

The schedule as explicit periods. Dates are generated from the
unadjusted contractual anchor: period k ends at `issue + k` steps,
computed in one step from the issue date, never by stepping from an
already-clamped date (which drifts: a monthly schedule issued on
the 30th would otherwise pay on the 28th from March onward). When
the maturity date falls between grid dates, the final period is a
stub marked `regular=false`.
"""
function distribution_periods(terms::SukukTerms)
    step = Month(12 ÷ terms.freq)
    periods = DistributionPeriod[]
    start = terms.issue
    k = 1
    while true
        grid = terms.issue + step * k
        if grid >= terms.maturity
            push!(periods, DistributionPeriod(start, terms.maturity,
                                              adjust_date(terms.maturity,
                                                          terms.adjustment),
                                              grid == terms.maturity))
            break
        end
        push!(periods, DistributionPeriod(start, grid,
                                          adjust_date(grid, terms.adjustment),
                                          true))
        start = grid
        k += 1
    end
    dates = [p.date for p in periods]
    all(dates[i] < dates[i + 1] for i in 1:(length(dates) - 1)) ||
        throw(ArgumentError("business-day adjustment $(terms.adjustment) " *
                            "collapses the schedule: payment dates are " *
                            "not strictly increasing"))
    return periods
end

"""
    distribution_dates(terms)

Scheduled distribution dates from issue to maturity, one per
period: the periods' payment dates. The maturity date is always
the final unadjusted period end.
"""
function distribution_dates(terms::SukukTerms)
    return [p.date for p in distribution_periods(terms)]
end

# Distribution amount of one bullet period, before principal. A
# regular period pays the fixed periodic distribution; a stub pays
# its actual 30/360 fraction of a year at the profit rate.
function _period_distribution(terms::SukukTerms, p::DistributionPeriod)
    p.regular && return terms.face * terms.profit_rate / terms.freq
    return terms.face * terms.profit_rate *
           yearfrac(p.start, p.finish, Thirty360)
end

function _round_payment(amount::Float64, rounding::Symbol)
    rounding === :none && return amount
    rounding === :cent && return round(amount, RoundNearestTiesUp; digits=2)
    throw(ArgumentError("unknown payment rounding policy: $rounding"))
end

"""
    payment_schedule(terms; rounding=:none) -> Vector{CashFlow}

Full cash-flow schedule. Bullet structures pay the periodic profit
distribution each period and face plus the last distribution at
maturity; a final stub period pays its accrued fraction instead of
a full distribution. Amortizing (murabaha installment) structures
split the total deferred sale price, face plus total profit, into
equal installments.

Rounding policy: amounts are carried at full precision by default
(`rounding=:none`). With `rounding=:cent` each payment is rounded
to cents (ties up) at payment time; for installments, the rounding
residual is absorbed by the final payment so the schedule still
sums to the deferred sale price. Principal itself is not rounded.
"""
function payment_schedule(terms::SukukTerms; rounding::Symbol=:none)
    rounding in (:none, :cent) ||
        throw(ArgumentError("unknown payment rounding policy: $rounding"))
    periods = distribution_periods(terms)
    n = length(periods)
    if terms.amortizing
        total = terms.face * (1 + terms.profit_rate *
                              yearfrac(terms.issue, terms.maturity,
                                       Actual365))
        amounts = fill(total / n, n)
        if rounding === :cent
            amounts = _round_payment.(amounts, :cent)
            amounts[end] = _round_payment(amounts[end] +
                                          (total - sum(amounts)), :cent)
        end
        return [CashFlow(p.date, a) for (p, a) in zip(periods, amounts)]
    else
        cfs = [CashFlow(p.date,
                        _round_payment(_period_distribution(terms, p),
                                       rounding))
               for p in periods]
        cfs[end] = CashFlow(periods[end].date, cfs[end].amount + terms.face)
        return cfs
    end
end

"""
    remaining_cashflows(cfs, settlement) -> Vector{CashFlow}

Cash flows dated after `settlement`: the ones a buyer settling on
that date will actually receive. Earlier cash flows already belong
to the seller.
"""
function remaining_cashflows(cfs::Vector{CashFlow}, settlement::Date)
    return [cf for cf in cfs if cf.date > settlement]
end

"""
    accrued_profit(terms, settlement; daycount=:thirty_360)

Profit accrued toward the next distribution the buyer will receive:
the period's scheduled distribution (the fixed periodic amount for a
regular period, the accrued fraction for a stub) scaled by the
elapsed share of its accrual period. Zero on a distribution date
and once the final payment date is reached.

Entitlement follows the payment date, as `remaining_cashflows`
states it: a buyer settling before a distribution's payment date
receives that distribution and compensates the seller for the share
earned up to settlement. On unadjusted terms the accrual period is
the contractual period and the elapsed share is measured under
`daycount`. When the terms declare a business-day adjustment, the
accrual period runs from the previous adjusted payment date (the
issue date for the first period) to the next adjusted payment date
and the elapsed share is the actual-day share of that span, so
accrued profit reaches the full distribution only at payment and
resets on the payment date itself. Measuring adjusted accrual on
the unadjusted grid instead reset it up to two days before a
following payment, putting nearly a whole distribution into the
clean price for a weekend, and kept charging it after a preceding
payment had already been made.
"""
function accrued_profit(terms::SukukTerms, settlement::Date;
                        daycount=:thirty_360)
    settlement <= terms.issue &&
        throw(ArgumentError("settlement must be after issue"))
    periods = distribution_periods(terms)
    if terms.adjustment === :unadjusted
        settlement >= terms.maturity && return 0.0
        i = findlast(p -> p.start <= settlement < p.finish, periods)
        p = periods[i]
        period = yearfrac(p.start, p.finish, daycount)
        period <= 0 && return 0.0
        return _period_distribution(terms, p) *
               yearfrac(p.start, settlement, daycount) / period
    end
    i = findfirst(p -> settlement < p.date, periods)
    i === nothing && return 0.0
    p = periods[i]
    start = i == 1 ? terms.issue : periods[i - 1].date
    span = Dates.value(p.date - start)
    span <= 0 && return 0.0
    return _period_distribution(terms, p) *
           Dates.value(settlement - start) / span
end
