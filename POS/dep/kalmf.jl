"""
    Written by: yuto
    Created At: 2026年(令和8)10月12日
    Description: Main algorithm of GAIA, the Kalman Filter. This filter singles out needed data and outputs the Standardized innovation.
"""

module kfMod
# Using
using StatsPlots, KalmanFilters, Dates, DataFrames, InteractiveUtils

# Includes
include("fh.jl")

# Functions
using .fhMod
export df, std_innov

#==========#

measurements = Float64[] # zₜ
estimates = Float64[] # xₜ
std_innov = Float64[]

df = getCSV(dir, DataFrame)

function kalmf(df::DataFrame, estimates::Vector{Float64}, std_innov::Vector{Float64})
    # MAIN DEFINITIONS (ARBITRARY DATA, NEEDS TO BE A SCALAR AND NOT A VECTOR)
    F::Float32 = 1.0         # state-transaction matrix (1x1); F = [1] since no changes in state
    H::Float32 = 1.0         # measurement matrix (1x1) ; H = [1] since there is a direct measurement of the state
    Q::Float32 = 0.1         # var(q)
    R::Float32 = 0.5         # var(w) or var(measurements)
    x_init::Float32 = 1.0    # init est
    p_init::Float32 = 1.0    # init cov(xₜ₋₁)
    
    C_df = getClientTime(df)
    S_df = getServerTime(df)
    for i in 1:size(C_df, 1) # using ClientTime dataframe as guide
        push!(measurements, S_df[i] - C_df[i])
    end


    let mu = measurement_update(
        x_init,
        p_init,
        measurements[1],
        H,
        R
    )

    push!(estimates, get_state(mu)[1])

    for z ∈ measurements[2:end]

        prediction = time_update( # Step 1 and 2 (xₜ₋₁ and pₜ₋₁)
            get_state(mu),
            get_covariance(mu),
            F,
            Q
        )

        xₜ₋₁ = get_state(prediction)
        pₜ₋₁ = get_covariance(prediction)

        ν = z .- (H .* xₜ₋₁)[1] # innovation

        S = (H .* pₜ₋₁ .* H')[1, 1] .+ R[1, 1] # innovation variance

        r = ν ./ sqrt(S) # standardized innovation

        push!(std_innov, r) # y2

        mu = measurement_update( # Steps 3 to 7 (νₜ -> Sₜ -> Kₜ -> x̂ₜ -> Pₜ)
            get_state(prediction),
            get_covariance(prediction),
            z,
            H,
            R
        )

        push!(estimates, get_state(mu)[1])
    end
    end ## let ... end 

    return estimates, std_innov
end

end # module