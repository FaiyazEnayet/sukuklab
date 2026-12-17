# Convention uncertainty, identifiability and the source-to-output
# error budget (P2/10). The fixture is a quote whose cash-price
# convention, day count and first payment date are all unknown. The
# expected values below are recomputed independently in this file
# from the documented schedule and accrued rules, not copied from
# the implementation's output.

@testset "assumptions_source_terms_and_inventory" begin
    terms = SukukTerms("fixture-3y", 100.0, 0.05, Date(2026, 1, 15),
                       Date(2029, 1, 15), 2, "ijara")
    st = SourceTerms(terms, Date(2026, 4, 15), 99.0;
                     source="fixture quote, conventions unstated")
    @test st.price_convention == :unknown
    @test st.daycount === nothing
    @test st.first_payment === nothing

    inv = ambiguity_inventory(st)
    @test [a.field for a in inv] ==
          [:price_convention, :daycount, :first_payment]
    @test inv[1].alternatives == ["clean", "full"]
    @test inv[2].alternatives == ["30/360", "Actual/365"]
    @test length(inv[3].alternatives) == 3
    @test all(a -> !isempty(a.affects), inv)

    # A fully stated quote has an empty inventory.
    known = SourceTerms(terms, Date(2026, 4, 15), 99.0;
                        price_convention=:clean, daycount=Thirty360,
                        first_payment=Date(2026, 7, 15))
    @test isempty(ambiguity_inventory(known))

    @test_throws ArgumentError SourceTerms(terms, Date(2026, 4, 15),
                                           -1.0)
    @test_throws ArgumentError SourceTerms(terms, Date(2026, 4, 15),
                                           99.0;
                                           price_convention=:dirty)
    @test_throws ArgumentError SourceTerms(terms, Date(2025, 12, 31),
                                           99.0)
end

@testset "assumptions_lineage_graph" begin
    terms = SukukTerms("fixture-3y", 100.0, 0.05, Date(2026, 1, 15),
                       Date(2029, 1, 15), 2, "ijara")
    target = SukukTerms("target-2y", 100.0, 0.04, Date(2026, 1, 15),
                        Date(2028, 1, 15), 2, "ijara")
    st = SourceTerms(terms, Date(2026, 4, 15), 99.0)
    g = data_lineage(st; target=target)
    kinds = [n.kind for n in g.nodes]
    # Source fields first, then parser, schedule, curve, value/risk.
    @test :source_field in kinds
    @test :parser in kinds
    @test :schedule in kinds
    @test :zero_curve in kinds
    @test :value_risk in kinds
    ids = Set(n.id for n in g.nodes)
    @test all(e -> e.from in ids && e.to in ids, g.edges)
    # Every unknown source field is marked unknown in the graph.
    unknown = [n.id for n in g.nodes if n.status == :unknown]
    @test :price_convention in unknown
    @test :daycount in unknown
    @test :first_payment in unknown
    text = lineage_text(g)
    @test occursin("source field", text)
    @test occursin("zero curve", text)
    @test occursin("unknown", text)
end

