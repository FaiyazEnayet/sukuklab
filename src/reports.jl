"""
Calibration consistency versus market observability report.

A bootstrapped curve is only observed at its pillars. This report
states, for one calibration, exactly what the market observed and
what the model supplied: every fitted instrument with its
residuals and provenance, and every long maturity past the last
pillar as a model value only, never as a market observation.

The report is built by `make_report` from the same inputs the
calibration itself consumes, so every number in the ledger is
generated, never pasted in. The ledger is written out in three
forms (text, CSV and JSON) by the `report_text`, `report_csv` and
`report_json` functions, and `validate_consistency_report`
checks a parsed ledger against the machine-checkable schema
`REPORT_SCHEMA_VERSION`.

Conventions stated here rather than left implicit:

- A fitted instrument is one whose maturity is a pillar of the
  fitted curve. A maturity between pillars is interpolated, and a
  maturity past the last pillar is extrapolated: both are model
  values, and the report marks them as not market observed.
- `modeled_quote_error` is the model price minus the price the
  instrument's own quote implies (through `quote_price`, when a
  `QuoteInput` is supplied). It exists only when a quote
  conversion exists; without a quote it is `nothing` and is listed
  in `unavailable_fields`.
- `price_type` says what the quoted price is. A `:model_price`
  comes from a published rate under a documented convention, not
  from a recorded clearing price, so a report on such a fit lists
  `clearing_price` as unavailable.
- Quote conflicts are tracked, not resolved. Two quotes at one
  maturity that disagree, or a quote whose implied price disagrees
  with the quoted price it sits next to, make the report
  `:conflict` with the conflict named; no curve is fitted and no
  quote is averaged away.
- Exact-fit infeasibility is tracked the same way: a quote set
  with no solution reports `:infeasible`, names the failing
  instrument, and keeps the rows that were fitted before it.
"""

using Dates

const REPORT_SCHEMA_VERSION = "sukuklab/calibration-consistency/1"

const REPORT_INTERPOLATION_FAMILIES = (:linear_zero, :log_discount, :smooth)
const REPORT_SOURCE_TYPES = (:published_auction_rate, :quoted_price,
                             :modeled_price, :model_extrapolation)
const REPORT_PRICE_TYPES = (:model_price, :quoted_price, :clearing_price)
const REPORT_SOLVER_STATUSES = (:exact, :approximate, :infeasible,
                                :conflict, :unobserved)

"""
    ConsistencyFit(...)

One fitted instrument in a consistency report: its label and
maturity, the quoted and model prices, the absolute and relative
residuals, the modeled quote error when a quote conversion exists
(`nothing` otherwise), the interpolation family the model price
was read under, the solver status for this instrument, the source
type, the market (observation) date, the price type, and the
fields that are unavailable for this fit.
"""
struct ConsistencyFit
    label::String
    maturity::Date
    time_years::Float64
    quoted_price::Float64
    model_price::Float64
    abs_residual::Float64
    rel_residual::Float64
    modeled_quote_error::Union{Float64,Nothing}
    interpolation_family::Symbol
    solver_status::Symbol
    source_type::Symbol
    market_date::Date
    price_type::Symbol
    unavailable_fields::Vector{String}
end

"""
    UnobservedMaturity(...)

One long maturity past the last fitted pillar. It carries the
model zero rate under the report's interpolation family, and it
is marked `market_observed=false` with source type
`:model_extrapolation`: the value is a model answer, not a market
observation, and the report never presents it as one. `date` is
the calendar date `time_years` past the anchor, used only as a
label for the maturity.
"""
struct UnobservedMaturity
    time_years::Float64
    date::Date
    zero_rate::Float64
    interpolation_family::Symbol
    market_observed::Bool
    source_type::Symbol
    note::String
end

