#!/bin/bash
# Install the Linux image on ONE tablet. Run it while the tablet runs ANDROID with adb (USB debugging + adb root).
#   ./scripts/deploy.sh [--dist DIR] [--release TAG|latest] [--boot] [--linux-in-recovery]
# Default layout (what you want):
#   partition `boot`     = Linux   -> the tablet starts LINUX by itself
#   partition `recovery` = the ORIGINAL Android boot image -> `adb reboot recovery` (or the recovery key) starts ANDROID
# The original `boot` image is backed up first (backups/<emmc serial>/boot.img), and so is the original `recovery`.
# Back to Android for good: `android-boot --yes` on the tablet, or scripts/restore.sh <emmc serial>.
#   --linux-in-recovery  old layout: Android stays the default, Linux starts only with `adb reboot recovery`
#   --boot               reboot the tablet at the end
#   --no-rootfs          do NOT push debian.img again (only rewrite boot and recovery): to switch back to Linux after `android-boot`
#   --default            accepted for compatibility (it is now the default)
# Connect tablets one at a time (they all report the same adb serial).
# Writes only: partitions `boot` and `recovery` (backed up first, each write is read back and compared) and /data/linux.
set -euo pipefail
REPO=${REPO:-tsiresymila1/rk3288-aio-linux}
DIST=./dist; REL=""; BOOT=0; LAYOUT=boot; ROOTFS=1
while [ $# -gt 0 ]; do case $1 in
  --dist) DIST=$2; shift 2;; --release) REL=$2; shift 2;; --boot) BOOT=1; shift;; --default) shift;; --linux-in-recovery) LAYOUT=recovery; shift;; --no-rootfs) ROOTFS=0; shift;; *) echo "unknown $1"; exit 2;; esac; done
say() { printf '\n== %s\n' "$*"; }
die() { echo "ABORT: $*" >&2; exit 1; }
A() { adb "$@"; }

if [ -n "$REL" ]; then
  say "downloading release $REL"
  mkdir -p "$DIST"
  [ "$REL" = latest ] && REL=""
  gh release download $REL -R "$REPO" -D "$DIST" --clobber -p boot-linux.img -p debian.img.zst -p SHA256SUMS
fi
[ -f "$DIST/boot-linux.img" ] && [ -f "$DIST/debian.img.zst" ] || die "missing images in $DIST"
( cd "$DIST" && shasum -a 256 -c SHA256SUMS ) || die "checksum mismatch"

say "waiting for tablet (Android, adb)"
if [ -z "${ANDROID_SERIAL:-}" ] && [ "$(adb devices | grep -cw device)" -gt 1 ]; then
  adb devices; die "several adb devices connected: unplug the others or set ANDROID_SERIAL=<serial>"
fi
A wait-for-device
A root >/dev/null 2>&1 || true; sleep 3; A wait-for-device
[ "$(A shell id | grep -c 'uid=0')" = 1 ] || die "no adb root on this tablet"

say "sanity checks"
HW=$(A shell getprop ro.hardware | tr -d '\r')
[ "$HW" = rk30board ] || die "unexpected hardware '$HW' (expected rk30board)"
REC=$(A shell 'readlink /dev/block/platform/*/by-name/recovery' | tr -d '\r')
UD=$(A shell 'readlink /dev/block/platform/*/by-name/userdata' | tr -d '\r')
[ "$REC" = /dev/block/mmcblk0p6 ] || die "recovery is '$REC', expected mmcblk0p6"
RSZ=$(A shell cat /sys/block/mmcblk0/mmcblk0p6/size | tr -d '\r')
[ "$RSZ" = 65536 ] || die "recovery partition size $RSZ sectors, expected 65536"
A shell mount | grep -q ' /data ext4 ' || die "/data is not ext4"
ID=$(A shell 'cat /sys/class/mmc_host/mmc0/mmc0:*/serial' | tr -d '\r\n')
[ -n "$ID" ] || die "cannot read eMMC serial"
echo "tablet eMMC serial: $ID   userdata=$UD"
NEED=$(( $(stat -f %z "$DIST/debian.img.zst" 2>/dev/null || stat -c %s "$DIST/debian.img.zst") * 7 / 1024 ))   # decompressed image is ~6x the .zst; in KiB
FREE=$(A shell 'stat -f -c "%a %S" /data' | tr -d '\r' | awk '{print int($1*$2/1024)}')   # KiB; Android's df prints human units (20.0G)
echo "free on /data: ${FREE:-?} KiB (need ~$NEED KiB)"
[ "$ROOTFS" = 0 ] || [ "${FREE:-0}" -gt "$NEED" ] || die "not enough free space on /data"

B=backups/$ID; mkdir -p "$B"
ALREADY=$(A shell '[ -f /data/linux/.deployed ] && echo yes || echo no' | tr -d '\r')
if [ ! -f "$B/recovery.img" ]; then
  if [ "$ALREADY" = yes ]; then echo "WARNING: already deployed earlier, no original recovery backup for this unit"
  else say "backing up original recovery -> $B/recovery.img"
       A exec-out "dd if=/dev/block/mmcblk0p6 bs=1048576 2>/dev/null" > "$B/recovery.img"
       [ "$(stat -f %z "$B/recovery.img" 2>/dev/null || stat -c %s "$B/recovery.img")" = 33554432 ] || die "backup size wrong"
       shasum -a 256 "$B/recovery.img" > "$B/recovery.img.sha256"; chmod 444 "$B/recovery.img"; fi
