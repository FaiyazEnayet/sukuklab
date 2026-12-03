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
- `HaganWestMonotoneConvex`: the instantaneous forward rate is
  interpolated directly, bucket by bucket, after Hagan and West
  ("Interpolation Methods for Curve Construction", Applied
  Mathematical Finance 13(2), 2006). The forward on each bucket
  is either monotone or convex, its average over the bucket is
  exactly the bucket's discrete forward, and beyond the last
  pillar the forward at the last node continues unchanged.

The advanced challenger for the curve family comparison,
Hagan-West monotone-convex forward interpolation, is
`HaganWestMonotoneConvex` below: the instantaneous forward rate
is interpolated directly, one bucket at a time, so the curve is
read through its forwards rather than through its zero rates or
its log discounts.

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
    HaganWestMonotoneConvex()

Hagan-West monotone-convex forward interpolation. On each bucket
between two nodes the instantaneous forward is built from the
bucket's discrete forward and the forwards at the two nodes, and
the log discount is the exact integral of that forward, so the
curve passes through every pillar.
"""
struct HaganWestMonotoneConvex <: InterpolationMethod end

"""
    interpolation_method(name::Symbol) -> InterpolationMethod

Resolve a method name to its method: `:linear_zero` gives
`LinearZeroRate()`, `:log_discount` gives `LinearLogDiscount()`,
`:hagan_west` gives `HaganWestMonotoneConvex()`. Any other name
is rejected.
"""
function interpolation_method(name::Symbol)
    name === :linear_zero && return LinearZeroRate()
    name === :log_discount && return LinearLogDiscount()
    name === :hagan_west && return HaganWestMonotoneConvex()
    throw(ArgumentError("unknown interpolation method: $name"))
end

"""
    method_name(method::InterpolationMethod) -> Symbol

The canonical name of a method: `:linear_zero`, `:log_discount`
or `:hagan_west`.
"""
method_name(::LinearZeroRate) = :linear_zero
method_name(::LinearLogDiscount) = :log_discount
method_name(::HaganWestMonotoneConvex) = :hagan_west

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
    instantaneous_forward_at(method, pillars, zeros, t) -> Float64

Instantaneous forward profit rate at year fraction `t` under
`method`: the derivative of `-log_discount_at(...)` at `t`. `t`
must not be negative; at `t = 0` the value is the limit from the
right. The result is negative when the curve implies it, and it
is reported rather than floored at zero. Under `LinearZeroRate`
the forward jumps at the pillars (the right-hand segment's slope
is used exactly at a pillar); under `LinearLogDiscount` it is
constant on each segment; under `HaganWestMonotoneConvex` it is
continuous everywhere.
"""
function instantaneous_forward_at(::LinearZeroRate, pillars, zeros,
                                  t::Real)
    t = float(t)
    t < 0 && throw(ArgumentError("t must not be negative"))
    _validate_interpolation_inputs(pillars, zeros)
    p, z = pillars, zeros
    t <= p[1] && return z[1]
    t >= p[end] && return z[end]
    i = searchsortedlast(p, t)
    w = (t - p[i]) / (p[i + 1] - p[i])
    r = z[i] * (1 - w) + z[i + 1] * w
    slope = (z[i + 1] - z[i]) / (p[i + 1] - p[i])
    return r + t * slope
end

function instantaneous_forward_at(::LinearLogDiscount, pillars, zeros,
                                  t::Real)
    t = float(t)
    t < 0 && throw(ArgumentError("t must not be negative"))
    _validate_interpolation_inputs(pillars, zeros)
    p = pillars
    ld = _pillar_log_discounts(p, zeros)
    # The forward is minus the slope of the log discount.
    t <= p[1] && return -ld[1] / p[1]
    if t >= p[end]
        return length(p) == 1 ? -ld[1] / p[1] :
            -(ld[end] - ld[end - 1]) / (p[end] - p[end - 1])
    end
    i = searchsortedlast(p, t)
    return -(ld[i + 1] - ld[i]) / (p[i + 1] - p[i])
end