"""
    QuoteConflict(...)

One quote conflict found while building a report. `kind` is
`:duplicate_maturity` (two quotes share a maturity date, so the
sequential solver cannot fit both) or `:quote_price_mismatch`
(a quote's implied price disagrees with the quoted price it sits
next to). `values` holds the disagreeing prices.
"""
struct QuoteConflict
    maturity::Date
    kind::Symbol
    detail::String
    values::Vector{Float64}
end

"""
    ConsistencyReport(...)

One calibration consistency report: the schema version, the curve
anchor, the market date, the source type and interpolation family,
the overall `status` (`:exact`, `:approximate`, `:infeasible` or
`:conflict`), the fitted curve (`nothing` when infeasible or in
conflict), one `ConsistencyFit` per fitted instrument, one
`UnobservedMaturity` per requested long maturity past the last
pillar, any quote conflicts, the largest absolute and relative
residuals over the fitted rows, a short `message`, and a
`provenance` string naming the source the numbers were generated
from (empty when the report was built from bare instruments).
"""
struct ConsistencyReport
    schema::String
    anchor::Date
    market_date::Date
    source_type::Symbol
    interpolation_family::Symbol
    status::Symbol
    curve::Union{ZeroCurve,Nothing}
    fits::Vector{ConsistencyFit}
    unobserved::Vector{UnobservedMaturity}
    conflicts::Vector{QuoteConflict}
    max_abs_residual::Float64
    max_rel_residual::Float64
    message::String
    provenance::String
end

function _report_number(x::Float64)
    isnan(x) && return "null"
    isinf(x) && return x > 0 ? "\"+Inf\"" : "\"-Inf\""
    return repr(x)
end

function _report_number(x::Nothing)
    return "null"
end

function _json_escape(s::AbstractString)
    io = IOBuffer()
    for c in s
        if c == '"'
            print(io, "\\\"")
        elseif c == '\\'
            print(io, "\\\\")
        elseif c == '\n'
            print(io, "\\n")
        elseif c == '\r'
            print(io, "\\r")
        elseif c == '\t'
            print(io, "\\t")
        else
            print(io, c)
        end
    end
    return String(take!(io))
end

function _json_string(s::AbstractString)
    return "\"" * _json_escape(s) * "\""
end

function _fmt_or_na(x::Float64)
    isnan(x) && return "unavailable"
    return repr(x)
end

function _fmt_or_na(x::Nothing)
    return "unavailable"
end

function _unobserved_rows(curve, anchor::Date, family::Symbol,
                           long_maturities)
    rows = UnobservedMaturity[]
    curve === nothing && return rows
    last_pillar = curve.pillars[end]
    for t in long_maturities
        tf = float(t)
        (isfinite(tf) && tf > 0) || throw(ArgumentError(
            "long maturities must be positive and finite"))
        tf <= last_pillar && continue
        scheme = _scheme_curve(family, anchor, curve.pillars, curve.zeros)
        z = zero_rate(scheme, tf)
        push!(rows, UnobservedMaturity(
            tf, anchor + Day(round(Int, tf * 365)), z, family, false,
            :model_extrapolation,
            "model value under $family interpolation; not market observed"))
    end
    return rows
end

