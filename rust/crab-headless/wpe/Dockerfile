# Linux x86_64 only. Build via build.sh from the isolated six-crate context.
ARG BASE=debian:sid-slim
ARG SDK=toolchain
FROM ${BASE} AS toolchain
RUN apt-get -o Acquire::Retries=2 update && DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y \
    g++ pkg-config libwpewebkit-2.0-dev libxkbcommon-dev xkb-data libegl-mesa0 libgl1-mesa-dri \
    libgl1 libgles2 fonts-dejavu-core dbus-daemon bubblewrap xdg-dbus-proxy \
    cargo rustc && rm -rf /var/lib/apt/lists/*
RUN pkg-config --atleast-version=2.54 wpe-webkit-2.0 && pkg-config --modversion wpe-webkit-2.0 wpe-platform-headless-2.0 xkbcommon && rustc -V && cargo -V
WORKDIR /code

FROM ${SDK} AS build
ADD deps.tar.gz ./
COPY . .
RUN sha256sum -c SOURCE.sha256 >/dev/null
RUN set -eu; \
    cc -std=c11 -Wall -Wextra -Werror -fsyntax-only $(pkg-config --cflags wpe-webkit-2.0 wpe-platform-headless-2.0 xkbcommon) crab-browser-core/src/wpe.c; \
    cargo test --locked --offline -j2 -p crab-browser-core -p crab-headless --features wpe; \
    cargo test --locked --offline -j2 -p crab-browser-core -p crab-headless; \
    cargo test --locked --offline -j2 -p crab-agent; \
    cargo test --locked --offline -j2 -p crab-mcp; \
    cargo build --locked --offline -j2 -p crab-headless; \
    b=target/debug/crab-headless; "$b" --help | grep -q -- '--chrome PATH'; \
    if ldd "$b" | grep -i webkit; then exit 1; fi; \
    if "$b" --once --chrome /missing >/tmp/fail 2>&1; then exit 1; fi; grep 'Chromium was not found' /tmp/fail
RUN set -eu; cargo build --locked --offline -j2 -p crab-headless --features wpe --release -p crab-mcp; \
    b=target/release/crab-headless; "$b" --help | grep 'Linux WPE'; \
    if env -u WAYLAND_DISPLAY "$b" --once --headed >/tmp/fail 2>&1; then exit 1; fi; grep 'requires WAYLAND_DISPLAY' /tmp/fail; \
    for option in '--chrome /missing' '--locale en-US'; do \
      if "$b" --once $option >/tmp/fail 2>&1; then exit 1; fi; grep 'WPE does not support' /tmp/fail; \
    done; \
    if "$b" --once --support-dir /tmp/root-check >/tmp/fail 2>&1; then exit 1; fi; grep 'WPE requires a non-root' /tmp/fail; \
    ldd "$b" | grep -i libWPEWebKit; nm -D "$b" | grep 'w wpe_display_wayland_new'; \
    nm -D "$(ldd "$b" | awk '/libWPEWebKit/ {print $3}')" | grep ' T wpe_display_wayland_new'; \
    target/release/crab-mcp --version; sha256sum "$b" target/release/crab-mcp; \
    cargo clean -p crab-browser-core --offline --profile dev; \
    if PKG_CONFIG_LIBDIR=/missing cargo check --locked --offline -j2 --features wpe -p crab-browser-core >/tmp/missing 2>&1; then exit 1; fi; \
    grep 'Missing wpe-webkit-2.0' /tmp/missing; test -x "$b"
FROM scratch
COPY --from=build /code/target/release/crab-headless /usr/local/bin/crab-headless
COPY --from=build /code/target/release/crab-mcp /usr/local/bin/crab-mcp
COPY crab-headless/test-wpe.py /test-wpe.py
COPY SOURCE.sha256 /SOURCE.sha256
COPY wpe/boot.sh wpe/guest.sh wpe/supervise.py /