# --- Hagan-West monotone-convex forward interpolation ---
#
# Hagan and West, "Interpolation Methods for Curve Construction",
# Applied Mathematical Finance 13(2), 2006. The construction, in
# the paper's own terms:
#
# - Nodes are the anchor (time 0, log discount exactly 0) and the
#   pillars. The discrete forward on bucket i, the interval from
#   node i-1 to node i, is the average forward over that bucket:
#   d_i = (ld_{i-1} - ld_i) / (t_i - t_{i-1}).
# - The instantaneous forward at interior node i is the
#   interval-weighted average of the two neighbouring discrete
#   forwards; at the ends, f_0 = d_1 - (f_1 - d_1) / 2 and
#   f_n = d_n - (f_{n-1} - d_n) / 2. With a single pillar the
#   forward is constant at the one discrete forward.
# - On bucket i write g(x) = f(t) - d_i with x the position in
#   the bucket from 0 to 1. The base quadratic,
#   g(x) = g_{i-1} (1 - 4x + 3x^2) + g_i (-2x + 3x^2), integrates
#   to exactly 0 over the bucket, so the average forward over the
#   bucket is d_i and the curve passes through every pillar.
# - Where the base quadratic would leave the range the neighbours
#   set, it is replaced on part of the bucket by a flat section,
#   sized so the integral stays 0: when one end is more than
#   twice as far from the average as the other (the steep case)
#   the curve stays flat at the near end then rises; when one end
#   is less than half as far (the shallow case) it curves first
#   then stays flat at the far end; when both ends sit on the
#   same side of the average the curve dips to one common level
#   in between and comes back. On every bucket the forward is
#   therefore monotone or convex, never overshooting, and the
#   integral condition is preserved exactly in every case.
#
# No positivity collar is applied anywhere: a bucket whose
# discrete forward is negative keeps a negative forward, as the
# library's negative-rate fixtures require.

struct _HaganWestBucket
    start::Float64
    width::Float64
    discrete::Float64
    g0::Float64
    g1::Float64
    region::Symbol
    eta::Float64
    a::Float64
end

const _HW_TINY = 1e-12

function _hagan_west_classify(g0, g1)
    # Both ends on the same side of the bucket average: the
    # forward dips to one common level in between and comes back.
    if (g0 >= 0 && g1 >= 0) || (g0 <= 0 && g1 <= 0)
        s = g0 + g1
        abs(s) < _HW_TINY && return (:quadratic, 0.0, 0.0)
        eta = g1 / s
        (_HW_TINY < eta < 1 - _HW_TINY) ||
            return (:quadratic, 0.0, 0.0)
        return (:bowl, eta, -g0 * g1 / s)
    end
    # Opposite signs from here on, so g1 - g0 cannot vanish.
    span = g1 - g0
    abs(span) < _HW_TINY && return (:quadratic, 0.0, 0.0)
    # Steep: the far end is more than twice as far from the
    # average as the near end. Flat at the near end, then a
    # rising quadratic to the far end.
    steep = g0 < 0 ? g1 > -2 * g0 : g1 < -2 * g0
    if steep
        eta = (g1 + 2 * g0) / span
        (_HW_TINY < eta < 1 - _HW_TINY) &&
            return (:flat_then_curve, eta, 0.0)
        return (:quadratic, 0.0, 0.0)
    end
    # Shallow: the far end is less than half as far from the
    # average as the near end. Curve first, then flat at the
    # far end.
    shallow = g0 > 0 ? (-g0 / 2 < g1 < 0) : (0 < g1 < -g0 / 2)
    if shallow
        eta = 3 * g1 / span
        (_HW_TINY < eta < 1 - _HW_TINY) &&
            return (:curve_then_flat, eta, 0.0)
        return (:quadratic, 0.0, 0.0)
    end
    # Middle band: the base quadratic is already monotone.
    return (:quadratic, 0.0, 0.0)
end

function _hagan_west_buckets(pillars, zeros)
    p = pillars
    ld = _pillar_log_discounts(p, zeros)
    n = length(p)
    discrete = Vector{Float64}(undef, n)
    for i in 1:n
        t_prev = i == 1 ? 0.0 : p[i - 1]
        ld_prev = i == 1 ? 0.0 : ld[i - 1]
        discrete[i] = (ld_prev - ld[i]) / (p[i] - t_prev)
    end
    node = Vector{Float64}(undef, n + 1)
    if n == 1
        node[1] = discrete[1]
        node[2] = discrete[1]
    else
        for i in 1:(n - 1)
            t_prev = i == 1 ? 0.0 : p[i - 1]
            span = p[i + 1] - t_prev
            node[i + 1] = ((p[i] - t_prev) / span) * discrete[i + 1] +
                          ((p[i + 1] - p[i]) / span) * discrete[i]
        end
        node[1] = discrete[1] - (node[2] - discrete[1]) / 2
        node[n + 1] = discrete[n] - (node[n] - discrete[n]) / 2
    end
    buckets = Vector{_HaganWestBucket}(undef, n)
    for i in 1:n
        t_prev = i == 1 ? 0.0 : p[i - 1]
        g0 = node[i] - discrete[i]
        g1 = node[i + 1] - discrete[i]
        region, eta, a = _hagan_west_classify(g0, g1)
        buckets[i] = _HaganWestBucket(t_prev, p[i] - t_prev,
                                      discrete[i], g0, g1,
                                      region, eta, a)
    end
    return buckets, node, ld
