"""
    Written by: yuto
    Description: Classification of each transaction for GAIA (charts are drawn in the browser, not in Julia).
"""
module clsMod

export classify_all, classifyTransaction, count_classes
export TransCond, NORMAL, LATENCY_ANOMALY, STATE_DESYNC, LATENCY_ASSOCIATED_DESYNC, THRESHOLD

const THRESHOLD = 3.97

@enum TransCond begin
    NORMAL = 0
    LATENCY_ANOMALY = 1
    STATE_DESYNC = 2
    LATENCY_ASSOCIATED_DESYNC = 3
end

"""
    classifyTransaction(s, sd; threshold)

  |s| > threshold, sd = 1  -> LATENCY_ASSOCIATED_DESYNC
  |s| > threshold, sd = 0  -> LATENCY_ANOMALY
  |s| ≤ threshold, sd = 1  -> STATE_DESYNC
  otherwise                -> NORMAL
"""
function classifyTransaction(s::Real, sd::Integer; threshold::Real=THRESHOLD)
    (sd == 0 || sd == 1) || error("Invalid SDI value: expected 0 or 1.")
    hi = abs(s) > threshold
    if hi && sd == 1
        return LATENCY_ASSOCIATED_DESYNC
    elseif hi
        return LATENCY_ANOMALY
    elseif sd == 1
        return STATE_DESYNC
    else
        return NORMAL
    end
end

"Count of every class (zero included)."
count_classes(conds::AbstractVector{TransCond}) = Dict(c => count(==(c), conds) for c in instances(TransCond))

"Classify every transaction. Returns (conditions, counts)."
function classify_all(SI::AbstractVector{<:Real}, SDI::AbstractVector{<:Integer}; threshold::Real=THRESHOLD)
    length(SI) == length(SDI) || error("Input vectors must have matching lengths.")
    conds = TransCond[classifyTransaction(s, d; threshold=threshold) for (s, d) in zip(SI, SDI)]
    return conds, count_classes(conds)
end

end # module
