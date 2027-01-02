#!/bin/sh
# Container entrypoint: build an initramfs from this image's Debian userspace.
set -eu
cd /
case "${1:-}" in headless) headed=0;; headed) headed=1;; *) exit 2;; esac
cp /extra/guest.sh /init
chmod 755 /init
mkdir -p /guest /run /dev /tmp /sys /proc /var /home
test -r /usr/share/X11/xkb/rules/evdev
{
    printf '%s\n' init bin sbin lib lib64 usr usr/bin usr/sbin usr/lib usr/share usr/local usr/share/locale var home dev tmp run sys proc
    for dir in extra usr/lib/python3.* usr/bin/python3* usr/bin/xkbcomp usr/bin/Xvfb usr/bin/xwd usr/bin/weston \
        usr/share/weston usr/lib/weston usr/share/libdrm usr/lib/X11 usr/share/xkeyboard-config-* usr/share/X11 \
        etc usr/lib64 usr/lib/x86_64-linux-gnu usr/libexec usr/share/glib-2.0 usr/share/fonts usr/share/fontconfig \
        usr/share/dbus-1 usr/share/mime usr/share/zoneinfo usr/share/drirc.d usr/share/glvnd usr/share/vulkan \
        usr/lib/os-release usr/lib/locale usr/share/locale/en usr/lib/wpe-webkit-2.0; do
        if [ -e "$dir" ]; then
            find "$dir" ! -name '*.a' ! -name '*.o' ! -name 'libclang*' ! -name 'libnode*' ! -name 'libQt*'
        fi
    done
    for name in bash sh dash env busybox mkdir chmod chown mount cat ls echo cp rm ln uname id date true false timeout \
        dbus-daemon dbus-uuidgen dbus-run-session xdg-dbus-proxy bwrap setpriv unshare readlink dirname basename head tail sleep \
        printf tr sort grep getent mktemp cut wc stat awk mawk gzip sed find dd od base64; do
        if [ -e "usr/bin/$name" ]; then echo "usr/bin/$name"; fi
    done
} >/guest/list
sort -u /guest/list | cpio -o --quiet -H newc >/guest/root.cpio
set -- /boot/vmlinuz-*
test "$#" = 1
timeout 420s qemu-system-x86_64 -machine q35,accel=tcg -cpu max -smp 2 -m 3584 \
    -nodefaults -no-reboot -display none -serial stdio -nic none -kernel "$1" \
    -initrd /guest/root.cpio -append "console=ttyS0 rdinit=/init quiet panic=1 random.trust_cpu=on crab.headed=$headed"
