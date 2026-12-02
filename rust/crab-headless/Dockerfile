# Headless CrabScape for Linux VMs and containers.
#
#   docker build -f rust/crab-headless/Dockerfile -t crab-headless .
#   docker run --rm -v "$PWD/agent-data:/data" crab-headless
#
# The agent endpoint is a Unix socket under the mounted /data directory; the
# discovery file is /data/rust-agent-headless.json.

FROM rust:1.90-bookworm AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates git pkg-config && \
    rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY rust /src/rust
WORKDIR /src/rust
# Constrain parallel rustc jobs so the image also builds on a small VM or an
# emulated x86_64 builder. Native release builds can override with --build-arg.
ARG CARGO_BUILD_JOBS=2
ENV CARGO_BUILD_JOBS=${CARGO_BUILD_JOBS}
RUN cargo build --release -p crab-headless --locked

FROM debian:bookworm-slim AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends \
        chromium xvfb ca-certificates fonts-liberation fonts-dejavu-core \
        fonts-noto-color-emoji fonts-noto-cjk && \
    rm -rf /var/lib/apt/lists/* /var/cache/apt
RUN useradd --system --uid 10001 --home-dir /data --shell /usr/sbin/nologin crab && \
    mkdir -p /data && chown crab:crab /data
LABEL org.opencontainers.image.title="crab-headless" \
      org.opencontainers.image.description="Display-less Chromium with the CrabScape agent surface: 28 MCP tools, optional Xvfb-headed mode, 0600 socket or authenticated TCP." \
      org.opencontainers.image.licenses="NOASSERTION"
COPY --from=build /src/rust/target/release/crab-headless /usr/local/bin/crab-headless
COPY rust/crab-headless/entrypoint.sh /usr/local/bin/crab-entrypoint
RUN chmod 0755 /usr/local/bin/crab-entrypoint
USER crab
WORKDIR /data
VOLUME ["/data"]
HEALTHCHECK --interval=10s --timeout=3s --start-period=15s \
    CMD ["crab-headless", "--check", "--support-dir", "/data"]
ENTRYPOINT ["/usr/local/bin/crab-entrypoint", "crab-headless"]
CMD ["--agent", "--support-dir", "/data", "--chrome", "/usr/bin/chromium", "--url", "about:blank"]