function _fit_rows(rep, instruments, anchor::Date, family::Symbol,
                   quotes, labels, source_type::Symbol,
                   market_date::Date, price_type::Symbol,
                   partial_curve=nothing)
    rows = ConsistencyFit[]
    ordered = sort(instruments, by=x -> x[1][end].date)
    quote_by_maturity = Dict{Date,QuoteInput}()
    if quotes !== nothing
        for ((cfs, _), q) in zip(ordered, quotes)
            q === nothing && continue
            quote_by_maturity[cfs[end].date] = q
        end
    end
    # The curve the model prices are read under: the fitted curve
    # when the set calibrated, or the curve through the instruments
    # fitted before the failure when the set turned out infeasible.
    # With neither, there is no model price to report.
    curve = rep.curve === nothing ? partial_curve : rep.curve
    scheme = curve === nothing ? nothing :
        _scheme_curve(family, anchor, curve.pillars, curve.zeros)
    for (i, (cfs, price)) in enumerate(ordered)
        maturity = cfs[end].date
        t = yearfrac(anchor, maturity, :actual_365)
        row = rep.rows[i]
        unavailable = String[]
        price_type === :model_price && push!(unavailable, "clearing_price")
        model_price = if scheme === nothing
            NaN
        elseif row.status === :infeasible
            NaN
        else
            sum(cf.amount * discount(scheme, cf.date) for cf in cfs)
        end
        abs_res = isnan(model_price) ? NaN : abs(model_price - price)
        rel_res = isnan(abs_res) ? NaN : abs_res / price
        q = get(quote_by_maturity, maturity, nothing)
        modeled_error = nothing
        if q === nothing
            push!(unavailable, "modeled_quote_error")
        elseif !isnan(model_price)
            modeled_error = model_price - quote_price(q, maturity, anchor)
        end
        solver = row.status
        if row.status === :infeasible
            push!(unavailable, "model_price")
        end
        push!(rows, ConsistencyFit(
            labels[i], maturity, t, price, model_price, abs_res, rel_res,
            modeled_error, family, solver, source_type, market_date,
            price_type, unavailable))
    end
    return rows
end

function _max_finite(values)
    finite = [v for v in values if isfinite(v)]
    return isempty(finite) ? NaN : maximum(finite)
end

function _conflict_report(anchor::Date, market_date::Date,
                           source_type::Symbol, family::Symbol,
                           conflicts::Vector{QuoteConflict},
                           provenance::String)
    return ConsistencyReport(
        REPORT_SCHEMA_VERSION, anchor, market_date, source_type, family,
        :conflict, nothing, ConsistencyFit[], UnobservedMaturity[],
        conflicts, NaN, NaN,
        "quote conflict: $(conflicts[1].detail)", provenance)
end

