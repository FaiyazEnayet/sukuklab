@testset "stage3_p2_11_portfolio_cashflow_engine" begin
    # P2/11: portfolio cash-flow engine. Positions carry their terms,
    # quantity, settlement, currency and optional clean quote, so the
    # portfolio aggregates dated receipts themselves instead of
    # averaging precomputed scalars. Expected values below are
    # computed by hand or by independent discounting written out in
    # this file, never through the aggregation code under test.
    settle = Date(2026, 1, 1)
    terms_a = SukukTerms("A", 100.0, 0.05, settle, Date(2028, 1, 1),
                         2, "ijara")
    terms_b = SukukTerms("B", 100.0, 0.03, settle, Date(2027, 1, 1),
                         2, "wakala")
    pos_a = Position(terms_a, 10.0, settle, "USD")
    pos_b = Position(terms_b, 4.0, settle, "USD")
    portfolio = [pos_a, pos_b]

    # Independent flat-curve discounting from settlement.
    pv_flat(cfs, r) = sum(cf.amount *
                          exp(-r * yearfrac(settle, cf.date, :actual_365))
                          for cf in cfs)
    curve = ZeroCurve(settle, [0.5, 1.0, 2.0], [0.04, 0.04, 0.04])
    ctx = ValuationContext(settle, curve)

    # --- Independent aggregation of total dated receipts -----------
    # A pays 2.5 per certificate half-yearly, 102.5 at maturity;
    # B pays 1.5, then 101.5. Ten of A and four of B give the dated
    # totals below, with same-date receipts merged into one flow.
    agg = aggregate_cashflows(portfolio)
    @test [cf.date for cf in agg] == [Date(2026, 7, 1), Date(2027, 1, 1),
                                      Date(2027, 7, 1), Date(2028, 1, 1)]
    @test [cf.amount for cf in agg] ≈ [31.0, 431.0, 25.0, 1025.0]

    # Settled flows belong to the seller: settling after the first
    # distribution drops it from the aggregate.
    later = [Position(terms_a, 10.0, Date(2026, 8, 1), "USD"),
             Position(terms_b, 4.0, Date(2026, 8, 1), "USD")]
    @test [cf.amount for cf in aggregate_cashflows(later)] ≈
        [431.0, 25.0, 1025.0]

    # --- Single-instrument identity --------------------------------
    single = [Position(terms_a, 1.0, settle, "USD")]
    sched = payment_schedule(terms_a)
    agg_single = aggregate_cashflows(single)
    @test [cf.date for cf in agg_single] == [cf.date for cf in sched]
    @test [cf.amount for cf in agg_single] ≈ [cf.amount for cf in sched]
    @test portfolio_full_value(single, ctx) ≈ price(ctx, terms_a)
    @test portfolio_full_value(single, ctx) ≈ pv_flat(sched, 0.04)

    # At a nominal yield basis the single-instrument portfolio IRR
    # is that yield, at any quantity.
    yctx = ValuationContext(settle, NominalYield(0.045, 2))
    @test portfolio_irr([Position(terms_a, 7.0, settle, "USD")], yctx) ≈
        0.045 atol = 1e-10

    # --- Portfolio full value and IRR from aggregate flows ---------
    value = portfolio_full_value(portfolio, ctx)
    @test value ≈ pv_flat(agg, 0.04)
    @test value ≈ 10 * price(ctx, terms_a) + 4 * price(ctx, terms_b)

    irr = portfolio_irr(portfolio, ctx)
    # The IRR reprices the aggregate receipts to the portfolio value
    # under semiannual compounding, checked by hand here.
    pv_irr = sum(cf.amount /
                 (1 + irr / 2)^(2 * yearfrac(settle, cf.date,
                                             :actual_365))
                 for cf in agg)
    @test pv_irr ≈ value rtol = 1e-10
    @test portfolio_irr(portfolio, value) ≈ irr

    # The value-weighted average of the individual yields is a
    # different number from the portfolio IRR, and is labeled an
    # average: it equals the value-weighted mean of the two
    # instrument yields implied by their own curve values.
    va = 10 * price(ctx, terms_a)
    vb = 4 * price(ctx, terms_b)
    ya = ytm_from_price(payment_schedule(terms_a), price(ctx, terms_a),
                        settle; m=2)
    yb = ytm_from_price(payment_schedule(terms_b), price(ctx, terms_b),
                        settle; m=2)
    wavg = weighted_average_yield(portfolio, ctx)
    @test wavg ≈ (va * ya + vb * yb) / (va + vb)
    # On this flat curve every instrument yield is the same nominal
    # equivalent of 4% continuous, so the average and the IRR agree.
    # On a sloped curve they separate by a wide margin: the average
    # weights yields by value alone, the IRR by the dates and sizes
    # of the aggregate receipts.
    @test wavg ≈ irr atol = 1e-10
    sloped = ValuationContext(settle,
                              ZeroCurve(settle, [0.5, 1.0, 2.0],
                                        [0.02, 0.04, 0.06]))
    @test abs(weighted_average_yield(portfolio, sloped) -
              portfolio_irr(portfolio, sloped)) > 1e-3
    hs = [Holding("A", va, ya, 1.8, 4.0), Holding("B", vb, yb, 0.95, 1.1)]
    @test weighted_average_yield(hs) ≈ weighted_ytm(hs)
    @test weighted_ytm(hs) ≈ wavg

    # IRR is not definable at a non-positive value.
    @test isnan(portfolio_irr(portfolio, 0.0))
    @test isnan(portfolio_irr(portfolio, -100.0))

    # --- Quantity identities ---------------------------------------
    doubled = [Position(terms_a, 20.0, settle, "USD"),
               Position(terms_b, 8.0, settle, "USD")]
    @test [cf.amount for cf in aggregate_cashflows(doubled)] ≈
        2 .* [cf.amount for cf in agg]
    @test portfolio_full_value(doubled, ctx) ≈ 2 * value
    @test portfolio_irr(doubled, ctx) ≈ irr atol = 1e-10
    @test weighted_average_yield(doubled, ctx) ≈ wavg

    # --- Currencies: no silent mixing ------------------------------
    pos_b_aed = Position(terms_b, 4.0, settle, "AED")
    mixed = [pos_a, pos_b_aed]
    @test_throws ArgumentError aggregate_cashflows(mixed)
    @test_throws ArgumentError portfolio_full_value(mixed, ctx)
    @test_throws ArgumentError portfolio_irr(mixed, ctx)

    # A sourced conversion with its valuation date unlocks the
    # aggregation, and the converted receipts are exact.
    fx = [FxConversion("AED", "USD", 0.2723, settle,
                       "fixture conversion, stated for this test")]
    agg_fx = aggregate_cashflows(mixed; fx=fx)
    @test [cf.amount for cf in agg_fx] ≈
        [25.0 + 0.2723 * 6.0, 25.0 + 0.2723 * 406.0, 25.0, 1025.0]
    @test portfolio_full_value(mixed, ctx; fx=fx) ≈
        10 * price(ctx, terms_a) + 0.2723 * 4 * price(ctx, terms_b)
    @test portfolio_full_value(mixed, ctx; fx=fx,
                               base_currency="USD") ≈
        portfolio_full_value(mixed, ctx; fx=fx)

    # A conversion dated away from settlement, or without a source,
    # does not unlock anything.
    stale = [FxConversion("AED", "USD", 0.2723, Date(2025, 12, 31),
                          "fixture conversion")]
    @test_throws ArgumentError aggregate_cashflows(mixed; fx=stale)
    @test_throws ArgumentError FxConversion("AED", "USD", 0.2723,
                                            settle, "  ")
    @test_throws ArgumentError FxConversion("AED", "USD", -0.2723,
                                            settle, "fixture")

    # --- Quote-based valuation -------------------------------------
    # Settling 2026-04-01, a quarter of the 30/360 year into the
    # first period, accrued profit per certificate of A is half the
    # 2.5 distribution: 1.25. A clean quote of 101 on three
    # certificates is a full value of 3 * 102.25.
    quoted = [Position(terms_a, 3.0, Date(2026, 4, 1), "USD";
                       clean_quote=101.0)]
    @test portfolio_full_value(quoted) ≈ 306.75
    @test_throws ArgumentError portfolio_full_value(portfolio)

    # --- Curve exposures -------------------------------------------
    exposures = curve_exposures(portfolio, ctx)
    @test exposures.base_currency == "USD"
    @test exposures.pillars == [0.5, 1.0, 2.0]
    @test exposures.base_value ≈ value
    @test exposures.key_rate_dv01s ≈
        10 .* key_rate_dv01s(ctx, terms_a) .+
        4 .* key_rate_dv01s(ctx, terms_b)
    # Parallel DV01 against independent discounting at 4.01%.
    @test exposures.parallel_dv01 ≈ value - pv_flat(agg, 0.0401)
    @test sum(exposures.key_rate_dv01s) ≈ exposures.parallel_dv01 rtol = 1e-3

    # --- Zero-curve scenarios, exact full repricing ----------------
    adverse = portfolio_curve_scenario(portfolio, ctx, 100.0)
    @test adverse.base_value ≈ value
    @test adverse.stressed_value ≈ pv_flat(agg, 0.05)
    @test adverse.change ≈ pv_flat(agg, 0.05) - value
    @test adverse.change < 0

    beneficial = portfolio_curve_scenario(portfolio, ctx, -100.0)
    @test beneficial.stressed_value ≈ pv_flat(agg, 0.03)
    @test beneficial.change > 0

    # A twist scenario is the exact full reprice on the twisted
    # curve, and the empty twist reprices at the base value.
    twist = CurveTwist(0.0, 100.0)
    twisted_ctx = ValuationContext(settle, twist_curve(curve, twist))
    scenario = portfolio_curve_scenario(portfolio, ctx, twist)
    @test scenario.stressed_value ≈
        portfolio_full_value(portfolio, twisted_ctx)
    @test scenario.change < 0
    @test portfolio_curve_scenario(portfolio, ctx,
                                   CurveTwist(0.0, 0.0)).change ≈ 0.0 atol = 1e-12

    # Scenarios respect the same currency rule.
    @test_throws ArgumentError portfolio_curve_scenario(mixed, ctx, 100.0)
    mixed_adverse = portfolio_curve_scenario(mixed, ctx, 100.0; fx=fx)
    @test mixed_adverse.stressed_value ≈ pv_flat(agg_fx, 0.05)

    # --- Validation -------------------------------------------------
    @test_throws ArgumentError Position(terms_a, 0.0, settle, "USD")
    @test_throws ArgumentError Position(terms_a, 1.0, settle, "US")
    @test_throws ArgumentError Position(terms_a, 1.0,
                                        Date(2025, 12, 31), "USD")
    @test_throws ArgumentError Position(terms_a, 1.0,
                                        Date(2028, 1, 1), "USD")
    @test_throws ArgumentError aggregate_cashflows(Position[])
    mismatched = [pos_a, Position(terms_b, 4.0, Date(2026, 2, 1), "USD")]
    @test_throws ArgumentError aggregate_cashflows(mismatched)
    @test_throws ArgumentError portfolio_full_value(mismatched, ctx)
    wrong_ctx = ValuationContext(Date(2026, 2, 1), curve)
    @test_throws ArgumentError portfolio_full_value(portfolio, wrong_ctx)
end
