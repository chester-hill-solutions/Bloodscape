#!/usr/bin/python3
"""Run one guest test, reap its process tree, and report the exit status."""
import ctypes
import os
import subprocess
import sys
import time

if len(sys.argv) < 2:
    raise SystemExit("usage: supervise.py COMMAND [ARG ...]")

libc = ctypes.CDLL(None, use_errno=True)
if libc.prctl(36, 1, 0, 0, 0) != 0:  # PR_SET_CHILD_SUBREAPER
    raise SystemExit("cannot become child subreaper")

display = compositor = None
try:
    if os.environ.get("CRAB_HEADLESS_HEADED") == "1":
        display = subprocess.Popen(["Xvfb", "-displayfd", "1", "-screen", "0", "1280x900x24",
                                    "-nolisten", "tcp", "-noreset"], stdout=subprocess.PIPE)
        number = display.stdout.readline().strip().decode()
        if not number.isdigit():
            raise SystemExit("Xvfb startup failed")
        os.environ.update(DISPLAY=":" + number, WAYLAND_DISPLAY="wayland-test")
        compositor = subprocess.Popen(["weston", "--backend=x11", "--renderer=pixman",
            "--shell=kiosk-shell.so", "--socket=wayland-test", "--idle-time=0",
            "--no-config", "--width=1280", "--height=800"])
        deadline = time.monotonic() + 15
        while not os.path.exists(os.environ["XDG_RUNTIME_DIR"] + "/wayland-test"):
            if compositor.poll() is not None or time.monotonic() >= deadline:
                raise SystemExit("Weston startup failed")
            time.sleep(0.05)
    rc = subprocess.call(sys.argv[1:])
finally:
    for child in (compositor, display):
        if child is not None:
            child.terminate()
            child.wait(timeout=12)
# Do not kill outstanding browser children and count that as clean teardown.
deadline = time.monotonic() + 10
while True:
    try:
        pid, _ = os.waitpid(-1, os.WNOHANG)
    except ChildProcessError:
        break
    if time.monotonic() >= deadline:
        raise SystemExit("guest still has live descendants")
    if not pid:
        time.sleep(0.05)
print(f"WPE_REAPED no_children=1 rc={rc}", flush=True)
raise SystemExit(rc)
