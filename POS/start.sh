#!/bin/sh
# Starts the ASP.NET site. Julia is started per analysis by the site (GAIA_JULIA_MODE=process, the default),
# so it uses no memory while idle. Set GAIA_JULIA_MODE=server to keep a resident Julia API instead.
mkdir -p "$GAIA_DATA_DIR"

# Bind to whatever port the host provides at RUNTIME (Render, Vercel, ...). Default 10000 (Render's default).
export ASPNETCORE_URLS="http://0.0.0.0:${PORT:-10000}"

if [ "${GAIA_JULIA_MODE:-process}" = "server" ]; then
  julia --project=/app/dep --threads=1 --heap-size-hint=200M /app/dep/main.jl serve &
fi
exec dotnet pos.Web.dll
