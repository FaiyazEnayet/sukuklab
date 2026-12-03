"""
Method-aware curve models.

`CurveModel` is a zero curve plus the interpolation method that
reads it: the same pillars priced through `LinearZeroRate` and
through `LinearLogDiscount` are two different models, and they
agree exactly at the pillars and diverge between and beyond them.
Making the method part of the model is the point of the curve
family comparison: the comparison in part 2 prices the same
instruments and the same off-pillar tenors under each method of
one model, instead of converting between separate curve types.

Conventions are the same as `ZeroCurve`: the discount factor at
the anchor is exactly 1, the zero rate at t = 0 is undefined, and
interpolated forwards are reported as they come out, negative
values included. A `CurveModel` built from a `ZeroCurve` carries
that curve's pillars and zeros unchanged.
"""

using Dates

"""
    CurveModel(anchor, pillars, zeros, method)
    CurveModel(curve::ZeroCurve, method)
    CurveModel(anchor, pillars, zeros, method::Symbol)

A zero curve read through one interpolation method. `method` is
an `InterpolationMethod`, or one of the symbols accepted by
`interpolation_method` (`:linear_zero`, `:log_discount`,
`:hagan_west`).
"""
struct CurveModel{M<:InterpolationMethod}
    anchor::Date
    pillars::Vector{Float64}
    zeros::Vector{Float64}
    method::M

    function CurveModel{M}(anchor::Date, pillars::Vector{Float64},
                           zeros::Vector{Float64}, method::M) where
            {M<:InterpolationMethod}
        _validate_interpolation_inputs(pillars, zeros)
        return new{M}(anchor, pillars, zeros, method)
    end
end

function CurveModel(anchor::Date, pillars::Vector{Float64},
                    zeros::Vector{Float64},
                    method::InterpolationMethod)
    return CurveModel{typeof(method)}(anchor, pillars, zeros, method)
end

function CurveModel(anchor::Date, pillars::Vector{Float64},
                    zeros::Vector{Float64}, method::Symbol)
    return CurveModel(anchor, pillars, zeros, interpolation_method(method))
end

function CurveModel(curve::ZeroCurve, method::InterpolationMethod)
    return CurveModel(curve.anchor, copy(curve.pillars),
                      copy(curve.zeros), method)
end

function CurveModel(curve::ZeroCurve, method::Symbol)
    return CurveModel(curve, interpolation_method(method))
end

"""
    interpolation_family(model) -> Symbol

The canonical name of the model's interpolation method
(`:linear_zero`, `:log_discount` or `:hagan_west`).
"""
interpolation_family(model::CurveModel) = method_name(model.method)

"""
    discount(model, t) / discount(model, date)

Discount factor: `exp(-r(t) * t)` under the model's method. At
`t = 0` (the anchor date) the factor is exactly 1. With a `Date`,
the year fraction is measured from the model anchor with
Actual/365.
"""
function discount(model::CurveModel, t::Real)
    return discount_factor_at(model.method, model.pillars, model.zeros, t)
end

function discount(model::CurveModel, d::Date)
    return discount(model, yearfrac(model.anchor, d, :actual_365))
end

"""
    zero_rate(model, t)

Continuously compounded zero rate at year fraction `t` under the
model's method. `t` must be positive.
"""
function zero_rate(model::CurveModel, t::Real)
    return zero_rate_at(model.method, model.pillars, model.zeros, t)
end

"""
    forward_rate(model, t1, t2)

Continuously compounded forward profit rate between year fractions
`t1` and `t2` under the model's method. The result is negative
when the curve falls steeply enough between the two times; that is
the interpolation speaking, and it is reported rather than floored
at zero.
"""
function forward_rate(model::CurveModel, t1::Real, t2::Real)
    return forward_rate_at(model.method, model.pillars, model.zeros,
                           t1, t2)
end

