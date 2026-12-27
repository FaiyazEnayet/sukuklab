# Portfolio ladder: maturity buckets, profit/principal calendar,
# concentration and yield summary over named long holdings. The
# fixture below is computed by hand in the comments, and the
# parity checks regroup per-holding receipts independently of
# the ladder code, so a bucket or calendar that drifted from the
# holdings behind it would fail here.

@testset "portfolio ladder" begin
    settle = Date(2026, 1, 1)
    # A: 10 x 1000 face, 5% semiannual bullet to 2028, at par.
    #    Profit 250 each half year, principal 10000 at maturity.
    # B: 4 x 1000 face, 3% semiannual bullet to 2030, quoted 950.
    #    Profit 60 each half year, principal 4000 at maturity.
    # C: 2 x 1000 face, 6% semiannual installments to 2027,
    #    quoted 1010. Total profit 60 per certificate over the
    #    year, so each installment of 530 per certificate splits
    #    into 500 principal and 30 profit under the stated
    #    pro rata allocation; doubled, 1000 and 60.
    terms_a = SukukTerms("A", 1000.0, 0.05, settle, Date(2028, 1, 1),
                         2, "ijara")
    terms_b = SukukTerms("B", 1000.0, 0.03, settle, Date(2030, 1, 1),
                         2, "wakala")
    terms_c = SukukTerms("C", 1000.0, 0.06, settle, Date(2027, 1, 1),
                         2, "murabaha"; amortizing=true)
    holdings = [LadderHolding("h1", "Issuer One", terms_a, 10, settle,
                              "USD"; clean_quote=1000.0),
                LadderHolding("h2", "issuer  one", terms_b, 4, settle,
                              "USD"; clean_quote=950.0),
                LadderHolding("h3", "Issuer Two", terms_c, 2, settle,
                              "USD"; clean_quote=1010.0)]
    ladder = portfolio_ladder(holdings)

    @test ladder.settlement == settle
    @test ladder.base_currency == "USD"
    @test ladder.yield_compounding == 2
    @test [r.id for r in ladder.rows] == ["h1", "h2", "h3"]
    @test [r.face for r in ladder.rows] == [10000.0, 4000.0, 2000.0]
    @test [r.full_value for r in ladder.rows] ==
          [10000.0, 3800.0, 2020.0]
    @test ladder.total_face == 16000.0
    @test ladder.total_full_value == 15820.0
    @test ladder.total_profit == 1600.0
    @test ladder.total_principal == 16000.0
    @test ladder.total_principal_outstanding == 16000.0
    @test ladder.total_receipts == 17600.0
    @test sum(r.share for r in ladder.rows) ≈ 1.0
    @test ladder.rows[1].remaining_profit == 1000.0
    @test ladder.rows[3].remaining_principal == 2000.0
    @test ladder.rows[3].principal_outstanding == 2000.0

    # Buckets run contiguously: 2029 matures nothing and says so,
    # with no fabricated yield. Bucket sums are portfolio totals.
    @test [b.year for b in ladder.buckets] == [2027, 2028, 2029, 2030]
    @test [b.holding_count for b in ladder.buckets] == [1, 1, 0, 1]
    @test ladder.buckets[3].full_value == 0.0
    @test ladder.buckets[3].weighted_yield === nothing
    @test ladder.buckets[2].weighted_yield ≈ ladder.rows[1].ytm
    @test sum(b.face for b in ladder.buckets) ≈ ladder.total_face
    @test sum(b.full_value for b in ladder.buckets) ≈
          ladder.total_full_value
    @test sum(b.remaining_profit for b in ladder.buckets) ≈
          ladder.total_profit
    @test sum(b.remaining_principal for b in ladder.buckets) ≈
          ladder.total_principal
    @test sum(b.remaining_total for b in ladder.buckets) ≈
          ladder.total_receipts
    @test sum(b.share for b in ladder.buckets) ≈ 1.0
    @test sum(b.face_share for b in ladder.buckets) ≈ 1.0

    # Calendar by hand from the fixture comments. Same-date
    # receipts merge, and the payer count names how many
    # holdings contribute to each date.
    expected_calendar = [
        (Date(2026, 7, 1), 370.0, 1000.0, 3),
        (Date(2027, 1, 1), 370.0, 1000.0, 3),
        (Date(2027, 7, 1), 310.0, 0.0, 2),
        (Date(2028, 1, 1), 310.0, 10000.0, 2),
        (Date(2028, 7, 1), 60.0, 0.0, 1),
        (Date(2029, 1, 1), 60.0, 0.0, 1),
        (Date(2029, 7, 1), 60.0, 0.0, 1),
        (Date(2030, 1, 1), 60.0, 4000.0, 1)]
    @test [(e.date, e.profit, e.principal, e.holding_count)
           for e in ladder.calendar] == expected_calendar
    @test sum(e.profit for e in ladder.calendar) ≈ ladder.total_profit
    @test sum(e.principal for e in ladder.calendar) ≈
          ladder.total_principal
    @test sum(e.total for e in ladder.calendar) ≈ ladder.total_receipts
    @test ladder.calendar[end].cumulative_total ≈ ladder.total_receipts
    @test ladder.calendar[end].cumulative_share ≈ 1.0
    @test ladder.next_payment_date == Date(2026, 7, 1)
    @test ladder.final_payment_date == Date(2030, 1, 1)

    # Calendar parity against the position layer: the dated
    # totals are the aggregate receipts, split or not.
    positions = [h.position for h in holdings]
    agg = aggregate_cashflows(positions)
    @test [e.date for e in ladder.calendar] == [cf.date for cf in agg]
    @test [e.total for e in ladder.calendar] ≈ [cf.amount for cf in agg]
    @test ladder.total_full_value ≈ portfolio_full_value(positions)

    # Annual totals group the calendar by payment year and sum
    # back to the same receipts.
    @test [a.year for a in ladder.annual] == 2026:2030
    @test [a.total for a in ladder.annual] ==
          [1370.0, 1680.0, 10370.0, 120.0, 4060.0]
    @test sum(a.profit for a in ladder.annual) ≈ ladder.total_profit
    @test sum(a.principal for a in ladder.annual) ≈
          ladder.total_principal

    # Issuer concentration groups "Issuer One" and "issuer  one"
    # as one issuer under the first spelling. HHI and the
    # effective count follow from the shares by hand.
    issuer = ladder.issuer_concentration
    @test [e.label for e in issuer.entries] ==
          ["Issuer One", "Issuer Two"]
    @test issuer.entries[1].holding_count == 2
    @test issuer.entries[1].full_value == 13800.0
    @test issuer.entries[1].face_share ≈ 0.875
    share_one = 13800.0 / 15820.0
    @test issuer.hhi ≈ share_one^2 + (1 - share_one)^2
    @test issuer.effective_count ≈ 1 / issuer.hhi
    @test issuer.largest_label == "Issuer One"
    @test issuer.largest_share ≈ share_one

    # Bucket concentration excludes the empty 2029 bucket and
    # sorts by share, so 2028 leads.
    bucket_conc = ladder.bucket_concentration
    @test [e.label for e in bucket_conc.entries] ==
          ["2028", "2030", "2027"]
    @test sum(e.share for e in bucket_conc.entries) ≈ 1.0
    @test bucket_conc.hhi ≈
          sum((v / 15820.0)^2 for v in (10000.0, 3800.0, 2020.0))

    # The two yields stay distinct. The portfolio yield reprices
    # the aggregate receipts to the portfolio value, checked by
    # discounting written out here; the average yield is the
    # value-weighted mean of the row yields.
    pv = sum(cf.amount /
             (1 + ladder.portfolio_yield / 2)^
                 (2 * Dates.value(cf.date - settle) / 365)
             for cf in agg)
    @test pv ≈ ladder.total_full_value rtol = 1e-10
    @test ladder.portfolio_yield ≈
          portfolio_irr(positions, ladder.total_full_value)
    @test ladder.average_yield ≈
          sum(r.share * r.ytm for r in ladder.rows)
    @test abs(ladder.portfolio_yield - ladder.average_yield) > 0.001
    @test ladder.weighted_modified_duration ≈
          sum(r.share * r.modified_duration for r in ladder.rows)
    @test ladder.weighted_convexity ≈
          sum(r.share * r.convexity for r in ladder.rows)

    # Weighted average maturity is face-weighted to contractual
    # maturity; weighted average life is principal-weighted to
    # principal receipt, so the installments pull it earlier.
    wam = (10000.0 * 730 + 4000.0 * 1461 + 2000.0 * 365) /
          (16000.0 * 365)
    @test ladder.weighted_average_maturity ≈ wam
    wal_days = 1000.0 * 181 + 1000.0 * 365 + 10000.0 * 730 +
               4000.0 * 1461
    @test ladder.weighted_average_life ≈ wal_days / (16000.0 * 365)
    @test ladder.weighted_average_life <
          ladder.weighted_average_maturity

    # Curve form: every holding repriced under the context, and
    # the totals match the position layer under the same curve.
    curve = ZeroCurve(settle, [0.5, 1.0, 2.0, 4.0],
                      [0.04, 0.04, 0.04, 0.04])
    ctx = ValuationContext(settle, curve)
    curve_ladder = portfolio_ladder(holdings, ctx)
    @test curve_ladder.total_full_value ≈
          portfolio_full_value(positions, ctx)
    @test curve_ladder.portfolio_yield ≈ portfolio_irr(positions, ctx)
    @test [e.total for e in curve_ladder.calendar] ==
          [e.total for e in ladder.calendar]
    @test_throws ArgumentError portfolio_ladder(
        holdings, ValuationContext(Date(2026, 2, 1), curve))

    # Single holding identity: every view collapses to the one
    # instrument, both yields are its yield, concentration is 1.
    single = portfolio_ladder([holdings[1]])
    @test length(single.buckets) == 1
    @test single.portfolio_yield ≈ single.average_yield
    @test single.average_yield ≈ single.rows[1].ytm
    @test single.issuer_concentration.hhi == 1.0
    @test single.issuer_concentration.effective_count == 1.0
    @test single.weighted_modified_duration ≈
          modified_duration(position_cashflows(positions[1]),
                            single.rows[1].ytm, settle; m=2)

    # Currency consistency: an AED holding enters a USD ladder
    # only through a sourced conversion dated at settlement,
    # and every amount converts by that rate.
    aed = LadderHolding("h4", "Issuer Three", terms_a, 1, settle,
                        "AED"; clean_quote=1000.0)
    @test_throws ArgumentError portfolio_ladder([holdings[1], aed])
    fx = [FxConversion("AED", "USD", 0.25, settle, "fixture rate")]
    mixed = portfolio_ladder([holdings[1], aed]; fx=fx)
    @test mixed.base_currency == "USD"
    @test mixed.total_face == 10250.0
    @test mixed.total_full_value == 10250.0
    @test mixed.rows[2].currency == "AED"
    @test mixed.rows[2].face == 250.0
    @test sum(e.total for e in mixed.calendar) ≈ mixed.total_receipts
    stale_fx = [FxConversion("AED", "USD", 0.25, Date(2025, 12, 31),
                             "fixture rate")]
    @test_throws ArgumentError portfolio_ladder([holdings[1], aed];
                                                fx=stale_fx)

    # Strict validation of the ladder itself.
    @test_throws ArgumentError portfolio_ladder(LadderHolding[])
    @test_throws ArgumentError portfolio_ladder(
        [holdings[1],
         LadderHolding(" h1 ", "Other", terms_b, 1, settle, "USD";
                       clean_quote=950.0)])
    @test_throws ArgumentError LadderHolding(" ", "Issuer",
                                             positions[1])
    @test_throws ArgumentError LadderHolding("x", "  ", positions[1])
    @test_throws ArgumentError LadderHolding(
        "x", "Issuer", Position(terms_a, -1, settle, "USD"))
    @test_throws ArgumentError portfolio_ladder(holdings; m=0)
    no_quote = LadderHolding("h9", "Issuer", terms_a, 1, settle, "USD")
    @test_throws ArgumentError portfolio_ladder([no_quote])
    later = LadderHolding("h8", "Issuer", terms_a, 1,
                          Date(2026, 2, 1), "USD"; clean_quote=1000.0)
    @test_throws ArgumentError portfolio_ladder([holdings[1], later])

    # Settlement on a payment date: that receipt belongs to the
    # seller and leaves the calendar, principal and profit both.
    on_date = portfolio_ladder([LadderHolding(
        "d1", "Issuer", terms_a, 1, Date(2026, 7, 1), "USD";
        clean_quote=1000.0)])
    @test on_date.calendar[1].date == Date(2027, 1, 1)
    @test on_date.total_profit == 75.0
    @test on_date.total_principal == 1000.0

    # Amortizing holding bought mid-life: face held is still the
    # contractual face, but only the remaining installments'
    # principal share is outstanding, and life is shorter than
    # maturity for the same holding.
    terms_m = SukukTerms("M", 1000.0, 0.06, settle, Date(2028, 1, 1),
                         2, "murabaha"; amortizing=true)
    mid = portfolio_ladder([LadderHolding(
        "m1", "Issuer", terms_m, 2, Date(2026, 8, 1), "USD";
        clean_quote=1010.0)])
    @test mid.rows[1].face == 2000.0
    @test mid.rows[1].principal_outstanding == 1500.0
    @test mid.total_profit == 180.0
    @test mid.weighted_average_life < mid.weighted_average_maturity

    # A final stub pays its accrued fraction as profit, with the
    # whole face as principal on the same date.
    stub_terms = SukukTerms("Stub", 1000.0, 0.06, Date(2026, 1, 15),
                            Date(2026, 8, 15), 2, "ijara")
    stub = portfolio_ladder([LadderHolding(
        "s1", "Issuer", stub_terms, 1, Date(2026, 1, 15), "USD";
        clean_quote=1000.0)])
    @test [(e.profit, e.principal) for e in stub.calendar] ==
          [(30.0, 0.0), (5.0, 1000.0)]

    # Zero profit rate: receipts are principal alone.
    zero_terms = SukukTerms("Zero", 1000.0, 0.0, settle,
                            Date(2027, 1, 1), 2, "ijara")
    zero = portfolio_ladder([LadderHolding(
        "z1", "Issuer", zero_terms, 3, settle, "USD";
        clean_quote=900.0)])
    @test zero.total_profit == 0.0
    @test zero.total_principal == 3000.0
    @test all(e.profit == 0.0 for e in zero.calendar)

    # Business-day adjustment across a year boundary: maturity
    # Sunday 2028-12-31 pays Monday 2029-01-01 under following.
    # The bucket year is the contractual 2028, the calendar and
    # annual totals carry the principal in 2029, and the bucket
    # receipts still sum to the portfolio receipts.
    adj_terms = SukukTerms("Adjusted", 1000.0, 0.05,
                           Date(2026, 12, 31), Date(2028, 12, 31),
                           1, "ijara"; adjustment=:following)
    adj = portfolio_ladder([LadderHolding(
        "a1", "Issuer", adj_terms, 1, Date(2027, 1, 15), "USD";
        clean_quote=1000.0)])
    @test adj.buckets[1].year == 2028
    @test adj.calendar[end].date == Date(2029, 1, 1)
    @test adj.calendar[end].principal == 1000.0
    @test adj.annual[end].year == 2029
    @test adj.annual[end].principal == 1000.0
    @test sum(b.remaining_total for b in adj.buckets) ≈
          adj.total_receipts

    # Preceding adjustment can pay the final receipt before
    # contractual maturity. Settling on that payment date leaves
    # nothing to receive, and the ladder refuses the holding
    # instead of reporting a yield on no receipts. Settling the
    # day before keeps the receipt.
    prec_terms = SukukTerms("Preceding", 1000.0, 0.05,
                            Date(2026, 1, 1), Date(2028, 1, 1),
                            1, "ijara"; adjustment=:preceding)
    @test_throws ArgumentError portfolio_ladder([LadderHolding(
        "p1", "Issuer", prec_terms, 1, Date(2027, 12, 31), "USD";
        clean_quote=1000.0)])
    prec = portfolio_ladder([LadderHolding(
        "p1", "Issuer", prec_terms, 1, Date(2027, 12, 30), "USD";
        clean_quote=1000.0)])
    @test prec.calendar[end].date == Date(2027, 12, 31)
    @test prec.total_principal == 1000.0
