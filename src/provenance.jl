"""
Provenance and convention uncertainty.

A published quote often arrives without the conventions that give
it meaning: whether the number is a clean or a full (cash) price,
which day count accrues profit, and when the first distribution
falls. Each defensible reading of the same quote produces a
different schedule, accrued amount, implied yield, fitted zero
curve and downstream value, while every reading reprices the quote
itself exactly. That spread is assumption, not solver error, and
this file keeps the two apart.

`SourceTerms` records which source fields are observed, assumed or
unknown. `data_lineage` draws the per-instrument graph from source
field through parser, scheduled cash flow and zero curve to value
and risk. `ambiguity_inventory` lists the unknown fields with
their defensible alternatives. `convention_sensitivity` enumerates
those alternatives, marks every scenario as assumed, and
recomputes value and risk under each one; `error_budget` reports
the numerical tolerance (solver and calibration residuals)
separately from the assumption-driven output range.

Effects are conditional on the assumed scenario. No priors are
invented, no scenario is presented as market data, and the range
across scenarios is not a probabilistic confidence interval.
"""

using Dates

"""
    SourceField(name, value, status)

One field of a source quote: its `name`, the recorded `value` as
text, and its `status`, one of `:observed` (stated by the source),
`:assumed` (chosen by the analyst) or `:unknown` (not stated).
"""
struct SourceField
    name::Symbol
    value::String
    status::Symbol

    function SourceField(name::Symbol, value::AbstractString,
                         status::Symbol)
        status in (:observed, :assumed, :unknown) ||
            throw(ArgumentError("unknown field status: $status"))
        return new(name, String(value), status)
    end
end

"""
    SourceTerms(terms, settlement, quoted_price; price_convention=:unknown, daycount=nothing, first_payment=nothing, source="")

A quoted instrument with its provenance. `terms` and
`quoted_price` (in currency units for `terms.face`) are the stated
facts; `settlement` is the valuation date. The three conventions
that a quote may leave unstated are explicit: `price_convention`
is `:clean`, `:full` or `:unknown`; `daycount` is a `DayCount` or
`nothing` when unstated; `first_payment` is the first distribution
date or `nothing` when unstated. `source` labels where the quote
came from. The `fields` inventory records every source field with
its status, so nothing unstated is silently filled in.
"""
struct SourceTerms
    terms::SukukTerms
    settlement::Date
    quoted_price::Float64
    price_convention::Symbol
    daycount::Union{DayCount,Nothing}
    first_payment::Union{Date,Nothing}
    source::String
    fields::Vector{SourceField}
end

function SourceTerms(terms::SukukTerms, settlement::Date,
                     quoted_price::Real;
                     price_convention::Symbol=:unknown,
                     daycount::Union{DayCount,Symbol,Nothing}=nothing,
                     first_payment::Union{Date,Nothing}=nothing,
                     source::AbstractString="")
    price_convention in (:clean, :full, :unknown) ||
        throw(ArgumentError("price_convention must be :clean, " *
                            ":full or :unknown, got " *
                            "$price_convention"))
    quoted_price = float(quoted_price)
    (isfinite(quoted_price) && quoted_price > 0) ||
        throw(ArgumentError("quoted_price must be positive and finite"))
    settlement < terms.issue &&
        throw(ArgumentError("settlement must not precede issue"))
    settlement >= terms.maturity &&
        throw(ArgumentError("settlement must precede maturity"))
    dc = daycount isa Symbol ? DayCount(daycount) : daycount
    if first_payment !== nothing
        terms.issue < first_payment <= terms.maturity ||
            throw(ArgumentError("first_payment must fall after " *
                                "issue and no later than maturity"))
    end
    fields = SourceField[
        SourceField(:face, string(terms.face), :observed),
        SourceField(:profit_rate, string(terms.profit_rate), :observed),
        SourceField(:issue, string(terms.issue), :observed),
        SourceField(:maturity, string(terms.maturity), :observed),
        SourceField(:freq, string(terms.freq), :observed),
        SourceField(:settlement, string(settlement), :observed),
        SourceField(:quoted_price, string(quoted_price), :observed),
        SourceField(:price_convention,
                    price_convention == :unknown ? "unstated" :
                    string(price_convention),
                    price_convention == :unknown ? :unknown : :observed),
        SourceField(:daycount,
                    dc === nothing ? "unstated" :
                    dc == Thirty360 ? "30/360" : "Actual/365",
                    dc === nothing ? :unknown : :observed),
        SourceField(:first_payment,
                    first_payment === nothing ? "unstated" :
                    string(first_payment),
                    first_payment === nothing ? :unknown : :observed),
    ]
    return SourceTerms(terms, settlement, quoted_price,
                       price_convention, dc, first_payment,
                       String(source), fields)
