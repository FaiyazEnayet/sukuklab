# Accrued profit under a declared business-day adjustment.
#
# Entitlement follows the adjusted payment date: a buyer settling
# before that date receives the distribution, so accrued profit must
# run up to the adjusted date and reset on it. Accrual measured on
# the unadjusted grid instead resets up to two days early under
# :following (the clean price absorbs nearly a whole distribution)
# and keeps charging after the flow has been paid under :preceding
# (the clean price drops by nearly a whole distribution). On the
# fixture below the old clean price jumped by about 10 per 1,000
# face across one weekend and the yield implied by a fixed clean
# quote moved by about 115 basis points.

@testset "adjusted accrued profit" begin
    # Monthly, 12% on 1,000 face: a 10.0 distribution. The first
    # grid date, 2026-02-28, is a Saturday, so :following pays on
    # Monday 2026-03-02 and :preceding and :modified_following pay
    # on Friday 2026-02-27.
    mk(adj) = SukukTerms("Adjusted", 1000.0, 0.12,
                         Date(2026, 1, 31), Date(2027, 1, 31), 12,
                         "ijara"; adjustment=adj)
    for adj in (:following, :preceding, :modified_following)
        terms = mk(adj)
        pay = distribution_dates(terms)[1]
        # Zero on the adjusted payment date itself: the buyer no
        # longer receives that distribution.
        @test accrued_profit(terms, pay) == 0.0
        # One day before payment the seller has earned nearly the
        # whole distribution, never more than it.
        before = accrued_profit(terms, pay - Day(1))
        @test 9.0 < before <= 10.0
        # Accrued is monotone across the boundary weekend and the
        # clean price moves only by a day of accrual and
        # discounting, not by a distribution.
        days = collect(Date(2026, 2, 25):Day(1):Date(2026, 3, 4))
        cleans = [price_decomposition(terms, 0.12, d).clean_price
                  for d in days]
        @test all(abs.(diff(cleans)) .< 0.1)
        # The yield implied by one fixed clean quote is likewise
        # continuous across the weekend.
        yields = [ytm_from_clean_price(terms, 999.0, d) for d in days]
        @test all(abs.(diff(yields)) .< 0.005)
        # Clean plus accrued still reconciles to the full price on
        # every day of the boundary.
        for d in days
            dec = price_decomposition(terms, 0.12, d)
            @test dec.clean_price + dec.accrued ≈ dec.full_price
        end
    end

    # Following past maturity: maturity 2026-02-28 is a Saturday and
    # the final payment lands 2026-03-02. Settling on 2026-03-01 the
    # buyer still receives principal plus the final distribution, so
    # accrued is nearly the whole final distribution, and it is zero
    # once the adjusted final payment date is reached.
    fol = SukukTerms("Following maturity", 1000.0, 0.12,
                     Date(2025, 8, 31), Date(2026, 2, 28), 2, "ijara";
                     adjustment=:following)
    @test distribution_dates(fol)[end] == Date(2026, 3, 2)
    @test 55.0 < accrued_profit(fol, Date(2026, 3, 1)) <= 60.0
    @test accrued_profit(fol, Date(2026, 3, 2)) == 0.0
    @test accrued_profit(fol, Date(2026, 3, 3)) == 0.0

    # Unadjusted terms keep the established day-count share exactly:
    # halfway through a semiannual period at 30/360 is half the
    # distribution.
    plain = SukukTerms("Plain", 1000.0, 0.06,
                       Date(2026, 1, 15), Date(2027, 1, 15), 2, "ijara")
    @test accrued_profit(plain, Date(2026, 4, 15)) ≈ 15.0
    @test accrued_profit(plain, Date(2026, 7, 15)) == 0.0
end
