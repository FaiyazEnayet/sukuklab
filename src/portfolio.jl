"""
Portfolio helpers for sukuk holdings.

Two layers live here. `Holding` carries precomputed scalar risk
measures, and its aggregates are market-value weighted averages: a
holding twice as large counts twice as much in the average yield,
duration and convexity. An average of individual yields is not the
yield of the portfolio itself, so `Position` carries the source
terms instead and the portfolio functions below aggregate the dated
cash flows directly, solve the portfolio IRR from those aggregate
receipts, and reprice the whole portfolio exactly under curve
scenarios.
"""

"""
    Holding(name, market_value, ytm, mod_duration, convexity)

One position, with its risk measures already computed (see
`analytics.jl`). The name must be non-blank, the market value
non-negative and every measure finite: a NaN market value
previously passed the negativity check (every comparison with
NaN is false) and poisoned every weighted average downstream.
"""
struct Holding
    name::String
    market_value::Float64
    ytm::Float64
    mod_duration::Float64
    convexity::Float64

    function Holding(name, market_value, ytm, mod_duration, convexity)
        name = _checked_label(name, "name")
        market_value = _checked_float(market_value, "market_value")
        ytm = _checked_float(ytm, "ytm")
        mod_duration = _checked_float(mod_duration, "mod_duration")
        convexity = _checked_float(convexity, "convexity")
        (isfinite(market_value) && market_value >= 0) ||
            throw(ArgumentError("market_value must be non-negative " *
                                "and finite"))
        isfinite(ytm) ||
            throw(ArgumentError("ytm must be finite"))
        isfinite(mod_duration) ||
            throw(ArgumentError("mod_duration must be finite"))
        isfinite(convexity) ||
            throw(ArgumentError("convexity must be finite"))
        return new(name, market_value, ytm, mod_duration, convexity)
    end
end

"""
    portfolio_value(holdings)

Total market value.
"""
function portfolio_value(holdings::Vector{Holding})
    isempty(holdings) && throw(ArgumentError("no holdings given"))
    return sum(h.market_value for h in holdings)
end

function _weights(holdings::Vector{Holding})
    isempty(holdings) && throw(ArgumentError("no holdings given"))
    total = portfolio_value(holdings)
    (isfinite(total) && total > 0) ||
        throw(ArgumentError("portfolio has no positive finite " *
                            "market value"))
    return [h.market_value / total for h in holdings]
end

"""
    weighted_ytm(holdings)

Market-value-weighted average of the individual yields to maturity.
This is an average of yields, explicitly not the internal rate of
return of the aggregated portfolio cash flows; for that quantity,
which weights each receipt by its date as well as its size, see
`portfolio_irr` on `Position`s. The two numbers generally differ.
"""
function weighted_ytm(holdings::Vector{Holding})
    w = _weights(holdings)
    return sum(w[i] * holdings[i].ytm for i in eachindex(holdings))
end

"""
    weighted_duration(holdings)

Market-value-weighted average modified duration, in years.
"""
function weighted_duration(holdings::Vector{Holding})
    w = _weights(holdings)
    return sum(w[i] * holdings[i].mod_duration for i in eachindex(holdings))
end

"""
    weighted_convexity(holdings)

Market-value-weighted average convexity, in years squared.
"""
function weighted_convexity(holdings::Vector{Holding})
    w = _weights(holdings)
    return sum(w[i] * holdings[i].convexity for i in eachindex(holdings))
end

# ---------------------------------------------------------------------------
# Portfolio stress scenarios.
#
# The holdings above are priced off deterministic schedules: neither
# the structure label nor the cash flows say anything about default,
# collateral or legal risk. This section layers two explicit what-if
# devices over the curve pricing path: a twist of the zero curve, and
# a stylized hazard/recovery overlay on the remaining cash flows.
# A scenario loss is then attributed to the curve move alone, the
# modeled credit component alone, and the interaction of the two.
# ---------------------------------------------------------------------------

