    @testset "finite_input_validation" begin
        # Non-finite or impossible inputs are refused at the pricing
        # boundary with ArgumentError, the same refusal the curve
        # constructors already give. A NaN yield previously slipped
        # past every comparison and came back as Inf, the overflow
        # answer, and an infinite yield priced at exactly zero.
        for bad in (NaN, Inf, -Inf)
            @test_throws ArgumentError sukuk_price(bad, 0.05, 0.05, 5.0)
            @test_throws ArgumentError sukuk_price(100.0, bad, 0.05, 5.0)
            @test_throws ArgumentError sukuk_price(100.0, 0.05, bad, 5.0)
            @test_throws ArgumentError sukuk_price(100.0, 0.05, 0.05, bad)
            @test_throws ArgumentError sukuk_price(100.0, 0.05, 0.05, 5.0;
                                                   m=bad)
        end
        # A negative profit rate is impossible for these instruments:
        # SukukTerms has always refused it, and the closed-form
        # pricer now agrees instead of pricing a negative coupon.
        @test_throws ArgumentError sukuk_price(100.0, -0.05, 0.05, 5.0)

        # The yield inversion refuses the same malformed inputs
        # instead of reporting them as a missing root, and refuses
        # malformed solver controls.
        @test_throws ArgumentError sukuk_ytm(100.0, NaN, 0.05, 5.0)
        @test_throws ArgumentError sukuk_ytm(100.0, 100.0, NaN, 5.0)
        @test_throws ArgumentError sukuk_ytm(100.0, 100.0, 0.05, Inf)
        @test_throws ArgumentError sukuk_ytm_result(100.0, 100.0, 0.05,
                                                    5.0; ftol=NaN)
        @test_throws ArgumentError sukuk_ytm_result(100.0, 100.0, 0.05,
                                                    5.0; xtol=Inf)
        @test_throws ArgumentError sukuk_ytm_result(100.0, 100.0, 0.05,
                                                    5.0; xtol=-1e-12)
        @test_throws ArgumentError sukuk_ytm_result(100.0, 100.0, 0.05,
                                                    5.0; maxiter=0)

        # Foundational constructors refuse non-finite terms, so a
        # NaN face or profit rate can no longer build an instrument
        # whose every schedule and price is NaN.
        issue = Date(2026, 1, 15)
        maturity = Date(2028, 1, 15)
        for bad in (NaN, Inf, -Inf)
            @test_throws ArgumentError CashFlow(maturity, bad)
            @test_throws ArgumentError SukukTerms("x", bad, 0.05, issue,
                                                  maturity, 2, "ijara")
            @test_throws ArgumentError SukukTerms("x", 100.0, bad, issue,
                                                  maturity, 2, "ijara")
        end
        # A nominal yield at or below -m has no positive discount
        # base, so it is refused where it is stated, not later at
        # pricing time.
        @test_throws ArgumentError NominalYield(-2.0, 2)
        @test_throws ArgumentError NominalYield(-5.0, 2)
        @test_throws ArgumentError NominalYield(Inf, 2)

        # Cash-flow pricing and the running yield refuse non-finite
        # yields, distributions and prices.
        cfs = [CashFlow(Date(2027, 1, 15), 105.0)]
        anchor = Date(2026, 1, 15)
        @test_throws ArgumentError price_from_cashflows(cfs, NaN, anchor)
        @test_throws ArgumentError price_from_cashflows(cfs, Inf, anchor)
        @test_throws ArgumentError price_from_cashflows(cfs, -Inf, anchor)
        @test_throws ArgumentError ytm_from_price_result(cfs, 100.0,
                                                         anchor;
                                                         ftol=Inf)
        @test_throws ArgumentError current_yield(NaN, 100.0)
        @test_throws ArgumentError current_yield(Inf, 100.0)
        @test_throws ArgumentError current_yield(-5.0, 100.0)
        @test_throws ArgumentError current_yield(5.0, NaN)
        @test_throws ArgumentError current_yield(5.0, Inf)

        # The BigFloat reference calculations refuse the same
        # inputs, so the independent check can never bless a price
        # the Float64 pricer would refuse to compute.
        for bad in (NaN, Inf, -Inf)
            @test_throws ArgumentError reference_sukuk_price(bad, 0.05,
                                                             0.05, 5.0)
            @test_throws ArgumentError reference_sukuk_price(100.0, bad,
                                                             0.05, 5.0)
            @test_throws ArgumentError reference_sukuk_price(100.0, 0.05,
                                                             bad, 5.0)
            @test_throws ArgumentError reference_sukuk_price(100.0, 0.05,
                                                             0.05, bad)
            @test_throws ArgumentError reference_sukuk_price(100.0, 0.05,
                                                             0.05, 5.0;
                                                             m=bad)
        end
        @test_throws ArgumentError reference_sukuk_price(100.0, -0.05,
                                                         0.05, 5.0)
        @test_throws ArgumentError reference_price([1.0], [105.0], NaN)
        @test_throws ArgumentError reference_price([1.0], [105.0], Inf)
        @test_throws ArgumentError reference_price([NaN], [105.0], 0.05)
        @test_throws ArgumentError reference_price([Inf], [105.0], 0.05)
        @test_throws ArgumentError reference_price([-1.0], [105.0], 0.05)
        @test_throws ArgumentError reference_price([1.0], [NaN], 0.05)
        @test_throws ArgumentError reference_price([1.0], [Inf], 0.05)

        # Valid inputs behave exactly as before, including the
        # honest overflow answer near the domain boundary: a finite
        # yield whose true price passes the largest finite Float64
        # still reports Inf, and only the non-finite inputs changed.
        @test sukuk_price(100.0, 0.05, 0.05, 5.0) ≈ 100.0 atol = 1e-8
        @test sukuk_price(100.0, 0.0, 0.05, 5.0) ≈ 100.0 / 1.025^10
        @test sukuk_price(100.0, 0.05, -0.5, 5.0) > 100.0
        @test sukuk_price(100.0, 0.0, -1.999999, 30.0) == Inf
        @test CashFlow(maturity, -2.0).amount == -2.0
        @test CashFlow(maturity, 0.0).amount == 0.0
        @test NominalYield(-0.5, 2).rate == -0.5
        @test current_yield(0.0, 100.0) == 0.0
        @test price_from_cashflows(cfs, 0.05, anchor) ≈
              105.0 / 1.025^(2 * 365 / 365)
        @test Float64(reference_sukuk_price(100.0, 0.05, 0.05, 5.0)) ≈
              100.0 atol = 1e-8
        @test Float64(reference_price([0.0], [105.0], 0.05)) == 105.0
    end
