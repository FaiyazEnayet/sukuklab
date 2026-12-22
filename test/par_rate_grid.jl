    @testset "par_rate_grid" begin
        # par_rate must refuse a maturity that does not land on a
        # whole number of distribution periods, the same refusal
        # sukuk_price already gives. Rounding to the nearest period
        # count counted a distribution after maturity: on a flat
        # 5% curve the old code returned a 0.75y semiannual par
        # rate of 3.7268% built from distributions at 0.5y and
        # 1.0y, and that rate prices the distributions a 0.75y
        # instrument actually makes at 98.23 per 100 face, not par.
        anchor = Date(2026, 1, 13)
        flat = ZeroCurve(anchor, [10.0], [log(1.05)])
        for (T, m) in ((0.4, 2), (0.75, 2), (1.25, 2), (2.3, 2),
                       (1.1, 1), (0.3, 4), (2.0 / 3, 2))
            @test_throws ArgumentError par_rate(flat, T, m)
        end
        # A non-finite or non-positive maturity is the same kind
        # of refusal, with ArgumentError rather than the
        # InexactError the old rounding produced.
        for bad in (NaN, Inf, -Inf, 0.0, -1.0)
            @test_throws ArgumentError par_rate(flat, bad, 2)
        end
        @test_throws ArgumentError par_rate(flat, 1.0, 0)

        # On-grid maturities are unchanged and still price at par
        # by independent discounting on a sloped curve: the par
        # distributions plus principal discount back to face.
        curve = ZeroCurve(anchor, [0.5, 1.0, 2.0, 5.0],
                          [0.03, 0.035, 0.04, 0.045])
        for (T, m) in ((0.5, 2), (1.0, 2), (2.0, 2), (5.0, 2),
                       (1.0, 1), (3.0, 4), (0.25, 4))
            r = par_rate(curve, T, m)
            n = round(Int, m * T)
            pv = sum((100 * r / m) * discount(curve, i / m)
                     for i in 1:n) + 100 * discount(curve, T)
            @test pv ≈ 100.0 atol = 1e-9
        end
        # The flat-curve closed form still holds.
        @test par_rate(flat, 5.0, 2) ≈ 2 * (sqrt(1.05) - 1) atol = 1e-12
        # A maturity a hair off the grid inside the shared 1e-9
        # period tolerance is accepted, as in sukuk_price.
        @test par_rate(flat, 1.0 + 1e-12, 2) ≈ par_rate(flat, 1.0, 2)
    end