"""
    instantaneous_forward(model, t)

Instantaneous forward profit rate at year fraction `t` under the
model's method: the derivative of the log discount at `t`. `t`
must not be negative; at `t = 0` the value is the limit from the
right. Under `HaganWestMonotoneConvex` this is the interpolated
forward itself, continuous everywhere; under `LinearZeroRate` it
jumps at the pillars.
"""
function instantaneous_forward(model::CurveModel, t::Real)
    return instantaneous_forward_at(model.method, model.pillars,
                                    model.zeros, t)
end

"""
    sample_curve(model, times) -> NamedTuple

Baseline capture for one model: the discount factor and zero rate
at each of `times` (year fractions, each positive), returned as
`(times, discounts, zero_rates)`. The values are the model read at
those times, nothing more; part 2 compares these samples across
methods on the same times.
"""
function sample_curve(model::CurveModel, times)
    ts = Float64[float(t) for t in times]
    all(t -> t > 0, ts) ||
        throw(ArgumentError("sample times must be positive"))
    return (times=ts,
            discounts=[discount(model, t) for t in ts],
            zero_rates=[zero_rate(model, t) for t in ts])
end

"""
    forward_range(model, times) -> NamedTuple

Sampled forward-rate range for one model: the minimum and maximum
forward rate over consecutive points of `times` (year fractions,
sorted, at least two), plus whether any sampled forward is
negative. The range is a diagnostic of the forward curve the
method implies, not a bound on it.
"""
function forward_range(model::CurveModel, times)
    ts = sort(unique(Float64[float(t) for t in times]))
    length(ts) >= 2 ||
        throw(ArgumentError("forward range needs at least two times"))
    all(t -> t > 0, ts) ||
        throw(ArgumentError("sample times must be positive"))
    fwds = [forward_rate(model, ts[i], ts[i + 1])
            for i in 1:(length(ts) - 1)]
    return (min_forward=minimum(fwds), max_forward=maximum(fwds),
            has_negative_forward=minimum(fwds) < 0)
end

