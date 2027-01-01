ARG SDK=crab-wpe-sdk:local
FROM ${SDK}
RUN apt-get -o Acquire::Retries=2 update && DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y \
    qemu-system-x86 linux-image-cloud-amd64 busybox-static cpio kmod dbus-bin libglx-mesa0 \
    python3 weston xvfb x11-apps x11-xkb-utils && rm -rf /var/lib/apt/lists/*
RUN useradd -u 10001 -m -s /bin/sh crab && test -r /usr/share/X11/xkb/rules/evdev && qemu-system-x86_64 --version
WORKDIR /
