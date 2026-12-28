"""
Liability immunization: build the cheapest long-only sukuk
portfolio whose value and curve exposure match a dated liability
schedule.

The position layer values a portfolio that already exists and the
ladder reports where its receipts sit. This file answers the
inverse question a portfolio manager actually starts from: given
payments that must be made on known dates, and a shelf of
candidate sukuk with market quotes, which holdings fund those
payments while leaving the surplus insensitive to curve moves?

The construction is Redington immunization, strengthened from a
single parallel duration number to the full key-rate profile:

- present value and parallel DV01 of assets equal those of the
  liabilities exactly, in both matching modes;
- key-rate DV01 at every pillar of the pricing curve matches the
  liability key-rate DV01 at that pillar within a tolerance band
  (`match=:key_rate`, the default), so steepeners and flatteners
  are neutralised to first order and not only parallel shifts.
  The band is not a fudge: exact pillar equality is generally
  impossible, because coupon-bearing candidates always carry some
  short-pillar exposure that a bullet liability does not, so the
  band width is stated (`key_rate_tolerance`, as a fraction of
  liability parallel DV01) and a quadratic penalty on the
  residual inside the band pulls the profile toward the liability
  profile instead of letting it rest on a band edge.
  `match=:parallel` keeps the residual penalty without the
  bands, for shelves too small to span every pillar;
- dollar convexity of assets is at least that of liabilities
  (`convexity_floor=true`, the default), so a large parallel move
  in either direction leaves a surplus rather than a deficit.
  Convexity is bought with dispersion and key-rate matching with
  concentration, so the two constraints trade off directly: a
  band too narrow to admit a barbell makes the pair infeasible,
  and the report says so instead of quietly dropping either.

Subject to those constraints and to long-only holdings with an
optional per-candidate share cap, the optimizer minimises the
purchase cost at the candidates' clean quotes (falling back to
curve value where no quote is stated), so paper trading cheap to
the curve is bought first. A small quadratic concentration
penalty keeps the solution unique and spreads weight across
near-identical candidates instead of cornering into one name; at
the default penalty the cost distortion is below a basis point of
the liability value. The quadratic program is solved by an
infeasible-start primal-dual interior-point method written here
on `LinearAlgebra` alone, in value-share variables so every
constraint row is scaled to order one.

Infeasibility is a reported outcome, not an exception and never a
silently relaxed portfolio: when no long-only portfolio on the
shelf can match the liabilities, the result carries
`status=:infeasible`, zero lots and a message naming the blocking
condition where a necessary condition proves it (share caps that
cannot fund the liability, a liability key-rate exposure outside
the range the candidates span, or a convexity floor above every
candidate). Every optimal result is verified by exact repricing:
the surplus is recomputed under parallel shifts and twists of the
curve, repricing assets and liabilities in full rather than
trusting the duration arithmetic that built the portfolio.
"""

using Dates
using LinearAlgebra

"""
    ImmunizationScenario(name, asset_value, liability_value, surplus)

Exact repricing of an immunized portfolio and its liabilities
under one moved curve: both full values in the base currency and
the surplus, assets minus liabilities. The base scenario surplus
is zero up to solver tolerance by construction; the shifted
scenarios are the verification that the construction worked.
"""
struct ImmunizationScenario
    name::String
    asset_value::Float64
    liability_value::Float64
    surplus::Float64
end

"""
    ImmunizationResult(...)

Outcome of `immunize`. `status` is `:optimal` or `:infeasible`
and `message` states the outcome in words. `lots` aligns with the
candidate list (one lot is the candidate `Position` as stated, so
`quantities` is lots times each candidate quantity) and `shares`
is each holding's share of asset value. `positions` holds the
constructed long positions with nonzero weight, ready for
`portfolio_ladder`, `curve_exposures` and the rest of the
position layer. `cost` is the purchase cost at clean quotes plus
accrued profit, in `base_currency`; `asset_value` and
`liability_value` are curve present values and `surplus` their
difference. The key-rate DV01 vectors are per pillar of the
pricing curve, assets, liabilities and their residual, and the
dollar convexities are second derivatives of value under a
parallel zero-rate shift. `scenarios` reprices both sides exactly
under shifted and twisted curves. On an infeasible result the
lots, shares and asset figures are zero and `positions` and
`scenarios` are empty.
"""
struct ImmunizationResult
    status::Symbol
    message::String
    base_currency::String
    names::Vector{String}
    lots::Vector{Float64}
    quantities::Vector{Float64}
    shares::Vector{Float64}
    positions::Vector{Position}
    cost::Float64
    liability_value::Float64
    asset_value::Float64
    surplus::Float64
    liability_key_rate_dv01::Vector{Float64}
    asset_key_rate_dv01::Vector{Float64}
    key_rate_residual::Vector{Float64}
    liability_parallel_dv01::Float64
    asset_parallel_dv01::Float64
    liability_dollar_convexity::Float64
    asset_dollar_convexity::Float64
    scenarios::Vector{ImmunizationScenario}
    iterations::Int
