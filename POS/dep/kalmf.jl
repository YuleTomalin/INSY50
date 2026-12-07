"""
    Written by: yuto
    Description: Main algorithm of GAIA, a 1-D (scalar) Kalman filter over the latency series.
                 Outputs the standardized innovation.
"""
module kfMod

using ..fhMod
export kalmf, run_kalman

"""
    run_kalman(z; F=1.0, H=1.0, Q=0.1, R=0.5) -> (estimates, std_innov)

Scalar Kalman filter, a pure function (no global state, safe to call repeatedly / in batch).

Initialization is data-driven, NOT an artificial constant: x₁ = z₁ and P₁ = R.
Step 1 has no prediction, so its standardized innovation is defined as 0.0.
Both outputs have the same length as `z` (aligned with the transaction steps).

For k ≥ 2:
    x⁻ = F x,  P⁻ = F P F + Q
    ν = z - H x⁻               (innovation)
    S = H P⁻ H + R             (innovation variance)
    r = ν / √S                 (standardized innovation)
    K = P⁻ H / S,  x = x⁻ + K ν,  P = (1 - K H) P⁻
"""
function run_kalman(z::AbstractVector{<:Real}; F::Real=1.0, H::Real=1.0, Q::Real=0.1, R::Real=0.5)
    n = length(z)
    n >= 2 || error("Need at least 2 measurements, got $n.")
    est = Vector{Float64}(undef, n)
    si  = zeros(Float64, n)

    x = Float64(z[1])
    P = Float64(R)
    est[1] = x

    for k in 2:n
        xp = F * x
        Pp = F * P * F + Q
        ν  = z[k] - H * xp
        S  = H * Pp * H + R
        si[k] = ν / sqrt(S)
        K  = Pp * H / S
        x  = xp + K * ν
        P  = (1 - K * H) * Pp
        est[k] = x
    end
    return est, si
end

"Run the filter over the latency of a transaction DataFrame."
kalmf(df; kwargs...) = run_kalman(getLatency(df); kwargs...)

end # module
