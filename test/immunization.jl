# Liability immunization: cheapest long-only portfolio matching
# liability value and curve exposure, verified by exact repricing,
# plus the curve finite-input and aliasing audit regressions the
# optimizer relies on.

@testset "immunization" begin
    settle = Date(2026, 1, 15)
    curve = ZeroCurve(settle, [0.5, 1.0, 2.0, 3.0, 5.0, 7.0, 10.0],
                      [0.038, 0.039, 0.041, 0.043, 0.045, 0.047,
                       0.048])
    ctx = ValuationContext(settle, curve)
    function candidate(name, years, rate; clean_quote=nothing,
                       currency="USD", quantity=1.0)
        terms = SukukTerms(name, 1000.0, rate, settle,
                           settle + Year(years), 2, "ijara")
        return Position(terms, quantity, settle, currency;
                        clean_quote=clean_quote)
    end
    shelf = [candidate("1y", 1, 0.04), candidate("2y", 2, 0.04),
             candidate("3y", 3, 0.045), candidate("5y", 5, 0.045),
             candidate("7y", 7, 0.05), candidate("10y", 10, 0.05)]
    liabilities = [CashFlow(settle + Year(3), 20000.0),
                   CashFlow(settle + Year(5), 30000.0)]

    # Key-rate matching: value, every pillar exposure and the
    # convexity floor hold, shares fund fully, and exact repricing
    # leaves a non-negative surplus under parallel moves and a
    # near-zero surplus under twists.
    result = immunize(liabilities, shelf, ctx)
    @test result.status == :optimal
    @test result.base_currency == "USD"
    @test sum(result.shares) ≈ 1.0 atol = 1e-9
    @test all(share -> share >= 0, result.shares)
    @test result.asset_value ≈ result.liability_value rtol = 1e-9
    @test abs(result.surplus) < 1e-6 * result.liability_value
    @test maximum(abs, result.key_rate_residual) <=
          0.10 * result.liability_parallel_dv01 * (1 + 1e-9)
    @test result.asset_parallel_dv01 ≈
          result.liability_parallel_dv01 rtol = 1e-6
    @test result.asset_dollar_convexity >=
          result.liability_dollar_convexity * (1 - 1e-9)
    # No quotes stated, so cost is curve value up to the small
    # concentration penalty distortion.
    @test result.cost ≈ result.liability_value rtol = 1e-6
    @test length(result.scenarios) == 9
    for scenario in result.scenarios
        if startswith(scenario.name, "parallel")
            @test scenario.surplus >=
                  -1e-6 * result.liability_value
        elseif scenario.name != "base"
            @test abs(scenario.surplus) <
                  0.003 * result.liability_value
        end
    end
    # Constructed positions reconcile through the position layer.
    @test portfolio_full_value(result.positions, ctx) ≈
          result.asset_value rtol = 1e-12
    @test sum(p.quantity for p in result.positions) ≈
          sum(result.quantities) rtol = 1e-12
    text = immunization_text(result)
    @test occursin("optimal", text)
    @test occursin("steepener", text)

    # Parallel matching needs only duration: same funding and
    # convexity guarantees, with a wider key-rate residual allowed.
    parallel = immunize(liabilities, shelf, ctx; match=:parallel)
    @test parallel.status == :optimal
    @test parallel.asset_value ≈ parallel.liability_value rtol = 1e-9
    @test parallel.asset_parallel_dv01 ≈
          parallel.liability_parallel_dv01 rtol = 1e-7
    @test parallel.asset_dollar_convexity >=
          parallel.liability_dollar_convexity * (1 - 1e-9)
    for scenario in parallel.scenarios
        startswith(scenario.name, "parallel") &&
            @test scenario.surplus >=
                  -1e-6 * parallel.liability_value
    end

    # A candidate quoted cheap to the curve is bought first and
    # the funding cost drops below liability value; a share cap
    # binds it and raises the cost back toward par funding.
    clean5 = price(ctx, shelf[4].terms)
    cheap_shelf = [shelf[1], shelf[2], shelf[3],
                   candidate("5y cheap", 5, 0.045;
                             clean_quote=clean5 - 40.0),
                   shelf[5], shelf[6]]
    cheap = immunize(liabilities, cheap_shelf, ctx)
    @test cheap.status == :optimal
    @test cheap.cost < cheap.liability_value - 100.0
    @test cheap.shares[4] > 0.6
    capped = immunize(liabilities, cheap_shelf, ctx;
                      max_share=[1.0, 1.0, 1.0, 0.6, 1.0, 1.0])
    @test capped.status == :optimal
    @test capped.shares[4] <= 0.6 + 1e-9
    @test capped.cost > cheap.cost
    @test capped.asset_value ≈ capped.liability_value rtol = 1e-9

    # Identical candidates split under the concentration penalty
    # rather than cornering into the first name.
    twins = [candidate("5y twin A", 5, 0.045),
             candidate("5y twin B", 5, 0.045),
             candidate("1y", 1, 0.04), candidate("10y", 10, 0.05)]
    twin_result = immunize([CashFlow(settle + Year(5), 40000.0)],
                           twins, ctx; match=:parallel)
    @test twin_result.status == :optimal
    @test twin_result.shares[1] ≈ twin_result.shares[2] atol = 1e-6

    # Scaling every liability scales lots and cost, not shares.
    doubled = immunize([CashFlow(cf.date, 2 * cf.amount)
                        for cf in liabilities], shelf, ctx)
    @test doubled.shares ≈ result.shares atol = 1e-8
    @test doubled.cost ≈ 2 * result.cost rtol = 1e-9
    @test doubled.lots ≈ 2 .* result.lots rtol = 1e-8

    # Foreign-currency candidate through a sourced conversion
    # dated at settlement; without it the frame refuses.
    aed = candidate("5y AED", 5, 0.045; currency="AED")
    fx_shelf = [shelf[1], shelf[3], aed, shelf[6]]
    fx = [FxConversion("AED", "USD", 0.2723, settle,
                       "test fixture rate")]
    fx_result = immunize(liabilities, fx_shelf, ctx;
                         base_currency="USD", fx=fx)
    @test fx_result.status == :optimal
    @test fx_result.asset_value ≈ fx_result.liability_value rtol = 1e-9
    @test_throws ArgumentError immunize(liabilities, fx_shelf, ctx;
                                        base_currency="USD")

    # Infeasibility is reported with the blocking condition, zero
    # lots and no fabricated portfolio.
    long_liability = [CashFlow(settle + Year(10), 50000.0)]
    short_shelf = shelf[1:3]
    infeasible = immunize(long_liability, short_shelf, ctx)
    @test infeasible.status == :infeasible
    @test occursin("pillar", infeasible.message)
    @test all(iszero, infeasible.lots)
    @test isempty(infeasible.positions)
    @test isempty(infeasible.scenarios)
    capped_out = immunize(liabilities, shelf, ctx; max_share=0.1)
    @test capped_out.status == :infeasible
    @test occursin("share caps", capped_out.message)
    # Convexity floor above every candidate: a single bullet
    # liability far out against short paper only, duration
    # matching waived by construction of the parallel range check
    # would also block, so use key-rate mode with the floor on a
    # shelf whose longest paper is the liability tenor itself but
    # amortizing-style short convexity is not available; instead
    # check the floor can be switched off explicitly.
    no_floor = immunize(liabilities, shelf, ctx;
                        convexity_floor=false)
    @test no_floor.status == :optimal
    @test no_floor.asset_value ≈ no_floor.liability_value rtol = 1e-9

    # Malformed input throws where it is stated.
    @test_throws ArgumentError immunize(CashFlow[], shelf, ctx)
    @test_throws ArgumentError immunize(liabilities, Position[], ctx)
    @test_throws ArgumentError immunize(
        [CashFlow(settle, 100.0)], shelf, ctx)
    @test_throws ArgumentError immunize(
        [CashFlow(settle + Year(1), -100.0)], shelf, ctx)
    @test_throws ArgumentError immunize(liabilities, shelf, ctx;
                                        match=:duration)
    @test_throws ArgumentError immunize(liabilities, shelf, ctx;
                                        max_share=0.0)
    @test_throws ArgumentError immunize(liabilities, shelf, ctx;
                                        max_share=[0.5, 0.5])
    @test_throws ArgumentError immunize(liabilities, shelf, ctx;
                                        concentration_penalty=-1.0)
    @test_throws ArgumentError immunize(liabilities, shelf, ctx;
                                        concentration_penalty=NaN)
    @test_throws ArgumentError immunize(liabilities, shelf, ctx;
                                        key_rate_tolerance=-0.01)
    @test_throws ArgumentError immunize(liabilities, shelf, ctx;
                                        key_rate_penalty=Inf)
    # Exact pillar equality is impossible here: coupon candidates
    # carry short-pillar exposure the bullet liabilities do not.
    exact = immunize(liabilities, shelf, ctx;
                     key_rate_tolerance=0.0)
    @test exact.status == :infeasible
    short_candidate = candidate("short", 5, 0.045; quantity=-1.0)
    @test_throws ArgumentError immunize(
        liabilities, [short_candidate, shelf[6]], ctx)
    late = Position(shelf[4].terms, 1.0, settle + Day(30), "USD")
    @test_throws ArgumentError immunize(liabilities,
                                        [shelf[1], late], ctx)

    # Duplicate liability dates merge to the same portfolio.
    split_liabilities = [CashFlow(settle + Year(3), 12000.0),
                         CashFlow(settle + Year(3), 8000.0),
                         CashFlow(settle + Year(5), 30000.0)]
    merged_result = immunize(split_liabilities, shelf, ctx)
    @test merged_result.shares ≈ result.shares atol = 1e-8
    @test merged_result.liability_value ≈ result.liability_value

    # Audit regressions: non-finite curve times are refused with
    # ArgumentError (a NaN time previously fell through every
    # comparison into a BoundsError), an empty curve cannot be
    # constructed, and mutating the caller's pillar or zero
    # vectors cannot break a constructed curve.
    for bad in (NaN, Inf, -Inf)
        @test_throws ArgumentError zero_rate(curve, bad)
        @test_throws ArgumentError discount(curve, bad)
        @test_throws ArgumentError forward_rate(curve, 0.5, bad)
        @test_throws ArgumentError bump_pillar(curve, 1, bad)
    end
    @test_throws ArgumentError ZeroCurve(settle, Float64[], Float64[])
    pillars = [1.0, 2.0]
    zeros = [0.03, 0.04]
    guarded = ZeroCurve(settle, pillars, zeros)
    pillars[2] = 0.5
    zeros[1] = 0.99
    @test guarded.pillars == [1.0, 2.0]
    @test guarded.zeros == [0.03, 0.04]
    @test zero_rate(guarded, 1.5) ≈ 0.035

    # LogDiscountCurve and SmoothCurve refuse non-finite times with
    # ArgumentError, matching ZeroCurve.
    df_pillars = [0.5, 1.0, 2.0, 5.0]
    df_values = exp.(-[0.038, 0.039, 0.041, 0.045] .* df_pillars)
    log_curve = LogDiscountCurve(settle, df_pillars, df_values)
    smooth_curve = SmoothCurve(settle, df_pillars, df_values)
    for c in (log_curve, smooth_curve)
        for bad in (NaN, Inf, -Inf)
            @test_throws ArgumentError discount(c, bad)
            @test_throws ArgumentError zero_rate(c, bad)
            @test_throws ArgumentError forward_rate(c, 0.5, bad)
            @test_throws ArgumentError forward_rate(c, bad, 1.0)
        end
    end

    # When liability parallel DV01 underflows to zero while present
    # value remains positive, key-rate mode reports infeasible
    # instead of silently dropping the bands, and parallel mode
    # keeps the scaled constraint finite.
    tiny_curve = ZeroCurve(settle, [0.5, 1.0, 2.0], [740.0, 740.0, 740.0])
    tiny_ctx = ValuationContext(settle, tiny_curve)
    tiny_liab = [CashFlow(settle + Day(365), 1.0)]
    tiny_cand = [Position(SukukTerms("1y zero", 1.0, 0.0, settle,
                                     settle + Day(365), 1, "ijara"),
                          1.0, settle, "USD")]
    tiny_kr = immunize(tiny_liab, tiny_cand, tiny_ctx; match=:key_rate)
    @test tiny_kr.status == :infeasible
    @test occursin("not positive", tiny_kr.message)
    tiny_par = immunize(tiny_liab, tiny_cand, tiny_ctx; match=:parallel)
    @test tiny_par.status == :optimal
    @test all(isfinite, tiny_par.shares)
    @test sum(tiny_par.shares) ≈ 1.0 atol = 1e-9
end