fi

if [ "$ROOTFS" = 1 ]; then
  say "firmware from this tablet's Android (wifi/bt)"
  F=$(mktemp -d)
  A pull /system/vendor/firmware/bcm43438a1.hcd "$F/BCM43430A1.hcd" >/dev/null || true
  A shell mkdir -p /data/linux/firmware
  for f in "$F"/*; do [ -f "$f" ] && A push "$f" /data/linux/firmware/ >/dev/null; done
  rm -rf "$F"

  say "pushing debian.img (this takes a few minutes)"
  T=$(mktemp -d); zstd -dc "$DIST/debian.img.zst" > "$T/debian.img"
  SZ=$(stat -f %z "$T/debian.img" 2>/dev/null || stat -c %s "$T/debian.img")
  A push "$T/debian.img" /data/linux/debian.img.tmp
  GOT=$(A shell stat -c %s /data/linux/debian.img.tmp | tr -d '\r')
  [ "$GOT" = "$SZ" ] || die "pushed size $GOT != $SZ"
  A shell 'mv /data/linux/debian.img.tmp /data/linux/debian.img && touch /data/linux/.deployed && sync'
  rm -rf "$T"
fi

N=$(stat -f %z "$DIST/boot-linux.img" 2>/dev/null || stat -c %s "$DIST/boot-linux.img")
WANT=$(shasum -a 256 "$DIST/boot-linux.img" | cut -d' ' -f1)

# write_part <local image> <partition number> <label>: write, flush, drop the cache, read back and compare (aborts on mismatch)
write_part() {
  local img=$1 part=$2 label=$3 size want got
  size=$(stat -f %z "$img" 2>/dev/null || stat -c %s "$img"); want=$(shasum -a 256 "$img" | cut -d' ' -f1)
  A push "$img" /data/local/tmp/part-write.img >/dev/null
  A shell "dd if=/data/local/tmp/part-write.img of=/dev/block/mmcblk0p$part bs=1048576; sync; echo 3 > /proc/sys/vm/drop_caches; rm /data/local/tmp/part-write.img" >/dev/null 2>&1
  got=$(A exec-out "dd if=/dev/block/mmcblk0p$part bs=1048576 count=$(( size / 1048576 + 1 )) 2>/dev/null" | head -c "$size" | shasum -a 256 | cut -d' ' -f1)
  [ "$got" = "$want" ] || die "$label read-back mismatch! restore with scripts/restore.sh $ID (or Loader mode)"
  echo "$label written and verified"
}

if [ "$LAYOUT" = boot ]; then
  say "Linux in boot (default start), original Android boot image in recovery"
  BP=$(A shell 'readlink /dev/block/platform/*/by-name/boot' | tr -d '\r')
  [ "$BP" = /dev/block/mmcblk0p5 ] || die "boot is '$BP', expected mmcblk0p5"
  BSZ=$(A shell cat /sys/block/mmcblk0/mmcblk0p5/size | tr -d '\r')
  [ "$BSZ" = 65536 ] || die "boot partition size $BSZ sectors, expected 65536"
  HAVE=$(A shell '[ -f /data/linux/.default-boot ] && echo yes || echo no' | tr -d '\r')
  if [ ! -f "$B/boot.img" ]; then
    [ "$HAVE" = yes ] && die "boot already holds Linux and there is no original boot backup in $B: cannot continue safely"
    echo "backing up the original boot -> $B/boot.img"
    A exec-out "dd if=/dev/block/mmcblk0p5 bs=1048576 2>/dev/null" > "$B/boot.img"
    [ "$(stat -f %z "$B/boot.img" 2>/dev/null || stat -c %s "$B/boot.img")" = 33554432 ] || die "boot backup size wrong"
    shasum -a 256 "$B/boot.img" > "$B/boot.img.sha256"; chmod 444 "$B/boot.img"
  fi
  [ "$(head -c 8 "$B/boot.img")" = "ANDROID!" ] || die "$B/boot.img is not an Android boot image"
  # keep a copy on the tablet so Linux itself can put Android back (android-boot)
  A push "$B/boot.img" /data/linux/android-boot.img >/dev/null
  A push "$B/boot.img.sha256" /data/linux/android-boot.img.sha256 >/dev/null
  write_part "$B/boot.img" 6 "recovery (Android)"      # first: a working Android entry is in place before boot changes
  write_part "$DIST/boot-linux.img" 5 "boot (Linux)"
  A shell 'touch /data/linux/.default-boot' >/dev/null
  echo "$(date -u +%FT%TZ) deployed $(cat "$DIST/SHA256SUMS" | tr '\n' ' ') layout=boot(linux)+recovery(android)" >> "$B/deploy.log"
  say "OK. Linux starts by itself. Android: 'adb reboot recovery' from Android, or 'android-boot --yes' from Linux."
  [ "$BOOT" = 1 ] && A reboot || true
else
  say "Linux in recovery (Android stays the default start)"
  write_part "$DIST/boot-linux.img" 6 "recovery (Linux)"
  echo "$(date -u +%FT%TZ) deployed $(cat "$DIST/SHA256SUMS" | tr '\n' ' ') layout=recovery(linux)" >> "$B/deploy.log"
  say "OK. Android is untouched. Boot Linux with:  adb reboot recovery"
  [ "$BOOT" = 1 ] && A reboot recovery || true
fi
