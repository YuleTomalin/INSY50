"""
    Written by: yuto
    Description: Desynchronization checker for GAIA. Given the client state and server state per transaction step.
"""
module desMod

export sdi, sdi_causal

"""
    sdi(ClientState, ServerState) -> Vector{Int}

State Divergence Indicator, D(t) = 1[Ĉ(t) ≠ Ŝ(t)]  (exclusive OR).

     Ĉ | Ŝ | D
     1 | 1 | 0
     0 | 0 | 0
     1 | 0 | 1
     0 | 1 | 1

This now matches the written definition. (The old code computed ¬Ĉ ∧ Ŝ, which ignores the
case Ĉ=1, Ŝ=0 and therefore contradicted the definition.)
"""
function sdi(ClientState::AbstractVector{Bool}, ServerState::AbstractVector{Bool})
    length(ClientState) == length(ServerState) || error("State vectors must have the same length.")
    return Int.(xor.(ClientState, ServerState))
end

"""
    sdi_causal(ClientState, ServerState)

Alternative (NOT the default): only the causally impossible case is divergent, the server finished (Ŝ=1)
while the client has not (Ĉ=0). Ĉ=1, Ŝ=0 is treated as "server still processing". This is the old behaviour
(¬Ĉ ∧ Ŝ), kept only for comparison.
"""
function sdi_causal(ClientState::AbstractVector{Bool}, ServerState::AbstractVector{Bool})
    length(ClientState) == length(ServerState) || error("State vectors must have the same length.")
    return Int.((.!ClientState) .& ServerState)
end

end