"""
    HazardOverlay(hazard, recovery)

A stylized credit overlay on a sukuk's remaining cash flows: a
constant hazard rate `hazard` (per year) and a recovery fraction
`recovery` of each flow's amount, paid instead of the flow when
default occurs first. A flow at time `t` years after settlement is
weighted by

    1 - (1 - recovery) * (1 - exp(-hazard * t)),

the survival probability `exp(-hazard * t)` plus recovery on the
defaulted share. Zero hazard makes the overlay inert at any
recovery, and recovery of 1 makes it inert at any hazard.

Both parameters are model assumptions chosen by the analyst. They
are **not** estimated from market data, and in particular not from
the January 2026 IILM auction record in `data/iilm_2026-01.json`:
that record holds observed clearing profit rates for the four
auctioned series and no default or recovery history, so nothing in
it calibrates this overlay. The overlay answers "what if losses
like this happened", never "what losses the market expects".
"""
struct HazardOverlay
    hazard::Float64
    recovery::Float64

    function HazardOverlay(hazard::Real, recovery::Real)
        hazard = float(hazard)
        recovery = float(recovery)
        isfinite(hazard) ||
            throw(ArgumentError("hazard must be finite"))
        hazard < 0 &&
            throw(ArgumentError("hazard cannot be negative"))
        isfinite(recovery) ||
            throw(ArgumentError("recovery must be finite"))
        0 <= recovery <= 1 ||
            throw(ArgumentError("recovery must lie in [0, 1]"))
        return new(hazard, recovery)
    end
end

# Expected payment fraction of a flow `t` years after settlement
# under the overlay. Written in this form so the two inert cases are
# exact, not approximate: hazard 0 gives exp(0) == 1 and the fraction
# is 1 whatever the recovery, and recovery 1 zeroes the second term
# whatever the hazard.
_overlay_fraction(overlay::HazardOverlay, t::Float64) =
    1 - (1 - overlay.recovery) * (1 - exp(-overlay.hazard * t))

"""
    stressed_price(ctx, terms, overlay)

Full price at settlement of `terms` under the curve context `ctx`
with the credit `overlay` applied to the remaining cash flows: each
flow is weighted by the overlay's expected payment fraction and
discounted on the context curve, rescaled to settlement exactly as
in `price`. With zero hazard, or with unit recovery, the result is
the unstressed `price` to the last bit.
"""
function stressed_price(ctx::ValuationContext{ZeroCurve},
                        terms::SukukTerms, overlay::HazardOverlay)
    ctx.settlement < terms.issue &&
        throw(ArgumentError("settlement must not precede issue"))
    curve = ctx.basis
    remaining = remaining_cashflows(payment_schedule(terms),
                                    ctx.settlement)
    df_settle = discount(curve, ctx.settlement)
    total = 0.0
    for cf in remaining
        t = yearfrac(ctx.settlement, cf.date, :actual_365)
        total += cf.amount * _overlay_fraction(overlay, t) *
                 discount(curve, cf.date)
    end
    return total / df_settle
end

"""
    CurveTwist(short_bps, long_bps)

A twist of the zero curve: the short end moves by `short_bps`
basis points and the long end by `long_bps`, with the shift at
each pillar interpolated linearly in pillar time between the first
and last pillars. Equal ends give a parallel shift; a single-pillar
curve takes the short-end shift. Both ends at zero leave the curve
unchanged.
"""
struct CurveTwist
    short_bps::Float64
    long_bps::Float64

    function CurveTwist(short_bps::Real, long_bps::Real)
        short_bps = float(short_bps)
        long_bps = float(long_bps)
        isfinite(short_bps) ||
            throw(ArgumentError("short_bps must be finite"))
        isfinite(long_bps) ||
            throw(ArgumentError("long_bps must be finite"))
        return new(short_bps, long_bps)
    end
end

"""
    twist_curve(curve, twist)

A copy of `curve` with every pillar's zero rate moved by the
twist's interpolated shift at that pillar. The anchor and pillars
are unchanged, and `curve` itself is not modified.
"""
function twist_curve(curve::ZeroCurve, twist::CurveTwist)
    p, z = curve.pillars, curve.zeros
    isempty(p) && throw(ArgumentError("curve has no pillars"))
    length(p) == 1 &&
        return ZeroCurve(curve.anchor, copy(p),
                         [z[1] + twist.short_bps / 1e4])
    span = p[end] - p[1]
    zeros = [z[i] + (twist.short_bps +
                     (twist.long_bps - twist.short_bps) *
                     (p[i] - p[1]) / span) / 1e4
             for i in eachindex(p)]
    return ZeroCurve(curve.anchor, copy(p), zeros)
