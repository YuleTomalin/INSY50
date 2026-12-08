"""
    Written by: yuto
    Description: File handling for GAIA. Pure functions only: nothing is read from disk when this file is loaded.
"""
module fhMod

using CSV, DataFrames, Dates

export getClientTime, getServerTime, getLatency, getCSV, getSteps, getDateTimes
export getClientState, getServerState
export DATA_DIR, OUT_DIR

# Directories (resolved relative to this file, so they work from any working directory / in Docker)
# Both can be overridden with environment variables (the Docker image sets them; the C# site reads the same ones).
const DATA_DIR = normpath(get(ENV, "GAIA_DATA_DIR", joinpath(@__DIR__, "..", "res", "data")))
const OUT_DIR  = normpath(get(ENV, "GAIA_OUT_DIR",  joinpath(@__DIR__, "..", "res")))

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

const _DATE_FORMATS = (dateformat"yyyy-mm-dd", dateformat"m/d/yyyy", dateformat"yyyy/mm/dd", dateformat"dd-mm-yyyy")

# Accepts a Date, a DateTime, or a string in one of the common formats.
function _todate(x)
    x isa Date && return x
    x isa DateTime && return Date(x)
    str = strip(string(x))
    for f in _DATE_FORMATS
        try
            return Date(str, f)
        catch
        end
    end
    error("Unrecognised date value: '$str'")
end

"""
    getDateTimes(df)

Client initiation time (T_C) as a full DateTime: the Date column (5) plus the ClientTransTime column (3).
Used as the x-axis of every plot.
"""
getDateTimes(df::DataFrame) =
    DateTime.(_todate.(df[:, 5])) .+ Millisecond.(round.(Int, getClientTime(df) .* 1000))

"Seventh column (ClientDone) as a Bool vector."
getClientState(df::DataFrame) = Bool.(df[:, 7])

"Eighth column (ServerDone) as a Bool vector."
getServerState(df::DataFrame) = Bool.(df[:, 8])

"Sixth column (Step) as an Int32 vector."
getSteps(df::DataFrame) = Int32.(df[:, 6])

"Read a CSV into a DataFrame."
getCSV(path::AbstractString) = CSV.read(path, DataFrame)

end
