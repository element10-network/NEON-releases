#!/bin/bash
# Neon flasher for the Nebra ROCK Pi 4 Indoor: started from the card under balena's bootloader
# (hardware/devices/nebra-rockpi4.md, "The flasher"; card 11 ran it on the board 2026-12-19).
# 1. (only if FLASH-BOOT holds "backup-emmc") back up the whole eMMC to a new partition on the card;
# 2. write neon-emmc.img.xz from FLASH-BOOT to the eMMC and read it back;
# 3. give the eMMC's root file system its own UUID, so it never clashes with the card's (or a stock
#    Armbian card's), and put neon.txt from FLASH-BOOT on it, with a setup code made here if it has none;
# 4. power off. (NEON_FLASH_* variables exist only for a test run on loop devices.) On any failure it
#    stops, keeps the eMMC as far as it got, and does not power off.
set -u
BOOT=/run/neon-boot; BK=/run/neon-backup; EM=/run/neon-emmc
LOG=/run/neon-flash.log

say() {
  echo "$(date -u +%T) $*" >> "$LOG"
  for t in /dev/ttyS2 /dev/tty1; do printf '\r\nneon-flash: %s\r\n' "$*" > "$t" 2>/dev/null; done
}
save_log() { [ -d "$BOOT" ] && mountpoint -q "$BOOT" && cp "$LOG" "$BOOT/neon-flash.log" && sync; }
leds() { for l in /sys/class/leds/*; do [ -e "$l/trigger" ] || continue; echo "$1" > "$l/trigger" 2>/dev/null; [ "$1" = none ] && echo 1 > "$l/brightness" 2>/dev/null; done; }
fail() { say "FAILED: $*"; say "The eMMC was not finished. Nothing powers off; send neon-flash.log from FLASH-BOOT."; save_log; leds none; exit 1; }

leds heartbeat
say "Neon flasher started"

ROOTDEV=$(findmnt -no SOURCE /) || fail "no root device"
CARD=${NEON_FLASH_CARD:-/dev/$(lsblk -no PKNAME "$ROOTDEV")}
[ "$CARD" != /dev/ ] || fail "no card disk for $ROOTDEV"
EMMC=${NEON_FLASH_EMMC:-}
[ -n "$EMMC" ] || for b in /sys/block/mmcblk[0-9]; do
  [ "$(cat "$b/device/type" 2>/dev/null)" = MMC ] || continue
  [ "/dev/${b##*/}" = "$CARD" ] && continue
  [ -z "$EMMC" ] || fail "more than one eMMC"
  EMMC=/dev/${b##*/}
done
[ -n "$EMMC" ] || fail "no eMMC found"
say "card $CARD (root $ROOTDEV), eMMC $EMMC ($(( $(blockdev --getsize64 "$EMMC") / 1048576 )) MiB)"

mkdir -p "$BOOT" "$BK" "$EM"
mount -t "${NEON_FLASH_BOOTFS:-vfat}" "${CARD}p4" "$BOOT" || fail "cannot mount FLASH-BOOT"
IMG=$BOOT/neon-emmc.img.xz
[ -f "$IMG" ] || fail "no neon-emmc.img.xz on FLASH-BOOT"
SIZE=$(xz --robot --list "$IMG" | awk '$1=="totals"{print $5}')
[ -n "$SIZE" ] && [ "$SIZE" -gt 0 ] || fail "cannot read neon-emmc.img.xz"
[ "$SIZE" -lt "$(blockdev --getsize64 "$EMMC")" ] || fail "the image is larger than the eMMC"
grep -qs " $EMMC" /proc/mounts && fail "the eMMC is mounted"

# 1. Backup
if [ -e "$BOOT/backup-emmc" ]; then
  P4END=$(sfdisk -d "$CARD" | awk -F'[=,]' '/p4 :/{s=$2+0; z=$4+0; print s+z}')
  [ -n "$P4END" ] || fail "cannot read the card's partition table"
  if [ ! -b "${CARD}p2" ]; then
    say "creating the backup partition on the card"
    echo "start=$P4END, type=83" | sfdisk --append --no-reread --force "$CARD" >> "$LOG" 2>&1 || fail "sfdisk"
    partx -a --nr 2 "$CARD" >> "$LOG" 2>&1 || partprobe "$CARD" >> "$LOG" 2>&1
    udevadm settle 2>/dev/null
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ -b "${CARD}p2" ] && break; sleep 1; done
    [ -b "${CARD}p2" ] || fail "the backup partition did not appear"
  fi
  if [ "$(blkid -s LABEL -o value "${CARD}p2")" != NEON-BACKUP ]; then
    mkfs.ext4 -q -F -L NEON-BACKUP "${CARD}p2" >> "$LOG" 2>&1 || fail "mkfs.ext4"
  fi
  mount "${CARD}p2" "$BK" || fail "cannot mount the backup partition"
  if [ -e "$BK/emmc.done" ]; then
    say "the backup is already on the card, skipping it"
  else
    rm -f "$BK"/emmc.*
    sfdisk -d "$EMMC" > "$BK/emmc.partitions.txt" 2>&1
    say "backing up the eMMC to the card (about 10 to 20 minutes)"
    dd if="$EMMC" bs=4M status=none | tee >(sha256sum | cut -d' ' -f1 > "$BK/emmc.sha256") \
      | zstd -T0 -3 -q -o "$BK/emmc.img.zst"
    ps="${PIPESTATUS[*]}"; [ "$ps" = "0 0 0" ] || fail "the backup did not complete ($ps; card full?)"
    sleep 2; sync
    say "checking the backup"
    [ "$(zstd -dc "$BK/emmc.img.zst" | sha256sum | cut -d' ' -f1)" = "$(cat "$BK/emmc.sha256")" ] || fail "the backup does not match the eMMC"
    touch "$BK/emmc.done"; sync
    say "backup done: $(du -h "$BK/emmc.img.zst" | cut -f1)"
  fi
  umount "$BK"
