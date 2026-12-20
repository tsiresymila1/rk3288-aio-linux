#!/bin/bash
# Build the Debian bookworm armhf kiosk rootfs into $1 (run as root; needs qemu-user binfmt unless already armhf).
set -euo pipefail
R=${1:?usage: build-rootfs.sh <dir>}
HERE=$(cd "$(dirname "$0")" && pwd)
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
rm -rf "$R"
# 1) minimal system (installing everything inside debootstrap trips dconf-service under qemu)
debootstrap --arch=armhf --foreign --variant=minbase bookworm "$R" http://deb.debian.org/debian
[ -e /usr/bin/qemu-arm-static ] && cp /usr/bin/qemu-arm-static "$R/usr/bin/" || true
chroot "$R" /debootstrap/debootstrap --second-stage
cat > "$R/etc/apt/sources.list" <<S
deb http://deb.debian.org/debian bookworm main non-free-firmware
deb http://deb.debian.org/debian-security bookworm-security main non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main non-free-firmware
S
printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d"; chmod +x "$R/usr/sbin/policy-rc.d"
mount -t proc proc "$R/proc"; trap 'umount "$R/proc" 2>/dev/null || true' EXIT
# 2) packages
chroot "$R" apt-get update -qq
chroot "$R" apt-get install -y --no-install-recommends \
  systemd systemd-sysv udev dbus kmod libpam-systemd network-manager wpasupplicant openssh-server \
  chromium fonts-dejavu-core alsa-utils bluez ca-certificates sudo iproute2 iputils-ping less nano curl \
  libgl1-mesa-dri libegl1 seatd rfkill procps e2fsprogs xwayland locales tzdata busybox-static \
  firmware-brcm80211 zstd dbus-user-session libinput-bin chromium-sandbox systemd-timesyncd bluez-tools libglib2.0-bin dconf-cli \
  xfce4 xfce4-terminal thunar mousepad lightdm lightdm-gtk-greeter xserver-xorg-core xserver-xorg-input-libinput \
  onboard at-spi2-core gir1.2-atspi-2.0 sway squeekboard wlr-randr network-manager-gnome policykit-1 dbus-x11 fonts-noto-core \
  pipewire pipewire-pulse pipewire-alsa wireplumber pavucontrol
# remote access: Tailscale (official repo; joins a tablet to its owner's private network, see remote-access)
chroot "$R" sh -c 'curl -fsSL https://pkgs.tailscale.com/stable/debian/bookworm.noarmor.gpg -o /usr/share/keyrings/tailscale-archive-keyring.gpg &&
  curl -fsSL https://pkgs.tailscale.com/stable/debian/bookworm.tailscale-keyring.list -o /etc/apt/sources.list.d/tailscale.list &&
  apt-get update -qq && apt-get install -y --no-install-recommends tailscale'
# 3) our files + users + services
cp -a "$HERE/overlay/." "$R/"
chown -R 0:0 "$R/etc" "$R/usr/local" "$R/usr/share/kiosk" "$R/usr/share/applications/kiosk-mode.desktop"   # overlay keeps the CI runner uid otherwise: sudo then ignores /etc/sudoers.d (uid 1001)
chmod 0440 "$R/etc/sudoers.d/"*
chroot "$R" useradd -m -s /bin/bash -G video,audio,input,render,sudo,dialout kiosk
chroot "$R" passwd -l kiosk >/dev/null
chroot "$R" passwd -l root >/dev/null
echo rk3288-kiosk > "$R/etc/hostname"
chroot "$R" systemctl enable tailscaled.service kiosk.service first-boot-id.service fw-sync.service grow-rootfs.service wifi-mac.service systemd-timesyncd.service bluetooth.service i2s-mclk.service audio-defaults.service NetworkManager.service ssh.service serial-getty@ttyGS0.service
# printer bridge: binary comes from the printer-bridge release (set PRINTER_BRIDGE_BIN to its armhf build)
if [ -n "${PRINTER_BRIDGE_BIN:-}" ]; then
  install -m 0755 "$PRINTER_BRIDGE_BIN" "$R/usr/local/bin/printer-bridge"
  chroot "$R" systemctl enable printer-bridge.service
else
  echo "WARN: PRINTER_BRIDGE_BIN not set, printer-bridge not installed" >&2
fi
chroot "$R" systemctl enable lightdm.service
# audio server for every user: it moves running apps to a USB sound card as soon as one is plugged in
chroot "$R" systemctl --global enable pipewire.socket pipewire-pulse.socket wireplumber.service
chroot "$R" systemctl set-default desktop.target   # change with: mode kiosk | mode desktop
chroot "$R" systemctl mask getty@tty1.service
# wifi: Debian ships only board-specific nvram files; the AP6212 one is the right generic default
ln -sf brcmfmac43430-sdio.AP6212.txt "$R/lib/firmware/brcm/brcmfmac43430-sdio.txt"
chroot "$R" dconf update   # system-wide defaults for the on-screen keyboard
# every unit must get its own machine-id (generated at first boot), never the builder's
: > "$R/etc/machine-id"; rm -f "$R/var/lib/dbus/machine-id"
# 4) shrink
rm -f "$R/usr/sbin/policy-rc.d" "$R/usr/bin/qemu-arm-static"
chroot "$R" apt-get clean
rm -rf "$R"/var/lib/apt/lists/* "$R"/usr/share/doc/* "$R"/usr/share/man/*
umount "$R/proc" 2>/dev/null || true; trap - EXIT
du -sh "$R"
