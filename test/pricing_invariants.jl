@testset "pricing_and_risk_invariants" begin
    @testset "sukuk_price monotonicity, par identity, and ytm round-trip" begin
        face = 100.0
        yields = [-0.01, 0.0, 0.02, 0.04, 0.06, 0.10, 0.15]
        for T in (1.0, 2.0, 5.0, 10.0, 20.0)
            for profit_rate in (0.02, 0.05, 0.08)
                for m in (1, 2, 4)
                    # Par identity.
                    @test isapprox(sukuk_price(face, profit_rate, profit_rate, T; m=m), face; atol=1e-9)

                    # Strict monotonic decrease as yield increases.
                    prices = [sukuk_price(face, profit_rate, y, T; m=m) for y in yields]
                    @test all(isfinite.(prices))
                    @test all(prices .> 0.0)
                    @test all(prices[i] > prices[i + 1] for i in 1:(length(prices) - 1))

                    # Discount / premium sign relative to par.
                    for (y, p) in zip(yields, prices)
                        if y > profit_rate
                            @test p < face
                        elseif y < profit_rate
                            @test p > face
                        end
                        # Yield-to-maturity round-trip inversion.
                        solved = sukuk_ytm(p, face, profit_rate, T; m=m)
                        @test isapprox(solved, y; atol=1e-9)
                    end
                end
            end
        end

        # Coupon monotonicity for fixed yield, maturity, and frequency.
        rates = [0.01, 0.03, 0.05, 0.08, 0.12]
        for y in (0.02, 0.05, 0.09)
            ps = [sukuk_price(face, r, y, 7.0; m=2) for r in rates]
            @test all(ps[i] < ps[i + 1] for i in 1:(length(ps) - 1))
        end
    end

    @testset "duration, convexity, and dv01 finite-difference parity" begin
        anchor = Date(2025, 1, 15)
        h = 1e-5
        for years in (2, 5, 10)
            for m in (1, 2)
                for c in (0.03, 0.06)
                    n = years * m
                    step_months = div(12, m)
                    coupon = 100.0 * c / m
                    cfs = [
                        CashFlow(anchor + Month(k * step_months), k == n ? 100.0 + coupon : coupon)
                        for k in 1:n
                    ]
                    for y in (0.02, 0.05, 0.09)
                        p0 = price_from_cashflows(cfs, y, anchor; m=m)
                        pp = price_from_cashflows(cfs, y + h, anchor; m=m)
                        pm = price_from_cashflows(cfs, y - h, anchor; m=m)

                        mac = macaulay_duration(cfs, y, anchor; m=m)
                        mod = modified_duration(cfs, y, anchor; m=m)
                        conv = convexity(cfs, y, anchor; m=m)
                        d01 = dv01(cfs, y, anchor; m=m)

                        # Analytical modified/Macaulay relationship.
                        @test isapprox(mod, mac / (1.0 + y / m); rtol=1e-10)

                        # Duration lies strictly inside (0, maturity) for coupon sukuk.
                        @test 0.0 < mac < Float64(years)

                        # Central finite-difference modified duration and convexity.
                        fd_mod = -(pp - pm) / (2.0 * h * p0)
                        fd_conv = (pp + pm - 2.0 * p0) / (h^2 * p0)
                        @test isapprox(mod, fd_mod; rtol=1e-6)
                        @test isapprox(conv, fd_conv; rtol=1e-4)
                        @test conv > 0.0

                        # DV01 matches symmetric 1 bp price shift.
                        p_up = price_under_shift(cfs, y, 1.0, anchor; m=m)
                        p_dn = price_under_shift(cfs, y, -1.0, anchor; m=m)
                        @test isapprox(d01, -(p_up - p_dn) / 2.0; rtol=1e-3, atol=1e-5)

                        # Yield recovery from cashflow price.
                        @test isapprox(ytm_from_price(cfs, p0, anchor; m=m), y; atol=1e-9)
                    end
                end
            end
        end
    end

    @testset "day-count convention invariants" begin
        d0 = Date(2025, 1, 15)
        d1 = Date(2025, 4, 15)
        d2 = Date(2025, 7, 15)
        d3 = Date(2026, 1, 15)

        for (dc, sym) in ((Thirty360, :thirty_360), (Actual365, :actual_365))
            @test yearfrac(d0, d0, dc) == 0.0
            @test isapprox(yearfrac(d0, d3, dc), 1.0; atol=1e-12)
            @test yearfrac(d0, d1, dc) < yearfrac(d0, d2, dc) < yearfrac(d0, d3, dc)
            @test yearfrac(d0, d2, sym) == yearfrac(d0, d2, dc)
        end

        @test_throws ArgumentError DayCount(:invalid_convention)
    end

    @testset "coupon conservation and clean/dirty decomposition" begin
        issue = Date(2025, 1, 15)
        maturity = Date(2030, 1, 15)
        terms = SukukTerms("Invariant-5Y", 100.0, 0.05, issue, maturity, 2, :ijarah)
        sched = payment_schedule(terms)

        # Total scheduled cashflows equal principal plus 5 years of 5% profit.
        total_cf = sum(cf.amount for cf in sched)
        @test isapprox(total_cf, 125.0; atol=1e-9)

        settlement = Date(2025, 10, 15)
        rem = remaining_cashflows(sched, settlement)
        @test !isempty(rem)
        @test all(cf.date > settlement for cf in rem)

        for dc in (:thirty_360, :actual_365)
            acc = accrued_profit(terms, settlement; daycount=dc)
            @test acc >= 0.0
            for y in (0.03, 0.05, 0.08)
                decomp = price_decomposition(terms, y, settlement; daycount=dc)
                @test isapprox(decomp.clean + decomp.accrued, decomp.dirty; atol=1e-9)
                @test isapprox(decomp.accrued, acc; atol=1e-9)
                solved = ytm_from_clean_price(terms, decomp.clean, settlement; daycount=dc)
                @test isapprox(solved, y; atol=1e-8)
            end
        end
    end
end
