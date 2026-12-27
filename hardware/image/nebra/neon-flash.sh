#!/bin/bash
# Neon flasher for the Nebra ROCK Pi 4 Indoor: started from the card under balena's bootloader
# (hardware/devices/nebra-rockpi4.md, "The flasher"; card 11 ran it on the board 2026-12-19).
# 0. check neon.txt on FLASH-BOOT, before anything is written (the eMMC's first boot would stop on a
#    mistake in it, and no computer reads the eMMC);
# 1. (only if FLASH-BOOT holds "backup-emmc") back up the whole eMMC to a new partition on the card;
# 2. write neon-emmc.img.xz from FLASH-BOOT to the eMMC and read it back;
# 3. give the eMMC's root file system its own UUID, so it never clashes with a stock Armbian card's (the
#    image's is Armbian's own; this card has another, build-nebra.sh), and put neon.txt from FLASH-BOOT on it;
# 4. power off. A card that already did it (neon-flash-done.txt on FLASH-BOOT) only powers off.
#    (NEON_FLASH_* variables exist only for a test run on loop devices.) On any failure it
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
# neon.txt as neon-firstboot.sh takes it: prints what is wrong with it (nothing: it is fine). The rules
# are that script's (change both), and the region, preset and device setup.sh would refuse (review
# 2026-12-21). In a subshell: LC_ALL=C counts bytes, as sh does there.
check_neon_txt() (
  LC_ALL=C
  raw() { sed -n "s/^[[:space:]]*$1[[:space:]]*=//p" "$BOOT/neon.txt" | tail -n 1 | tr -d '\r'; }
  trimmed() { raw "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; }
  value() { raw "$1" | sed 's/[[:space:]]#.*$//; s/^[[:space:]]*//; s/[[:space:]]*$//'; }
  wrong() { echo "$*"; exit 0; }
  for k in NEON_REGION NEON_PRESET NEON_DEVICE NEON_REF NEON_HELIUM NEON_WIFI_COUNTRY NEON_SSH_USER; do
    case "$(value "$k")" in *[!A-Za-z0-9_./:-]*) wrong "$k has characters that are not allowed" ;; esac
  done
  case "$(value NEON_REGION)" in "" | EU868 | US915) ;; *) wrong "NEON_REGION must be EU868 or US915 (or empty)" ;; esac
  case "$(value NEON_DEVICE)" in "" | nebra-rockpi4) ;; *) wrong "NEON_DEVICE must be nebra-rockpi4 (or empty)" ;; esac
  case "$(value NEON_PRESET)" in
    "" | ShortFast | ShortSlow | MediumFast | MediumSlow | LongFast | ShortTurbo | LongModerate | LongSlow) ;;
    *) wrong "NEON_PRESET must be ShortFast, ShortSlow, MediumFast, MediumSlow, LongFast, ShortTurbo, LongModerate or LongSlow (or empty)" ;;
  esac
  user=$(value NEON_SSH_USER); hash=$(trimmed NEON_SSH_HASH); key=$(trimmed NEON_SSH_KEY)
  if [ -n "$user" ]; then
    printf '%s' "$user" | grep -Eq '^[a-z_][a-z0-9_-]{0,31}$' || wrong "NEON_SSH_USER must be lowercase letters, digits, - and _ (at most 32)"
    # shellcheck disable=SC2016
    case "$hash" in '' | '$6$'* | '$5$'* | '$y$'*) ;; *) wrong 'NEON_SSH_HASH must be a password hash from: openssl passwd -6 (it starts with $6$)' ;; esac
    case "$key" in '' | ssh-ed25519\ * | ssh-rsa\ * | ecdsa-sha2-*\ * | sk-ssh-ed25519@openssh.com\ * | sk-ecdsa-sha2-*\ *) ;;
      *) wrong "NEON_SSH_KEY must be a public key line (ssh-ed25519 AAAA...)" ;;
    esac
    [ -n "$hash$key" ] || wrong "NEON_SSH_USER needs NEON_SSH_HASH or NEON_SSH_KEY (else nobody could log in)"
  fi
  pw=$(trimmed NEON_SETUP_PASSWORD)
  if [ -n "$pw" ]; then
    { [ "${#pw}" -ge 8 ] && [ "${#pw}" -le 63 ]; } || wrong "NEON_SETUP_PASSWORD needs 8 to 63 characters"
    case "$pw" in *[!\ -~]*) wrong "NEON_SETUP_PASSWORD may have letters, digits, spaces and the usual signs only (no accented letters)" ;; esac
  fi
)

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
# A card that already wrote this eMMC and was left in (Armbian's U-Boot on the eMMC starts the card first):
# no second write at every power-on. To write again (a reinstall), delete neon-flash-done.txt on a computer.
if [ -e "$BOOT/neon-flash-done.txt" ]; then
  say "This card already wrote Neon to the eMMC. Take the card out and power on again."
  say "(To write the eMMC again, delete neon-flash-done.txt from FLASH-BOOT on a computer.) Powering off."
  umount "$BOOT"; sync; sleep 20
  [ -n "${NEON_FLASH_TEST:-}" ] || systemctl poweroff
  exit 0