end

"""
    StressScenario(twist, overlay)

One portfolio stress scenario: a `CurveTwist` of the pricing curve
combined with a `HazardOverlay` on the cash flows. The no-argument
form is the empty scenario (no twist, zero hazard) and reprices
every instrument at its base price.
"""
struct StressScenario
    twist::CurveTwist
    overlay::HazardOverlay
end

StressScenario() = StressScenario(CurveTwist(0.0, 0.0),
                                  HazardOverlay(0.0, 0.0))

"""
    StressResult(base_price, stressed_price, rate_loss, credit_loss, interaction_loss, total_loss)

The outcome of one scenario on one instrument: the base and
stressed full prices, and the loss attribution. `rate_loss` is the
loss from the curve twist alone (overlay off), `credit_loss` the
loss from the overlay alone (curve untwisted), and
`interaction_loss` the remainder, so the three sum to
`total_loss`, the base price minus the stressed price. A component
is negative when that leg of the scenario gains money on its own
(a downward twist, for instance).
"""
struct StressResult
    base_price::Float64
    stressed_price::Float64
    rate_loss::Float64
    credit_loss::Float64
    interaction_loss::Float64
    total_loss::Float64
end

"""
    stress_scenario(ctx, terms, scenario)

Stress one instrument under `scenario` in the curve context `ctx`
and attribute the loss. The stressed price applies the twist and
the overlay together; the two single-leg prices behind the
attribution apply each on its own.
"""
function stress_scenario(ctx::ValuationContext{ZeroCurve},
                         terms::SukukTerms, scenario::StressScenario)
    base = price(ctx, terms)
    twisted = ValuationContext(ctx.settlement,
                               twist_curve(ctx.basis, scenario.twist);
                               daycount=ctx.daycount)
    rate_price = price(twisted, terms)
    credit_price = stressed_price(ctx, terms, scenario.overlay)
    stressed = stressed_price(twisted, terms, scenario.overlay)
    rate_loss = base - rate_price
    credit_loss = base - credit_price
    total_loss = base - stressed
    interaction_loss = total_loss - rate_loss - credit_loss
    return StressResult(base, stressed, rate_loss, credit_loss,
                        interaction_loss, total_loss)
end

"""
    PortfolioStress(results, base_value, stressed_value, rate_loss, credit_loss, interaction_loss, total_loss)

The outcome of one scenario on a whole portfolio: one
`StressResult` per instrument, in the order the instruments were
given, and the portfolio totals, which are the sums of the
per-instrument figures with the same attribution split.
"""
struct PortfolioStress
    results::Vector{StressResult}
    base_value::Float64
    stressed_value::Float64
    rate_loss::Float64
    credit_loss::Float64
    interaction_loss::Float64
    total_loss::Float64
end

"""
    stress_scenario(ctx, terms::Vector, scenario)

Stress every instrument in `terms` under `scenario` and aggregate
the per-instrument results into a `PortfolioStress`.
"""
function stress_scenario(ctx::ValuationContext{ZeroCurve},
                         terms::Vector{SukukTerms},
                         scenario::StressScenario)
    isempty(terms) && throw(ArgumentError("no instruments given"))
    results = [stress_scenario(ctx, t, scenario) for t in terms]
    return PortfolioStress(results,
                           sum(r.base_price for r in results),
                           sum(r.stressed_price for r in results),
                           sum(r.rate_loss for r in results),
                           sum(r.credit_loss for r in results),
                           sum(r.interaction_loss for r in results),
                           sum(r.total_loss for r in results))
end

# ---------------------------------------------------------------------------
# Position layer: portfolio cash-flow engine.
#
# A Position keeps the source schedule behind a holding: the terms,
# how many certificates are held, the settlement date the receipts
# are measured from, the currency those receipts are paid in, and
# optionally the clean quote per certificate, which must be
# positive when stated. Portfolio quantities
# are then computed from the dated receipts themselves. The
# portfolio IRR solves for the single yield that reprices the
# aggregate receipts to the portfolio value; the value-weighted
# average yield averages the individual yields and is labeled as
# such wherever it appears.
#
# Currencies are never mixed silently. Aggregating positions paid
# in different currencies requires an FxConversion for each foreign
# currency, carrying its rate, its valuation date and its source,
# and the valuation date must be the portfolio settlement date: a
# conversion observed on another day prices a different portfolio.
# ---------------------------------------------------------------------------

