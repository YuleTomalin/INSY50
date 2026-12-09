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
    -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()'

# Where analysis CSV files live (outside wwwroot, so never public).
# NOTE: on Render's free tier this disk is wiped on every deploy/restart; attach a persistent disk to keep files.
ENV GAIA_DATA_DIR=/tmp/data
ENV GAIA_DEP_DIR=/app/dep

# Keep .NET lean inside a small container (512 MB total is shared with Julia):
# no background GC threads/heaps, and collect more eagerly.
ENV DOTNET_gcConcurrent=0
ENV DOTNET_GCConserveMemory=7
ENV DOTNET_TieredPGO=0
# small young-generation budget (16 MB): the default can grow to tens of MB per allocation burst
ENV DOTNET_GCgen0MaxBudget=0x1000000

COPY start.sh /app/start.sh
RUN sed -i 's/\r$//' /app/start.sh && chmod +x /app/start.sh

# (the listening port is set at runtime in start.sh from $PORT)

ENTRYPOINT ["/app/start.sh"]