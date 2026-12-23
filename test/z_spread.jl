# Z-spread over the curve: the constant spread added to every zero
# rate so the discounted flows match the market full price. Oracles
# are independent discounting sums written out in plain arithmetic,
# plus the real January 2026 IILM curve against the UAE retail
# T-Sukuk at par. On the previous code none of these functions
# exist, so every test here fails there.

@testset "z_spread over the curve" begin
    anchor = Date(2026, 1, 15)
    # Flat 4% curve; flows priced at a flat 5% continuous rate sit
    # exactly 100bp over it, whatever the year fractions are.
    flat = ZeroCurve(anchor, [1.0, 5.0], [0.04, 0.04])
    cfs = [CashFlow(Date(2027, 1, 15), 50.0),
           CashFlow(Date(2028, 1, 15), 50.0),
           CashFlow(Date(2031, 1, 15), 1050.0)]
    t_of(cf) = Dates.value(cf.date - anchor) / 365
    at_rate(r) = sum(cf.amount * exp(-r * t_of(cf)) for cf in cfs)

    @test price_at_spread(cfs, flat, 0.0) ≈ price_from_curve(cfs, flat)
    @test price_at_spread(cfs, flat, 0.01) ≈ at_rate(0.05) atol = 1e-10
    @test price_at_spread(cfs, flat, -0.01) ≈ at_rate(0.03) atol = 1e-10
    @test price_at_spread(cfs, flat, 0.02) <
          price_at_spread(cfs, flat, 0.0) <
          price_at_spread(cfs, flat, -0.02)
    @test z_spread(cfs, at_rate(0.05), flat) ≈ 0.01 atol = 1e-10
    @test z_spread(cfs, at_rate(0.04), flat) ≈ 0.0 atol = 1e-10
    # A price above the curve price is a negative spread, reported
    # as it comes out rather than floored at zero.
    @test z_spread(cfs, at_rate(0.03), flat) ≈ -0.01 atol = 1e-10
    # Wide spreads on both sides round-trip through the pricer.
    for s in (-0.03, 0.005, 0.05, 0.25)
        @test z_spread(cfs, price_at_spread(cfs, flat, s), flat) ≈ s atol = 1e-9
    end

    # Sloped curve: the target is built by independent discounting
    # at zero-plus-spread, with the linear zero interpolation
    # written out by hand.
    sloped = ZeroCurve(anchor, [0.5, 2.0, 5.0], [0.03, 0.04, 0.045])
    function zero_hand(t)
        t <= 0.5 && return 0.03
        t >= 5.0 && return 0.045
        if t < 2.0
            return 0.03 + (0.04 - 0.03) * (t - 0.5) / 1.5
        end
        return 0.04 + (0.045 - 0.04) * (t - 2.0) / 3.0
    end
    target = sum(cf.amount * exp(-(zero_hand(t_of(cf)) + 0.0123) *
                                 t_of(cf)) for cf in cfs)
    @test z_spread(cfs, target, sloped) ≈ 0.0123 atol = 1e-10
    @test price_at_spread(cfs, sloped, 0.0123) ≈ target atol = 1e-10

    # Settlement context: the curve anchors before settlement, the
    # spread discounts only the time from settlement to each flow,
    # and settled flows are excluded.
    terms = SukukTerms("ctx fixture", 1000.0, 0.05, anchor,
                       Date(2031, 1, 15), 2, "ijara")
    settle = Date(2026, 10, 15)
    ctx = ValuationContext(settle, sloped)
    remaining = remaining_cashflows(payment_schedule(terms), settle)
    t_settle = Dates.value(settle - anchor) / 365
    df_settle = exp(-zero_hand(t_settle) * t_settle)
    full_at(s) = sum(cf.amount *
                     exp(-zero_hand(t_of(cf)) * t_of(cf)) *
                     exp(-s * (t_of(cf) - t_settle))
                     for cf in remaining) / df_settle
    @test price_at_spread(ctx, terms, 0.0) ≈ price(ctx, terms)
    @test price_at_spread(ctx, terms, 0.008) ≈ full_at(0.008) atol = 1e-10
    @test z_spread(ctx, terms, full_at(0.008)) ≈ 0.008 atol = 1e-10
    @test z_spread(ctx, payment_schedule(terms), full_at(-0.004)) ≈
          -0.004 atol = 1e-10
    # The clean-price form adds accrued back: the same spread comes
    # out of the quoted clean price as out of the full price.
    accrued = accrued_profit(terms, settle)
    @test z_spread_from_clean_price(ctx, terms,
                                    full_at(0.008) - accrued) ≈
          0.008 atol = 1e-10

    # Amortizing murabaha installments carry a spread the same way.
    murabaha = SukukTerms("installments", 1000.0, 0.0525, anchor,
                          Date(2033, 1, 15), 2, "murabaha";
                          amortizing=true)
    mctx = ValuationContext(Date(2027, 4, 15), sloped)
    mfull = price_at_spread(mctx, murabaha, 0.015)
    @test z_spread(mctx, murabaha, mfull) ≈ 0.015 atol = 1e-10

    # Real data: the January 2026 IILM curve (four pillars inside a
    # year, flat extrapolation beyond) against the UAE retail
    # T-Sukuk at a par full price of 1000 on 1000 face at settlement
    # 2026-10-10. The zero-spread curve price is 1077.36, so par
    # sits about 167bp over the extrapolated curve.
    record = load_auction_record(joinpath(@__DIR__, "..", "data",
                                          "iilm_2026-01.json"))
    curve = auction_curve(record)
    uae = SukukTerms("UAE retail T-Sukuk 2031", 1000.0, 0.0506,
                     Date(2026, 9, 30), Date(2031, 9, 30), 2, "ijara")
    uctx = ValuationContext(Date(2026, 10, 10), curve)
    @test price_at_spread(uctx, uae, 0.0) ≈ 1077.3587234280296 atol = 1e-9
    s_uae = z_spread(uctx, uae, 1000.0)
    @test s_uae ≈ 0.016687373 atol = 1e-8
    @test 166 < 10000 * s_uae < 168
    @test price_at_spread(uctx, uae, s_uae) ≈ 1000.0 atol = 1e-8
    # The quoted clean price at par full is 998.5944 (accrued
    # 1.4056), and it implies the same spread.
    @test z_spread_from_clean_price(uctx, uae, 998.5944444444444) ≈
          s_uae atol = 1e-10

    # No finite spread: non-positive or non-finite prices, no flow
    # after the valuation date, and a price at or below the value
    # of flows dated on the valuation date, which no spread moves.
    @test isnan(z_spread(cfs, 0.0, flat))
    @test isnan(z_spread(cfs, -10.0, flat))
    @test isnan(z_spread(cfs, Inf, flat))
    @test isnan(z_spread(cfs, NaN, flat))
    @test isnan(z_spread(CashFlow[], 100.0, flat))
    @test isnan(z_spread([CashFlow(anchor, 100.0)], 100.0, flat))
    with_anchor = [CashFlow(anchor, 100.0),
                   CashFlow(Date(2027, 1, 15), 50.0)]
    @test isnan(z_spread(with_anchor, 100.0, flat))
    @test isnan(z_spread(with_anchor, 90.0, flat))
    # Above that floor the anchor flow is a constant and the later
    # flow identifies the spread: 100 + 50*exp(-(0.04+s)) = 140.
    s_floor = z_spread(with_anchor, 140.0, flat)
    @test s_floor ≈ -log(40 / 50) - 0.04 atol = 1e-10
    @test price_at_spread(with_anchor, flat, s_floor) ≈ 140.0 atol = 1e-9

    # Contract violations throw rather than returning a number: a
    # negative flow breaks monotonicity, a non-finite spread cannot
    # price, a flow before the anchor has no discount factor, and
    # settlement before issue is refused as everywhere else.
    @test_throws ArgumentError z_spread(
        [CashFlow(Date(2027, 1, 15), -50.0),
         CashFlow(Date(2028, 1, 15), 1050.0)], 900.0, flat)
    @test_throws ArgumentError price_at_spread(cfs, flat, NaN)
    @test_throws ArgumentError price_at_spread(cfs, flat, Inf)
    @test_throws ArgumentError z_spread(
        [CashFlow(Date(2025, 1, 15), 50.0)], 40.0, flat)
    early = ValuationContext(Date(2025, 12, 15), flat)
    @test_throws ArgumentError z_spread(early, terms, 1000.0)
    @test_throws ArgumentError z_spread_from_clean_price(early, terms,
                                                         990.0)
end