"""
    compare_curve_families(curve, instruments; methods, forward_times,
                           smoothness_grid, reference_years,
                           reference_rate, face) -> NamedTuple

The full curve family comparison for one fitted curve: the same
instruments and the same off-pillar tenors priced under every
method, on the same fixtures. `curve` is the fitted `ZeroCurve`;
`instruments` is a vector of `(cashflows, quoted_price)` pairs in
the `bootstrap` form, and may be empty. `methods` defaults to all
three (`:linear_zero`, `:log_discount`, `:hagan_west`) and must
include `:linear_zero`, which is the baseline every price shift
is measured against.

The result carries, per method, the largest absolute and relative
repricing residual over the instruments (NaN when there are no
instruments), the minimum and maximum instantaneous forward over
`forward_times` and whether any sampled forward is negative, the
first and second derivative smoothness diagnostics of the
instantaneous forward over `smoothness_grid` (largest absolute
central-difference first and second derivatives, plus the total
variation of the forward), and the reference bullet prices at
`reference_years` years (annual bullet at `reference_rate` on
`face`, priced through the method) with their shifts against the
baseline. It also carries one row per instrument with the quoted
price, the price under each method and the shift against the
baseline, and the runtime and allocations of the comparison run
itself (measured after a warmup pass).

Defaults: `forward_times` is the pillars with their midpoints
plus 2, 5 and 10 years; `smoothness_grid` runs from 0.02 years to
10 years (or the last pillar, whichever is later) in 0.02 year
steps; `reference_years` is `(5, 10)`, `reference_rate` 0.04,
`face` 100.0.
"""
function compare_curve_families(curve::ZeroCurve,
                                instruments::AbstractVector;
                                methods=(:linear_zero, :log_discount,
                                         :hagan_west),
                                forward_times=nothing,
                                smoothness_grid=nothing,
                                reference_years=(5, 10),
                                reference_rate=0.04,
                                face=100.0)
    meths = Symbol[Symbol(m) for m in methods]
    isempty(meths) &&
        throw(ArgumentError("compare needs at least one method"))
    :linear_zero in meths || throw(ArgumentError(
        "compare needs :linear_zero as the baseline"))
    models = [CurveModel(curve, m) for m in meths]
    baseline_idx = findfirst(==(Symbol(:linear_zero)), meths)
    pts = Float64[curve.pillars...]
    for i in 1:(length(curve.pillars) - 1)
        push!(pts, (curve.pillars[i] + curve.pillars[i + 1]) / 2)
    end
    append!(pts, (2.0, 5.0, 10.0))
    fwd_times = forward_times === nothing ? sort(unique(pts)) :
        sort(unique(Float64[float(t) for t in forward_times]))
    all(t -> t > 0, fwd_times) ||
        throw(ArgumentError("forward times must be positive"))
    grid = smoothness_grid === nothing ?
        collect(0.02:0.02:max(10.0, curve.pillars[end])) :
        sort(unique(Float64[float(t) for t in smoothness_grid]))
    length(grid) >= 3 ||
        throw(ArgumentError("smoothness grid needs at least 3 points"))
    all(t -> t > 0, grid) ||
        throw(ArgumentError("smoothness times must be positive"))
    ref_years = Int[Int(y) for y in reference_years]
    all(y -> y >= 1, ref_years) ||
        throw(ArgumentError("reference years must be positive"))

    function bullet_price(model, years)
        total = 0.0
        for k in 1:years
            amount = k == years ? face * (1 + reference_rate) :
                     face * reference_rate
            total += amount * discount(model, float(k))
        end
        return total
    end

    function run()
        rows = NamedTuple[]
        inst_rows = NamedTuple[]
        prices = Vector{Vector{Float64}}()
        for (cfs, quoted) in instruments
            row_prices = [sum(cf.amount * discount(model, cf.date)
                              for cf in cfs) for model in models]
            push!(prices, row_prices)
            push!(inst_rows, (quoted=Float64(quoted),
                              prices=row_prices,
                              shifts=[p - row_prices[baseline_idx]
                                      for p in row_prices]))
        end
        for (mi, model) in enumerate(models)
            if isempty(instruments)
                max_abs = NaN
                max_rel = NaN
            else
                abs_res = [abs(prices[j][mi] - inst_rows[j].quoted)
                           for j in eachindex(inst_rows)]
                rel_res = [abs_res[j] / abs(inst_rows[j].quoted)
                           for j in eachindex(inst_rows)]
                max_abs = maximum(abs_res)
                max_rel = maximum(rel_res)
            end
            fvals = [instantaneous_forward(model, t) for t in fwd_times]
            gvals = [instantaneous_forward(model, t) for t in grid]
            h = grid[2] - grid[1]
            first = Vector{Float64}(undef, length(grid))
            second = Vector{Float64}(undef, length(grid))
            for i in eachindex(grid)
                if i == 1
                    first[i] = (gvals[2] - gvals[1]) / h
                    second[i] = (gvals[3] - 2 * gvals[2] + gvals[1]) /
                                (h * h)
                elseif i == length(grid)
                    first[i] = (gvals[end] - gvals[end - 1]) / h
                    second[i] = (gvals[end] - 2 * gvals[end - 1] +
                                 gvals[end - 2]) / (h * h)
                else
                    first[i] = (gvals[i + 1] - gvals[i - 1]) / (2 * h)
                    second[i] = (gvals[i + 1] - 2 * gvals[i] +
                                 gvals[i - 1]) / (h * h)
                end
            end
            ref_prices = [bullet_price(model, y) for y in ref_years]
            push!(rows, (method=meths[mi],
                         max_abs_residual=max_abs,
                         max_rel_residual=max_rel,
                         min_forward=minimum(fvals),
                         max_forward=maximum(fvals),
                         has_negative_forward=minimum(fvals) < 0,
                         max_abs_first_derivative=maximum(abs.(first)),
                         max_abs_second_derivative=maximum(abs.(second)),
                         forward_total_variation=sum(abs.(diff(gvals))),
                         reference_prices=ref_prices))
        end
        base_prices = rows[baseline_idx].reference_prices
        for (mi, row) in enumerate(rows)
            rows[mi] = merge(row,
                             (reference_shifts=[p - base_prices[j]
                                               for (j, p) in
                                               enumerate(row.reference_prices)],))
        end
        return (rows=rows, instruments=inst_rows)
    end

    run()
    bytes = @allocated run()
    t0 = time_ns()
    out = run()
    seconds = (time_ns() - t0) / 1e9
    return (methods=meths, baseline=:linear_zero,
            reference_years=ref_years, reference_rate=reference_rate,
            face=face, rows=out.rows, instruments=out.instruments,
            seconds=seconds, bytes=bytes)