fi
# 0. neon.txt, while it can still be corrected
if [ -f "$BOOT/neon.txt" ]; then
  WRONG=$(check_neon_txt)
  if [ -n "$WRONG" ]; then
    say "STOPPED, nothing was written to the eMMC. neon.txt: $WRONG."
    say "Correct neon.txt on FLASH-BOOT on a computer, put the card back and power on again."
    save_log; umount "$BOOT"; leds none; exit 1
  fi
fi
IMG=$BOOT/neon-emmc.img.xz
[ -f "$IMG" ] || fail "no neon-emmc.img.xz on FLASH-BOOT"
SIZE=$(xz --robot --list "$IMG" | awk '$1=="totals"{print $5}')
[ -n "$SIZE" ] && [ "$SIZE" -gt 0 ] || fail "cannot read neon-emmc.img.xz"
[ "$SIZE" -lt "$(blockdev --getsize64 "$EMMC")" ] || fail "the image is larger than the eMMC"
grep -qs "^$EMMC" /proc/mounts && fail "the eMMC is mounted"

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
  # Each Nebra's own, by its eMMC's number: a card written again keeps the partition of an earlier use, and
  # another board's backup there is not this one's.
  ID=${NEON_FLASH_ID:-$(cat "/sys/block/${EMMC##*/}/device/cid" 2>/dev/null)}
  B=$BK/emmc-${ID:-unknown}
  if [ -n "$ID" ] && [ -e "$B.done" ]; then
    say "the backup is already on the card, skipping it"
  else
    rm -f "$B".*
    sfdisk -d "$EMMC" > "$B.partitions.txt" 2>&1
    say "backing up the eMMC to the card (about 10 to 20 minutes)"
    dd if="$EMMC" bs=4M status=none | tee >(sha256sum | cut -d' ' -f1 > "$B.sha256") \
      | zstd -T0 -3 -q -o "$B.img.zst"
    ps="${PIPESTATUS[*]}"; [ "$ps" = "0 0 0" ] || fail "the backup did not complete ($ps). If the card is full (it may hold another Nebra's backup), use another card"
    sleep 2; sync
    say "checking the backup"
    [ "$(zstd -dc "$B.img.zst" | sha256sum | cut -d' ' -f1)" = "$(cat "$B.sha256")" ] || fail "the backup does not match the eMMC"
    touch "$B.done"; sync
    say "backup done: $(du -h "$B.img.zst" | cut -f1)"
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
# The image's own UUID (Armbian's, the same in every copy of it), read from what was written.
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
# neon.txt as edited on FLASH-BOOT (the eMMC cannot be read from a computer). No setup code is made
# (owner 2026-12-21): the setup page asks for one only if neon.txt sets NEON_SETUP_PASSWORD.
if [ -f "$BOOT/neon.txt" ]; then
  cp "$BOOT/neon.txt" "$EM/boot/neon.txt" || fail "copying neon.txt"
fi
sync; umount "$EM"
say "the eMMC's root is UUID $NEW"

# 4. Done
echo "Neon was written to this Nebra's eMMC on $(date -u '+%F %T') UTC." > "$BOOT/neon-flash-done.txt"
say "DONE. The board powers off now: take the card out, close the lid and power it on."
save_log; umount "$BOOT"; sync
sleep 3
[ -n "${NEON_FLASH_TEST:-}" ] || systemctl poweroff