function _currency_code(currency)
    (currency isa AbstractString || currency isa Symbol) ||
        throw(ArgumentError("currency must be a three-letter code, " *
                            "got \"$currency\""))
    code = uppercase(strip(String(currency)))
    # ASCII only: isletter admits codes such as a three-letter
    # string ending in an accented letter, which is not a currency
    # code and would never match a conversion stated in ASCII.
    (length(code) == 3 && all(c -> 'A' <= c <= 'Z', code)) ||
        throw(ArgumentError("currency must be a three-letter code, " *
                            "got \"$currency\""))
    return code
end

"""
    Position(terms, quantity, settlement, currency; clean_quote=nothing)

One portfolio position: `quantity` certificates of `terms` (each
certificate carries the face in `terms`), held from `settlement`,
with receipts paid in `currency`, a three-letter code such as
"USD" or "AED". A negative quantity is a short position. The
optional `clean_quote` is the quoted clean price per certificate in
`currency` and must be positive when stated; with it, the position
has a quote-based full value of
`quantity * (clean_quote + accrued profit per certificate)`.

Settlement must lie on or after issue and before maturity, so the
position always has receipts still to come.
"""
struct Position
    terms::SukukTerms
    quantity::Float64
    settlement::Date
    currency::String
    clean_quote::Union{Nothing,Float64}

    function Position(terms::SukukTerms, quantity::Real,
                      settlement::Date, currency;
                      clean_quote::Union{Nothing,Real}=nothing)
        quantity = _checked_float(quantity, "quantity")
        isfinite(quantity) ||
            throw(ArgumentError("quantity must be finite"))
        quantity == 0 &&
            throw(ArgumentError("quantity cannot be zero"))
        settlement < terms.issue &&
            throw(ArgumentError("settlement must not precede issue"))
        settlement >= terms.maturity &&
            throw(ArgumentError("settlement must precede maturity"))
        quote_value = clean_quote === nothing ? nothing :
                      _checked_float(clean_quote, "clean_quote")
        if quote_value !== nothing &&
           !(isfinite(quote_value) && quote_value > 0)
            throw(ArgumentError("clean_quote must be positive " *
                                "and finite"))
        end
        return new(terms, quantity, settlement,
                   _currency_code(currency), quote_value)
    end
end

"""
    FxConversion(from_currency, to_currency, rate, valuation_date, source)

A sourced currency conversion: one unit of `from_currency` is
`rate` units of `to_currency`, observed on `valuation_date`
according to `source`. The source must be stated; an unsourced rate
is not a conversion this library will aggregate with. Portfolio
aggregation accepts a conversion only when its valuation date is
the portfolio settlement date.
"""
struct FxConversion
    from_currency::String
    to_currency::String
    rate::Float64
    valuation_date::Date
    source::String

    function FxConversion(from_currency, to_currency, rate::Real,
                          valuation_date::Date, source)
        rate = _checked_float(rate, "conversion rate")
        (isfinite(rate) && rate > 0) ||
            throw(ArgumentError("conversion rate must be positive " *
                                "and finite"))
        source = _checked_label(source,
                                "a currency conversion source")
        from_code = _currency_code(from_currency)
        to_code = _currency_code(to_currency)
        from_code == to_code &&
            throw(ArgumentError("conversion currencies must differ"))
        return new(from_code, to_code, rate, valuation_date, source)
    end
end