end

# Dollar convexity of dated flows under a parallel shift of every
# zero rate: value as a function of the shift s is
# sum(amount * exp(-s * tau) * df(date) / df(settlement)) with tau
# the Actual/365 time from settlement, so the second derivative at
# s = 0 weights each present value by tau^2. Flows on or before
# settlement are settled and excluded, as in `price`.
function _dollar_convexity(cfs::Vector{CashFlow}, curve::ZeroCurve,
                           settlement::Date)
    df_settle = discount(curve, settlement)
    total = 0.0
    for cf in cfs
        cf.date > settlement || continue
        tau = yearfrac(settlement, cf.date, :actual_365)
        total += tau^2 * cf.amount * discount(curve, cf.date) /
                 df_settle
    end
    return total
end

# Key-rate DV01 of a bare cash-flow schedule (the liabilities) by
# the same pillar-bump repricing the asset side uses.
function _cashflow_key_rate_dv01(cfs::Vector{CashFlow},
                                 ctx::ValuationContext{ZeroCurve})
    base = price(ctx, cfs)
    return [begin
                bumped = ValuationContext(
                    ctx.settlement,
                    bump_pillar(ctx.basis, i, 1.0);
                    daycount=ctx.daycount)
                base - price(bumped, cfs)
            end for i in eachindex(ctx.basis.pillars)]
end

function _cashflow_parallel_dv01(cfs::Vector{CashFlow},
                                 ctx::ValuationContext{ZeroCurve})
    curve = ctx.basis
    bumped = ZeroCurve(curve.anchor, copy(curve.pillars),
                       curve.zeros .+ 1e-4)
    moved = ValuationContext(ctx.settlement, bumped;
                             daycount=ctx.daycount)
    return price(ctx, cfs) - price(moved, cfs)
end

