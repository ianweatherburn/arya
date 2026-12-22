# syntax=docker/dockerfile:1
#
# Dockerfile for Arya
#
# Stages:
#   1) frontend - builds the Svelte SPA with Node/Vite into static files.
#   2) build    - uses the official Swift image to compile the Vapor app.
#   3) runtime  - slim image with the binary, libvips/librsvg, and the SPA.
#
# You do NOT need Swift, Node, or libvips installed on the host. Everything
# happens inside Docker. Build with:  docker compose build
#
# --- Caching strategy -------------------------------------------------------
# The expensive part of a build is compiling the Swift dependency graph
# (Vapor, NIO, AsyncHTTPClient, Crypto, ...), roughly 300s cold. That work is
# done in its own layer against a stub App target, so the artifacts live in an
# ordinary image layer rather than a BuildKit cache mount.
#
# This matters because `--mount=type=cache` contents are stored in BuildKit's
# cache store, which `docker system prune` clears and BuildKit's own GC evicts
# on a size/age policy. They also cannot be exported by `--cache-to`, so there
# is no way to preserve or back one up. An image layer, by contrast, is
# reused by ordinary layer caching and survives a builder prune.
#
# The dependency layer is invalidated only when Package.swift or
# Package.resolved changes. Editing anything under Sources/ rebuilds the App
# module alone.
#
# NOTE: do not add a `--mount=type=cache,target=/build/.build` to the final
# build step. It would mask the warmed .build directory from the layer below
# and reintroduce full recompiles. It buys nothing here anyway: `-c release`
# uses whole-module optimization, so any edit recompiles the whole App module
# regardless.

# ---------------------------------------------------------------------------
# Stage 1: frontend (Svelte SPA)
# ---------------------------------------------------------------------------
FROM node:22-slim AS frontend

WORKDIR /frontend

# Install from the lockfile so the dependency set is deterministic. Cached
# unless package.json or package-lock.json changes. The npm cache mount stops
# sharp from re-fetching its prebuilt binary on every rebuild of this layer.
COPY frontend/package.json frontend/package-lock.json ./
RUN --mount=type=cache,target=/root/.npm,sharing=locked \
    npm ci

# Build the SPA. Output lands in /frontend/dist.
COPY frontend/ ./
# The app version lives at the repo root; vite.config.js reads it from here.
COPY VERSION ./VERSION
RUN npm run build

# ---------------------------------------------------------------------------
# Stage 2: build (Vapor)
# ---------------------------------------------------------------------------
FROM swift:6.0-jammy AS build

WORKDIR /build

# --- Dependency warm-up layer ---
# Compile the full dependency graph against a stub App target. Package.resolved
# is copied if present (the trailing wildcard tolerates its absence); commit it
# so this layer resolves to a pinned dependency set rather than whatever the
# newest Vapor 4.x is on the day the layer rebuilds.
COPY Package.swift Package.resolve[d] ./
RUN --mount=type=cache,target=/root/.cache/org.swift.swiftpm,sharing=locked \
    mkdir -p Sources/App \
    && printf 'import Vapor\n@main struct Warmup { static func main() {} }\n' \
       > Sources/App/warmup.swift \
    && swift build -c release --product App \
    && rm -rf Sources

# --- App layer ---
# Everything above is already compiled, so only the App module is built here.
# The binary is copied to /staging for the runtime stage to pick up.
COPY Sources ./Sources
RUN swift build -c release --product App \
    && mkdir -p /staging \
    && cp "$(swift build -c release --show-bin-path)/App" /staging/App

# ---------------------------------------------------------------------------
# Stage 3: runtime
# ---------------------------------------------------------------------------
# The official -slim image already contains the Swift runtime libraries, so we
# do not need to copy *.so files manually from the build stage. We only add the
# extra OS packages this app needs (image tools, certs, gosu).
FROM swift:6.0-jammy-slim AS runtime

# Install runtime dependencies:
#   - libvips + librsvg for image conversion/flip (PHASE 3)
#   - ca-certificates for HTTPS calls to TMDB
#   - tzdata for sane timestamps
#   - gosu for dropping privileges to PUID/PGID at start
#   - unzip for ThePosterDB set ZIP imports
RUN export DEBIAN_FRONTEND=noninteractive \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        tzdata \
        libvips-tools \
        librsvg2-2 \
        gosu \
        unzip \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY --from=build /staging/App /app/App

# Bring in the built Svelte SPA as Vapor's Public directory. Vapor resolves
# app.directory.publicDirectory to <workdir>/Public/, so the static assets and
# index.html live here.
COPY --from=frontend /frontend/dist /app/Public

COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

EXPOSE 8080

# The entrypoint script adjusts ownership / drops to PUID:PGID, then execs App.
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["/app/App"]
