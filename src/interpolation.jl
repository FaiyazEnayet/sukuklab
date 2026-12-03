"""
Interpolation methods for profit-rate curves.

A bootstrapped curve is only observed at its pillars. Between them,
and beyond the last one, the curve is whatever the interpolation
method says it is, and the method is part of the model, not a
property of a separate curve type. This file names the methods
explicitly and implements each one from first principles on the
pillar log discounts, with the anchor (time 0, log discount exactly
0) as the first node.

Two baseline methods live here:

- `LinearZeroRate`: zero rates linear between pillars, flat outside
  them. This is the long-standing `ZeroCurve` behaviour.
- `LinearLogDiscount`: log discount factors linear between pillars,
  so the forward rate is piecewise constant, one value per segment.
  Before the first pillar the segment runs from the anchor; beyond
  the last pillar the final segment's forward continues unchanged.

The advanced challenger for the curve family comparison,
Hagan-West monotone-convex forward interpolation, is not here yet:
it is the subject of part 2 of this work, and it will arrive as
another method in this same file, judged against these baselines
on the same fixtures.

No method constrains forwards to be positive. A steeply falling
segment of zero rates implies negative forwards over that segment,
and the methods report them as they come out.
"""

"""
    InterpolationMethod

Abstract supertype for curve interpolation methods. A method
answers one question: given pillar times and pillar zero rates,
what is the log discount factor at any time `t`?
"""
abstract type InterpolationMethod end

"""
    LinearZeroRate()

Zero rates linear between pillars, flat outside them.
"""
struct LinearZeroRate <: InterpolationMethod end

"""
    LinearLogDiscount()

Log discount factors linear between pillars (piecewise constant
forwards). The segment before the first pillar runs from the
anchor; beyond the last pillar the final segment's forward
continues unchanged.
"""
struct LinearLogDiscount <: InterpolationMethod end

"""
    interpolation_method(name::Symbol) -> InterpolationMethod

Resolve a method name to its method: `:linear_zero` gives
`LinearZeroRate()`, `:log_discount` gives `LinearLogDiscount()`.
Any other name is rejected.
"""
function interpolation_method(name::Symbol)
    name === :linear_zero && return LinearZeroRate()
    name === :log_discount && return LinearLogDiscount()
    throw(ArgumentError("unknown interpolation method: $name"))
end

"""
    method_name(method::InterpolationMethod) -> Symbol

The canonical name of a method: `:linear_zero` or `:log_discount`.
"""
method_name(::LinearZeroRate) = :linear_zero
method_name(::LinearLogDiscount) = :log_discount

# Shared validation for the pillar inputs of every method: the
# same rules as ZeroCurve (finite, positive, strictly increasing
# pillar times; finite zero rates).
function _validate_interpolation_inputs(pillars, zeros)
    length(pillars) == length(zeros) ||
        throw(ArgumentError("pillars and zeros must match in length"))
    isempty(pillars) && throw(ArgumentError("curve has no pillars"))
    all(isfinite, pillars) ||
        throw(ArgumentError("pillars must be finite year fractions"))
    all(p -> p > 0, pillars) ||
        throw(ArgumentError("pillars must be positive year fractions"))
    all(pillars[i] < pillars[i + 1] for i in 1:(length(pillars) - 1)) ||
        throw(ArgumentError("pillars must be strictly increasing"))
    all(isfinite, zeros) ||
        throw(ArgumentError("zero rates must be finite"))
    return nothing
end

# Log discount factors at the pillars, from the zero rates.
_pillar_log_discounts(pillars, zeros) = -zeros .* pillars

"""
    log_discount_at(method, pillars, zeros, t) -> Float64

Log discount factor at year fraction `t` under `method`. At `t = 0`
the value is exactly 0. `t` must not be negative.
"""
function log_discount_at(::LinearZeroRate, pillars, zeros, t::Real)
    t = float(t)
    t < 0 && throw(ArgumentError("t must not be negative"))
    t == 0 && return 0.0
    _validate_interpolation_inputs(pillars, zeros)
    p, z = pillars, zeros
    t <= p[1] && return -z[1] * t
    t >= p[end] && return -z[end] * t
    i = searchsortedlast(p, t)
    w = (t - p[i]) / (p[i + 1] - p[i])
    return -(z[i] * (1 - w) + z[i + 1] * w) * t
end

function log_discount_at(::LinearLogDiscount, pillars, zeros, t::Real)
    t = float(t)
    t < 0 && throw(ArgumentError("t must not be negative"))
    t == 0 && return 0.0
    _validate_interpolation_inputs(pillars, zeros)
    p = pillars
    ld = _pillar_log_discounts(p, zeros)
    t <= p[1] && return ld[1] * (t / p[1])
    if t >= p[end]
        slope = length(p) == 1 ? ld[1] / p[1] :
            (ld[end] - ld[end - 1]) / (p[end] - p[end - 1])
        return ld[end] + slope * (t - p[end])
    end
    i = searchsortedlast(p, t)
    w = (t - p[i]) / (p[i + 1] - p[i])
    return ld[i] * (1 - w) + ld[i + 1] * w
end

"""
    discount_factor_at(method, pillars, zeros, t) -> Float64

Discount factor at year fraction `t` under `method`:
`exp(log_discount_at(...))`. At `t = 0` the factor is exactly 1.
"""
function discount_factor_at(method::InterpolationMethod, pillars, zeros,
                            t::Real)
    t = float(t)
    t < 0 && throw(ArgumentError("t must not be negative"))
    t == 0 && return 1.0
    return exp(log_discount_at(method, pillars, zeros, t))
end

"""
    zero_rate_at(method, pillars, zeros, t) -> Float64

Continuously compounded zero rate at year fraction `t` under
`method`: `-log_discount_at(...) / t`. `t` must be positive: the
rate at t = 0 is not defined by the pillar set (the discount
factor there is defined instead, and is exactly 1).
"""
function zero_rate_at(method::InterpolationMethod, pillars, zeros, t::Real)
    t = float(t)
    t <= 0 && throw(ArgumentError("t must be positive"))
    return -log_discount_at(method, pillars, zeros, t) / t
end

"""
    forward_rate_at(method, pillars, zeros, t1, t2) -> Float64

Continuously compounded forward profit rate between year fractions
`t1` and `t2` under `method`, from the log discounts at the two
ends. The result is negative when the curve falls steeply enough
between the two times; that is the interpolation speaking, and it
is reported rather than floored at zero.
"""
function forward_rate_at(method::InterpolationMethod, pillars, zeros,
                         t1::Real, t2::Real)
    t1, t2 = float(t1), float(t2)
    0 < t1 < t2 || throw(ArgumentError("need 0 < t1 < t2"))
    ld1 = log_discount_at(method, pillars, zeros, t1)
    ld2 = log_discount_at(method, pillars, zeros, t2)
    return (ld1 - ld2) / (t2 - t1)
end