end

"""
    Ambiguity(field, alternatives, affects)

One unstated convention: the `field`, its defensible
`alternatives` as labels, and the outputs it `affects`.
"""
struct Ambiguity
    field::Symbol
    alternatives::Vector{String}
    affects::Vector{Symbol}
end

# The defensible first-payment shapes when the date is unstated: a
# regular first period, a short first stub and a long first stub.
# Each carries its assumed date, computed from the issue anchor.
function _first_payment_alternatives(terms::SukukTerms)
    step_months = 12 ÷ terms.freq
    step = Month(step_months)
    candidates = Tuple{Symbol,Date}[
        (:regular, terms.issue + step),
        (:short_first_stub,
         terms.issue + Month(max(1, step_months ÷ 2))),
        (:long_first_stub, terms.issue + step * 2),
    ]
    out = Tuple{Symbol,Date}[]
    for (kind, date) in candidates
        date < terms.maturity || continue
        any(d -> d == date, last.(out)) && continue
        push!(out, (kind, date))
    end
    return out
end

"""
    ambiguity_inventory(st) -> Vector{Ambiguity}

The unstated conventions of a `SourceTerms`, each with the
defensible alternatives the sensitivity study enumerates and the
outputs they affect. A fully stated quote has an empty inventory.
"""
function ambiguity_inventory(st::SourceTerms)
    inv = Ambiguity[]
    if st.price_convention == :unknown
        push!(inv, Ambiguity(:price_convention, ["clean", "full"],
                             [:full_price, :clean_price,
                              :implied_yield, :zero_curve,
                              :target_price]))
    end
    if st.daycount === nothing
        push!(inv, Ambiguity(:daycount, ["30/360", "Actual/365"],
                             [:accrued, :clean_price, :full_price,
                              :implied_yield]))
    end
    if st.first_payment === nothing
        labels = ["$(replace(string(kind), "_" => " ")) first payment on $(date) (assumed)"
                  for (kind, date) in
                  _first_payment_alternatives(st.terms)]
        push!(inv, Ambiguity(:first_payment, labels,
                             [:schedule, :accrued, :implied_yield,
                              :duration, :dv01, :zero_curve,
                              :target_price]))
    end
    return inv
end

"""
    LineageNode(id, kind, label, status)
    LineageEdge(from, to, transform)
    LineageGraph(nodes, edges)

A per-instrument data-lineage graph. Node kinds run from
`:source_field` through `:parser`, `:schedule` and `:zero_curve`
to `:value_risk`; each edge names the transform that carries one
stage into the next. Unknown source fields keep their `:unknown`
status in the graph.
"""
struct LineageNode
    id::Symbol
    kind::Symbol
    label::String
    status::Symbol
end

struct LineageEdge
    from::Symbol
    to::Symbol
    transform::String
end

struct LineageGraph
    nodes::Vector{LineageNode}
    edges::Vector{LineageEdge}
end