# Common settlement and base currency of a portfolio, with the
# conversion factor into the base currency for each position.
# Every position must settle on the same date: receipts measured
# from different settlement dates do not form one portfolio. The
# base currency defaults to the first position's currency.
function _portfolio_frame(positions::Vector{Position};
                          base_currency=nothing,
                          fx::Vector{FxConversion}=FxConversion[])
    isempty(positions) && throw(ArgumentError("no positions given"))
    # Two conversions for one currency pair make the aggregate
    # depend on list order: the first match used to win silently,
    # so the same portfolio valued differently when the list was
    # reversed. A stated conversion set must be unambiguous.
    pairs = [(c.from_currency, c.to_currency) for c in fx]
    length(unique(pairs)) == length(pairs) ||
        throw(ArgumentError("duplicate currency conversion for " *
                            "one currency pair; state each pair once"))
    settlement = positions[1].settlement
    all(p -> p.settlement == settlement, positions) ||
        throw(ArgumentError("all positions must share one " *
                            "settlement date"))
    base = base_currency === nothing ? positions[1].currency :
           _currency_code(base_currency)
    factors = Float64[]
    for p in positions
        if p.currency == base
            push!(factors, 1.0)
            continue
        end
        i = findfirst(c -> c.from_currency == p.currency &&
                           c.to_currency == base, fx)
        i === nothing &&
            throw(ArgumentError("position in $(p.currency) cannot " *
                                "be aggregated into $base without " *
                                "a sourced FxConversion"))
        conversion = fx[i]
        conversion.valuation_date == settlement ||
            throw(ArgumentError("the $(p.currency) to $base " *
                                "conversion is dated " *
                                "$(conversion.valuation_date), not " *
                                "the settlement date $settlement"))
        push!(factors, conversion.rate)
    end
    return settlement, base, factors
end

"""
    position_cashflows(position)

The dated receipts still to come on `position`, in its own
currency: the remaining schedule of its terms, scaled by its
quantity. Flows dated on or before settlement belong to the seller
and are excluded.
"""
function position_cashflows(position::Position)
    remaining = remaining_cashflows(payment_schedule(position.terms),
                                    position.settlement)
    return [CashFlow(cf.date, position.quantity * cf.amount)
            for cf in remaining]
end

"""
    aggregate_cashflows(positions; base_currency=nothing, fx=FxConversion[])

Total dated receipts of the portfolio, in the base currency:
every position's remaining cash flows, scaled by quantity,
converted where a sourced `FxConversion` is supplied, merged by
date and sorted. All positions must share one settlement date.
Positions in a currency other than the base currency (the first
position's currency unless `base_currency` is given) are rejected
unless `fx` carries a conversion for that currency dated at
settlement, so AED and USD receipts are never added together by
accident.
"""
function aggregate_cashflows(positions::Vector{Position};
                             base_currency=nothing,
                             fx::Vector{FxConversion}=FxConversion[])
    _, _, factors = _portfolio_frame(positions;
                                     base_currency=base_currency, fx=fx)
    totals = Dict{Date,Float64}()
    for (p, factor) in zip(positions, factors)
        for cf in position_cashflows(p)
            totals[cf.date] = get(totals, cf.date, 0.0) +
                              factor * cf.amount
        end
    end
    dates = sort!(collect(keys(totals)))
    return [CashFlow(d, totals[d]) for d in dates]
end

"""
    position_full_value(position, ctx) / position_full_value(position)

Full (dirty) value of one position in its own currency. With a
valuation context, the terms are repriced in full under `ctx`,
whose settlement must be the position's settlement, and scaled by
quantity. Without one, the value comes from the position's clean
quote plus accrued profit per certificate, and a position with no
quote is rejected.
"""
function position_full_value(position::Position, ctx::ValuationContext)
    ctx.settlement == position.settlement ||
        throw(ArgumentError("valuation settlement " *
                            "$(ctx.settlement) differs from the " *
                            "position settlement " *
                            "$(position.settlement)"))
    return position.quantity * price(ctx, position.terms)
end

function position_full_value(position::Position)
    position.clean_quote === nothing &&
        throw(ArgumentError("position in $(position.terms.name) " *
                            "has no clean quote to value from"))
    accrued = position.settlement == position.terms.issue ? 0.0 :
              accrued_profit(position.terms, position.settlement)
    return position.quantity * (position.clean_quote + accrued)
end

