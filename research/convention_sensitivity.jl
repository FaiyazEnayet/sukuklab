# Convention uncertainty study (P2/10).
#
# Question: when a quote does not state its cash-price convention,
# first payment date or day count, what part of the reported
# valuation range comes from assumptions rather than solver error?
#
# The fixture quote below is stated in full except for those three
# conventions. Every defensible reading is enumerated as an
# assumed scenario, value and risk are recomputed under each one,
# and the numerical tolerance (solver and calibration residuals)
# is reported separately from the assumption-driven range. No
# priors are attached: effects are conditional on the assumed
# scenario, the range across scenarios is not a confidence
# interval, and no scenario is market data.
#
# Run from the repository root:
#   julia --project=. research/convention_sensitivity.jl

using SukukLab
using Dates

terms = SukukTerms("fixture-3y", 100.0, 0.05, Date(2026, 1, 15),
                   Date(2029, 1, 15), 2, "ijara")
target = SukukTerms("target-2y", 100.0, 0.04, Date(2026, 1, 15),
                    Date(2028, 1, 15), 2, "ijara")
# A known 6-month discount bill anchors the short pillar. Its
# price is stated, so it carries no convention ambiguity.
bill = ([CashFlow(Date(2026, 10, 15), 100.0)], 98.0)

st = SourceTerms(terms, Date(2026, 4, 15), 99.0;
                 source="fixture quote, conventions unstated")

println("Ambiguity inventory:")
for a in ambiguity_inventory(st)
    println("  $(a.field): alternatives ",
            join(a.alternatives, "; "),
            " | affects ", join(string.(a.affects), ", "))
end
println()
println(lineage_text(data_lineage(st; target=target)))
println()

cs = convention_sensitivity(st; target=target,
                            calibration_bill=bill)
println(sensitivity_table(cs))
println()

# The identifiability counterexample in one pair: two assumed
# conventions calibrate with zero residual, yet price the target
# instrument differently off their fitted curves.
clean = only(filter(s -> s.price_convention == :clean &&
                         s.daycount == Thirty360 &&
                         s.first_payment_kind == :regular,
                    cs.scenarios))
full = only(filter(s -> s.price_convention == :full &&
                        s.daycount == Thirty360 &&
                        s.first_payment_kind == :regular,
                   cs.scenarios))
println("Counterexample (assumed clean vs assumed full, both " *
        "30/360, regular first payment):")
println("  calibration residuals: $(clean.calibration_residual) " *
        "and $(full.calibration_residual) currency units " *
        "per 100 face")
println("  fitted zero at 3y: " *
        "$(round(clean.zero_at_maturity * 1e4; digits=2)) bp vs " *
        "$(round(full.zero_at_maturity * 1e4; digits=2)) bp")
println("  target-2y price off each curve: " *
        "$(round(clean.target_price; digits=4)) vs " *
        "$(round(full.target_price; digits=4)) currency units " *
        "per 100 face (difference " *
        "$(round(abs(clean.target_price - full.target_price); digits=4)))")
println("  The residual cannot separate the two readings; the " *
        "target difference is assumption, not solver error.")