"""
    data_lineage(st; target=nothing) -> LineageGraph

The lineage of one quoted instrument: every source field feeds
the parser (`SourceTerms`), the parser's terms generate the
scheduled cash flows, the schedule and quote calibrate the zero
curve, and the curve produces value and risk. With a `target`
instrument, its value off the fitted curve is a further node, so
the path from an unstated convention to a downstream price is
explicit.
"""
function data_lineage(st::SourceTerms; target=nothing)
    nodes = LineageNode[]
    edges = LineageEdge[]
    for f in st.fields
        push!(nodes, LineageNode(f.name, :source_field,
                                 "$(f.name) = $(f.value)", f.status))
        push!(edges, LineageEdge(f.name, :parser,
                                 "recorded with status $(f.status)"))
    end
    push!(nodes, LineageNode(:parser, :parser,
                             "SourceTerms parser", :observed))
    push!(nodes, LineageNode(:schedule, :schedule,
                             "scheduled cash flows", :assumed))
    push!(nodes, LineageNode(:accrued_full, :schedule,
                             "accrued profit and full price",
                             :assumed))
    push!(nodes, LineageNode(:implied_yield, :value_risk,
                             "implied yield and DV01", :assumed))
    push!(nodes, LineageNode(:zero_curve, :zero_curve,
                             "zero curve (bootstrap)", :assumed))
    push!(nodes, LineageNode(:value_risk, :value_risk,
                             "value and risk", :assumed))
    push!(edges, LineageEdge(:parser, :schedule,
                             "first payment shape sets the grid"))
    push!(edges, LineageEdge(:parser, :accrued_full,
                             "price convention and day count"))
    push!(edges, LineageEdge(:schedule, :accrued_full,
                             "period containing settlement"))
    push!(edges, LineageEdge(:schedule, :implied_yield,
                             "remaining cash flows"))
    push!(edges, LineageEdge(:accrued_full, :implied_yield,
                             "full price inverted to yield"))
    push!(edges, LineageEdge(:schedule, :zero_curve,
                             "calibrating cash flows"))
    push!(edges, LineageEdge(:accrued_full, :zero_curve,
                             "full price as calibration target"))
    push!(edges, LineageEdge(:zero_curve, :value_risk,
                             "discounting and pillar bumps"))
    if target !== nothing
        push!(nodes, LineageNode(:target_value, :value_risk,
                                 "target instrument value " *
                                 "($(target.name))", :assumed))
        push!(edges, LineageEdge(:zero_curve, :target_value,
                                 "target cash flows discounted " *
                                 "on the fitted curve"))
    end
    return LineageGraph(nodes, edges)
end

"""
    lineage_text(graph) -> String

The lineage graph as readable text: one line per node with its
kind and status, then one line per edge with its transform.
"""
function lineage_text(g::LineageGraph)
    lines = String["data lineage (source field -> parser -> " *
                   "scheduled cash flow -> zero curve -> " *
                   "value/risk):"]
    for n in g.nodes
        push!(lines, "  [$(n.kind)] $(n.label) ($(n.status))")
    end
    for e in g.edges
        push!(lines, "  $(e.from) -> $(e.to): $(e.transform)")
    end
    return join(lines, "\n")
end

# Schedule under an assumed first payment date, bullet shape. The
# grid runs from the assumed first payment in regular steps to
# maturity; a period spanning exactly one step pays the fixed
# periodic distribution and any other period (a stub) pays its
# 30/360 fraction of a year, matching the contractual stub rule in
# cashflows.jl. The regular first payment reproduces
# payment_schedule exactly.
function _assumed_schedule(terms::SukukTerms, first_payment::Date)
    terms.amortizing &&
        throw(ArgumentError("convention sensitivity covers bullet " *
                            "structures; installment schedules " *
                            "split a deferred sale price whose " *
                            "total depends on the same unstated " *
                            "conventions"))
    step = Month(12 ÷ terms.freq)
    boundaries = Date[terms.issue, first_payment]
    k = 1
    while first_payment + step * k < terms.maturity
        push!(boundaries, first_payment + step * k)
        k += 1
    end
    boundaries[end] == terms.maturity ||
        push!(boundaries, terms.maturity)
    cfs = CashFlow[]
    distributions = Float64[]
    for i in 2:length(boundaries)
        start, finish = boundaries[i - 1], boundaries[i]
        amount = finish == start + step ?
                 terms.face * terms.profit_rate / terms.freq :
                 terms.face * terms.profit_rate *
                 yearfrac(start, finish, Thirty360)
        push!(distributions, amount)
        push!(cfs, CashFlow(finish,
                            amount + (finish == terms.maturity ?
                                      terms.face : 0.0)))
    end
    return boundaries, distributions, cfs
end

# Accrued profit at settlement under an assumed schedule and day
# count: the containing period's distribution scaled by the elapsed
# share of the period, as in accrued_profit.
function _assumed_accrued(boundaries, distributions, settlement,
                          daycount::DayCount)
    settlement <= boundaries[1] && return 0.0
    i = findlast(j -> boundaries[j] <= settlement < boundaries[j + 1],
                 1:(length(boundaries) - 1))
    i === nothing && return 0.0
    start, finish = boundaries[i], boundaries[i + 1]
    period = yearfrac(start, finish, daycount)
    period <= 0 && return 0.0
    return distributions[i] *
           yearfrac(start, settlement, daycount) / period