"""
    make_report(instruments, anchor; labels=nothing, quotes=nothing,
        source_type=:quoted_price, market_date=anchor,
        price_type=:quoted_price, interpolation_family=:linear_zero,
        long_maturities=(2.0, 5.0, 10.0), provenance="") -> ConsistencyReport

Build a calibration consistency report for `(cashflows, price)`
pairs on a curve anchored at `anchor`.

- `labels` names one fitted instrument per pair (default
  `"instrument 1"`, ... in maturity order).
- `quotes` carries one `QuoteInput` (or `nothing`) per pair, in
  the same order as `instruments`; a supplied quote gives the
  fit a `modeled_quote_error`, an absent one lists
  `modeled_quote_error` as unavailable.
- `source_type` is `:quoted_price` by default; `:model_extrapolation`
  is reserved for unobserved maturities and is rejected here.
- `market_date` is the observation date the quotes were taken on.
- `price_type` says what the quoted price is (`:quoted_price`,
  `:model_price` or `:clearing_price`).
- `interpolation_family` is `:linear_zero`, `:log_discount` or
  `:smooth`: the family the model prices and the unobserved
  zero rates are read under.
- `long_maturities` lists year times to report as unobserved
  maturities; only times past the last fitted pillar appear.

Duplicate maturities and quote/price disagreements are reported
as conflicts (`status == :conflict`) with no curve fitted.
An infeasible set reports `:infeasible` and keeps the model
prices of the instruments fitted before the failure, read on the
curve through those alone; it reports no curve and no unobserved
maturities.
Malformed quote sets are rejected with the same validation errors
as `bootstrap`; they are contract violations, not report outcomes.
"""
function make_report(instruments::Vector{Tuple{Vector{CashFlow},Float64}},
                     anchor::Date;
                     labels=nothing,
                     quotes=nothing,
                     source_type::Symbol=:quoted_price,
                     market_date::Date=anchor,
                     price_type::Symbol=:quoted_price,
                     interpolation_family::Symbol=:linear_zero,
                     long_maturities=(2.0, 5.0, 10.0),
                     provenance::String="")
    interpolation_family in REPORT_INTERPOLATION_FAMILIES || throw(ArgumentError(
        "unknown interpolation family: $interpolation_family"))
    source_type in REPORT_SOURCE_TYPES || throw(ArgumentError(
        "unknown source type: $source_type"))
    source_type === :model_extrapolation && throw(ArgumentError(
        "source type :model_extrapolation is reserved for unobserved maturities"))
    price_type in REPORT_PRICE_TYPES || throw(ArgumentError(
        "unknown price type: $price_type"))
    isempty(instruments) &&
        throw(ArgumentError("no instruments given"))
    labels === nothing &&
        (labels = ["instrument $i" for i in 1:length(instruments)])
    length(labels) == length(instruments) || throw(ArgumentError(
        "labels must carry one label per instrument"))
    if quotes !== nothing
        length(quotes) == length(instruments) || throw(ArgumentError(
            "quotes must carry one entry per instrument"))
        for q in quotes
            q === nothing && continue
            q isa QuoteInput || throw(ArgumentError(
                "quotes must be QuoteInput values or nothing"))
        end
    end

    # Quote conflicts are detected before any solve: two quotes at
    # one maturity, or a quote whose implied price disagrees with
    # the quoted price beside it.
    ordered = sort(instruments, by=x -> x[1][end].date)
    ordered_labels = [labels[i] for i in
                      sortperm(instruments, by=x -> x[1][end].date)]
    ordered_quotes = quotes === nothing ? nothing :
        [quotes[i] for i in sortperm(instruments, by=x -> x[1][end].date)]
    conflicts = QuoteConflict[]
    seen = Dict{Date,Float64}()
    for (cfs, price) in ordered
        maturity = cfs[end].date
        if haskey(seen, maturity)
            push!(conflicts, QuoteConflict(
                maturity, :duplicate_maturity,
                "two quotes share maturity $maturity " *
                "($(seen[maturity]) and $price); the sequential solver " *
                "fits one pillar per maturity and cannot fit both",
                [seen[maturity], price]))
        else
            seen[maturity] = price
        end
    end
    if ordered_quotes !== nothing
        for ((cfs, price), q) in zip(ordered, ordered_quotes)
            q === nothing && continue
            implied = quote_price(q, cfs[end].date, anchor)
            if abs(implied - price) > 1e-9 * max(1.0, abs(price))
                push!(conflicts, QuoteConflict(
                    cfs[end].date, :quote_price_mismatch,
                    "quote for maturity $(cfs[end].date) implies price " *
                    "$implied but the quoted price is $price",
                    [implied, price]))
            end
        end
    end
    if !isempty(conflicts)
        return _conflict_report(anchor, market_date, source_type,
                                interpolation_family, conflicts, provenance)
    end

    rep = calibration_report(instruments, anchor)
    # An infeasible set has no fitted curve, but the instruments
    # fitted before the failure still have model prices: rebuild
    # the curve through those alone for the fit rows. The report
    # still carries no curve, and no unobserved maturities are
    # reported from a calibration that failed.
    partial_curve = nothing
    if rep.curve === nothing
        nfitted = count(r -> r.status !== :infeasible, rep.rows)
        if nfitted >= 1
            partial_curve = bootstrap(ordered[1:nfitted], anchor)
        end
    end
    fits = _fit_rows(rep, instruments, anchor, interpolation_family,
                     ordered_quotes, ordered_labels, source_type,
                     market_date, price_type, partial_curve)
    unobserved = _unobserved_rows(rep.curve, anchor, interpolation_family,
                                  long_maturities)
    return ConsistencyReport(
        REPORT_SCHEMA_VERSION, anchor, market_date, source_type,
        interpolation_family, rep.status, rep.curve, fits, unobserved,
        QuoteConflict[],
        _max_finite([f.abs_residual for f in fits]),
        _max_finite([f.rel_residual for f in fits]),
        rep.message, provenance)
end

