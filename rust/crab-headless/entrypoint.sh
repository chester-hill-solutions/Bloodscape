#!/bin/sh
# Starts a virtual display for headed Chromium inside a display-less container.
#
# Headed mode exists because bot protection treats headless Chromium
# differently from a browser with a real window. Xvfb provides the window
# without a physical display server; the agent still reads pixels through CDP.
set -eu

headed=0
# Match the CLI's parser: "1", or "true"/"yes" in any case.
case "$(printf '%s' "${CRAB_HEADLESS_HEADED:-0}" | tr '[:upper:]' '[:lower:]')" in
  1|true|yes) headed=1 ;;
esac
for argument in "$@"; do
  [ "$argument" = "--headed" ] && headed=1
done
# The health check and probe never launch Chromium, so they must not pay for a
# display (or wait on one) in a separate short-lived process.
case " $* " in
  *" --check "*|*" --probe "*) headed=0 ;;
esac

if [ "$headed" = "1" ] && [ -z "${DISPLAY:-}" ]; then
  # /tmp is a fresh tmpfs in the hardened container, so the X sockets have no
  # directory until we make one. Xvfb refuses to create it as a non-root user.
  mkdir -p /tmp/.X11-unix /tmp/.ICE-unix
  Xvfb :99 -screen 0 1280x900x24 -nolisten tcp -ac &
  xvfb=$!
  export DISPLAY=:99
  attempts=0
  while [ ! -S /tmp/.X11-unix/X99 ]; do
    attempts=$((attempts + 1))
    if [ "$attempts" -gt 100 ]; then
      echo "crab-entrypoint: Xvfb did not create /tmp/.X11-unix/X99" >&2
      kill "$xvfb" 2>/dev/null || true
      exit 1
    fi
    sleep 0.1
  done
fi

"$@" &
child=$!
stopping=0
forward() { stopping=1; kill -TERM "$child" 2>/dev/null || true; }
trap forward TERM INT
# A trapped signal interrupts wait() with 128+signal even though the child is
# still running. Keep waiting until it is reaped, so its cleanup (discovery,
# socket, Chromium) finishes before PID 1 exits and Docker kills the rest.
status=0
while :; do
  status=0
  wait "$child" || status=$?
  kill -0 "$child" 2>/dev/null || break
done
if [ -n "${xvfb:-}" ]; then
  kill "$xvfb" 2>/dev/null || true
  wait "$xvfb" 2>/dev/null || true
fi
# A requested stop is a clean exit, not the interrupted wait's 143.
if [ "$stopping" = 1 ] && [ "$status" = 143 ]; then
  status=0
fi
exit "$status"