end

@testset "portfolio audit regressions" begin
    settle = Date(2026, 1, 1)
    terms = SukukTerms("A", 1000.0, 0.05, settle, Date(2028, 1, 1),
                       2, "ijara")

    # Holding measures must be finite with a non-blank name. A
    # NaN market value previously passed every check, because
    # comparisons with NaN are false, and a Bool became 1.0.
    @test_throws ArgumentError Holding("x", NaN, 0.05, 1.0, 1.0)
    @test_throws ArgumentError Holding("x", Inf, 0.05, 1.0, 1.0)
    @test_throws ArgumentError Holding("x", 100.0, Inf, 1.0, 1.0)
    @test_throws ArgumentError Holding("x", 100.0, 0.05, NaN, 1.0)
    @test_throws ArgumentError Holding("x", 100.0, 0.05, 1.0, NaN)
    @test_throws ArgumentError Holding("  ", 100.0, 0.05, 1.0, 1.0)
    @test_throws ArgumentError Holding("x", true, 0.05, 1.0, 1.0)
    @test_throws ArgumentError portfolio_value(Holding[])
    huge = [Holding("a", 1e308, 0.05, 1.0, 1.0),
            Holding("b", 1e308, 0.05, 1.0, 1.0)]
    @test_throws ArgumentError weighted_ytm(huge)

    # A clean quote must be positive, a quantity must not be a
    # Bool, and a currency code is three ASCII letters.
    @test_throws ArgumentError Position(terms, 1, settle, "USD";
                                        clean_quote=-500.0)
    @test_throws ArgumentError Position(terms, 1, settle, "USD";
                                        clean_quote=0.0)
    @test_throws ArgumentError Position(terms, true, settle, "USD")
    @test_throws ArgumentError Position(terms, 1, settle, "USÉ")
    @test Position(terms, 1, settle, " usd ").currency == "USD"

    # Duplicate conversions for one pair previously resolved by
    # list order, so reversing the list changed the portfolio
    # value. Both orders are refused now, for every aggregate.
    usd = Position(terms, 1, settle, "USD"; clean_quote=1000.0)
    aed = Position(terms, 1, settle, "AED"; clean_quote=1000.0)
    dup_fx = [FxConversion("AED", "USD", 0.27, settle, "source A"),
              FxConversion("AED", "USD", 9.99, settle, "source B")]
    @test_throws ArgumentError portfolio_full_value([usd, aed];
                                                    fx=dup_fx)
    @test_throws ArgumentError portfolio_full_value(
        [usd, aed]; fx=reverse(dup_fx))
    @test_throws ArgumentError aggregate_cashflows([usd, aed];
                                                   fx=dup_fx)
    @test_throws ArgumentError FxConversion("AED", "USD", true,
                                            settle, "source")
    @test_throws ArgumentError FxConversion("AED", "USD", 0.27,
                                            settle, "  ")

    # Foundational terms refuse silent coercion: blank labels, a
    # Bool face or frequency, a fractional frequency stated as
    # 2.0, and a non-Bool amortizing flag.
    @test_throws ArgumentError SukukTerms(" ", 1000.0, 0.05, settle,
                                          Date(2028, 1, 1), 2, "ijara")
    @test_throws ArgumentError SukukTerms("A", 1000.0, 0.05, settle,
                                          Date(2028, 1, 1), 2, " ")
    @test_throws ArgumentError SukukTerms("A", true, 0.05, settle,
                                          Date(2028, 1, 1), 2, "ijara")
    @test_throws ArgumentError SukukTerms("A", 1000.0, 0.05, settle,
                                          Date(2028, 1, 1), true,
                                          "ijara")
    @test_throws ArgumentError SukukTerms("A", 1000.0, 0.05, settle,
                                          Date(2028, 1, 1), 2.0,
                                          "ijara")
    @test_throws ArgumentError SukukTerms("A", 1000.0, 0.05, settle,
                                          Date(2028, 1, 1), 2, "ijara";
                                          amortizing=1)
    @test_throws ArgumentError CashFlow(Date(2027, 1, 1), true)
end
