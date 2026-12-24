# Yield to call and yield to worst over a declared redemption
# schedule. Early redemption at a stated price on stated dates is a
# standard term of real sukuk; pricing premium paper to maturity
# alone overstates the return if it is redeemed early. The oracles
# are truncated cash-flow schedules priced with the existing yield
# solver, plus the par identity: at a clean price of par the worst
# yield collapses to the yield to maturity.

@testset "yield to worst" begin
    # UAE-like terms: 1,000 face, 5.06% semiannual, five years.
    terms = SukukTerms("Callable", 1000.0, 0.0506,
                      Date(2026, 9, 30), Date(2031, 9, 30), 2, "ijara")
    settle = terms.issue
    par_call = RedemptionOption(Date(2029, 9, 30), 1000.0)

    # Premium paper: the par redemption in three years binds, and
    # the maturity yield overstates the worst return by about 40
    # basis points at a clean price of 1030 and about 65 at 1050.
    for (clean, ytc_expected) in ((1030.0, 0.03986), (1050.0, 0.03293))
        result = yield_to_worst(terms, [par_call], clean, settle)
        ytm = ytm_from_clean_price(terms, clean, settle)
        @test result.yield ≈ ytc_expected atol = 2e-4
        @test result.yield < ytm - 0.003
        @test result.redemption_date == Date(2029, 9, 30)
        @test result.redemption_price == 1000.0
        @test result.ytm ≈ ytm
        @test yield_to_call(terms, par_call, clean, settle) ≈ result.yield
    end

    # At par the worst yield is the maturity yield, to the small
    # Actual/365 discounting wedge the dated pricer carries.
    at_par = yield_to_worst(terms, [par_call], 1000.0, settle)
    @test at_par.yield ≈ at_par.ytm atol = 1e-3
    @test at_par.yield ≈ terms.profit_rate atol = 1e-3

    # Discount paper is never redeemed early at par: maturity binds.
    discount = yield_to_worst(terms, [par_call], 970.0, settle)
    @test discount.redemption_date === nothing
    @test discount.yield ≈ discount.ytm

    # Several redemption dates: the minimum yield binds, and a date
    # already past at settlement is not exercisable.
    options = [RedemptionOption(Date(2028, 9, 30), 1010.0),
               RedemptionOption(Date(2029, 9, 30), 1000.0),
               RedemptionOption(Date(2030, 9, 30), 1000.0)]
    multi = yield_to_worst(terms, options, 1050.0, settle)
    @test multi.yield == minimum(yield_to_call(terms, o, 1050.0, settle)
                                  for o in options)
    later = Date(2029, 10, 1)
    clean_later = price_decomposition(terms, 0.04, later).clean_price
    past = yield_to_worst(terms, options, clean_later, later)
    @test past.redemption_date != Date(2028, 9, 30)
    @test past.redemption_date != Date(2029, 9, 30)

    # No redemption schedule: yield to worst is yield to maturity.
    none = yield_to_worst(terms, RedemptionOption[], 1030.0, settle)
    @test none.redemption_date === nothing
    @test none.yield ≈ none.ytm

    # Redemption between distribution dates pays the redemption
    # price plus profit accrued to that date, on top of the
    # distributions before it. The truncated schedule reprices to
    # the full price at the yield to call.
    off_grid = RedemptionOption(Date(2029, 12, 31), 1005.0)
    cfs = cashflows_to_redemption(terms, off_grid, settle)
    @test cfs[end].date == Date(2029, 12, 31)
    @test cfs[end].amount ≈ 1005.0 + accrued_profit(terms, Date(2029, 12, 31))
    @test all(cf.date <= off_grid.date for cf in cfs)
    ytc = yield_to_call(terms, off_grid, 1030.0, settle)
    @test price_from_cashflows(cfs, ytc, settle; m=terms.freq) ≈ 1030.0 atol = 1e-8

    # Preceding adjustment pays the final distribution plus
    # principal on Friday 2026-02-27, before the Sunday maturity.
    # Redemption on that Friday, on the Saturday, or at maturity
    # replaces the principal inside the final flow, so principal
    # is paid once and only the 60.0 distribution rides alongside
    # the 1,000 redemption price.
    prec = SukukTerms("Preceding maturity", 1000.0, 0.12,
                      Date(2025, 9, 1), Date(2026, 3, 1), 2, "ijara";
                      adjustment=:preceding)
    @test distribution_dates(prec)[end] == Date(2026, 2, 27)
    for redeem in (Date(2026, 2, 27), Date(2026, 2, 28),
                   Date(2026, 3, 1))
        option = RedemptionOption(redeem, 1000.0)
        cfs_prec = cashflows_to_redemption(prec, option, prec.issue)
        @test cfs_prec[end - 1].amount ≈ 60.0
        @test cfs_prec[end].amount ≈ 1000.0
        @test sum(cf.amount for cf in cfs_prec) ≈ 1060.0
        @test yield_to_call(prec, option, 1000.0, prec.issue) ≈
              ytm_from_clean_price(prec, 1000.0, prec.issue) atol = 2e-3
    end

    # Invalid schedules are refused, not silently repaired.
    @test_throws ArgumentError RedemptionOption(Date(2029, 9, 30), 0.0)
    @test_throws ArgumentError RedemptionOption(Date(2029, 9, 30), NaN)
    @test_throws ArgumentError yield_to_worst(
        terms, [par_call, par_call], 1030.0, settle)
    @test_throws ArgumentError yield_to_worst(
        terms, [RedemptionOption(Date(2032, 9, 30), 1000.0)], 1030.0, settle)
    @test_throws ArgumentError yield_to_worst(
        terms, [RedemptionOption(Date(2026, 9, 30), 1000.0)], 1030.0, settle)
    amortizing = SukukTerms("Installments", 1000.0, 0.05,
                            Date(2026, 9, 30), Date(2031, 9, 30), 2,
                            "murabaha"; amortizing=true)
    @test_throws ArgumentError yield_to_worst(
        amortizing, [par_call], 1000.0, settle)
end
