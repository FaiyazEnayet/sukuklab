@testset "stage3_sukuklab_1_6_part_1" begin
    # P1/6 part 1: source contract, baseline capture, fixture and
    # independent oracle. The two baseline interpolation families
    # (linear zero rate, linear log discount) are pinned against
    # values computed by hand from the stated definitions, never
    # through the code under test. The Hagan-West challenger and
    # the full comparison report arrive in part 2.
    anchor = Date(2026, 1, 1)

    # Independent oracle: log discount factors from the documented
    # definitions, written out here in plain arithmetic. The linear
    # zero oracle interpolates the zero rate and returns -r * t;
    # the log-discount oracle interpolates the log discount itself,
    # with the anchor (0, 0) as the first node and the last
    # segment's slope continuing past the last pillar.
    function oracle_ld_linear_zero(pillars, zeros, t)
        if t <= pillars[1]
            r = zeros[1]
        elseif t >= pillars[end]
            r = zeros[end]
        else
            i = searchsortedlast(pillars, t)
            w = (t - pillars[i]) / (pillars[i + 1] - pillars[i])
            r = zeros[i] * (1 - w) + zeros[i + 1] * w
        end
        return -r * t
    end

    function oracle_ld_log_discount(pillars, zeros, t)
        ld = -zeros .* pillars
        if t <= pillars[1]
            return ld[1] * t / pillars[1]
        elseif t >= pillars[end]
            slope = (ld[end] - ld[end - 1]) /
                    (pillars[end] - pillars[end - 1])
            return ld[end] + slope * (t - pillars[end])
        else
            i = searchsortedlast(pillars, t)
            w = (t - pillars[i]) / (pillars[i + 1] - pillars[i])
            return ld[i] * (1 - w) + ld[i + 1] * w
        end
    end

    oracle_df(oracle, pillars, zeros, t) = exp(oracle(pillars, zeros, t))
    oracle_forward(oracle, pillars, zeros, t1, t2) =
        (oracle(pillars, zeros, t1) - oracle(pillars, zeros, t2)) / (t2 - t1)

    # Known-answer fixture: the same pillar set as the SU6 model-risk
    # fixture, so the numbers below can be checked against it.
    # Pillars at 0.25, 0.5, 1.0 and 2.0 years; log discounts -0.01,
    # -0.018, -0.036 and -0.06; zero rates 4%, 3.6%, 3.6% and 3%.
    ft = [0.25, 0.5, 1.0, 2.0]
    fz = [0.04, 0.036, 0.036, 0.03]
    fd = exp.([-0.01, -0.018, -0.036, -0.06])
    fcurve = ZeroCurve(anchor, ft, fz)
    lin = CurveModel(fcurve, :linear_zero)
    logd = CurveModel(fcurve, :log_discount)

    @testset "methods resolve and validate" begin
        @test interpolation_method(:linear_zero) isa LinearZeroRate
        @test interpolation_method(:log_discount) isa LinearLogDiscount
        @test method_name(LinearZeroRate()) == :linear_zero
        @test method_name(LinearLogDiscount()) == :log_discount
        @test_throws ArgumentError interpolation_method(:hagan_west_monotone)
        # Part 2 added the Hagan-West challenger, so :hagan_west
        # now resolves instead of throwing.
        @test interpolation_method(:hagan_west) isa HaganWestMonotoneConvex
        @test interpolation_family(lin) == :linear_zero
        @test interpolation_family(logd) == :log_discount
        # The model carries the source curve's pillars and zeros.
        @test lin.pillars == ft
        @test lin.zeros == fz
        @test logd.pillars == ft
        @test logd.zeros == fz
        # Validation mirrors ZeroCurve: mismatched lengths, repeated
        # or non-positive pillars, non-finite rates are rejected.
        @test_throws ArgumentError CurveModel(anchor, [0.5, 1.0],
                                              [0.03], :linear_zero)
        @test_throws ArgumentError CurveModel(anchor, [0.5, 0.5],
                                              [0.03, 0.04], :linear_zero)
        @test_throws ArgumentError CurveModel(anchor, [0.0, 1.0],
                                              [0.03, 0.04], :log_discount)
        @test_throws ArgumentError CurveModel(anchor, [0.5, 1.0],
                                              [0.03, NaN], :linear_zero)
        @test_throws ArgumentError CurveModel(anchor, Float64[], Float64[],
                                              :linear_zero)
        @test_throws ArgumentError log_discount_at(LinearZeroRate(),
                                                   [0.5], [0.03], -0.5)
        @test_throws ArgumentError zero_rate_at(LinearZeroRate(),
                                                [0.5], [0.03], 0.0)
        @test_throws ArgumentError forward_rate_at(LinearZeroRate(),
                                                   [0.5], [0.03],
                                                   1.0, 0.5)
    end

    @testset "baseline oracle on known-answer fixture" begin
        grid = [0.1, 0.25, 0.375, 0.5, 0.75, 1.0, 1.5, 2.0, 4.0]
        for t in grid
            @test discount(lin, t) ≈
                  oracle_df(oracle_ld_linear_zero, ft, fz, t) atol = 1e-12
            @test discount(logd, t) ≈
                  oracle_df(oracle_ld_log_discount, ft, fz, t) atol = 1e-12
            @test zero_rate(lin, t) ≈
                  -oracle_ld_linear_zero(ft, fz, t) / t atol = 1e-12
            @test zero_rate(logd, t) ≈
                  -oracle_ld_log_discount(ft, fz, t) / t atol = 1e-12
        end
        # Hand-computed spot values, worked out in the comments.
        # t = 0.375: linear zero uses the averaged rate 0.038, so
        # log df = -0.038 * 0.375 = -0.01425; log discount
        # interpolates -0.01 towards -0.018 and gives -0.014.
        @test log_discount_at(LinearZeroRate(), ft, fz, 0.375) ≈ -0.01425
        @test log_discount_at(LinearLogDiscount(), ft, fz, 0.375) ≈ -0.014
        @test discount(lin, 0.375) ≈ exp(-0.01425) atol = 1e-12
        @test discount(logd, 0.375) ≈ exp(-0.014) atol = 1e-12
        # t = 1.5: linear zero rate 0.033, log df -0.0495; log
        # discount interpolates halfway from -0.036 to -0.06, -0.048.
        @test discount(lin, 1.5) ≈ exp(-0.0495) atol = 1e-12
        @test discount(logd, 1.5) ≈ exp(-0.048) atol = 1e-12
        # t = 4.0, past the last pillar: linear zero holds 3%, log
        # df -0.12; log discount continues the last segment's
        # forward of 2.4%, log df -0.06 - 0.024 * 2 = -0.108.
        @test discount(lin, 4.0) ≈ exp(-0.12) atol = 1e-12
        @test discount(logd, 4.0) ≈ exp(-0.108) atol = 1e-12
        # Forwards between two pillars are scheme-independent
        # (both pass through the same pillar log discounts), but a
        # forward spanning partial segments is not: over 0.375 to
        # 0.75 the linear-zero forward is 0.034 exactly, while the
        # log-discount forward is 0.013 / 0.375.
        @test forward_rate(lin, 0.25, 0.5) ≈ 0.032 atol = 1e-12
        @test forward_rate(logd, 0.25, 0.5) ≈ 0.032 atol = 1e-12
        @test forward_rate(lin, 0.375, 0.75) ≈ 0.034 atol = 1e-12
        @test forward_rate(logd, 0.375, 0.75) ≈ 0.013 / 0.375 atol = 1e-12
        for (t1, t2) in ((0.1, 0.4), (0.6, 1.5), (1.5, 4.0))
            @test forward_rate(lin, t1, t2) ≈
                  oracle_forward(oracle_ld_linear_zero, ft, fz, t1, t2)
            @test forward_rate(logd, t1, t2) ≈
                  oracle_forward(oracle_ld_log_discount, ft, fz, t1, t2)
        end
        # Date-based discounting agrees with the year-fraction path.
        @test discount(lin, anchor) == 1.0
        @test discount(logd, anchor) == 1.0
        d6 = anchor + Month(6)
        t6 = yearfrac(anchor, d6, :actual_365)
        @test discount(lin, d6) ≈
              oracle_df(oracle_ld_linear_zero, ft, fz, t6) atol = 1e-12
        @test discount(logd, d6) ≈
              oracle_df(oracle_ld_log_discount, ft, fz, t6) atol = 1e-12
    end

    @testset "pillar agreement and off-pillar divergence" begin
        # Both baselines pass through the pillars exactly.
        for c in (lin, logd)
            for (t, d) in zip(ft, fd)
                @test discount(c, t) ≈ d atol = 1e-12
                @test zero_rate(c, t) ≈ -log(d) / t atol = 1e-12
            end
        end
        # Between pillars they diverge, and the gap is the baseline
        # model risk in one number: at t = 0.375 the log-discount
        # factor sits more than 2e-4 above the linear-zero factor.
        @test discount(logd, 0.375) - discount(lin, 0.375) > 2e-4
        # sample_curve reads the same values as the direct calls.
        s = sample_curve(lin, [0.375, 1.5, 4.0])
        @test s.times == [0.375, 1.5, 4.0]
        @test s.discounts ≈ [discount(lin, t) for t in (0.375, 1.5, 4.0)]
        @test s.zero_rates ≈ [zero_rate(lin, t) for t in (0.375, 1.5, 4.0)]
        @test_throws ArgumentError sample_curve(lin, [0.0, 1.0])
    end

    @testset "discount at anchor, positivity and continuity" begin
        for c in (lin, logd)
            @test discount(c, 0.0) == 1.0
            @test discount(c, anchor) == 1.0
            @test_throws ArgumentError zero_rate(c, 0.0)
            @test_throws ArgumentError discount(c, -0.5)
            # Discount factors stay positive on a fine grid out to
            # 10 years, including well past the last pillar.
            grid = 0.05:0.05:10.0
            @test all(t -> discount(c, t) > 0, grid)
            @test all(t -> isfinite(discount(c, t)), grid)
            # No discontinuity at any pillar: the left and right
            # limits agree to 1e-6 at a 1e-7 step, for both methods.
            for p in ft
                jump = abs(discount(c, p + 1e-7) - discount(c, p - 1e-7))
                @test jump <= 1e-6
                @test discount(c, p) ≈ discount(c, p + 1e-7) atol = 1e-6
            end
        end
        # Forward ranges on the pillar grid plus midpoints and
        # 2y/5y/10y are finite and positive on this fixture.
        pts = vcat(ft, [(ft[i] + ft[i + 1]) / 2 for i in 1:3],
                   [5.0, 10.0])
        for c in (lin, logd)
            r = forward_range(c, pts)
            @test isfinite(r.min_forward)
            @test isfinite(r.max_forward)
            @test r.min_forward >= 0.02
            @test r.max_forward <= 0.041
            @test r.has_negative_forward == false
        end
        @test_throws ArgumentError forward_range(lin, [1.0])
    end

    @testset "negative-rate fixture" begin
        # Steeply falling pillars, 25% at 3m down to 1% at 2y: the
        # forward over the segment is (0.01 * 2 - 0.25 * 0.25) / 1.75,
        # negative under both methods, and it is reported, not
        # floored at zero.
        fall = CurveModel(anchor, [0.25, 2.0], [0.25, 0.01],
                          LinearZeroRate())
        fall_log = CurveModel(anchor, [0.25, 2.0], [0.25, 0.01],
                              LinearLogDiscount())
        expected_fwd = (0.01 * 2.0 - 0.25 * 0.25) / 1.75
        @test expected_fwd < 0
        @test forward_rate(fall, 0.25, 2.0) ≈ expected_fwd atol = 1e-12
        @test forward_rate(fall_log, 0.25, 2.0) ≈ expected_fwd atol = 1e-12
        @test forward_range(fall, [0.25, 1.0, 2.0]).has_negative_forward
        @test forward_range(fall_log, [0.25, 1.0, 2.0]).has_negative_forward
        @test all(t -> discount(fall, t) > 0, 0.05:0.05:5.0)
        @test all(t -> discount(fall_log, t) > 0, 0.05:0.05:5.0)
        # A negative zero rate is representable too: at 1y the
        # discount factor is exp(0.02), above 1 and still positive,
        # and the forward from 0.5y to 1y is -0.09 exactly.
        neg = CurveModel(anchor, [0.5, 1.0], [0.05, -0.02],
                         LinearZeroRate())
        @test discount(neg, 1.0) ≈ exp(0.02) atol = 1e-12
        @test discount(neg, 1.0) > 1.0
        @test forward_rate(neg, 0.5, 1.0) ≈ -0.09 atol = 1e-12
        @test zero_rate(neg, 1.0) ≈ -0.02 atol = 1e-12
    end

    @testset "repricing residual on bootstrapped quotes" begin
        # Instruments priced on the true linear-zero curve, with
        # pillar times at the actual year fractions of 6, 12 and 24
        # months. Discount bills pin the 6m and 12m pillars; a
        # semiannual 4% bond maturing at 24m carries a coupon at 18
        # months, between the 12m and 24m pillars, so its price
        # genuinely depends on the interpolation between them. (A
        # bill at 18m would pin that coupon to a pillar and hide
        # the divergence, which is why there is none.)
        months = [6, 12, 24]
        ts = [yearfrac(anchor, anchor + Month(m), :actual_365)
              for m in months]
        tz = [0.04, 0.036, 0.03]
        pv_lin(cfs) = sum(cf.amount *
                          exp(oracle_ld_linear_zero(
                              ts, tz,
                              yearfrac(anchor, cf.date, :actual_365)))
                          for cf in cfs)
        pv_log(cfs) = sum(cf.amount *
                          exp(oracle_ld_log_discount(
                              ts, tz,
                              yearfrac(anchor, cf.date, :actual_365)))
                          for cf in cfs)
        bills = Tuple{Vector{CashFlow},Float64}[]
        for (m, t) in zip(months, ts)
            cfs = [CashFlow(anchor + Month(m), 100.0)]
            push!(bills, (cfs, 100.0 * exp(-tz[findfirst(==(m), months)] * t)))
        end
        # The bill prices above use the pillar zero directly; the
        # oracle agrees with them, which is the cross-check that
        # the fixture itself is consistent.
        for (cfs, price) in bills
            @test pv_lin(cfs) ≈ price atol = 1e-12
            @test pv_log(cfs) ≈ price atol = 1e-12
        end
        curve = bootstrap(bills, anchor)
        @test curve.pillars ≈ ts atol = 1e-9
        @test curve.zeros ≈ tz atol = 1e-9
        blin = CurveModel(curve, :linear_zero)
        blog = CurveModel(curve, :log_discount)
        # Both baselines reprice every bill to within 1e-8 per 100
        # face: at the pillars the schemes agree exactly.
        for (cfs, price) in bills
            for model in (blin, blog)
                rp = sum(cf.amount * discount(model, cf.date) for cf in cfs)
                @test abs(rp - price) <= 1e-8
            end
        end
        # The between-pillar coupon bond: priced on the true
        # linear-zero curve, the linear-zero model reprices it to
        # within 1e-8, while the log-discount model prices it from
        # its own oracle and lands more than 1e-3 away from the
        # quoted price. That gap is the baseline divergence, not a
        # calibration failure: no exact fit exists for the
        # log-discount scheme on this quote.
        bond_cfs = [CashFlow(anchor + Month(m), 2.0)
                    for m in (6, 12, 18, 24)]
        bond_cfs[end] = CashFlow(bond_cfs[end].date,
                                 bond_cfs[end].amount + 100.0)
        quoted = pv_lin(bond_cfs)
        rp_lin = sum(cf.amount * discount(blin, cf.date) for cf in bond_cfs)
        @test abs(rp_lin - quoted) <= 1e-8
        rp_log = sum(cf.amount * discount(blog, cf.date) for cf in bond_cfs)
        @test rp_log ≈ pv_log(bond_cfs) atol = 1e-12
        @test abs(rp_log - quoted) > 1e-3
        # calibration_report on the same quotes stays exact under
        # the library's linear-zero bootstrap. The 24m bill is left
        # out here because the bond also matures at 24m, and the
        # sequential solver fits one pillar per maturity.
        rep = calibration_report([bills[1:2]; [(bond_cfs, quoted)]],
                                 anchor)
        @test rep.status == :exact
        @test rep.max_residual <= 1e-8
    end

    @testset "iilm baseline capture" begin
        # The real January 2026 IILM pillars, read through both
        # baselines. The capture pins the off-pillar discount
        # factors and the 5y/10y reference prices against the
        # independent oracle, so part 2 can measure the Hagan-West
        # challenger against these numbers.
        record = load_auction_record(joinpath(@__DIR__, "..", "data",
                                              "iilm_2026-01.json"))
        icurve = auction_curve(record)
        @test length(icurve.pillars) == 4
        ilin = CurveModel(icurve, :linear_zero)
        ilog = CurveModel(icurve, :log_discount)
        times = [0.5, 1.0, 2.0, 5.0, 10.0]
        for (model, oracle) in ((ilin, oracle_ld_linear_zero),
                                (ilog, oracle_ld_log_discount))
            @test discount(model, 0.0) == 1.0
            s = sample_curve(model, times)
            for (t, d) in zip(times, s.discounts)
                @test d ≈ oracle_df(oracle, icurve.pillars, icurve.zeros, t) atol = 1e-12
                @test d > 0
            end
            # Both baselines agree at the fitted pillars.
            for (t, z) in zip(icurve.pillars, icurve.zeros)
                @test discount(model, t) ≈ exp(-z * t) atol = 1e-12
            end
            # The IILM pillars imply only positive forwards.
            pts = vcat(icurve.pillars,
                       [(icurve.pillars[i] + icurve.pillars[i + 1]) / 2
                        for i in 1:3], [2.0, 5.0, 10.0])
            r = forward_range(model, pts)
            @test isfinite(r.min_forward)
            @test r.min_forward >= 0
            @test r.has_negative_forward == false
        end
        # Off-pillar reference prices: 5y and 10y annual bullets at
        # a 4% profit rate, face 100, priced through each model and
        # checked against the oracle discount factors. The two
        # baselines diverge once the data runs out: the 10y spread
        # is over 1 per 100 face.
        function bullet_price(model, years, rate)
            total = 0.0
            for k in 1:years
                amount = k == years ? 100.0 * (1 + rate) : 100.0 * rate
                total += amount * discount(model, float(k))
            end
            return total
        end
        function bullet_oracle(oracle, years, rate)
            total = 0.0
            for k in 1:years
                amount = k == years ? 100.0 * (1 + rate) : 100.0 * rate
                total += amount * oracle_df(oracle, icurve.pillars,
                                            icurve.zeros, float(k))
            end
            return total
        end
        for years in (5, 10)
            @test bullet_price(ilin, years, 0.04) ≈
                  bullet_oracle(oracle_ld_linear_zero, years, 0.04) atol = 1e-9
            @test bullet_price(ilog, years, 0.04) ≈
                  bullet_oracle(oracle_ld_log_discount, years, 0.04) atol = 1e-9
        end
        @test abs(bullet_price(ilog, 10, 0.04) -
                  bullet_price(ilin, 10, 0.04)) > 1.0
    end
end
