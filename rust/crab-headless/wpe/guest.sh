#!/bin/busybox sh
# Minimal init for the disposable Debian userspace cpio. This script is PID 1.
set -eu
test "$$" = 1
export PATH=/bin:/usr/bin:/sbin:/usr/sbin
busybox mount -t devtmpfs devtmpfs /dev
exec </dev/console >/dev/console 2>&1
echo WPE_GUEST_BEGIN
trap 'echo WPE_GUEST_STOP; busybox poweroff -f' EXIT

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mkdir -p /dev/pts /dev/shm /run /tmp /home/crab /var/lib/dbus
mount -t devpts devpts /dev/pts
mount -t tmpfs -o mode=1777 tmpfs /dev/shm
mount -t tmpfs -o mode=1777 tmpfs /tmp
mount -t tmpfs tmpfs /run
mkdir -p /run/lock /run/user/10001 /run/dbus /tmp/.X11-unix /tmp/.ICE-unix /var/lib/xkb
chmod 1777 /tmp/.X11-unix /tmp/.ICE-unix /var/lib/xkb
chmod 755 /extra /extra/crab-headless /extra/crab-mcp
chmod 644 /extra/*.py
chmod 700 /run/user/10001
chown 10001:10001 /run/user/10001 /home/crab
dbus-uuidgen --ensure=/etc/machine-id
export CRAB_WPE_NETWORK=loopback

export HOME=/home/crab XDG_RUNTIME_DIR=/run/user/10001
export LANG=C.UTF-8 PYTHON_COLORS=0 WPE_PLATFORM=headless
export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe G_DEBUG=fatal-criticals
# This VM has no GPU. Ask WebKit to paint tiles on the CPU instead of
# allocating accelerated Skia buffers on an emulated GL driver.
export WEBKIT_SKIA_ENABLE_CPU_RENDERING=1
# Under TCG, llvmpipe's LLVM optimization passes delay the first frame of
# scrollable pages. Favor shader compile time in this disposable VM.
export GALLIVM_PERF=nopt
echo "RENDERER $GALLIUM_DRIVER skia_cpu=$WEBKIT_SKIA_ENABLE_CPU_RENDERING gallivm_perf=$GALLIVM_PERF"
ulimit -c 0
test -x /extra/crab-headless
test -x /extra/crab-mcp
test -r /extra/test-wpe.py

headed=0
for arg in $(cat /proc/cmdline); do
    [ "$arg" = crab.headed=1 ] && headed=1
done
if [ "$headed" = 1 ]; then
    export WPE_PLATFORM=wayland CRAB_HEADLESS_HEADED=1
    echo WPE_GUEST_MODE headed
else
    echo WPE_GUEST_MODE display-free
fi

cd "$HOME"
echo WPE_TEST_START
# Keep the fixture and the network helper together on private loopback.
# The enclosing VM also has no network adapter.
/usr/bin/unshare --net sh -ec 'busybox ip link set lo up; exec "$@"' guest \
    /usr/bin/setpriv --reuid=10001 --regid=10001 --init-groups \
    dbus-run-session -- /usr/bin/python3 -Bu /extra/supervise.py \
    /usr/bin/python3 -Bu /extra/test-wpe.py --binary /extra/crab-headless --guest

# The Python test owns its fixture lifecycle; this verifies it did not leave
# WebKit children behind before declaring the guest successful.
for path in /proc/[0-9]*/comm; do
    read -r name 2>/dev/null < "$path" || { test ! -e "$path" && continue; exit 71; }
    case "$name" in WPEWebProcess|WPENetworkProce*|WPEGPUProcess)
        echo "WPE_GUEST_LEAK $name"
        exit 71
        ;;
    esac
done
# Only in this disposable initramfs, after the supervised run. Hide the
# runtime and require the dynamic loader to stop before any engine starts.
lib=/usr/lib/x86_64-linux-gnu/libWPEWebKit-2.0.so.1
test -r "$lib"
busybox mv "$lib" /run/withheld-webkit
rc=0
/usr/bin/setpriv --reuid=10001 --regid=10001 --init-groups \
    /extra/crab-headless --once --sandbox --support-dir /home/crab/missing \
    >/run/missing.out 2>/run/missing.err || rc=$?
cat /run/missing.err
test "$rc" = 127
test ! -s /run/missing.out
grep -q 'libWPEWebKit-2.0.so.1: cannot open shared object file' /run/missing.err
echo "WPE_MISSING_RUNTIME_EXIT $rc"
echo WPE_GUEST_PASS