end

_fmt_number(x) = isnan(x) ? "n/a" : string(round(x, digits=6))
_fmt_fixed(x, digits) =
    isnan(x) ? "n/a" : string(round(x, digits=digits))

"""
    curve_family_report_text(result) -> String

Readable text rendering of a `compare_curve_families` result:
one line per method with the repricing residuals, the forward
extrema, the smoothness diagnostics and the reference prices with
their shifts against the linear-zero baseline, then one line per
instrument with the quoted price and the price under each method.
The text is generated from the result, never pasted.
"""
function curve_family_report_text(result)
    lines = String[]
    push!(lines, "Curve family comparison")
    push!(lines, "Baseline: linear_zero")
    push!(lines, "Methods: " * join(string.(result.methods), ", "))
    push!(lines, "Reference bullets: " *
            join(string.(result.reference_years), "y, ") *
            "y at $(result.reference_rate) on $(result.face) face")
    push!(lines, "")
    header = rpad("method", 12) * " " *
             rpad("max|resid|", 12) * " " *
             rpad("min fwd", 10) * " " *
             rpad("max fwd", 10) * " " *
             rpad("max|f'|", 10) * " " *
             rpad("max|f''|", 10) * " " *
             rpad("TV fwd", 10) * " " *
             rpad("ref prices", 22) * " " *
             rpad("ref shifts", 22)
    push!(lines, header)
    for row in result.rows
        push!(lines,
              rpad(string(row.method), 12) * " " *
              rpad(_fmt_number(row.max_abs_residual), 12) * " " *
              rpad(_fmt_fixed(row.min_forward, 6), 10) * " " *
              rpad(_fmt_fixed(row.max_forward, 6), 10) * " " *
              rpad(_fmt_fixed(row.max_abs_first_derivative, 4), 10) * " " *
              rpad(_fmt_fixed(row.max_abs_second_derivative, 4), 10) * " " *
              rpad(_fmt_fixed(row.forward_total_variation, 4), 10) * " " *
              rpad(join(_fmt_fixed.(row.reference_prices, 4), ", "), 22) * " " *
              rpad(join(_fmt_fixed.(row.reference_shifts, 4), ", "), 22))
    end
    push!(lines, "")
    if isempty(result.instruments)
        push!(lines, "Instruments: none")
    else
        push!(lines, "Instruments (quoted, then price under each " *
                "method, then shift against linear_zero):")
        for (j, inst) in enumerate(result.instruments)
            push!(lines, "  $j. quoted $(_fmt_fixed(inst.quoted, 4)): " *
                    "prices " *
                    join(_fmt_fixed.(inst.prices, 4), ", ") *
                    "; shifts " *
                    join(_fmt_fixed.(inst.shifts, 4), ", "))
        end
    end
    push!(lines, "")
    push!(lines, "Comparison runtime: $(_fmt_fixed(result.seconds, 6)) " *
            "seconds, $(result.bytes) bytes allocated")
    return join(lines, "\n") * "\n"
end