# Primal-dual interior point for
#   min  (1/2) * w'Qw + c'w   s.t.  A w = b,  G w >= h,
# in value-share variables w. Returns (w, converged, iterations,
# primal_residual). Infeasible start, Mehrotra predictor-corrector.
function _immunization_qp(c::Vector{Float64}, Q::Matrix{Float64},
                          A::Matrix{Float64}, b::Vector{Float64},
                          G::Matrix{Float64}, h::Vector{Float64},
                          upper::Vector{Float64})
    n = length(c)
    m = length(b)
    p = length(h)
    w = clamp.(pinv(A) * b, 1e-4, upper)
    s = max.(G * w .- h, 1e-4)
    z = 1.0 ./ max.(s, 1e-2)
    y = zeros(m)
    converged = false
    primal_residual = Inf
    iterations = 0
    for iter in 1:100
        iterations = iter
        r_d = Q * w .+ c .- A' * y .- G' * z
        r_p = A * w .- b
        r_g = G * w .- s .- h
        mu = dot(s, z) / p
        primal_residual = maximum(abs, r_p; init=0.0)
        if primal_residual < 1e-11 &&
           maximum(abs, r_d; init=0.0) < 1e-10 &&
           maximum(abs, r_g; init=0.0) < 1e-11 && mu < 1e-12
            converged = true
            break
        end
        # One Newton step for a given complementarity right-hand
        # side, eliminating the slack and multiplier steps.
        function newton(rhs_c)
            weights = z ./ s
            H = Q .+ G' * (weights .* G)
            for i in 1:n
                H[i, i] += 1e-13
            end
            rhs_w = -r_d .+ G' * (rhs_c ./ s .- weights .* r_g)
            kkt = [H -A'; A -1e-13 * Matrix{Float64}(I, m, m)]
            rhs = [rhs_w; -r_p]
            sol = try
                lu(kkt) \ rhs
            catch err
                err isa SingularException || rethrow()
                pinv(kkt) * rhs
            end
            dw = sol[1:n]
            dy = sol[(n + 1):(n + m)]
            ds = G * dw .+ r_g
            dz = rhs_c ./ s .- weights .* ds
            return dw, dy, ds, dz
        end
        function step_length(v, dv)
            alpha = 1.0
            for i in eachindex(v)
                if dv[i] < 0
                    alpha = min(alpha, -v[i] / dv[i])
                end
            end
            return alpha
        end
        dw, dy, ds, dz = newton(-s .* z)
        alpha_aff = min(step_length(s, ds), step_length(z, dz))
        mu_aff = dot(s .+ alpha_aff .* ds,
                     z .+ alpha_aff .* dz) / p
        sigma = mu > 0 ? clamp((mu_aff / mu)^3, 0.0, 1.0) : 0.0
        dw, dy, ds, dz = newton(-s .* z .- ds .* dz .+ sigma * mu)
        alpha = 0.99 * min(1.0, step_length(s, ds),
                           step_length(z, dz))
        alpha < 1e-13 && break
        w .+= alpha .* dw
        y .+= alpha .* dy
        s .+= alpha .* ds
        z .+= alpha .* dz
        all(isfinite, w) && all(isfinite, s) && all(isfinite, z) ||
            break
    end
    return w, converged, iterations, primal_residual
end

"""
    immunize(liabilities, candidates, ctx; base_currency=nothing,
             fx=FxConversion[], match=:key_rate,
             convexity_floor=true, max_share=nothing,
             concentration_penalty=1e-4, key_rate_tolerance=0.10,
             key_rate_penalty=10.0) -> ImmunizationResult

Build the cheapest long-only portfolio of `candidates` funding
`liabilities` under the zero-curve context `ctx`.

`liabilities` is a vector of dated `CashFlow`s owed after
settlement, in the base currency, with positive amounts; flows on
one date are merged. Each candidate is a `Position` stating one
lot: the optimizer chooses a non-negative number of lots of each,
so the constructed quantity is lots times the candidate quantity.
Candidates must settle on the context settlement date, be long,
and follow the currency rules of the position layer, with sourced
`fx` conversions dated at settlement for foreign-currency paper.
A candidate with a clean quote is bought at that quote plus
accrued profit; without one it is bought at curve value, so the
cost objective only discriminates where market quotes differ from
the curve.

The portfolio matches the liability present value exactly and,
with `match=:key_rate` (default), the liability key-rate DV01 at
every pillar within `key_rate_tolerance` times the liability
parallel DV01, with the residual inside the band penalised
quadratically at `key_rate_penalty` so the profile is centred
rather than parked on a band edge; with `match=:parallel` the
bands are dropped and the residual penalty alone shapes the
profile. Present value and parallel DV01 match exactly in both
modes. A zero tolerance demands exact pillar equality, which
coupon-bearing shelves generally cannot deliver against bullet
liabilities, and is then reported infeasible. With `convexity_floor=true` (default) asset dollar
convexity must be at least the liability dollar convexity.
`max_share` caps each candidate's share of asset value, as one
number or one per candidate. `concentration_penalty` is the
quadratic penalty on value shares in the objective; zero removes
it and identical candidates may then split arbitrarily.

Returns an `ImmunizationResult` with `status=:optimal` and exact
repricing scenarios, or `status=:infeasible` with zero lots and
the blocking condition named. Malformed input (settled or
non-positive liabilities, short candidates, mismatched settlement
dates, an unknown `match`, a share cap outside (0, 1]) throws
`ArgumentError`.
"""
function immunize(liabilities::Vector{CashFlow},
                  candidates::Vector{Position},
                  ctx::ValuationContext{ZeroCurve};
                  base_currency=nothing,
                  fx::Vector{FxConversion}=FxConversion[],
                  match::Symbol=:key_rate,
                  convexity_floor::Bool=true,
                  max_share=nothing,
                  concentration_penalty::Real=1e-4,
                  key_rate_tolerance::Real=0.10,
                  key_rate_penalty::Real=10.0)
    match in (:key_rate, :parallel) ||
        throw(ArgumentError("match must be :key_rate or :parallel, " *
                            "got :$match"))
    penalty = _checked_float(concentration_penalty,
                             "concentration_penalty")
    (isfinite(penalty) && penalty >= 0) ||
        throw(ArgumentError("concentration_penalty must be " *
                            "non-negative and finite"))
    tolerance = _checked_float(key_rate_tolerance,
                               "key_rate_tolerance")
    (isfinite(tolerance) && tolerance >= 0) ||
        throw(ArgumentError("key_rate_tolerance must be " *
                            "non-negative and finite"))
    kr_penalty = _checked_float(key_rate_penalty, "key_rate_penalty")
    (isfinite(kr_penalty) && kr_penalty >= 0) ||
        throw(ArgumentError("key_rate_penalty must be " *
                            "non-negative and finite"))
    isempty(liabilities) &&
        throw(ArgumentError("no liabilities given"))
    isempty(candidates) &&
        throw(ArgumentError("no candidates given"))
    settlement = ctx.settlement
    merged = Dict{Date,Float64}()
    for cf in liabilities
        cf.amount > 0 || throw(ArgumentError(
            "liability amounts must be positive, got " *
            "$(cf.amount) on $(cf.date)"))
        cf.date > settlement || throw(ArgumentError(
            "liability dated $(cf.date) is not after settlement " *
            "$settlement"))
        merged[cf.date] = get(merged, cf.date, 0.0) + cf.amount
    end
    liability_cfs = [CashFlow(d, merged[d])
                     for d in sort!(collect(keys(merged)))]
    frame_settlement, base, factors =
        _portfolio_frame(candidates; base_currency=base_currency,
                         fx=fx)
    frame_settlement == settlement || throw(ArgumentError(
        "candidate settlement $frame_settlement differs from the " *
        "valuation settlement $settlement"))
    n = length(candidates)
    caps = if max_share === nothing
        ones(n)
    elseif max_share isa Real && !(max_share isa Bool)
        fill(_checked_float(max_share, "max_share"), n)
    else
        length(max_share) == n || throw(ArgumentError(
            "max_share must be one number or one cap per candidate"))
        [_checked_float(v, "max_share") for v in max_share]
    end
    all(cap -> isfinite(cap) && 0 < cap <= 1, caps) ||
        throw(ArgumentError("max_share caps must lie in (0, 1]"))

    names = [p.terms.name for p in candidates]
    liability_value = price(ctx, liability_cfs)
    (isfinite(liability_value) && liability_value > 0) ||
        throw(ArgumentError("liabilities have no positive finite " *
                            "present value"))
    liability_kr = _cashflow_key_rate_dv01(liability_cfs, ctx)
    liability_parallel = _cashflow_parallel_dv01(liability_cfs, ctx)
    liability_convexity = _dollar_convexity(liability_cfs, ctx.basis,
                                            settlement)

    pv = Float64[]
    cost = Float64[]
    kr = Vector{Float64}[]
    parallel = Float64[]
    convexity = Float64[]
    for (p, factor) in zip(candidates, factors)
        p.quantity > 0 || throw(ArgumentError(
            "candidate $(p.terms.name) must be long: quantity " *
            "$(p.quantity) is not positive"))
        lot_value = factor * position_full_value(p, ctx)
        (isfinite(lot_value) && lot_value > 0) || throw(ArgumentError(
            "candidate $(p.terms.name) has no positive finite " *
            "curve value"))
        lot_cost = p.clean_quote === nothing ? lot_value :
                   factor * position_full_value(p)
        (isfinite(lot_cost) && lot_cost > 0) || throw(ArgumentError(
            "candidate $(p.terms.name) has no positive finite cost"))
        push!(pv, lot_value)
        push!(cost, lot_cost)
        push!(kr, factor * p.quantity *
                  key_rate_dv01s(ctx, p.terms))
        push!(parallel, factor * p.quantity *
                        curve_dv01(ctx, p.terms))
        push!(convexity, factor *
              _dollar_convexity(position_cashflows(p), ctx.basis,
                                settlement))
    end

    function infeasible(message, iterations=0)
        return ImmunizationResult(
            :infeasible, message, base, names, zeros(n), zeros(n),
            zeros(n), Position[], 0.0, liability_value, 0.0,
            -liability_value, liability_kr,
            zeros(length(liability_kr)), -liability_kr,
            liability_parallel, 0.0, liability_convexity, 0.0,
            ImmunizationScenario[], iterations)
    end

    # Necessary conditions, checked before solving so a proven
    # impossibility is named exactly. In value shares the matched
    # exposures are convex combinations of candidate exposures, so
    # a liability exposure outside the candidate range cannot be
    # matched by any long-only portfolio, capped or not.
    sum(caps) < 1 - 1e-12 && return infeasible(
        "share caps sum to $(round(sum(caps), digits=4)), below " *
        "the full funding share of 1")
    if match === :key_rate
        liability_parallel > 0 || return infeasible(
            "liability parallel DV01 is not positive, so key-rate " *
            "tolerance bands cannot be scaled")
        band = tolerance * liability_parallel / liability_value
        for i in eachindex(liability_kr)
            target = liability_kr[i] / liability_value
            ratios = [kr[j][i] / pv[j] for j in 1:n]
            if target < minimum(ratios) - band - 1e-12 ||
               target > maximum(ratios) + band + 1e-12
                return infeasible(
                    "liability key-rate DV01 at pillar " *
                    "$(ctx.basis.pillars[i])y is outside the range " *
                    "the candidates span by more than the stated " *
                    "tolerance band, so no long-only portfolio " *
                    "matches that pillar")
            end
        end
    end
    begin
        target = liability_parallel / liability_value
        ratios = parallel ./ pv
        if target < minimum(ratios) - 1e-12 ||
           target > maximum(ratios) + 1e-12
            return infeasible(
                "liability parallel DV01 per unit value is outside " *
                "the range the candidates span, so no long-only " *
                "portfolio matches its duration")
        end
    end
    if convexity_floor
        target = liability_convexity / liability_value
        ratios = convexity ./ pv
        target > maximum(ratios) + 1e-12 && return infeasible(
            "liability dollar convexity per unit value exceeds " *
            "every candidate, so the convexity floor cannot be met")
    end

    # Constraint rows in value-share variables.
    rows = Vector{Float64}[ones(n)]
    rhs = [1.0]
    begin
        ratios = parallel ./ pv
        target = liability_parallel / liability_value
        scale = max(abs(target), maximum(abs, ratios), 1e-14)
        push!(rows, ratios ./ scale)
        push!(rhs, target / scale)
    end
    A = reduce(vcat, (row' for row in rows))
    G_rows = Vector{Float64}[]
    G_rhs = Float64[]
    # Key-rate residual rows, scaled by liability parallel DV01
    # per unit value so a residual of 1 is the whole parallel
    # exposure. They enter the objective as a quadratic penalty
    # and, in key-rate mode, as tolerance-band inequalities.
    kr_scale = liability_parallel / liability_value
    kr_rows = Vector{Float64}[]
    kr_targets = Float64[]
    if kr_scale > 0
        for i in eachindex(liability_kr)
            push!(kr_rows,
                  [kr[j][i] / pv[j] for j in 1:n] ./ kr_scale)
            push!(kr_targets,
                  liability_kr[i] / liability_value / kr_scale)
        end
    elseif match === :key_rate
        return infeasible(
            "liability parallel DV01 is not positive, so key-rate " *
            "tolerance bands cannot be scaled")
    end
    if match === :key_rate
        for (row, target) in zip(kr_rows, kr_targets)
            push!(G_rows, row)
            push!(G_rhs, target - tolerance)
            push!(G_rows, -row)
            push!(G_rhs, -(target + tolerance))
        end
    end
    for j in 1:n
        row = zeros(n); row[j] = 1.0
        push!(G_rows, row); push!(G_rhs, 0.0)
        if caps[j] < 1
            row = zeros(n); row[j] = -1.0
            push!(G_rows, row); push!(G_rhs, -caps[j])
        end
    end
    if convexity_floor
        ratios = convexity ./ pv
        target = liability_convexity / liability_value
        scale = max(abs(target), maximum(abs, ratios), 1e-14)
        push!(G_rows, ratios ./ scale)
        push!(G_rhs, target / scale)
    end
    G = reduce(vcat, (row' for row in G_rows))
    Q = penalty * Matrix{Float64}(I, n, n)
    objective_c = cost ./ pv
    if kr_penalty > 0 && !isempty(kr_rows)
        B = reduce(vcat, (row' for row in kr_rows))
        Q .+= kr_penalty .* (B' * B)
        objective_c .-= kr_penalty .* (B' * kr_targets)
    end
    shares, converged, iterations, residual =
        _immunization_qp(objective_c, Q, A, rhs, G, G_rhs, caps)
    converged || return infeasible(
        "no feasible long-only portfolio was found on this shelf " *
        "(constraint residual $(round(residual, sigdigits=3))); " *
        "the matching constraints and caps appear jointly " *
        "infeasible", iterations)

    shares = [share < 1e-10 ? 0.0 : share for share in shares]
    lots = shares .* liability_value ./ pv
    quantities = lots .* [p.quantity for p in candidates]
    positions = Position[]
    for (p, quantity) in zip(candidates, quantities)
        quantity > 0 || continue
        push!(positions, Position(p.terms, quantity, settlement,
                                  p.currency;
                                  clean_quote=p.clean_quote))
    end
    asset_value = portfolio_full_value(positions, ctx;
                                       base_currency=base, fx=fx)
    exposures = curve_exposures(positions, ctx;
                                base_currency=base, fx=fx)
    asset_convexity = sum(
        factor * _dollar_convexity(position_cashflows(p), ctx.basis,
                                   settlement)
        for (p, factor) in zip(positions,
                               _portfolio_frame(positions;
                                                base_currency=base,
                                                fx=fx)[3]))
    total_cost = sum(lots .* cost)
    scenarios = ImmunizationScenario[]
    moves = Tuple{String,CurveTwist}[
        ("base", CurveTwist(0.0, 0.0)),
        ("parallel -200bp", CurveTwist(-200.0, -200.0)),
        ("parallel -100bp", CurveTwist(-100.0, -100.0)),
        ("parallel -50bp", CurveTwist(-50.0, -50.0)),
        ("parallel +50bp", CurveTwist(50.0, 50.0)),
        ("parallel +100bp", CurveTwist(100.0, 100.0)),
        ("parallel +200bp", CurveTwist(200.0, 200.0)),
        ("steepener -100/+100bp", CurveTwist(-100.0, 100.0)),
        ("flattener +100/-100bp", CurveTwist(100.0, -100.0)),
    ]
    for (name, twist) in moves
        moved = ValuationContext(settlement,
                                 twist_curve(ctx.basis, twist);
                                 daycount=ctx.daycount)
        asset = portfolio_full_value(positions, moved;
                                     base_currency=base, fx=fx)
        liability = price(moved, liability_cfs)
        push!(scenarios, ImmunizationScenario(name, asset, liability,
                                              asset - liability))
    end
    message = "funded at cost $(round(total_cost, digits=2)) " *
              "$base against liability value " *
              "$(round(liability_value, digits=2)) $base, matching " *
              (match === :key_rate ?
               "key-rate DV01 at every pillar within " *
               "$(round(100 * tolerance, digits=2))% of parallel " *
               "DV01" : "parallel DV01") *
              (convexity_floor ? " with dollar convexity at or " *
               "above the liability convexity" : "")
    return ImmunizationResult(
        :optimal, message, base, names, lots, quantities, shares,
        positions, total_cost, liability_value, asset_value,
        asset_value - liability_value, liability_kr,
        exposures.key_rate_dv01s,
        exposures.key_rate_dv01s .- liability_kr,
        liability_parallel, exposures.parallel_dv01,
        liability_convexity, asset_convexity, scenarios, iterations)
end

"""
    immunization_text(result) -> String

Plain-text report of an `ImmunizationResult`: status and message,
one line per candidate with lots, quantity and value share, the
cost against liability value, the key-rate residual by pillar,
and the exact repricing surplus under every scenario.
"""
function immunization_text(result::ImmunizationResult)
    lines = String[]
    push!(lines, "Immunization: $(result.status)")
    push!(lines, result.message)
    push!(lines, "Base currency: $(result.base_currency)")
    for i in eachindex(result.names)
        push!(lines, "  $(result.names[i]): " *
              "$(round(result.lots[i], digits=6)) lots, quantity " *
              "$(round(result.quantities[i], digits=6)), share " *
              "$(round(100 * result.shares[i], digits=2))%")
    end
    push!(lines, "Cost $(round(result.cost, digits=2)) against " *
          "liability value " *
          "$(round(result.liability_value, digits=2)); asset value " *
          "$(round(result.asset_value, digits=2)), surplus " *
          "$(round(result.surplus, digits=6))")
    push!(lines, "Key-rate DV01 residual by pillar: " *
          join((string(round(r, sigdigits=4))
                for r in result.key_rate_residual), ", "))
    push!(lines, "Dollar convexity: assets " *
          "$(round(result.asset_dollar_convexity, digits=2)), " *
          "liabilities " *
          "$(round(result.liability_dollar_convexity, digits=2))")
    for scenario in result.scenarios
        push!(lines, "  $(scenario.name): surplus " *
              "$(round(scenario.surplus, digits=4))")
    end
    return join(lines, "\n") * "\n"
end
