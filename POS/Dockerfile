# .NET SDK for building ASP.NET
FROM mcr.microsoft.com/dotnet/sdk:11.0 AS build

WORKDIR /app

COPY site/ ./site/

RUN dotnet publish ./site/src/pos.Web/pos.Web.csproj \
    -c Release \
    -o /publish

# Runtime environment
FROM mcr.microsoft.com/dotnet/aspnet:11.0 AS runtime

WORKDIR /app

# Install Julia
ARG JULIA_VERSION=1.12.0

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
    wget \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

RUN wget -q \
    https://julialang-s3.julialang.org/bin/linux/x64/1.12/julia-1.12.0-linux-x86_64.tar.gz \
    -O /tmp/julia.tar.gz && \
    tar -xzf /tmp/julia.tar.gz -C /opt && \
    ln -s /opt/julia-1.12.0/bin/julia /usr/local/bin/julia && \
    rm /tmp/julia.tar.gz

# Copy ASP.NET application
COPY --from=build /publish/ .

# Copy Julia application
COPY dep/ /app/dep/

# Install Julia dependencies
RUN julia --project=/app/dep \
    -e 'using Pkg; Pkg.instantiate()'

# Where analysis CSV files and generated charts live (outside wwwroot, so never public).
# NOTE: on Render's free tier this disk is wiped on every deploy/restart; attach a persistent disk to keep files.
ENV GAIA_DATA_DIR=/app/data
ENV GAIA_OUT_DIR=/app/out

COPY start.sh /app/start.sh
RUN sed -i 's/\r$//' /app/start.sh && chmod +x /app/start.sh

ENV ASPNETCORE_URLS=http://+:${PORT:-10000}

ENTRYPOINT ["/app/start.sh"]