"""
    portfolio_full_value(positions, ctx; base_currency=nothing, fx=FxConversion[])
    portfolio_full_value(positions; base_currency=nothing, fx=FxConversion[])

Full value of the portfolio in the base currency. With a valuation
context every position is repriced exactly under `ctx` and the
values are summed after conversion; without one, each position is
valued from its clean quote plus accrued profit. The currency
rules of `aggregate_cashflows` apply in both forms. Doubling every
quantity doubles the value, and a single position reproduces its
own full price times its quantity.
"""
function portfolio_full_value(positions::Vector{Position},
                              ctx::ValuationContext;
                              base_currency=nothing,
                              fx::Vector{FxConversion}=FxConversion[])
    settlement, _, factors = _portfolio_frame(positions;
                                              base_currency=base_currency,
                                              fx=fx)
    ctx.settlement == settlement ||
        throw(ArgumentError("valuation settlement " *
                            "$(ctx.settlement) differs from the " *
                            "portfolio settlement $settlement"))
    return sum(factor * position_full_value(p, ctx)
               for (p, factor) in zip(positions, factors))
end

function portfolio_full_value(positions::Vector{Position};
                              base_currency=nothing,
                              fx::Vector{FxConversion}=FxConversion[])
    _, _, factors = _portfolio_frame(positions;
                                     base_currency=base_currency, fx=fx)
    return sum(factor * position_full_value(p)
               for (p, factor) in zip(positions, factors))
end

"""
    portfolio_irr(positions, full_value; m=2, base_currency=nothing, fx=FxConversion[])
    portfolio_irr(positions, ctx; m=2, base_currency=nothing, fx=FxConversion[])

Internal rate of return of the portfolio: the nominal annual yield,
compounded `m` times per year, at which the aggregate dated
receipts discount to `full_value` (or to the portfolio full value
under `ctx`). This is the yield of the portfolio as one instrument,
computed from its receipts and their dates. It is not the
value-weighted average of the individual yields; see
`weighted_average_yield`, which generally gives a different number.

Returns NaN where the IRR is not definable, at a non-positive or
non-finite full value.
"""
function portfolio_irr(positions::Vector{Position}, full_value::Real;
                       m::Int=2, base_currency=nothing,
                       fx::Vector{FxConversion}=FxConversion[])
    settlement, _, _ = _portfolio_frame(positions;
                                        base_currency=base_currency,
                                        fx=fx)
    agg = aggregate_cashflows(positions; base_currency=base_currency,
                              fx=fx)
    return ytm_from_price(agg, float(full_value), settlement; m=m)
end

function portfolio_irr(positions::Vector{Position},
                       ctx::ValuationContext;
                       m::Int=2, base_currency=nothing,
                       fx::Vector{FxConversion}=FxConversion[])
    value = portfolio_full_value(positions, ctx;
                                 base_currency=base_currency, fx=fx)
    return portfolio_irr(positions, value; m=m,
                         base_currency=base_currency, fx=fx)
end

"""
    weighted_average_yield(holdings)
    weighted_average_yield(positions, ctx; m=2, base_currency=nothing, fx=FxConversion[])

Value-weighted average of the individual yields: each instrument's
own yield to maturity (implied by its full value under `ctx`, for
positions) weighted by its share of portfolio value. The label is
the point: this averages yields, so a receipt's date enters only
through its own instrument's yield. The portfolio's own yield, from
the aggregate receipts, is `portfolio_irr`. Every position value
must be positive for the weights to be shares of the portfolio.
"""
weighted_average_yield(holdings::Vector{Holding}) = weighted_ytm(holdings)

function weighted_average_yield(positions::Vector{Position},
                                ctx::ValuationContext;
                                m::Int=2, base_currency=nothing,
                                fx::Vector{FxConversion}=FxConversion[])
    settlement, _, factors = _portfolio_frame(positions;
                                              base_currency=base_currency,
                                              fx=fx)
    ctx.settlement == settlement ||
        throw(ArgumentError("valuation settlement " *
                            "$(ctx.settlement) differs from the " *
                            "portfolio settlement $settlement"))
    values = [factor * position_full_value(p, ctx)
              for (p, factor) in zip(positions, factors)]
    all(v -> v > 0, values) ||
        throw(ArgumentError("weighted average yield needs every " *
                            "position value to be positive"))
    yields = [ytm_from_price(position_cashflows(p),
                             position_full_value(p, ctx),
                             settlement; m=m)
              for p in positions]
    return sum(values .* yields) / sum(values)
end