"""
    make_report(record::AuctionRecord; face=100.0,
        interpolation_family=:linear_zero,
        long_maturities=(2.0, 5.0, 10.0), provenance="") -> ConsistencyReport

Build a consistency report for a sourced auction record. The
quotes are the record's published profit rates (source type
`:published_auction_rate`, price type `:model_price`), the market
date is the record's auction date, and every fit lists
`clearing_price` as unavailable, because the rates were published
without clearing prices.
"""
function make_report(record::AuctionRecord; face::Real=100.0,
                     interpolation_family::Symbol=:linear_zero,
                     long_maturities=(2.0, 5.0, 10.0),
                     provenance::String="")
    instruments = auction_instruments(record; face=face)
    quotes = Union{QuoteInput,Nothing}[
        QuoteInput(:simple_act_365_rate, i.profit_rate; face=face)
        for i in record.instruments]
    labels = [i.series for i in record.instruments]
    return make_report(instruments, auction_anchor(record);
                       labels=labels, quotes=quotes,
                       source_type=:published_auction_rate,
                       market_date=record.auction_date,
                       price_type=:model_price,
                       interpolation_family=interpolation_family,
                       long_maturities=long_maturities,
                       provenance=provenance)
end

"""
    observability(report, time_years) -> Symbol

How a maturity at `time_years` stands against the fitted curve:
`:fitted` when it is a pillar, `:interpolated` when it lies
between the first and last pillars, `:extrapolated` when it lies
past the last pillar, and `:unobserved` when the report has no
curve at all. Only `:fitted` is market observed.
"""
function observability(report::ConsistencyReport, time_years::Real)
    report.curve === nothing && return :unobserved
    t = float(time_years)
    t <= 0 && throw(ArgumentError("time_years must be positive"))
    pillars = report.curve.pillars
    any(abs(p - t) <= 1e-9 for p in pillars) && return :fitted
    t < pillars[end] && return :interpolated
    return :extrapolated
end

"""
    report_schema() -> Dict

The machine-checkable schema for a consistency ledger: the schema
version, the required top-level fields, the required fields of one
fitted row and one unobserved row, and the allowed values of every
enumerated field. `validate_consistency_report` checks a parsed
ledger against it.
"""
function report_schema()
    return Dict{String,Any}(
        "schema" => REPORT_SCHEMA_VERSION,
        "required" => ["schema", "anchor", "market_date", "source_type",
                       "interpolation_family", "status", "max_abs_residual",
                       "max_rel_residual", "message", "fits", "unobserved",
                       "conflicts"],
        "fit_required" => ["label", "maturity", "time_years",
                           "quoted_price", "model_price", "abs_residual",
                           "rel_residual", "modeled_quote_error",
                           "interpolation_family", "solver_status",
                           "source_type", "market_date", "price_type",
                           "market_observed", "unavailable_fields"],
        "unobserved_required" => ["time_years", "date", "zero_rate",
                                  "interpolation_family", "market_observed",
                                  "source_type", "note"],
        "conflict_required" => ["maturity", "kind", "detail", "values"],
        "allowed_interpolation_families" =>
            [String(s) for s in REPORT_INTERPOLATION_FAMILIES],
        "allowed_source_types" =>
            [String(s) for s in REPORT_SOURCE_TYPES],
        "allowed_price_types" =>
            [String(s) for s in REPORT_PRICE_TYPES],
        "allowed_solver_statuses" =>
            [String(s) for s in REPORT_SOLVER_STATUSES],
        "allowed_statuses" => ["exact", "approximate", "infeasible",
                               "conflict"],
    )
end

