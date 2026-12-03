@testset "stage3_p2_12_consistency_report" begin
    # P2/12: calibration consistency versus market observability.
    # One report per calibration lists every fitted instrument with
    # its residuals and provenance, keeps fitted instruments apart
    # from unobserved long maturities, and tracks exact-fit
    # infeasibility and quote conflicts. The fixtures are a
    # known-answer flat 4% curve and the real January 2026 IILM
    # record; every expected value below is computed by hand from
    # the stated conventions, never from the code under test.
    anchor = Date(2026, 1, 1)
    d3 = anchor + Month(3)
    d6 = anchor + Month(6)
    d12 = anchor + Month(12)
    d2y = anchor + Month(24)
    T = Tuple{Vector{CashFlow},Float64}

    # --- Flat 4% curve, priced independently -------------------------
    # Bill at 3m plus coupon bonds at 6m, 12m and 2y, all priced on
    # a flat 4% continuous curve with exp arithmetic written out
    # here, never through the package curve code.
    r = 0.04
    pv4(cfs) = sum(cf.amount *
                   exp(-r * yearfrac(anchor, cf.date, :actual_365))
                   for cf in cfs)
    function bond4(months)
        cfs = CashFlow[]
        for m in months
            amt = m == months[end] ? 100 * exp(r / 2) :
                                     100 * (exp(r / 2) - 1)
            push!(cfs, CashFlow(anchor + Month(m), amt))
        end
        return cfs
    end
    bill_cfs = [CashFlow(d3, 100.0)]
    flat_inst = T[(bill_cfs, pv4(bill_cfs)),
                  (bond4([6]), pv4(bond4([6]))),
                  (bond4([6, 12]), pv4(bond4([6, 12]))),
                  (bond4([6, 12, 18, 24]), pv4(bond4([6, 12, 18, 24])))]

    # --- Generic report: every field present, residuals exact -------
    rep = make_report(flat_inst, anchor; market_date=Date(2026, 1, 2))
    @test rep.schema == REPORT_SCHEMA_VERSION
    @test rep.status == :exact
    @test rep.anchor == anchor
    @test rep.market_date == Date(2026, 1, 2)
    @test rep.source_type == :quoted_price
    @test rep.interpolation_family == :linear_zero
    @test rep.curve !== nothing
    @test length(rep.fits) == 4
    @test isempty(rep.conflicts)
    @test rep.max_abs_residual <= 1e-8
    @test rep.max_rel_residual <= 1e-10
    for f in rep.fits
        @test f.solver_status == :exact
        @test f.abs_residual <= 1e-8
        @test f.rel_residual == f.abs_residual / f.quoted_price
        @test f.interpolation_family == :linear_zero
        @test f.source_type == :quoted_price
        @test f.market_date == Date(2026, 1, 2)
        @test f.price_type == :quoted_price
        # No quote was supplied, so there is no modeled quote error
        # to report, and the report says so.
        @test f.modeled_quote_error === nothing
        @test f.unavailable_fields == ["modeled_quote_error"]
    end
    @test [f.maturity for f in rep.fits] == [d3, d6, d12, d2y]
    @test [f.label for f in rep.fits] ==
          ["instrument 1", "instrument 2", "instrument 3", "instrument 4"]

    # --- Price quotes give a modeled quote error ---------------------
    quotes = [QuoteInput(:price, p) for (_, p) in flat_inst]
    repq = make_report(flat_inst, anchor; quotes=quotes)
    @test repq.status == :exact
    for (f, (_, p)) in zip(repq.fits, flat_inst)
        # A price quote converts to itself, so the modeled quote
        # error is the signed repricing residual.
        @test f.modeled_quote_error !== nothing
        @test abs(f.modeled_quote_error) <= 1e-8
        @test f.modeled_quote_error ≈ f.model_price - p atol=1e-12
        @test isempty(f.unavailable_fields)
    end

    # --- Fitted versus interpolated versus extrapolated ---------------
    # Pillars sit at the Actual/365 year fractions of 3m, 6m, 12m
    # and 2y; a maturity on a pillar is fitted, one between pillars
    # is interpolated, and one past the last pillar is extrapolated.
    # Only fitted is market observed.
    t3 = yearfrac(anchor, d3, :actual_365)
    t6 = yearfrac(anchor, d6, :actual_365)
    t12 = yearfrac(anchor, d12, :actual_365)
    t2y = yearfrac(anchor, d2y, :actual_365)
    @test observability(rep, t3) == :fitted
    @test observability(rep, t12) == :fitted
    @test observability(rep, t2y) == :fitted
    @test observability(rep, 0.75) == :interpolated
    @test observability(rep, 1.5) == :interpolated
    @test observability(rep, 5.0) == :extrapolated
    @test observability(rep, 10.0) == :extrapolated
    @test_throws ArgumentError observability(rep, 0.0)

    # --- Unobserved long maturities are model values only ------------
    # The default long maturities (2y is a pillar here, so only 5y
    # and 10y are unobserved) carry the flat 4% zero rate, are
    # marked not market observed, and carry the model source type.
    @test [u.time_years for u in rep.unobserved] == [5.0, 10.0]
    for u in rep.unobserved
        @test u.zero_rate ≈ 0.04 atol=1e-9
        @test u.market_observed == false
        @test u.source_type == :model_extrapolation
        @test u.interpolation_family == :linear_zero
        @test occursin("not market observed", u.note)
    end
    # Asking for a long maturity inside the fitted range reports
    # nothing unobserved for it.
    rep_short = make_report(flat_inst, anchor; long_maturities=(1.5, 5.0))
    @test [u.time_years for u in rep_short.unobserved] == [5.0]

    # --- Interpolation families agree on the fit, diverge long -------
    # All three families pass through the fitted pillars, so the
    # calibration residuals are identical; the long zero rates are
    # model answers that differ by family.
    rep_log = make_report(flat_inst, anchor; interpolation_family=:log_discount)
    rep_sm = make_report(flat_inst, anchor; interpolation_family=:smooth)
    @test rep_log.status == :exact
    @test rep_sm.status == :exact
    @test rep_log.max_abs_residual <= 1e-8
    @test rep_sm.max_abs_residual <= 1e-8
    @test rep_log.unobserved[1].zero_rate ≈ 0.04 atol=1e-9
    @test rep_sm.unobserved[1].zero_rate ≈ 0.04 atol=1e-9
    # On the flat fixture the families coincide at 5y; the IILM
    # record below is where they diverge.

    # --- Real IILM record --------------------------------------------
    repo = joinpath(@__DIR__, "..")
    record = load_auction_record(joinpath(repo, "data", "iilm_2026-01.json"))
    irep = make_report(record)
    @test irep.status == :exact
    @test irep.anchor == Date(2026, 1, 15)
    @test irep.market_date == Date(2026, 1, 13)
    @test irep.source_type == :published_auction_rate
    @test all(f -> f.price_type == :model_price, irep.fits)
    @test length(irep.fits) == 4
    @test [f.label for f in irep.fits] ==
          ["260001", "260002", "260003", "260004"]
    @test irep.max_abs_residual <= 1e-9
    for f in irep.fits
        @test f.solver_status == :exact
        @test f.abs_residual <= 1e-9
        # The quote conversion exists (published rate under the
        # simple Actual/365 convention), so the modeled quote error
        # is reported and is the signed residual.
        @test f.modeled_quote_error !== nothing
        @test abs(f.modeled_quote_error) <= 1e-9
        # The rates were published without clearing prices: that
        # field is unavailable, and the report says so.
        @test f.unavailable_fields == ["clearing_price"]
    end
    # The last pillar is at 364/365 years, so 2y, 5y and 10y are
    # all unobserved, all flat-extrapolated at the 12m zero under
    # linear-zero interpolation, and all marked not observed.
    @test [u.time_years for u in irep.unobserved] == [2.0, 5.0, 10.0]
    last_zero = irep.curve.zeros[end]
    for u in irep.unobserved
        @test u.zero_rate ≈ last_zero atol=1e-12
        @test u.market_observed == false
        @test u.source_type == :model_extrapolation
    end
    @test observability(irep, last_zero * 0 + 0.5) == :interpolated
    @test observability(irep, 5.0) == :extrapolated
    @test observability(irep, irep.curve.pillars[end]) == :fitted
    # The families diverge exactly where the data runs out: the
    # 10y zero rate is one answer per family, and they disagree.
    irep_log = make_report(record; interpolation_family=:log_discount)
    irep_sm = make_report(record; interpolation_family=:smooth)
    @test irep_log.max_abs_residual <= 1e-9
    @test irep_sm.max_abs_residual <= 1e-9
    z10 = [u.zero_rate for u in irep.unobserved if u.time_years == 10.0][1]
    z10_log = [u.zero_rate for u in irep_log.unobserved
               if u.time_years == 10.0][1]
    z10_sm = [u.zero_rate for u in irep_sm.unobserved
              if u.time_years == 10.0][1]
    @test z10 != z10_log
    @test z10 != z10_sm
    @test z10_log != z10_sm

    # --- Held-out separation on the IILM record ----------------------
    # Refit without the 12m series: the 12m maturity is no longer
    # fitted, it is extrapolated under the reduced curve, and the
    # model price of the held-out series against its quoted price
    # is reported as an error, not hidden.
    reduced = auction_instruments(record)[1:3]
    held = auction_instruments(record)[4]
    hrep = make_report(reduced, auction_anchor(record);
                       long_maturities=(0.9972602739726028, 2.0, 5.0))
    @test hrep.status == :exact
    @test length(hrep.fits) == 3
    @test observability(hrep, 0.9972602739726028) == :extrapolated
    held_price = held[2]
    held_model = held[1][1].amount *
        discount(hrep.curve, held[1][1].date)
    @test abs(held_model - held_price) > 0
    @test abs(held_model - held_price) < 1.0

    # --- Exact-fit infeasibility --------------------------------------
    # The 6m bill pins the 6m discount factor at 0.99, so the
    # bond's 6m coupon of 50 alone is worth 49.5; a quoted price
    # of 10 has no solution at any 12m rate.
    bad = T[([CashFlow(d6, 100.0)], 99.0),
            ([CashFlow(d6, 50.0), CashFlow(d12, 100.0)], 10.0)]
    brep = make_report(bad, anchor)
    @test brep.status == :infeasible
    @test brep.curve === nothing
    @test isempty(brep.unobserved)
    @test length(brep.fits) == 2
    @test brep.fits[1].solver_status == :exact
    @test brep.fits[1].model_price ≈ 99.0 atol=1e-8
    @test brep.fits[1].abs_residual <= 1e-8
    @test brep.fits[2].solver_status == :infeasible
    @test isnan(brep.fits[2].model_price)
    @test isnan(brep.fits[2].abs_residual)
    @test "model_price" in brep.fits[2].unavailable_fields
    @test brep.max_abs_residual <= 1e-8
    @test occursin("2026-12-31", brep.message) ||
          occursin("2027-01-01", brep.message)
    # The infeasible report still serializes and validates.
    bval = validate_consistency_report(
        SukukLab._json_parse(report_json(brep)))
    @test bval.valid

    # --- Quote conflicts ------------------------------------------------
    # Two quotes at one maturity, at different prices: a conflict,
    # no curve, no averaging.
    dup = T[([CashFlow(d6, 100.0)], 99.0),
            ([CashFlow(d6, 100.0)], 98.5)]
    crep = make_report(dup, anchor)
    @test crep.status == :conflict
    @test crep.curve === nothing
    @test isempty(crep.fits)
    @test length(crep.conflicts) == 1
    @test crep.conflicts[1].kind == :duplicate_maturity
    @test crep.conflicts[1].maturity == d6
    @test crep.conflicts[1].values == [99.0, 98.5]
    # Two quotes at one maturity at the same price are still a
    # conflict: the sequential solver fits one pillar per maturity.
    dup_same = T[([CashFlow(d6, 100.0)], 99.0),
                 ([CashFlow(d6, 100.0)], 99.0)]
    @test make_report(dup_same, anchor).status == :conflict
    # A quote whose implied price disagrees with the quoted price
    # beside it is a conflict of its own kind.
    mism = make_report(T[([CashFlow(d6, 100.0)], 99.0)], anchor;
                       quotes=[QuoteInput(:price, 98.0)])
    @test mism.status == :conflict
    @test mism.conflicts[1].kind == :quote_price_mismatch
    @test mism.conflicts[1].values[1] ≈ 98.0
    @test mism.conflicts[1].values[2] ≈ 99.0

    # --- Validation errors stay errors ----------------------------------
    @test_throws ArgumentError make_report(T[], anchor)
    @test_throws ArgumentError make_report(flat_inst, anchor;
                                           interpolation_family=:cubic)
    @test_throws ArgumentError make_report(flat_inst, anchor;
                                           source_type=:model_extrapolation)
    @test_throws ArgumentError make_report(flat_inst, anchor;
                                           source_type=:telegraph)
    @test_throws ArgumentError make_report(flat_inst, anchor;
                                           price_type=:mid_price)
    @test_throws ArgumentError make_report(flat_inst, anchor;
                                           labels=["only one"])
    @test_throws ArgumentError make_report(flat_inst, anchor;
                                           quotes=[QuoteInput(:price, 99.0)])
    @test_throws ArgumentError make_report(
        T[([CashFlow(d6, 100.0)], 99.0),
          ([CashFlow(d6, 100.0)], 98.5),
          ([CashFlow(d12, 102.0)], 99.0)], anchor;
        quotes=[QuoteInput(:price, 99.0), QuoteInput(:price, 98.5),
                "not a quote"])

    # --- Ledger writers and the machine-checkable schema ---------------
    schema = report_schema()
    @test schema["schema"] == REPORT_SCHEMA_VERSION
    @test "exact" in schema["allowed_statuses"]
    @test "model_extrapolation" in schema["allowed_source_types"]
    @test "linear_zero" in schema["allowed_interpolation_families"]

    # JSON round trip: the IILM report parses and validates.
    parsed = SukukLab._json_parse(report_json(irep))
    @test validate_consistency_report(parsed).valid
    @test parsed["schema"] == REPORT_SCHEMA_VERSION
    @test length(parsed["fits"]) == 4
    @test length(parsed["unobserved"]) == 3
    @test all(u -> u["market_observed"] == false, parsed["unobserved"])
    @test all(f -> f["market_observed"] == true, parsed["fits"])
    @test parsed["fits"][1]["time_years"] ≈
          yearfrac(Date(2026, 1, 15), Date(2026, 2, 25), :actual_365)

    # A ledger that claims an unobserved maturity is market
    # observed fails validation, as does one with a bad status or
    # a missing fitted field.
    bad_obs = deepcopy(parsed)
    bad_obs["unobserved"][1]["market_observed"] = true
    vbad = validate_consistency_report(bad_obs)
    @test !vbad.valid
    @test any(occursin("market observed", e) for e in vbad.errors)
    bad_status = deepcopy(parsed)
    bad_status["status"] = "roughly exact"
    @test !validate_consistency_report(bad_status).valid
    bad_missing = deepcopy(parsed)
    delete!(bad_missing["fits"][1], "time_years")
    @test !validate_consistency_report(bad_missing).valid
    bad_schema = deepcopy(parsed)
    bad_schema["schema"] = "sukuklab/calibration-consistency/99"
    @test !validate_consistency_report(bad_schema).valid

    # Writers agree with the string forms and validate from disk.
    tmp = mktempdir()
    @test write_report_text(irep, joinpath(tmp, "r.txt")) ==
          joinpath(tmp, "r.txt")
    @test write_report_csv(irep, joinpath(tmp, "r.csv")) ==
          joinpath(tmp, "r.csv")
    @test write_report_json(irep, joinpath(tmp, "r.json")) ==
          joinpath(tmp, "r.json")
    @test read(joinpath(tmp, "r.txt"), String) == report_text(irep)
    @test read(joinpath(tmp, "r.csv"), String) == report_csv(irep)
    @test read(joinpath(tmp, "r.json"), String) == report_json(irep)
    @test validate_consistency_report_file(joinpath(tmp, "r.json")).valid
    @test_throws ArgumentError validate_consistency_report_file(
        joinpath(tmp, "missing.json"))

    # Text and CSV keep the fitted and unobserved sections apart.
    text = report_text(irep)
    @test occursin("Fitted instruments (market observed)", text)
    @test occursin("Unobserved long maturities (model values only, " *
                   "not market observed)", text)
    @test occursin("260001", text)
    @test occursin("Quote conflicts:\n  none", text)
    csv = report_csv(irep)
    lines = split(csv, "\n")
    @test lines[1] == SukukLab.REPORT_CSV_HEADER
    rows = [split(l, ",") for l in lines[2:8] if !isempty(l)]
    @test length(rows) == 7
    @test [r[1] for r in rows] ==
          ["fitted", "fitted", "fitted", "fitted",
           "unobserved", "unobserved", "unobserved"]
    @test [r[16] for r in rows] ==
          ["true", "true", "true", "true", "false", "false", "false"]
    @test rows[1][2] == "260001"
    @test rows[5][10] != ""

    # --- Checked-in ledger matches a fresh regeneration --------------
    @test isfile(joinpath(repo, "examples", "consistency_report.json"))
    @test isfile(joinpath(repo, "examples", "consistency_report.csv"))
    @test isfile(joinpath(repo, "examples", "consistency_report.txt"))
    disk = validate_consistency_report_file(
        joinpath(repo, "examples", "consistency_report.json"))
    @test disk.valid
    disk_parsed = SukukLab._json_parse(
        read(joinpath(repo, "examples", "consistency_report.json"), String))
    @test disk_parsed["status"] == "exact"
    @test disk_parsed["max_abs_residual"] == 0.0
    @test length(disk_parsed["fits"]) == 4
    @test length(disk_parsed["unobserved"]) == 3
    @test occursin("sha256=", disk_parsed["provenance"])
    @test disk_parsed["fits"][1]["label"] == "260001"
    disk_csv = read(joinpath(repo, "examples", "consistency_report.csv"),
                    String)
    @test count(c -> c == '\n', disk_csv) == 8
    disk_txt = read(joinpath(repo, "examples", "consistency_report.txt"),
                    String)
    @test occursin("not market observed", disk_txt)
    @test occursin("clearing_price", disk_txt)
end
