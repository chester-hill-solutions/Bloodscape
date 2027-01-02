# Opt-in WPE runtime only. Build after provisioning the SDK and scratch carrier:
# docker build --network=none --build-arg SDK=... --build-arg CARRIER=... \
#   -f wpe/runtime.Dockerfile -t crab-wpe-runtime:local .
ARG SDK
ARG CARRIER

FROM ${CARRIER} AS carrier

FROM ${SDK}
COPY --from=carrier /usr/local/bin/crab-headless /usr/local/bin/crab-headless

RUN set -eu; \
    test -x /usr/local/bin/crab-headless; \
    test -x /usr/bin/bwrap; \
    test -x /usr/bin/dbus-run-session; \
    test -r /usr/share/X11/xkb/rules/evdev; \
    test -d /usr/share/X11/xkb/keycodes; \
    test -d /usr/share/X11/xkb/types; \
    test -d /usr/share/X11/xkb/compat; \
    test -d /usr/share/X11/xkb/symbols; \
    ldd /usr/local/bin/crab-headless > /tmp/runtime-libraries; \
    if grep 'not found' /tmp/runtime-libraries; then exit 1; fi; \
    grep -q 'libWPEWebKit' /tmp/runtime-libraries; \
    for helper in WPEWebProcess WPENetworkProcess; do test -x "/usr/lib/x86_64-linux-gnu/wpe-webkit-2.0/$helper"; done; \
    grep -q 'libxkbcommon' /tmp/runtime-libraries; \
    test -z "$(find /usr/bin /usr/local/bin /usr/lib \( -iname 'chromium*' -o -iname 'google-chrome*' -o -name 'libcef.so*' -o -name 'librune*.so*' \) -print -quit)"; \
    rm /tmp/runtime-libraries; \
    useradd --uid 10001 --create-home --shell /usr/sbin/nologin crab; \
    install -d -o crab -g crab -m 0700 /home/crab/support /run/user/10001; \
    chown crab:crab /home/crab

ENV CRAB_WPE_NETWORK=loopback \
    CRAB_HEADLESS_SUPPORT=/home/crab/support \
    HOME=/home/crab \
    XDG_RUNTIME_DIR=/run/user/10001 \
    WPE_PLATFORM=headless \
    LIBGL_ALWAYS_SOFTWARE=1 \
    GALLIUM_DRIVER=llvmpipe \
    WEBKIT_SKIA_ENABLE_CPU_RENDERING=1
USER 10001:10001
WORKDIR /home/crab

# WPE's startup preflight invokes bubblewrap and exits before serving if any
# required user, PID, or network namespace cannot be created.
ENTRYPOINT ["/usr/bin/dbus-run-session", "--", "/usr/local/bin/crab-headless"]
CMD ["--agent", "--sandbox", "--support-dir", "/home/crab/support"]