function _schema_errors(data::Dict{String,Any})
    schema = report_schema()
    errors = String[]
    for key in schema["required"]
        haskey(data, key) || push!(errors, "missing required field \"$key\"")
    end
    isempty(errors) || return errors
    data["schema"] == REPORT_SCHEMA_VERSION ||
        push!(errors, "schema is \"$(data["schema"])\", expected " *
                      "\"$REPORT_SCHEMA_VERSION\"")
    data["interpolation_family"] in schema["allowed_interpolation_families"] ||
        push!(errors, "unknown interpolation_family " *
                      "\"$(data["interpolation_family"])\"")
    data["source_type"] in schema["allowed_source_types"] ||
        push!(errors, "unknown source_type \"$(data["source_type"])\"")
    data["status"] in schema["allowed_statuses"] ||
        push!(errors, "unknown status \"$(data["status"])\"")
    for (i, row) in enumerate(data["fits"])
        row isa Dict{String,Any} ||
            (push!(errors, "fit $i is not an object"); continue)
        for key in schema["fit_required"]
            haskey(row, key) ||
                push!(errors, "fit $i is missing \"$key\"")
        end
        haskey(row, "solver_status") &&
            !(row["solver_status"] in schema["allowed_solver_statuses"]) &&
            push!(errors, "fit $i has unknown solver_status " *
                          "\"$(row["solver_status"])\"")
        haskey(row, "market_observed") && row["market_observed"] !== true &&
            push!(errors, "fit $i must be market observed")
        haskey(row, "price_type") &&
            !(row["price_type"] in schema["allowed_price_types"]) &&
            push!(errors, "fit $i has unknown price_type " *
                          "\"$(row["price_type"])\"")
    end
    for (i, row) in enumerate(data["unobserved"])
        row isa Dict{String,Any} ||
            (push!(errors, "unobserved $i is not an object"); continue)
        for key in schema["unobserved_required"]
            haskey(row, key) ||
                push!(errors, "unobserved $i is missing \"$key\"")
        end
        haskey(row, "market_observed") && row["market_observed"] !== false &&
            push!(errors, "unobserved $i must not be market observed")
        haskey(row, "source_type") &&
            row["source_type"] != "model_extrapolation" &&
            push!(errors, "unobserved $i must have source_type " *
                          "\"model_extrapolation\"")
    end
    for (i, row) in enumerate(data["conflicts"])
        row isa Dict{String,Any} ||
            (push!(errors, "conflict $i is not an object"); continue)
        for key in schema["conflict_required"]
            haskey(row, key) ||
                push!(errors, "conflict $i is missing \"$key\"")
        end
    end
    return errors
end

"""
    validate_consistency_report(data) -> NamedTuple

Check a parsed consistency ledger (a `Dict` from `_json_parse`
or equivalent) against `report_schema`. Returns
`(valid=true, errors=[])` when it conforms, or
`(valid=false, errors=[...])` naming every violation. A ledger
whose unobserved rows claim to be market observed, or whose
fitted rows claim otherwise, fails here.
"""
function validate_consistency_report(data::Dict{String,Any})
    errors = _schema_errors(data)
    return (valid=isempty(errors), errors=errors)
end

"""
    validate_consistency_report_file(path) -> NamedTuple

Parse the JSON ledger at `path` and validate it against the
schema, as `validate_consistency_report` does.
"""
function validate_consistency_report_file(path::AbstractString)
    isfile(path) ||
        throw(ArgumentError("consistency ledger not found: $path"))
    parsed = _json_parse(read(path, String))
    parsed isa Dict{String,Any} ||
        throw(ArgumentError("consistency ledger: top level must be a JSON object"))
    return validate_consistency_report(parsed)
end

# ---------------------------------------------------------------------------
# Ledger writers: text, CSV and JSON, all generated from the report.
# ---------------------------------------------------------------------------

const REPORT_CSV_HEADER = "section,label,maturity,time_years,quoted_price," *
    "model_price,abs_residual,rel_residual,modeled_quote_error," *
    "zero_rate_model,interpolation_family,solver_status,source_type," *
    "market_date,price_type,market_observed,unavailable_fields"

function _csv_num(x::Float64)
    isnan(x) && return ""
    return repr(x)
end

function _csv_num(x::Nothing)
    return ""
end