fi

# 2. Write and read back
say "writing Neon to the eMMC"
partx -d "$EMMC" >> "$LOG" 2>&1   # drop the old partitions from the kernel, so the new table can come in
wipefs -a -f "$EMMC" >> "$LOG" 2>&1
blkdiscard -f "$EMMC" >> "$LOG" 2>&1 || true
xz -dc "$IMG" | dd of="$EMMC" bs=4M iflag=fullblock conv=fsync status=none
ps="${PIPESTATUS[*]}"; [ "$ps" = "0 0" ] || fail "writing the eMMC ($ps)"
blockdev --flushbufs "$EMMC"; echo 3 > /proc/sys/vm/drop_caches
say "checking what was written"
xz -dc "$IMG" | cmp -n "$SIZE" - "$EMMC" >> "$LOG" 2>&1 || fail "the eMMC does not read back the same"

# 3. Own UUID, neon.txt
blockdev --rereadpt "$EMMC" >> "$LOG" 2>&1; [ -b "${EMMC}p1" ] || partx -a "$EMMC" >> "$LOG" 2>&1
udevadm settle 2>/dev/null
P1=${EMMC}p1
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -b "$P1" ] && break; sleep 1; done
[ -b "$P1" ] || fail "no ${P1} after writing"
# The image's own UUID (the same as the card's: both are the same Armbian), read from what was written.
OLD=$(blkid -p -s UUID -o value "$P1")
[ -n "$OLD" ] || fail "no UUID on ${P1}"
e2fsck -fy "$P1" >> "$LOG" 2>&1; [ $? -le 1 ] || fail "e2fsck on the eMMC"
tune2fs -U random "$P1" >> "$LOG" 2>&1 || fail "tune2fs"
NEW=$(blkid -p -s UUID -o value "$P1")
[ -n "$NEW" ] && [ "$NEW" != "$OLD" ] || fail "the new UUID"
mount "$P1" "$EM" || fail "cannot mount the eMMC's root"
sed -i "s/$OLD/$NEW/g" "$EM/boot/armbianEnv.txt" "$EM/etc/fstab" || fail "setting the UUID"
{ grep -q "$NEW" "$EM/boot/armbianEnv.txt" && grep -q "$NEW" "$EM/etc/fstab"; } || fail "the UUID is not in armbianEnv.txt and fstab"
echo nebra-rockpi4 > "$EM/etc/neon-device"
# neon.txt as edited on FLASH-BOOT (the eMMC cannot be read from a computer). The setup page's code:
# the one in it, else one made here (as neon-firstboot.sh makes them) and written to
# neon-flash-done.txt on FLASH-BOOT, the only place it can be read before the setup.
CODE=
if [ -f "$BOOT/neon.txt" ]; then
  cp "$BOOT/neon.txt" "$EM/boot/neon.txt" || fail "copying neon.txt"
fi
if [ -f "$EM/boot/neon.txt" ] && [ -z "$(sed -n 's/^[[:space:]]*NEON_SETUP_PASSWORD[[:space:]]*=//p' "$EM/boot/neon.txt" | tail -n 1 | tr -d '[:space:]')" ]; then
  CODE=$(tr -dc 23456789ABCDEFGHJKLMNPQRSTUVWXYZ < /dev/urandom 2>/dev/null | head -c 12 | sed 's/\(....\)\(....\)\(....\)/\1-\2-\3/')
  [ "${#CODE}" = 14 ] || fail "could not make a setup code"
  if grep -q '^[[:space:]]*NEON_SETUP_PASSWORD[[:space:]]*=' "$EM/boot/neon.txt"; then
    sed -i "s/^\([[:space:]]*NEON_SETUP_PASSWORD[[:space:]]*=\).*/\1$CODE/" "$EM/boot/neon.txt" || fail "writing the setup code"
  else
    printf '\nNEON_SETUP_PASSWORD=%s\n' "$CODE" >> "$EM/boot/neon.txt" || fail "writing the setup code"
  fi
fi
sync; umount "$EM"
say "the eMMC's root is UUID $NEW"

# 4. Done
{ echo "Neon was written to this Nebra's eMMC on $(date -u '+%F %T') UTC."
  [ -z "$CODE" ] || echo "Setup code (the setup page asks for it once): $CODE"
} > "$BOOT/neon-flash-done.txt"
say "DONE. The board powers off now: take the card out, close the lid and power it on."
save_log; umount "$BOOT"; sync
sleep 3
[ -n "${NEON_FLASH_TEST:-}" ] || systemctl poweroff
