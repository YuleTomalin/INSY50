#!/bin/sh
# Starts the Julia analysis service in the background, then the ASP.NET site in the foreground.
mkdir -p "$GAIA_DATA_DIR" "$GAIA_OUT_DIR"
julia --project=/app/dep /app/dep/main.jl serve &
exec dotnet pos.Web.dll