"""
    report_text(report) -> String

The human-readable ledger: header (schema, anchor, market date,
source type, interpolation family, status, message), one section
for the fitted instruments, one for the unobserved long
maturities (headed as model values only, not market observed),
and the quote conflicts, if any.
"""
function report_text(report::ConsistencyReport)
    io = IOBuffer()
    println(io, "Calibration consistency versus market observability")
    println(io, "Schema: $(report.schema)")
    println(io, "Anchor: $(report.anchor)")
    println(io, "Market date: $(report.market_date)")
    println(io, "Source type: $(report.source_type)")
    println(io, "Interpolation family: $(report.interpolation_family)")
    println(io, "Status: $(report.status)")
    println(io, "Message: $(report.message)")
    isempty(report.provenance) ||
        println(io, "Provenance: $(report.provenance)")
    println(io, "Max absolute residual: $(_fmt_or_na(report.max_abs_residual))")
    println(io, "Max relative residual: $(_fmt_or_na(report.max_rel_residual))")
    println(io, "")
    println(io, "Fitted instruments (market observed):")
    if isempty(report.fits)
        println(io, "  none")
    else
        for f in report.fits
            unavailable = isempty(f.unavailable_fields) ? "none" :
                join(f.unavailable_fields, "; ")
            println(io, "  $(f.label) maturity $(f.maturity) " *
                        "($(repr(f.time_years)) years): quoted " *
                        "$(repr(f.quoted_price)), model " *
                        "$(_fmt_or_na(f.model_price)), absolute residual " *
                        "$(_fmt_or_na(f.abs_residual)), relative residual " *
                        "$(_fmt_or_na(f.rel_residual)), modeled quote error " *
                        "$(_fmt_or_na(f.modeled_quote_error)), " *
                        "interpolation $(f.interpolation_family), solver " *
                        "$(f.solver_status), source $(f.source_type), " *
                        "price type $(f.price_type), unavailable: $unavailable")
        end
    end
    println(io, "")
    println(io, "Unobserved long maturities (model values only, " *
                "not market observed):")
    if isempty(report.unobserved)
        println(io, "  none")
    else
        for u in report.unobserved
            println(io, "  $(repr(u.time_years)) years ($(u.date)): zero rate " *
                        "$(repr(u.zero_rate)) under $(u.interpolation_family); " *
                        "$(u.note)")
        end
    end
    println(io, "")
    println(io, "Quote conflicts:")
    if isempty(report.conflicts)
        println(io, "  none")
    else
        for c in report.conflicts
            println(io, "  $(c.kind) at $(c.maturity): $(c.detail)")
        end
    end
    return String(take!(io))
end

"""
    report_csv(report) -> String

The CSV ledger: one row per fitted instrument and one row per
unobserved long maturity, with a `section` column and a
`market_observed` column keeping the two apart. Unobserved rows
leave the price columns blank and fill `zero_rate_model`.
"""
function report_csv(report::ConsistencyReport)
    io = IOBuffer()
    println(io, REPORT_CSV_HEADER)
    for f in report.fits
        println(io, join([
            "fitted", f.label, string(f.maturity), repr(f.time_years),
            repr(f.quoted_price), _csv_num(f.model_price),
            _csv_num(f.abs_residual), _csv_num(f.rel_residual),
            _csv_num(f.modeled_quote_error), "",
            string(f.interpolation_family), string(f.solver_status),
            string(f.source_type), string(f.market_date),
            string(f.price_type), "true",
            join(f.unavailable_fields, ";")], ","))
    end
    for u in report.unobserved
        println(io, join([
            "unobserved", "", string(u.date), repr(u.time_years),
            "", "", "", "", "", repr(u.zero_rate),
            string(u.interpolation_family), "unobserved",
            string(u.source_type), string(report.market_date),
            "", "false", ""], ","))
    end
    return String(take!(io))
end

