"""
    Written by: yuto
    Created At: 2026年(令和8)11月25日
    Description: Server transaction file using Oxygen.jl. C# -> Julia, Julia -> C#.
"""

module servMod

# Dependencies
using Oxygen, HTTP

#==========#

@post "/request" function(req::HTTP.Request)

    # Deserialize incoming JSON
    data = json(req)

    # Temporary response for testing communication
    return Dict(
        "status" => "success",
        "message" => "Julia received the request.",
        "received_data" => data
    )

end

@get "/health" function()
    return Dict(
        "status" => "healthy",
        "service" => "GAIA Julia API"
    )
end

# Start Julia HTTP server
function start_server()
    println("Starting GAIA Julia API...")
    serve(host="127.0.0.1", port=5050)
end

end