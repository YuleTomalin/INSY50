"""
    Written by: yuto
    Description: File handling for GAIA. Pure functions only: nothing is read from disk when this file is loaded.
"""
module fhMod

using CSV, DataFrames, Dates

export getClientTime, getServerTime, getLatency, getCSV, getSteps
export getClientState, getServerState
export DATA_DIR, OUT_DIR

# Directories (resolved relative to this file, so they work from any working directory / in Docker)
const DATA_DIR = normpath(joinpath(@__DIR__, "..", "res", "data"))
const OUT_DIR  = normpath(joinpath(@__DIR__, "..", "res"))

# Seconds since midnight (SS.sss) from a Time/DateTime column
_secs(col) = Float64.(Dates.value.(Hour.(col))) .* 3600 .+
             Float64.(Dates.value.(Minute.(col))) .* 60 .+
             Float64.(Dates.value.(Second.(col))) .+
             Float64.(Dates.value.(Millisecond.(col))) ./ 1000

"Client initiation time (Tᵤ) in seconds since midnight, from column 3."
getClientTime(df::DataFrame) = _secs(df[:, 3])

"Server processing time (Tₛ) in seconds since midnight, from column 4."
getServerTime(df::DataFrame) = _secs(df[:, 4])

"""
    getLatency(df)

Server time minus client time, per transaction, in seconds.
Differences are wrapped into [-12h, +12h] so a transaction that crosses midnight
does not produce a bogus ±86400 s latency.

CAVEAT (cross-clock measurement): the two timestamps come from two different clocks.
A constant clock offset is harmless to the Kalman innovation (see kalmf.jl, the filter
starts from the first measurement), but clock DRIFT during the run is indistinguishable
from latency. State this as a limitation in the paper.
"""
function getLatency(df::DataFrame)
    d = getServerTime(df) .- getClientTime(df)
    d = ifelse.(d .< -43200.0, d .+ 86400.0, d)
    d = ifelse.(d .>  43200.0, d .- 86400.0, d)
    return d
end

"Seventh column (ClientDone) as a Bool vector."
getClientState(df::DataFrame) = Bool.(df[:, 7])

"Eighth column (ServerDone) as a Bool vector."
getServerState(df::DataFrame) = Bool.(df[:, 8])

"Sixth column (Step) as an Int32 vector."
getSteps(df::DataFrame) = Int32.(df[:, 6])

"Read a CSV into a DataFrame."
getCSV(path::AbstractString) = CSV.read(path, DataFrame)

end