"""
    CurveExposures(base_currency, pillars, key_rate_dv01s, parallel_dv01, base_value)

Curve exposure of a portfolio in its base currency: the key-rate
DV01 at every pillar of the pricing curve (the fall in portfolio
full value per basis point rise in that pillar alone), the parallel
DV01 for a one basis point rise in every pillar at once, and the
base full value the exposures are measured at. The key-rate entries
sum to the parallel DV01 up to second-order cross terms.
"""
struct CurveExposures
    base_currency::String
    pillars::Vector{Float64}
    key_rate_dv01s::Vector{Float64}
    parallel_dv01::Float64
    base_value::Float64
end

"""
    curve_exposures(positions, ctx; base_currency=nothing, fx=FxConversion[])

Aggregate curve exposure of the portfolio under the zero-curve
context `ctx`: each position's key-rate and parallel DV01s, scaled
by quantity, converted into the base currency and summed. The
currency rules of `aggregate_cashflows` apply.
"""
function curve_exposures(positions::Vector{Position},
                         ctx::ValuationContext{ZeroCurve};
                         base_currency=nothing,
                         fx::Vector{FxConversion}=FxConversion[])
    settlement, base, factors = _portfolio_frame(positions;
                                                 base_currency=base_currency,
                                                 fx=fx)
    ctx.settlement == settlement ||
        throw(ArgumentError("valuation settlement " *
                            "$(ctx.settlement) differs from the " *
                            "portfolio settlement $settlement"))
    key_rates = zeros(length(ctx.basis.pillars))
    parallel = 0.0
    for (p, factor) in zip(positions, factors)
        scale = factor * p.quantity
        key_rates .+= scale .* key_rate_dv01s(ctx, p.terms)
        parallel += scale * curve_dv01(ctx, p.terms)
    end
    base_value = portfolio_full_value(positions, ctx;
                                      base_currency=base_currency,
                                      fx=fx)
    return CurveExposures(base, copy(ctx.basis.pillars), key_rates,
                          parallel, base_value)
end

"""
    PortfolioCurveScenario(base_value, stressed_value, change, base_currency)

One zero-curve scenario on a whole portfolio, all in the base
currency: the base full value, the stressed full value from exact
repricing of every position on the moved curve, and the change,
stressed minus base. The change is negative in an adverse scenario
(rates up, value down) and positive in a beneficial one.
"""
struct PortfolioCurveScenario
    base_value::Float64
    stressed_value::Float64
    change::Float64
    base_currency::String
end

"""
    portfolio_curve_scenario(positions, ctx, twist; base_currency=nothing, fx=FxConversion[])
    portfolio_curve_scenario(positions, ctx, shift_bps; base_currency=nothing, fx=FxConversion[])

Reprice the whole portfolio exactly under a moved zero curve: a
`CurveTwist` of the context curve, or a parallel shift of
`shift_bps` basis points (positive is adverse for a long portfolio,
negative beneficial). Every position is repriced in full on the
moved curve, never approximated from duration or DV01, and the
currency rules of `aggregate_cashflows` apply to both values.
"""
function portfolio_curve_scenario(positions::Vector{Position},
                                  ctx::ValuationContext{ZeroCurve},
                                  twist::CurveTwist;
                                  base_currency=nothing,
                                  fx::Vector{FxConversion}=FxConversion[])
    _, base, _ = _portfolio_frame(positions;
                                  base_currency=base_currency, fx=fx)
    base_value = portfolio_full_value(positions, ctx;
                                      base_currency=base_currency,
                                      fx=fx)
    moved = ValuationContext(ctx.settlement,
                             twist_curve(ctx.basis, twist);
                             daycount=ctx.daycount)
    stressed_value = portfolio_full_value(positions, moved;
                                          base_currency=base_currency,
                                          fx=fx)
    return PortfolioCurveScenario(base_value, stressed_value,
                                  stressed_value - base_value, base)
end

function portfolio_curve_scenario(positions::Vector{Position},
                                  ctx::ValuationContext{ZeroCurve},
                                  shift_bps::Real;
                                  base_currency=nothing,
                                  fx::Vector{FxConversion}=FxConversion[])
    shift = float(shift_bps)
    isfinite(shift) ||
        throw(ArgumentError("shift_bps must be finite"))
    return portfolio_curve_scenario(positions, ctx,
                                    CurveTwist(shift, shift);
                                    base_currency=base_currency, fx=fx)
end