end

"""
    ConventionScenario

One assumed reading of a quote and everything recomputed under it:
the assumed `price_convention`, `daycount` and `first_payment`
(with its shape, `first_payment_kind`), the assumed `schedule`,
`accrued`, `full_price` and `clean_price` in currency units for
the instrument face, the `implied_yield` as a decimal with its
`yield_solver_residual` in currency units, `modified_duration` in
years and `dv01` in currency units per basis point. When a
calibration bill and target are supplied, `calibration_residual`
(currency units), `zero_at_maturity` (decimal), `target_price`
and `target_dv01` are filled in; otherwise they are `NaN`. The
`label` marks the scenario as assumed.
"""
struct ConventionScenario
    label::String
    price_convention::Symbol
    daycount::DayCount
    first_payment::Date
    first_payment_kind::Symbol
    schedule::Vector{CashFlow}
    accrued::Float64
    full_price::Float64
    clean_price::Float64
    implied_yield::Float64
    yield_solver_residual::Float64
    modified_duration::Float64
    dv01::Float64
    calibration_residual::Float64
    zero_at_maturity::Float64
    target_price::Float64
    target_dv01::Float64
end

"""
    ConventionSensitivity

The full study for one `SourceTerms`: every assumed scenario,
recomputed end to end. See `error_budget` for the split between
numerical tolerance and the assumption-driven range, and
`sensitivity_table` for the table with units.
"""
struct ConventionSensitivity
    source::SourceTerms
    scenarios::Vector{ConventionScenario}
end

"""
    convention_sensitivity(st; target=nothing, calibration_bill=nothing) -> ConventionSensitivity

Enumerate the defensible alternatives for every unstated
convention of `st` (stated conventions contribute their single
value) and recompute the schedule, accrued, full and clean price,
implied yield, duration and DV01 under each assumed combination.

With `calibration_bill` (a `(cashflows, price)` pair for a known
discount instrument maturing before the quoted instrument) each
scenario also bootstraps a zero curve from the bill and the
quoted instrument under its assumed conventions, and reports the
calibration residual and the fitted zero rate at the quoted
maturity. With `target` (a `SukukTerms`) each scenario prices the
target off its fitted curve with its DV01, which is where an
unstated convention reaches an instrument the quote never priced.
`target` requires `calibration_bill`.

Every scenario is labelled assumed. Effects are conditional on
the scenario; no priors are attached and no scenario is market
data.
"""
function convention_sensitivity(st::SourceTerms; target=nothing,
                                calibration_bill=nothing)
    target !== nothing && calibration_bill === nothing &&
        throw(ArgumentError("target pricing needs a " *
                            "calibration_bill to fit the curve"))
    terms = st.terms
    conventions = st.price_convention == :unknown ?
                  [:clean, :full] : [st.price_convention]
    daycounts = st.daycount === nothing ?
                [Thirty360, Actual365] : [st.daycount]
    firsts = st.first_payment === nothing ?
             _first_payment_alternatives(terms) :
             [(:stated, st.first_payment)]
    scenarios = ConventionScenario[]
    for convention in conventions, dc in daycounts,
        (kind, first) in firsts
        boundaries, distributions, schedule =
            _assumed_schedule(terms, first)
        accrued = _assumed_accrued(boundaries, distributions,
                                   st.settlement, dc)
        full = convention == :clean ? st.quoted_price + accrued :
               st.quoted_price
        clean = full - accrued
        remaining = remaining_cashflows(schedule, st.settlement)
        solve = ytm_from_price_result(remaining, full, st.settlement;
                                      m=terms.freq)
        y = solve.yield
        duration = modified_duration(remaining, y, st.settlement;
                                     m=terms.freq)
        dv = dv01(remaining, y, st.settlement; m=terms.freq)
        calibration_residual = NaN
        zero_at_maturity = NaN
        target_price = NaN
        target_dv01 = NaN
        if calibration_bill !== nothing
            curve = bootstrap([calibration_bill, (remaining, full)],
                              st.settlement)
            calibration_residual =
                abs(price_from_curve(remaining, curve) - full)
            zero_at_maturity = zero_rate(
                curve, yearfrac(st.settlement, terms.maturity,
                                :actual_365))
            if target !== nothing
                ctx = ValuationContext(st.settlement, curve;
                                       daycount=dc)
                target_price = price(ctx, target)
                target_dv01 = curve_dv01(ctx, target)
            end
        end
        dc_label = dc == Thirty360 ? "30/360" : "Actual/365"
        label = "assumed $(convention) price, assumed $(dc_label) " *
                "day count, assumed " *
                "$(replace(string(kind), "_" => " ")) " *
                "first payment " *
                "$(first)"
        push!(scenarios, ConventionScenario(
            label, convention, dc, first, kind, schedule, accrued,
            full, clean, y, solve.abs_residual, duration, dv,
            calibration_residual, zero_at_maturity, target_price,
            target_dv01))
    end
    return ConventionSensitivity(st, scenarios)
