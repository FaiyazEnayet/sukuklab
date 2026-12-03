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
`interpolation_method` (`:linear_zero`, `:log_discount`).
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
(`:linear_zero` or `:log_discount`).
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