@testset "assumptions_sensitivity_table_and_budget" begin
    terms = SukukTerms("fixture-3y", 100.0, 0.05, Date(2026, 1, 15),
                       Date(2029, 1, 15), 2, "ijara")
    target = SukukTerms("target-2y", 100.0, 0.04, Date(2026, 1, 15),
                        Date(2028, 1, 15), 2, "ijara")
    # A known 6-month discount bill anchors the short pillar; its
    # price is stated, so it carries no convention ambiguity.
    bill = ([CashFlow(Date(2026, 10, 15), 100.0)], 98.0)
    st = SourceTerms(terms, Date(2026, 4, 15), 99.0;
                     source="fixture quote, conventions unstated")
    cs = convention_sensitivity(st; target=target,
                                calibration_bill=bill)

    # 2 price conventions x 2 day counts x 3 first-payment shapes,
    # every one labelled assumed, none presented as observed.
    @test length(cs.scenarios) == 12
    @test all(s -> occursin("assumed", s.label), cs.scenarios)
    @test all(s -> !occursin("observed price", s.label), cs.scenarios)

    # Independent oracle for the regular-first-payment, clean,
    # 30/360 scenario: accrued is half of the 2.5 distribution
    # (2026-01-15 to 2026-04-15 is 90/360 of a year, half the
    # 180/360 period), so the full price is 99 + 1.25.
    reg = only(filter(s -> s.price_convention == :clean &&
                           s.daycount == Thirty360 &&
                           s.first_payment_kind == :regular,
                      cs.scenarios))
    @test reg.first_payment == Date(2026, 7, 15)
    @test reg.accrued ≈ 1.25 atol = 1e-12
    @test reg.full_price ≈ 100.25 atol = 1e-12
    @test reg.clean_price ≈ 99.0 atol = 1e-12
    # The regular assumed schedule is the contractual schedule.
    @test reg.schedule == payment_schedule(terms)
    # Implied yield reprices the remaining flows at the full price.
    remaining = remaining_cashflows(reg.schedule, Date(2026, 4, 15))
    @test price_from_cashflows(remaining, reg.implied_yield,
                               Date(2026, 4, 15); m=2) ≈ reg.full_price atol = 1e-9

    # Actual/365 accrued oracle: 90 actual days elapsed of the
    # 181-day period, scaled distribution 2.5.
    act = only(filter(s -> s.price_convention == :clean &&
                           s.daycount == Actual365 &&
                           s.first_payment_kind == :regular,
                      cs.scenarios))
    @test act.accrued ≈ 2.5 * 90 / 181 atol = 1e-12

    # Identifiability: under an assumed full-price convention the
    # day count moves accrued and clean price but cannot move the
    # full price or the implied yield.
    fulls = filter(s -> s.price_convention == :full &&
                        s.first_payment_kind == :regular, cs.scenarios)
    @test length(fulls) == 2
    @test fulls[1].full_price == fulls[2].full_price == 99.0
    @test fulls[1].implied_yield ≈ fulls[2].implied_yield atol = 1e-12
    @test fulls[1].accrued != fulls[2].accrued
    @test fulls[1].clean_price != fulls[2].clean_price

    # Error budget: numerical tolerance (solver and calibration
    # residuals, currency units) is reported separately from, and
    # is far smaller than, the assumption-driven ranges.
    budget = error_budget(cs)
    @test budget.numerical_tolerance <= 1e-8
    @test budget.assumption_range.full_price.spread > 1.0
    @test budget.assumption_range.full_price.unit ==
          "currency units per 100 face"
    @test budget.assumption_range.implied_yield.unit ==
          "basis points"
    @test budget.assumption_range.implied_yield.spread > 10.0
    @test budget.assumption_range.target_price.spread > 0.1
    @test budget.assumption_range.dv01.unit ==
          "currency units per basis point per 100 face"
    @test budget.numerical_tolerance <
          budget.assumption_range.full_price.spread / 1e6

    table = sensitivity_table(cs)
    @test occursin("assumed", table)
    @test occursin("currency units per 100 face", table)
    @test occursin("basis points", table)
    @test occursin("not a confidence interval", table)
    @test !occursin("observed price", table)
end

@testset "assumptions_zero_residual_counterexample" begin
    terms = SukukTerms("fixture-3y", 100.0, 0.05, Date(2026, 1, 15),
                       Date(2029, 1, 15), 2, "ijara")
    target = SukukTerms("target-2y", 100.0, 0.04, Date(2026, 1, 15),
                        Date(2028, 1, 15), 2, "ijara")
    bill = ([CashFlow(Date(2026, 10, 15), 100.0)], 98.0)
    st = SourceTerms(terms, Date(2026, 4, 15), 99.0)
    cs = convention_sensitivity(st; target=target,
                                calibration_bill=bill)
    clean = only(filter(s -> s.price_convention == :clean &&
                             s.daycount == Thirty360 &&
                             s.first_payment_kind == :regular,
                        cs.scenarios))
    full = only(filter(s -> s.price_convention == :full &&
                            s.daycount == Thirty360 &&
                            s.first_payment_kind == :regular,
                       cs.scenarios))
    # Both assumed conventions calibrate exactly: the residual
    # cannot tell them apart.
    @test clean.calibration_residual <= 1e-8
    @test full.calibration_residual <= 1e-8
    @test all(s -> s.calibration_residual <= 1e-8, cs.scenarios)
    # Pricing a different instrument off each fitted curve differs
    # by far more than any solver tolerance: the quote does not
    # identify the convention, and the difference is assumption,
    # not numerical error.
    @test abs(clean.target_price - full.target_price) > 0.1
    @test clean.zero_at_maturity != full.zero_at_maturity
    notes = identifiability_notes(cs)
    @test any(n -> occursin("does not identify", n), notes)
end

@testset "assumptions_known_conventions_single_scenario" begin
    terms = SukukTerms("fixture-3y", 100.0, 0.05, Date(2026, 1, 15),
                       Date(2029, 1, 15), 2, "ijara")
    st = SourceTerms(terms, Date(2026, 4, 15), 99.0;
                     price_convention=:clean, daycount=Thirty360,
                     first_payment=Date(2026, 7, 15))
    cs = convention_sensitivity(st)
    @test length(cs.scenarios) == 1
    s = only(cs.scenarios)
    @test s.full_price ≈ 100.25 atol = 1e-12
    @test isnan(s.calibration_residual)
    @test isnan(s.target_price)
    budget = error_budget(cs)
    @test budget.assumption_range.full_price.spread == 0.0
end