end

function _range(values, unit::String)
    finite = filter(isfinite, values)
    isempty(finite) &&
        return (min=NaN, max=NaN, spread=NaN, unit=unit)
    lo, hi = extrema(finite)
    return (min=lo, max=hi, spread=hi - lo, unit=unit)
end

"""
    error_budget(cs) -> NamedTuple

The source-to-output error budget of a convention sensitivity
study, with the two kinds of uncertainty kept separate:

- `numerical_tolerance`: the largest solver or calibration
  residual across scenarios, in currency units for the instrument
  face. This is the part of the output range the arithmetic
  itself could explain.
- `assumption_range`: per output, the `(min, max, spread, unit)`
  across the assumed scenarios. The spread is conditional on the
  enumerated alternatives; it is not a confidence interval and
  carries no probability.
"""
function error_budget(cs::ConventionSensitivity)
    face = cs.source.terms.face
    price_unit = "currency units per $(face == round(face) ? Int(face) : face) face"
    residuals = Float64[]
    for s in cs.scenarios
        push!(residuals, s.yield_solver_residual)
        isfinite(s.calibration_residual) &&
            push!(residuals, s.calibration_residual)
    end
    ranges = (
        accrued=_range([s.accrued for s in cs.scenarios], price_unit),
        full_price=_range([s.full_price for s in cs.scenarios],
                          price_unit),
        clean_price=_range([s.clean_price for s in cs.scenarios],
                           price_unit),
        implied_yield=_range([s.implied_yield * 1e4
                              for s in cs.scenarios],
                             "basis points"),
        modified_duration=_range([s.modified_duration
                                  for s in cs.scenarios], "years"),
        dv01=_range([s.dv01 for s in cs.scenarios],
                    "currency units per basis point per " *
                    "$(face == round(face) ? Int(face) : face) face"),
        zero_at_maturity=_range([s.zero_at_maturity * 1e4
                                 for s in cs.scenarios],
                                "basis points"),
        target_price=_range([s.target_price for s in cs.scenarios],
                            price_unit),
        target_dv01=_range([s.target_dv01 for s in cs.scenarios],
                           "currency units per basis point per " *
                           "$(face == round(face) ? Int(face) : face) face"),
    )
    return (numerical_tolerance=maximum(residuals),
            numerical_unit=price_unit,
            assumption_range=ranges)
end

"""
    identifiability_notes(cs) -> Vector{String}

What the quote can and cannot identify, read off the computed
scenarios: whether every assumed convention calibrates exactly
while downstream values still move, and whether the day count is
invisible to the full price under an assumed full-price
convention. Notes are generated from the numbers, never asserted
ahead of them.
"""
function identifiability_notes(cs::ConventionSensitivity)
    notes = String[]
    budget = error_budget(cs)
    calibrated = filter(s -> isfinite(s.calibration_residual),
                        cs.scenarios)
    if length(calibrated) > 1 &&
       all(s -> s.calibration_residual <= 1e-8, calibrated) &&
       isfinite(budget.assumption_range.target_price.spread) &&
       budget.assumption_range.target_price.spread > 1e-6
        push!(notes, "every assumed convention calibrates with " *
                     "residual at most 1e-8, yet the target price " *
                     "moves by " *
                     "$(round(budget.assumption_range.target_price.spread; digits=4)) " *
                     "$(budget.assumption_range.target_price.unit) " *
                     "across scenarios: the quote does not " *
                     "identify the convention, and the target " *
                     "range is assumption, not solver error")
    end
    fulls = filter(s -> s.price_convention == :full, cs.scenarios)
    for a in fulls, b in fulls
        if a.first_payment == b.first_payment &&
           a.daycount != b.daycount &&
           a.full_price == b.full_price &&
           abs(a.implied_yield - b.implied_yield) <= 1e-12 &&
           a.accrued != b.accrued
            push!(notes, "under an assumed full-price convention " *
                         "the day count moves accrued and clean " *
                         "price but cannot move the full price " *
                         "or the implied yield: those outputs " *
                         "do not identify the day count")
            break
        end
    end
    push!(notes, "all effects are conditional on the assumed " *
                 "scenario; no priors are attached and the " *
                 "range across scenarios is not a confidence " *
                 "interval")
    return notes