function _fit_json(f::ConsistencyFit)
    fields = [
        "\"label\": $(_json_string(f.label))",
        "\"maturity\": \"$(f.maturity)\"",
        "\"time_years\": $(repr(f.time_years))",
        "\"quoted_price\": $(repr(f.quoted_price))",
        "\"model_price\": $(_report_number(f.model_price))",
        "\"abs_residual\": $(_report_number(f.abs_residual))",
        "\"rel_residual\": $(_report_number(f.rel_residual))",
        "\"modeled_quote_error\": $(_report_number(f.modeled_quote_error))",
        "\"interpolation_family\": \"$(f.interpolation_family)\"",
        "\"solver_status\": \"$(f.solver_status)\"",
        "\"source_type\": \"$(f.source_type)\"",
        "\"market_date\": \"$(f.market_date)\"",
        "\"price_type\": \"$(f.price_type)\"",
        "\"market_observed\": true",
        "\"unavailable_fields\": [" *
            join([_json_string(s) for s in f.unavailable_fields], ", ") * "]",
    ]
    return "    {" * join(fields, ", ") * "}"
end

function _unobserved_json(u::UnobservedMaturity)
    fields = [
        "\"time_years\": $(repr(u.time_years))",
        "\"date\": \"$(u.date)\"",
        "\"zero_rate\": $(repr(u.zero_rate))",
        "\"interpolation_family\": \"$(u.interpolation_family)\"",
        "\"market_observed\": false",
        "\"source_type\": \"$(u.source_type)\"",
        "\"note\": $(_json_string(u.note))",
    ]
    return "    {" * join(fields, ", ") * "}"
end

function _conflict_json(c::QuoteConflict)
    fields = [
        "\"maturity\": \"$(c.maturity)\"",
        "\"kind\": \"$(c.kind)\"",
        "\"detail\": $(_json_string(c.detail))",
        "\"values\": [" * join([repr(v) for v in c.values], ", ") * "]",
    ]
    return "    {" * join(fields, ", ") * "}"
end

"""
    report_json(report) -> String

The JSON ledger under `REPORT_SCHEMA_VERSION`: header fields,
one object per fitted instrument, one per unobserved long
maturity, and one per quote conflict. A `NaN` model price or
residual (an infeasible fit) is encoded as `null`.
"""
function report_json(report::ConsistencyReport)
    io = IOBuffer()
    println(io, "{")
    println(io, "  \"schema\": \"$REPORT_SCHEMA_VERSION\",")
    println(io, "  \"anchor\": \"$(report.anchor)\",")
    println(io, "  \"market_date\": \"$(report.market_date)\",")
    println(io, "  \"source_type\": \"$(report.source_type)\",")
    println(io, "  \"interpolation_family\": \"$(report.interpolation_family)\",")
    println(io, "  \"status\": \"$(report.status)\",")
    println(io, "  \"max_abs_residual\": $(_report_number(report.max_abs_residual)),")
    println(io, "  \"max_rel_residual\": $(_report_number(report.max_rel_residual)),")
    println(io, "  \"message\": $(_json_string(report.message)),")
    println(io, "  \"provenance\": $(_json_string(report.provenance)),")
    println(io, "  \"fits\": [")
    println(io, join([_fit_json(f) for f in report.fits], ",\n"))
    println(io, "  ],")
    println(io, "  \"unobserved\": [")
    println(io, join([_unobserved_json(u) for u in report.unobserved], ",\n"))
    println(io, "  ],")
    println(io, "  \"conflicts\": [")
    println(io, join([_conflict_json(c) for c in report.conflicts], ",\n"))
    println(io, "  ]")
    println(io, "}")
    return String(take!(io))
end

"""
    write_report_text(report, path)
    write_report_csv(report, path)
    write_report_json(report, path)

Write one ledger form to `path`, returning the path.
"""
function write_report_text(report::ConsistencyReport, path::AbstractString)
    write(path, report_text(report))
    return path
end

function write_report_csv(report::ConsistencyReport, path::AbstractString)
    write(path, report_csv(report))
    return path
end

function write_report_json(report::ConsistencyReport, path::AbstractString)
    write(path, report_json(report))
    return path
end