end

# Deviation of the instantaneous forward from the bucket average,
# g(x) = f(t) - d, at position x in [0, 1] along the bucket.
function _hw_g(b::_HaganWestBucket, x::Float64)
    if b.region === :quadratic
        return b.g0 * (1 - 4 * x + 3 * x * x) +
               b.g1 * (-2 * x + 3 * x * x)
    elseif b.region === :flat_then_curve
        x <= b.eta && return b.g0
        u = (x - b.eta) / (1 - b.eta)
        return b.g0 + (b.g1 - b.g0) * u * u
    elseif b.region === :curve_then_flat
        x >= b.eta && return b.g1
        u = (b.eta - x) / b.eta
        return b.g1 + (b.g0 - b.g1) * u * u
    else
        if x <= b.eta
            u = (b.eta - x) / b.eta
            return b.a + (b.g0 - b.a) * u * u
        else
            u = (x - b.eta) / (1 - b.eta)
            return b.a + (b.g1 - b.a) * u * u
        end
    end
end

# Integral of g from the start of the bucket to position x.
# Closed form in every region, so the pillar values come out
# exact rather than quadrature-approximate.
function _hw_G(b::_HaganWestBucket, x::Float64)
    if b.region === :quadratic
        return b.g0 * (x - 2 * x * x + x * x * x) +
               b.g1 * (-x * x + x * x * x)
    elseif b.region === :flat_then_curve
        x <= b.eta && return b.g0 * x
        d = x - b.eta
        return b.g0 * x +
               (b.g1 - b.g0) * d * d * d /
               (3 * (1 - b.eta) * (1 - b.eta))
    elseif b.region === :curve_then_flat
        if x <= b.eta
            u = (b.eta - x) / b.eta
            return b.g1 * x + (b.g0 - b.g1) * b.eta / 3 * (1 - u^3)
        else
            g_eta = b.g1 * b.eta + (b.g0 - b.g1) * b.eta / 3
            return g_eta + b.g1 * (x - b.eta)
        end
    else
        if x <= b.eta
            u = (b.eta - x) / b.eta
            return b.a * x + (b.g0 - b.a) * b.eta / 3 * (1 - u^3)
        else
            g_eta = b.a * b.eta + (b.g0 - b.a) * b.eta / 3
            d = x - b.eta
            return g_eta + b.a * d +
                   (b.g1 - b.a) * d * d * d /
                   (3 * (1 - b.eta) * (1 - b.eta))
        end
    end
end

function log_discount_at(::HaganWestMonotoneConvex, pillars, zeros,
                         t::Real)
    t = float(t)
    t < 0 && throw(ArgumentError("t must not be negative"))
    t == 0 && return 0.0
    _validate_interpolation_inputs(pillars, zeros)
    p = pillars
    buckets, node, ld = _hagan_west_buckets(p, zeros)
    if t >= p[end]
        terminal = node[end]
        return ld[end] - terminal * (t - p[end])
    end
    i = searchsortedlast(p, t) + 1
    b = buckets[i]
    x = (t - b.start) / b.width
    ld_before = i == 1 ? 0.0 : ld[i - 1]
    return ld_before - b.width * (b.discrete * x + _hw_G(b, x))
end

function instantaneous_forward_at(::HaganWestMonotoneConvex, pillars,
                                  zeros, t::Real)
    t = float(t)
    t < 0 && throw(ArgumentError("t must not be negative"))
    _validate_interpolation_inputs(pillars, zeros)
    p = pillars
    buckets, node, ld = _hagan_west_buckets(p, zeros)
    t >= p[end] && return node[end]
    i = searchsortedlast(p, t) + 1
    b = buckets[i]
    x = (t - b.start) / b.width
    return b.discrete + _hw_g(b, x)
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