end

"""
    sensitivity_table(cs) -> String

The sensitivity table with units: one row per assumed scenario
(accrued, full and clean price, implied yield, modified duration,
DV01, and calibration residual, fitted zero and target price/DV01
when computed), followed by the error budget split between
numerical tolerance and the assumption-driven range.
"""
function sensitivity_table(cs::ConventionSensitivity)
    st = cs.source
    budget = error_budget(cs)
    lines = String[]
    push!(lines, "convention sensitivity for $(st.terms.name): " *
                 "quoted $(st.quoted_price) at settlement " *
                 "$(st.settlement)" *
                 (isempty(st.source) ? "" : " ($(st.source))"))
    push!(lines, "every row is an assumed scenario, conditional " *
                 "on its stated conventions; no row is market " *
                 "data and the range across rows is not a " *
                 "confidence interval")
    push!(lines, "units: prices and accrued in " *
                 "$(budget.assumption_range.full_price.unit); " *
                 "implied yield and fitted zero in basis " *
                 "points; duration in years; DV01 in " *
                 "$(budget.assumption_range.dv01.unit); " *
                 "residuals in " *
                 "$(budget.assumption_range.full_price.unit)")
    header = rpad("assumed scenario", 92) *
             rpad("accrued", 10) * rpad("full", 10) *
             rpad("clean", 10) * rpad("yield bp", 11) *
             rpad("duration", 10) * rpad("dv01", 10)
    has_cal = any(s -> isfinite(s.calibration_residual),
                  cs.scenarios)
    has_target = any(s -> isfinite(s.target_price), cs.scenarios)
    has_cal && (header *= rpad("cal resid", 12) *
                          rpad("zero bp", 10))
    has_target && (header *= rpad("target", 10) *
                             rpad("target dv01", 12))
    push!(lines, header)
    fmt(x, d=4) = isfinite(x) ?
                  string(round(x; digits=d)) : "n/a"
    for s in cs.scenarios
        row = rpad(s.label, 92) *
              rpad(fmt(s.accrued), 10) * rpad(fmt(s.full_price), 10) *
              rpad(fmt(s.clean_price), 10) *
              rpad(fmt(s.implied_yield * 1e4, 2), 11) *
              rpad(fmt(s.modified_duration), 10) *
              rpad(fmt(s.dv01, 6), 10)
        has_cal && (row *= rpad(fmt(s.calibration_residual, 10), 12) *
                           rpad(fmt(s.zero_at_maturity * 1e4, 2), 10))
        has_target && (row *= rpad(fmt(s.target_price), 10) *
                              rpad(fmt(s.target_dv01, 6), 12))
        push!(lines, row)
    end
    push!(lines, "numerical tolerance (largest solver or " *
                 "calibration residual): " *
                 "$(budget.numerical_tolerance) " *
                 "$(budget.numerical_unit)")
    push!(lines, "assumption-driven ranges across the " *
                 "$(length(cs.scenarios)) assumed scenarios:")
    for (name, r) in pairs(budget.assumption_range)
        isfinite(r.spread) || continue
        push!(lines, "  $(name): $(round(r.min; digits=4)) to " *
                     "$(round(r.max; digits=4)) $(r.unit) " *
                     "(spread $(round(r.spread; digits=4)))")
    end
    for note in identifiability_notes(cs)
        push!(lines, "note: $(note)")
    end
    return join(lines, "\n")
end
