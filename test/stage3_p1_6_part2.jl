@testset "stage3_sukuklab_1_6_part_2" begin
    # P1/6 part 2: the Hagan-West monotone-convex challenger and the
    # full curve family comparison. The challenger is pinned against
    # an independent oracle written out here from the published
    # algorithm, and against reference values from QuantLib 1.44
    # (ConvexMonotoneInterpolation with quadraticity 0, monotonicity
    # 1 and forcePositive false, the pure Hagan-West method; log
    # discounts there come from adaptive quadrature of the forward,
    # quadrature error near 1e-13). The comparison report is pinned
    # on the same fixtures part 1 used, plus the real IILM record.
    anchor = Date(2026, 1, 1)

    # --- Independent oracle, from Hagan and West (2006) ---
    # Node forwards: interior nodes are interval-weighted averages
    # of the neighbouring discrete forwards, ends follow the
    # published boundary formulas. On each bucket g(x) = f - d with
    # x in [0, 1]; the base quadratic integrates to exactly 0, and
    # the three fixes keep the integral at 0 while keeping the
    # forward monotone or convex: flat-then-curve when the far end
    # is more than twice as far from the average as the near end,
    # curve-then-flat when it is less than half as far, and a dip
    # to one common level when both ends sit on the same side.
    function oracle_hw_nodes(pillars, zeros)
        ld = -zeros .* pillars
        n = length(pillars)
        t_nodes = [0.0; pillars]
        ld_nodes = [0.0; ld]
        d = [(ld_nodes[i] - ld_nodes[i + 1]) /
             (t_nodes[i + 1] - t_nodes[i]) for i in 1:n]
        f = Vector{Float64}(undef, n + 1)
        if n == 1
            f .= d[1]
        else
            for j in 2:n
                span = t_nodes[j + 1] - t_nodes[j - 1]
                f[j] = ((t_nodes[j] - t_nodes[j - 1]) / span) * d[j] +
                       ((t_nodes[j + 1] - t_nodes[j]) / span) * d[j - 1]
            end
            f[1] = d[1] - (f[2] - d[1]) / 2
            f[n + 1] = d[n] - (f[n] - d[n]) / 2
        end
        return (t_nodes, f, d, ld_nodes)
    end

    function oracle_hw_quad(g0, g1, x)
        g = g0 * (1 - 4 * x + 3 * x * x) + g1 * (-2 * x + 3 * x * x)
        G = g0 * (x - 2 * x * x + x * x * x) +
            g1 * (-x * x + x * x * x)
        return (g, G)
    end

    function oracle_hw_gG(g0, g1, x)
        tiny = 1e-12
        if (g0 >= 0 && g1 >= 0) || (g0 <= 0 && g1 <= 0)
            s = g0 + g1
            abs(s) < tiny && return oracle_hw_quad(g0, g1, x)
            eta = g1 / s
            (tiny < eta < 1 - tiny) ||
                return oracle_hw_quad(g0, g1, x)
            a = -g0 * g1 / s
            if x <= eta
                u = (eta - x) / eta
                return (a + (g0 - a) * u * u,
                        a * x + (g0 - a) * eta / 3 * (1 - u^3))
            else
                u = (x - eta) / (1 - eta)
                return (a + (g1 - a) * u * u,
                        a * eta + (g0 - a) * eta / 3 +
                        a * (x - eta) +
                        (g1 - a) * (x - eta)^3 / (3 * (1 - eta)^2))
            end
        end
        span = g1 - g0
        if (g0 < 0 && g1 > -2 * g0) || (g0 > 0 && g1 < -2 * g0)
            eta = (g1 + 2 * g0) / span
            if tiny < eta < 1 - tiny
                if x <= eta
                    return (g0, g0 * x)
                else
                    u = (x - eta) / (1 - eta)
                    return (g0 + (g1 - g0) * u * u,
                            g0 * x + (g1 - g0) * (x - eta)^3 /
                            (3 * (1 - eta)^2))
                end
            end
            return oracle_hw_quad(g0, g1, x)
        end
        if (g0 > 0 && -g0 / 2 < g1 < 0) ||
           (g0 < 0 && 0 < g1 < -g0 / 2)
            eta = 3 * g1 / span
            if tiny < eta < 1 - tiny
                if x <= eta
                    u = (eta - x) / eta
                    return (g1 + (g0 - g1) * u * u,
                            g1 * x + (g0 - g1) * eta / 3 * (1 - u^3))
                else
                    return (g1, g1 * eta + (g0 - g1) * eta / 3 +
                            g1 * (x - eta))
                end
            end
            return oracle_hw_quad(g0, g1, x)
        end
        return oracle_hw_quad(g0, g1, x)
    end

    function oracle_hw_ld(pillars, zeros, t)
        t_nodes, f, d, ld_nodes = oracle_hw_nodes(pillars, zeros)
        t >= t_nodes[end] && return ld_nodes[end] - f[end] * (t - t_nodes[end])
        i = searchsortedlast(t_nodes, t)
        i = max(i, 1)
        g0 = f[i] - d[i]
        g1 = f[i + 1] - d[i]
        x = (t - t_nodes[i]) / (t_nodes[i + 1] - t_nodes[i])
        _, G = oracle_hw_gG(g0, g1, x)
        return ld_nodes[i] - (t_nodes[i + 1] - t_nodes[i]) * (d[i] * x + G)
    end

    function oracle_hw_fwd(pillars, zeros, t)
        t_nodes, f, d, _ = oracle_hw_nodes(pillars, zeros)
        t >= t_nodes[end] && return f[end]
        i = searchsortedlast(t_nodes, t)
        i = max(i, 1)
        g0 = f[i] - d[i]
        g1 = f[i + 1] - d[i]
        x = (t - t_nodes[i]) / (t_nodes[i + 1] - t_nodes[i])
        g, _ = oracle_hw_gG(g0, g1, x)
        return d[i] + g
    end

    # Known-answer fixture, the same pillar set as part 1: pillars
    # at 0.25, 0.5, 1.0 and 2.0 years; log discounts -0.01,
    # -0.018, -0.036 and -0.06; zero rates 4%, 3.6%, 3.6% and 3%.
    ft = [0.25, 0.5, 1.0, 2.0]
    fz = [0.04, 0.036, 0.036, 0.03]
    hw = CurveModel(anchor, ft, fz, :hagan_west)

    @testset "method resolves" begin
        @test interpolation_method(:hagan_west) isa HaganWestMonotoneConvex
        @test method_name(HaganWestMonotoneConvex()) == :hagan_west
        @test interpolation_family(hw) == :hagan_west
        @test_throws ArgumentError interpolation_method(:hagan_west_monotone)
    end

    @testset "oracle on known-answer fixture" begin
        # Hand-computed node forwards: discrete forwards 4%,
        # 3.2%, 3.6% and 2.4%; interior nodes are interval-weighted
        # averages, ends follow the boundary formulas.
        @test instantaneous_forward(hw, 0.0) ≈ 0.042 atol = 1e-12
        @test instantaneous_forward(hw, 0.25) ≈ 0.036 atol = 1e-12
        @test instantaneous_forward(hw, 0.5) ≈ 1 / 30 atol = 1e-12
        @test instantaneous_forward(hw, 1.0) ≈ 0.032 atol = 1e-12
        @test instantaneous_forward(hw, 2.0) ≈ 0.02 atol = 1e-12
        # Hand-computed log discount at t = 0.1: first bucket,
        # x = 0.4, base quadratic with g0 = 0.002 and g1 = -0.004,
        # integral 0.000672, so ld = -0.25 * (0.016 + 0.000672).
        @test log_discount_at(HaganWestMonotoneConvex(), ft, fz, 0.1) ≈
              -0.004168 atol = 1e-12
        grid = [0.1, 0.25, 0.375, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 4.0]
        for t in grid
            @test log_discount_at(HaganWestMonotoneConvex(), ft, fz, t) ≈
                  oracle_hw_ld(ft, fz, t) atol = 1e-12
            @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                          ft, fz, t) ≈
                  oracle_hw_fwd(ft, fz, t) atol = 1e-12
            @test discount(hw, t) ≈ exp(oracle_hw_ld(ft, fz, t)) atol = 1e-12
            @test zero_rate(hw, t) ≈ -oracle_hw_ld(ft, fz, t) / t atol = 1e-12
        end
        # QuantLib 1.44 reference log discounts on the same grid.
        ql_ld = Dict(0.1 => -0.004168, 0.25 => -0.01,
                     0.375 => -0.013984567901234566, 0.5 => -0.018,
                     0.75 => -0.02697530864197531, 1.0 => -0.036,
                     1.5 => -0.0495, 2.0 => -0.06, 3.0 => -0.08,
                     4.0 => -0.10)
        for t in grid
            @test log_discount_at(HaganWestMonotoneConvex(), ft, fz, t) ≈
                  ql_ld[t] atol = 1e-9
        end
        # Instantaneous forwards of the baselines on this fixture:
        # linear zero gives r + t r', log discount gives the
        # segment's discrete forward. At 0.375 both are 0.032.
        lin = CurveModel(anchor, ft, fz, :linear_zero)
        logd = CurveModel(anchor, ft, fz, :log_discount)
        @test instantaneous_forward(lin, 0.375) ≈ 0.032 atol = 1e-12
        @test instantaneous_forward(logd, 0.375) ≈ 0.032 atol = 1e-12
        @test instantaneous_forward(lin, 0.75) ≈ 0.036 atol = 1e-12
        @test instantaneous_forward(logd, 0.75) ≈ 0.036 atol = 1e-12
        @test instantaneous_forward(logd, 4.0) ≈ 0.024 atol = 1e-12
        @test instantaneous_forward(hw, 4.0) ≈ 0.02 atol = 1e-12
        @test_throws ArgumentError instantaneous_forward(hw, -0.5)
    end

    @testset "oracle on region fixtures" begin
        # Wiggly pillars: buckets fall in the bowl and quadratic
        # regions, with a negative instantaneous forward inside
        # the second bucket.
        f2t = [0.5, 1.0, 2.0, 3.0, 5.0]
        f2z = [0.05, 0.02, 0.04, 0.03, 0.045]
        grid2 = [0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0, 7.0]
        for t in grid2
            @test log_discount_at(HaganWestMonotoneConvex(), f2t, f2z, t) ≈
                  oracle_hw_ld(f2t, f2z, t) atol = 1e-12
            @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                          f2t, f2z, t) ≈
                  oracle_hw_fwd(f2t, f2z, t) atol = 1e-12
        end
        @test log_discount_at(HaganWestMonotoneConvex(), f2t, f2z, 0.25) ≈
              -0.0153125 atol = 1e-9
        @test log_discount_at(HaganWestMonotoneConvex(), f2t, f2z, 0.75) ≈
              -0.022367969821673533 atol = 1e-9
        @test log_discount_at(HaganWestMonotoneConvex(), f2t, f2z, 1.5) ≈
              -0.050708173894557625 atol = 1e-9
        @test log_discount_at(HaganWestMonotoneConvex(), f2t, f2z, 2.5) ≈
              -0.08477017746913561 atol = 1e-9
        @test log_discount_at(HaganWestMonotoneConvex(), f2t, f2z, 4.0) ≈
              -0.143125 atol = 1e-9
        # The forward inside the second bucket goes negative even
        # though every pillar rate is positive: the interpolation
        # reports it rather than flooring it.
        @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f2t, f2z, 0.75) ≈
              -0.022674897119341564 atol = 1e-9
        @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f2t, f2z, 0.75) < 0
        # Steep interior bucket: the forward stays flat at the
        # near end through the flat section, then rises.
        f4t = [0.25, 2.0, 2.5, 3.0]
        f4z = [0.02, 0.02875, 0.031, 0.05083333333333333]
        grid4 = [0.1, 0.25, 1.0, 2.0, 2.25, 2.5, 2.75, 3.0, 4.0]
        for t in grid4
            @test log_discount_at(HaganWestMonotoneConvex(), f4t, f4z, t) ≈
                  oracle_hw_ld(f4t, f4z, t) atol = 1e-12
            @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                          f4t, f4z, t) ≈
                  oracle_hw_fwd(f4t, f4z, t) atol = 1e-12
        end
        @test log_discount_at(HaganWestMonotoneConvex(), f4t, f4z, 2.25) ≈
              -0.06694444444444443 atol = 1e-9
        @test log_discount_at(HaganWestMonotoneConvex(), f4t, f4z, 2.75) ≈
              -0.10984375 atol = 1e-9
        @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f4t, f4z, 2.0) ≈
              instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f4t, f4z, 2.25) atol = 1e-12
        @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f4t, f4z, 2.75) >
              instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f4t, f4z, 2.25)
        # Shallow interior bucket: the forward curves first, then
        # stays flat at the far end.
        f5t = [0.25, 2.0, 2.5, 3.0]
        f5z = [0.10, 0.016875, 0.0195, 0.02208333333333333]
        grid5 = [0.1, 0.25, 1.0, 2.0, 2.25, 2.5, 2.75, 3.0, 4.0]
        for t in grid5
            @test log_discount_at(HaganWestMonotoneConvex(), f5t, f5z, t) ≈
                  oracle_hw_ld(f5t, f5z, t) atol = 1e-12
            @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                          f5t, f5z, t) ≈
                  oracle_hw_fwd(f5t, f5z, t) atol = 1e-12
        end
        @test log_discount_at(HaganWestMonotoneConvex(), f5t, f5z, 1.0) ≈
              -0.028293064758857723 atol = 1e-9
        @test log_discount_at(HaganWestMonotoneConvex(), f5t, f5z, 2.25) ≈
              -0.040749036287680465 atol = 1e-9
        @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f5t, f5z, 2.48) ≈
              instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f5t, f5z, 2.5) atol = 1e-12
        @test instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f5t, f5z, 2.25) <
              instantaneous_forward_at(HaganWestMonotoneConvex(),
                                       f5t, f5z, 2.48)
    end

    @testset "pillar agreement, continuity and positivity" begin
        fd = exp.([-0.01, -0.018, -0.036, -0.06])
        for c in (hw, CurveModel(anchor, ft, fz, :linear_zero),
                  CurveModel(anchor, ft, fz, :log_discount))
            for (t, d) in zip(ft, fd)
                @test discount(c, t) ≈ d atol = 1e-12
            end
            @test discount(c, 0.0) == 1.0
            grid = 0.05:0.05:10.0
            @test all(t -> discount(c, t) > 0, grid)
            @test all(t -> isfinite(discount(c, t)), grid)
        end
        # The Hagan-West forward is continuous at every pillar,
        # where the linear-zero forward jumps: on this fixture the
        # left and right forward at 0.5y differ by 0.004 under
        # linear zero rates.
        lin = CurveModel(anchor, ft, fz, :linear_zero)
        for p in ft
            @test abs(instantaneous_forward(hw, p + 1e-7) -
                      instantaneous_forward(hw, p - 1e-7)) <= 1e-6
            jump = abs(discount(hw, p + 1e-7) - discount(hw, p - 1e-7))
            @test jump <= 1e-6
        end
        @test abs(instantaneous_forward(lin, 0.5 + 1e-7) -
                  instantaneous_forward(lin, 0.5 - 1e-7)) ≈
              0.008 atol = 1e-6
        # A single pillar is a constant forward under Hagan-West,
        # identical to log-discount interpolation.
        single = CurveModel(anchor, [1.0], [0.04], :hagan_west)
        single_log = CurveModel(anchor, [1.0], [0.04], :log_discount)
        for t in (0.25, 0.5, 1.0, 2.0, 5.0)
            @test discount(single, t) ≈ discount(single_log, t) atol = 1e-12
            @test instantaneous_forward(single, t) ≈ 0.04 atol = 1e-12
        end
        @test discount(single, 2.0) ≈ exp(-0.08) atol = 1e-12
    end

    @testset "negative-rate fixture" begin
        # Steeply falling pillars, 25% at 3m down to 1% at 2y,
        # under Hagan-West: the average forward over the bucket is
        # (0.01 * 2 - 0.25 * 0.25) / 1.75, negative, and the
        # instantaneous forward goes negative inside the bucket
        # and stays negative past the last pillar.
        fall = CurveModel(anchor, [0.25, 2.0], [0.25, 0.01],
                          HaganWestMonotoneConvex())
        @test forward_rate(fall, 0.25, 2.0) ≈
              (0.01 * 2.0 - 0.25 * 0.25) / 1.75 atol = 1e-12
        @test instantaneous_forward(fall, 1.5) < 0
        @test instantaneous_forward(fall, 2.0) < 0
        @test instantaneous_forward(fall, 3.0) < 0
        @test all(t -> discount(fall, t) > 0, 0.05:0.05:5.0)
        @test all(t -> isfinite(discount(fall, t)), 0.05:0.05:5.0)
        @test forward_range(fall, [0.25, 1.0, 2.0]).has_negative_forward
        @test log_discount_at(HaganWestMonotoneConvex(), [0.25, 2.0],
                              [0.25, 0.01], 0.5) ≈
              -0.10418367346938776 atol = 1e-9
        @test log_discount_at(HaganWestMonotoneConvex(), [0.25, 2.0],
                              [0.25, 0.01], 3.0) ≈
              0.12428571428571435 atol = 1e-9
        # A negative zero rate is representable too: at 1y the
        # discount factor is exp(0.02), above 1 and still positive.
        neg = CurveModel(anchor, [0.5, 1.0], [0.05, -0.02],
                         HaganWestMonotoneConvex())
        @test discount(neg, 1.0) ≈ exp(0.02) atol = 1e-12
        @test discount(neg, 1.0) > 1.0
        @test forward_rate(neg, 0.5, 1.0) ≈ -0.09 atol = 1e-12
    end

    @testset "repricing residual on bootstrapped quotes" begin
        # Quotes priced on the true Hagan-West curve, with pillar
        # times at the actual year fractions of 6, 12 and 24
        # months, exactly as part 1 built them. The 18m coupon
        # sits between pillars, so the bond tests the interpolation
        # itself, not just the pillar values.
        months = [6, 12, 24]
        ts = [yearfrac(anchor, anchor + Month(m), :actual_365)
              for m in months]
        tz = [0.04, 0.036, 0.03]
        true_hw = CurveModel(anchor, ts, tz, :hagan_west)
        bills = Tuple{Vector{CashFlow},Float64}[]
        for m in months
            cfs = [CashFlow(anchor + Month(m), 100.0)]
            price = sum(cf.amount * discount(true_hw, cf.date)
                        for cf in cfs)
            push!(bills, (cfs, price))
        end
        curve = bootstrap(bills, anchor)
        @test curve.pillars ≈ ts atol = 1e-9
        @test curve.zeros ≈ tz atol = 1e-9
        mhw = CurveModel(curve, :hagan_west)
        mlin = CurveModel(curve, :linear_zero)
        mlog = CurveModel(curve, :log_discount)
        for (cfs, price) in bills
            for model in (mhw, mlin, mlog)
                rp = sum(cf.amount * discount(model, cf.date) for cf in cfs)
                @test abs(rp - price) <= 1e-8
            end
        end
        bond_cfs = [CashFlow(anchor + Month(m), 2.0)
                    for m in (6, 12, 18, 24)]
        bond_cfs[end] = CashFlow(bond_cfs[end].date,
                                 bond_cfs[end].amount + 100.0)
        quoted = sum(cf.amount * discount(true_hw, cf.date)
                     for cf in bond_cfs)
        rp_hw = sum(cf.amount * discount(mhw, cf.date) for cf in bond_cfs)
        @test abs(rp_hw - quoted) <= 1e-8
        # A 9m bill priced on the Hagan-West curve: the baselines
        # price it from their own interpolation and land more than
        # 1e-3 away, which is the challenger divergence rather
        # than a calibration failure.
        nine = [CashFlow(anchor + Month(9), 100.0)]
        nine_price = sum(cf.amount * discount(true_hw, cf.date)
                         for cf in nine)
        @test abs(sum(cf.amount * discount(mhw, cf.date) for cf in nine) -
                  nine_price) <= 1e-8
        @test abs(sum(cf.amount * discount(mlin, cf.date) for cf in nine) -
                  nine_price) > 1e-3
        @test abs(sum(cf.amount * discount(mlog, cf.date) for cf in nine) -
                  nine_price) > 1e-3
    end

    @testset "comparison report on bootstrapped quotes" begin
        months = [6, 12, 24]
        ts = [yearfrac(anchor, anchor + Month(m), :actual_365)
              for m in months]
        tz = [0.04, 0.036, 0.03]
        true_hw = CurveModel(anchor, ts, tz, :hagan_west)
        bills = Tuple{Vector{CashFlow},Float64}[]
        for m in months
            cfs = [CashFlow(anchor + Month(m), 100.0)]
            price = sum(cf.amount * discount(true_hw, cf.date)
                        for cf in cfs)
            push!(bills, (cfs, price))
        end
        bond_cfs = [CashFlow(anchor + Month(m), 2.0)
                    for m in (6, 12, 18, 24)]
        bond_cfs[end] = CashFlow(bond_cfs[end].date,
                                 bond_cfs[end].amount + 100.0)
        quoted = sum(cf.amount * discount(true_hw, cf.date)
                     for cf in bond_cfs)
        push!(bills, (bond_cfs, quoted))
        # A 9m bill priced on the Hagan-West curve: an off-pillar
        # instrument, so the baselines cannot hide behind the
        # pillars when the comparison prices it.
        nine = [CashFlow(anchor + Month(9), 100.0)]
        nine_price = sum(cf.amount * discount(true_hw, cf.date)
                         for cf in nine)
        push!(bills, (nine, nine_price))
        curve = bootstrap(bills[1:3], anchor)
        res = compare_curve_families(curve, bills)
        @test res.methods == [:linear_zero, :log_discount, :hagan_west]
        @test res.baseline == :linear_zero
        @test res.reference_years == [5, 10]
        @test length(res.rows) == 3
        @test length(res.instruments) == 5
        by_method = Dict(r.method => r for r in res.rows)
        # The Hagan-West curve reprices every instrument to within
        # 1e-8 per 100 face; the baselines miss the 18m bond by
        # more than 1e-3, which is their divergence.
        @test by_method[:hagan_west].max_abs_residual <= 1e-8
        @test by_method[:linear_zero].max_abs_residual > 1e-3
        @test by_method[:log_discount].max_abs_residual > 1e-3
        # Forward extrema are finite and positive on this fixture
        # for every method, and no sampled forward is negative.
        for row in res.rows
            @test isfinite(row.min_forward)
            @test isfinite(row.max_forward)
            @test row.min_forward > 0
            @test row.has_negative_forward == false
            @test isfinite(row.max_abs_first_derivative)
            @test isfinite(row.max_abs_second_derivative)
            @test row.forward_total_variation > 0
        end
        # The Hagan-West forward is the smoothest of the three:
        # its largest first and second derivatives sit well below
        # the baselines, whose forwards jump at the pillars.
        @test by_method[:hagan_west].max_abs_first_derivative <
              by_method[:linear_zero].max_abs_first_derivative
        @test by_method[:hagan_west].max_abs_second_derivative <
              by_method[:linear_zero].max_abs_second_derivative
        # Reference prices diverge once the data runs out, and the
        # shifts against the baseline are the comparison in one
        # number per method.
        @test by_method[:linear_zero].reference_shifts == [0.0, 0.0]
        @test by_method[:log_discount].reference_shifts[2] > 1.0
        @test by_method[:hagan_west].reference_shifts[2] > 1.0
        @test by_method[:hagan_west].reference_prices[2] >
              by_method[:log_discount].reference_prices[2]
        # Runtime and allocations are reported, and the text
        # rendering is generated from the result.
        @test res.seconds >= 0
        @test res.bytes > 0
        text = curve_family_report_text(res)
        @test occursin("hagan_west", text)
        @test occursin("linear_zero", text)
        @test occursin("log_discount", text)
        @test curve_family_report_text(res) == text
        # Validation: the baseline must be among the methods, and
        # at least one method is required.
        @test_throws ArgumentError compare_curve_families(
            curve, bills; methods=(:log_discount, :hagan_west))
        @test_throws ArgumentError compare_curve_families(
            curve, bills; methods=Symbol[])
        @test_throws ArgumentError compare_curve_families(
            curve, bills; methods=(:nope,))
        # A single-method comparison still reports that method
        # with zero shifts against itself as the baseline.
        solo = compare_curve_families(curve, bills;
                                      methods=(:linear_zero,))
        @test length(solo.rows) == 1
        @test solo.rows[1].reference_shifts == [0.0, 0.0]
        # No instruments: residuals are reported as not available
        # rather than as a false zero.
        empty_res = compare_curve_families(curve, Tuple{Vector{CashFlow},Float64}[])
        @test isnan(empty_res.rows[1].max_abs_residual)
        @test isempty(empty_res.instruments)
    end

    @testset "iilm comparison report" begin
        record = load_auction_record(joinpath(@__DIR__, "..", "data",
                                              "iilm_2026-01.json"))
        icurve = auction_curve(record)
        instruments = auction_instruments(record)
        res = compare_curve_families(icurve, instruments)
        by_method = Dict(r.method => r for r in res.rows)
        # All three methods reprice the four fitted series
        # exactly: the series sit at the pillars.
        for row in res.rows
            @test row.max_abs_residual <= 1e-8
            @test row.min_forward > 0
            @test row.has_negative_forward == false
        end
        # The comparison verdict on the real record: the methods
        # agree where the data pins them and diverge where it runs
        # out. The Hagan-West 10y reference price sits above both
        # baselines, the 10y spread against linear zero above 1
        # per 100 face, and its forward curve is the smoothest.
        @test by_method[:hagan_west].reference_prices[2] >
              by_method[:log_discount].reference_prices[2]
        @test by_method[:hagan_west].reference_shifts[2] > 1.0
        @test by_method[:hagan_west].max_abs_first_derivative <
              by_method[:linear_zero].max_abs_first_derivative
        @test by_method[:hagan_west].max_abs_second_derivative <
              by_method[:linear_zero].max_abs_second_derivative
        @test by_method[:log_discount].reference_prices[2] ≈
              107.9448 atol = 1e-3
        @test by_method[:linear_zero].reference_prices[2] ≈
              104.5843 atol = 1e-3
        @test by_method[:hagan_west].reference_prices[2] ≈
              109.9425 atol = 1e-3
        @test res.seconds >= 0
        @test res.bytes > 0
        text = curve_family_report_text(res)
        @test occursin("hagan_west", text)
        @test occursin("99.5739", text)
        # The checked-in report matches a fresh regeneration,
        # apart from its runtime line, which varies run to run.
        # The first two lines are the provenance header the
        # generator script prepends.
        checked = read(joinpath(@__DIR__, "..", "examples",
                                "curve_family_report.txt"), String)
        fresh_lines = split(curve_family_report_text(res), "\n")
        disk_lines = split(checked, "\n")
        @test startswith(disk_lines[1],
                         "Source: data/iilm_2026-01.json sha256=")
        @test disk_lines[2] == ""
        @test disk_lines[3:(end - 2)] == fresh_lines[1:(end - 2)]
        @test startswith(disk_lines[end - 1], "Comparison runtime:")
    end
end
