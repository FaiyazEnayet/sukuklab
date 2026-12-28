"""
SukukLab: fixed-income analytics for sukuk, in Julia.

Cash-flow modeling for ijara, murabaha and wakala structures,
profit-rate curve bootstrapping, yield and duration analytics, and
portfolio aggregation. One clean import, no derivatives anywhere.
"""
module SukukLab

include("numerics.jl")
include("sukuk.jl")
include("cashflows.jl")
include("interpolation.jl")
include("curve.jl")
include("curve_models.jl")
include("marketdata.jl")
include("quote_risk.jl")
include("analytics.jl")
include("curve_risk.jl")
include("portfolio.jl")
include("ladder.jl")
include("immunization.jl")
include("reports.jl")
include("provenance.jl")

export sukuk_price, sukuk_ytm, sukuk_ytm_result,
    YieldSolveResult, YieldNoRootError, YieldNoConvergenceError,
    YieldPrecisionLimitError, reference_sukuk_price,
    reference_sukuk_ytm, reference_price, reference_ytm,
    CashFlow, SukukTerms, DayCount, Thirty360, Actual365, yearfrac,
    is_end_of_month, adjust_date, DistributionPeriod, distribution_periods,
    distribution_dates, payment_schedule,
    remaining_cashflows, accrued_profit,
    ZeroCurve, zero_rate, discount, forward_rate, par_rate, bootstrap,
    calibration_report, LogDiscountCurve, SmoothCurve,
    interpolation_model_risk,
    InterpolationMethod, LinearZeroRate, LinearLogDiscount,
    HaganWestMonotoneConvex,
    interpolation_method, method_name, log_discount_at,
    discount_factor_at, zero_rate_at, forward_rate_at,
    instantaneous_forward_at,
    CurveModel, interpolation_family, sample_curve, forward_range,
    instantaneous_forward, compare_curve_families,
    curve_family_report_text,
    AuctionSource, AuctionInstrument, AuctionRecord, load_auction_record,
    model_price, auction_anchor, auction_instruments, auction_curve,
    pricing_residuals,
    QuoteInput, quote_price, quote_price_derivative, auction_quotes,
    pv_at_zeros, residual_jacobian, implicit_quote_sensitivities,
    quote_risk,
    node_sensitivities, node_dv01, curve_risk, curve_risk_positions,
    PriceDecomposition, price_decomposition, ytm_from_clean_price,
    price_from_cashflows, ytm_from_price, ytm_from_price_result,
    current_yield,
    NominalYield, ValuationContext, price, price_from_curve,
    bump_pillar, key_rate_dv01, key_rate_dv01s, curve_dv01,
    price_at_spread, z_spread, z_spread_from_clean_price,
    RedemptionOption, YieldToWorstResult, cashflows_to_redemption,
    yield_to_call, yield_to_worst,
    PricedBatch, prepare_batch, price_batch, price_batch!,
    BenchmarkRow, BenchmarkReport, benchmark_pricing, benchmark_table,
    macaulay_duration, modified_duration, convexity, dv01,
    price_under_shift,
    Holding, portfolio_value, weighted_ytm, weighted_duration,
    weighted_convexity,
    Position, FxConversion, position_cashflows, aggregate_cashflows,
    position_full_value, portfolio_full_value, portfolio_irr,
    weighted_average_yield, CurveExposures, curve_exposures,
    PortfolioCurveScenario, portfolio_curve_scenario,
    LadderHolding, LadderRow, MaturityBucket, CalendarEntry,
    AnnualCashFlow, ConcentrationEntry, Concentration,
    PortfolioLadder, portfolio_ladder,
    ImmunizationScenario, ImmunizationResult, immunize,
    immunization_text,
    HazardOverlay, CurveTwist, twist_curve, stressed_price,
    StressScenario, StressResult, PortfolioStress, stress_scenario,
    ConsistencyReport, ConsistencyFit, UnobservedMaturity, QuoteConflict,
    REPORT_SCHEMA_VERSION, make_report, observability, report_schema,
    validate_consistency_report, validate_consistency_report_file,
    report_text, report_csv, report_json, write_report_text,
    write_report_csv, write_report_json,
    SourceField, SourceTerms, Ambiguity, ambiguity_inventory,
    LineageNode, LineageEdge, LineageGraph, data_lineage,
    lineage_text, ConventionScenario, ConventionSensitivity,
    convention_sensitivity, error_budget, identifiability_notes,
    sensitivity_table

end
