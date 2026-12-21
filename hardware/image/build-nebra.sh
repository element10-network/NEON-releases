#!/bin/sh
# Build the Neon flasher card for the Nebra ROCK Pi 4 Indoor (hardware/devices/nebra-rockpi4.md, "The
# flasher"): the card the Nebra boots through balenaOS's bootloader on its eMMC, which backs up the eMMC
# (optional), writes Neon to it and powers off. Card 11, built by hand on 2026-12-19, as a script:
#   - the eMMC's image, neon-emmc.img.xz: Armbian Trixie minimal for the Rock Pi 4B+ with the SPI and I2C
#     overlays, /etc/neon-device and the Pi image's first-boot installer (neon-firstboot);
#   - the card: partition 1 the same Armbian (its own UUID) with neon-flash.service (no resize), partition 4
#     a FAT32 FLASH-BOOT with the kernel, the dtb, the initrd (with a fixed /init and a bootconfig),
#     resinOS_uEnv.txt, balena-image-flasher, neon-emmc.img.xz and neon.txt.
# Nothing runs inside the image (no chroot): any Linux machine, as root, with loop devices.
#
#   sudo sh hardware/image/build-nebra.sh neon-atom-nebra.img.xz
#
# NEON_NEBRA_BASE: another Armbian Rock Pi 4B+ image (URL, file:// for a local one), with its SHA-256 in
# NEON_NEBRA_BASE_SHA256. Temporary files (about 5 GB) go to TMPDIR.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
NEBRA=$HERE/nebra
REPO=$(cd "$HERE/../.." && pwd)
OUT=${1:-neon-atom-nebra.img.xz}
# Armbian 26.11.3, the one card 11 carried (2026-12-19); its SHA-256 as Armbian publishes it (.sha).
BASE_URL=https://dl.armbian.com/rockpi-4bplus/archive/Armbian_26.11.3_Rockpi-4bplus_trixie_current_6.18.65_minimal.img.xz
BASE_SHA256=550a8bb2a5367428162e2956f7215f550c945d60a94442765608a162559f9b03
if [ -n "${NEON_NEBRA_BASE:-}" ]; then
    BASE_URL=$NEON_NEBRA_BASE
    BASE_SHA256=${NEON_NEBRA_BASE_SHA256:?set NEON_NEBRA_BASE_SHA256 for NEON_NEBRA_BASE}
fi
# The device tree the card's U-Boot commands load (resinOS_uEnv.txt names it).
DTB=rk3399-rock-pi-4b-plus.dtb

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
for t in curl xz sfdisk losetup blkid e2fsck tune2fs mkfs.vfat mcopy cpio gzip truncate od; do
    command -v "$t" >/dev/null || { echo "missing: $t" >&2; exit 1; }
done

WORK=$(mktemp -d "${TMPDIR:-/tmp}/neon-nebra.XXXXXX")
MNT=$WORK/mnt
LOOPS=""
cleanup() {
    umount "$MNT" 2>/dev/null || true
    for l in $LOOPS; do losetup -d "$l" 2>/dev/null || true; done
    rm -rf "$WORK"
}
trap cleanup EXIT
fail() { echo "$*" >&2; exit 1; }

# A partition of an image file as its own loop device (by offset: no partition scanning, no udev).
attach() {
    LOOP_DEV=$(losetup -f --show -o $(($2 * 512)) --sizelimit $(($3 * 512)) "$1")
    LOOPS="$LOOP_DEV $LOOPS"
}
detach() {
    losetup -d "$1"
    LOOPS=$(echo " $LOOPS " | sed "s| $1 | |")
}
mount_p1() { attach "$1" "$P1_START" "$P1_SIZE"; P1_DEV=$LOOP_DEV; mount "$P1_DEV" "$MNT"; }
umount_p1() {
    sync
    umount "$MNT"
    e2fsck -fy "$P1_DEV" >/dev/null || [ $? -le 1 ] || fail "e2fsck on $1"
    detach "$P1_DEV"
}
# Root's password locked (Armbian's is 1234, and its sshd lets root in with it: anyone on the network
# could). SSH for a person: NEON_SSH_* in neon.txt.
lock_root() {
    sed -i 's/^root:\([^:!*][^:]*\):/root:!\1:/' "$MNT/etc/shadow"
    grep -q '^root:[!*]' "$MNT/etc/shadow" || fail "root's password not locked"
}
# No Armbian first-login wizard (owner 2026-12-20: "users won't do that"): it logged root in on the
# screen and asked for a password, a user, a time zone. Nobody sits at a Nebra; the screen shows Neon's
# own progress instead (neon-firstboot.sh, neon-flash.sh) above a plain login prompt.
no_wizard() {
    rm -f "$MNT/root/.not_logged_in_yet"
    rm -f "$MNT/etc/systemd/system/getty@.service.d/override.conf" "$MNT/etc/systemd/system/serial-getty@.service.d/override.conf"
    rmdir "$MNT/etc/systemd/system/getty@.service.d" "$MNT/etc/systemd/system/serial-getty@.service.d" 2>/dev/null || true
    [ ! -e "$MNT/root/.not_logged_in_yet" ] || fail "the first-login wizard is still on"
    ! grep -rqs -- '--autologin' "$MNT/etc/systemd/system" || fail "a console still logs root in by itself"
}
le32() {
    # shellcheck disable=SC2059
    printf "$(printf '\\%03o\\%03o\\%03o\\%03o' $(($1 & 255)) $(($1 >> 8 & 255)) $(($1 >> 16 & 255)) $(($1 >> 24 & 255)))"
}

mkdir -p "$MNT"
echo "==> Base image: $BASE_URL"
curl -fL --retry 3 -o "$WORK/base.img.xz" "$BASE_URL"
echo "$BASE_SHA256  $WORK/base.img.xz" | sha256sum -c - || fail "base image SHA-256 mismatch"
xz -d "$WORK/base.img.xz"
IMG=$WORK/base.img
# Armbian's image: one partition, its own bootloader in front of it.
[ "$(sfdisk -d "$IMG" | grep -c ' : start=')" = 1 ] || fail "the base image does not have exactly one partition"
# shellcheck disable=SC2046
set -- $(sfdisk -d "$IMG" | sed -n 's/^.* : start= *\([0-9]*\), size= *\([0-9]*\),.*/\1 \2/p')
P1_START=$1 P1_SIZE=$2
# The card starts as the same image (sparse copy); the eMMC's is made from base.img in place.
cp --sparse=always "$IMG" "$WORK/card.img"

echo "==> The eMMC's image: overlays, the device, the first-boot installer"
mount_p1 "$IMG"
ENV=$MNT/boot/armbianEnv.txt
[ -f "$ENV" ] || fail "no /boot/armbianEnv.txt in the base image"
ROOT_UUID=$(sed -n 's/^rootdev=UUID=//p' "$ENV")
[ "$ROOT_UUID" = "$(blkid -p -s UUID -o value "$P1_DEV")" ] || fail "armbianEnv.txt's rootdev is not partition 1"
# SPI1 on the Pi-layout header as /dev/spidev1.0, I2C7 (the ECC608): as on the test bench (2026-12-19).
sed -i '/^overlays=/d; /^param_spidev_/d' "$ENV"
[ -z "$(tail -c 1 "$ENV")" ] || echo >> "$ENV"
printf 'overlays=spi-spidev i2c7\nparam_spidev_spi_bus=1\nparam_spidev_max_freq=10000000\n' >> "$ENV"
for o in spi-spidev i2c7; do
    [ -f "$MNT/boot/dtb/rockchip/overlay/rockchip-rk3399-$o.dtbo" ] || fail "no overlay $o in the base image"
done
echo nebra-rockpi4 > "$MNT/etc/neon-device"
install -d "$MNT/opt/neon/image"
install -m 755 "$REPO/hardware/scripts/setup.sh" "$MNT/opt/neon/image/setup.sh"
install -m 755 "$REPO/hardware/scripts/atom-name.sh" "$MNT/opt/neon/image/atom-name.sh"
install -m 755 "$HERE/neon-firstboot.sh" "$MNT/usr/local/sbin/neon-firstboot"
install -m 644 "$HERE/neon-firstboot.service" "$MNT/etc/systemd/system/neon-firstboot.service"
ln -sf /etc/systemd/system/neon-firstboot.service "$MNT/etc/systemd/system/multi-user.target.wants/neon-firstboot.service"
# (The flasher puts FLASH-BOOT's copy here, edited or not.)
install -m 644 "$NEBRA/neon.txt" "$MNT/boot/neon.txt"
git -C "$REPO" rev-parse --short HEAD 2>/dev/null > "$MNT/opt/neon/image/commit" || echo unknown > "$MNT/opt/neon/image/commit"
echo "$BASE_URL $BASE_SHA256" > "$MNT/opt/neon/image/base"
lock_root
no_wizard
umount_p1 "the eMMC's image"
EMMC_SIZE=$(stat -c %s "$IMG")
xz -T0 -9 -c "$IMG" > "$WORK/neon-emmc.img.xz"
rm -f "$IMG"

echo "==> The card's partition 1: the flasher"
IMG=$WORK/card.img
F4=$WORK/f4
mkdir -p "$F4" "$WORK/cpio"
# Its own UUID, not the eMMC's image's (both are one Armbian): with the same, a card started after a power
# cut in the middle of the flash could take the half-written eMMC for its root, and the flasher never ran
# (review 2026-12-21). A new one for each build (checked just before: tune2fs wants that).
CARD_UUID=$(cat /proc/sys/kernel/random/uuid)
attach "$IMG" "$P1_START" "$P1_SIZE"
e2fsck -fy "$LOOP_DEV" >/dev/null || [ $? -le 1 ] || fail "e2fsck on the card"
tune2fs -U "$CARD_UUID" "$LOOP_DEV" >/dev/null || fail "the card's UUID"
detach "$LOOP_DEV"
mount_p1 "$IMG"
[ "$(blkid -p -s UUID -o value "$P1_DEV")" = "$CARD_UUID" ] || fail "the card's UUID"
B=$MNT/boot
sed -i "s/$ROOT_UUID/$CARD_UUID/g" "$B/armbianEnv.txt" "$MNT/etc/fstab"
for f in "$B/armbianEnv.txt" "$MNT/etc/fstab"; do
    { grep -q "UUID=$CARD_UUID" "$f" && ! grep -q "$ROOT_UUID" "$f"; } || fail "the card's UUID is not in ${f#"$MNT"}"
done
KIMG=$(readlink "$B/Image") || fail "no /boot/Image link"
KVER=${KIMG#vmlinuz-}
[ "$(sed -n 's/^fdtfile=//p' "$B/armbianEnv.txt")" = "rockchip/$DTB" ] || fail "armbianEnv.txt's fdtfile is not rockchip/$DTB"
cp "$B/$KIMG" "$F4/Image"
cp "$B/dtb/rockchip/$DTB" "$F4/$DTB"
# The initrd's /init with one change (card 10): balena's U-Boot blanks console=, so /dev/console may not
# open, and the redirect of its last exec would end PID 1. Appended as a second cpio, which wins.
gzip -dc "$B/initrd.img-$KVER" | (cd "$WORK/cpio" && cpio -id --quiet init) || fail "no init in the initrd (not one gzip cpio?)"
# shellcheck disable=SC2016
LAST='exec run-init ${drop_caps} "${rootmnt}" "${init}" "$@" <"${rootmnt}/dev/console" >"${rootmnt}/dev/console" 2>&1'
[ "$(grep -cxF "$LAST" "$WORK/cpio/init")" = 1 ] || fail "the initrd's init does not end as expected"
awk -v last="$LAST" '$0 == last {
    print "# Neon: balena'"'"'s bootloader blanks console=, so /dev/console may not open; a failed redirect would end PID 1."
    print "neon_con=\"${rootmnt}/dev/console\""
    print "( : <\"${neon_con}\" ) 2>/dev/null || neon_con=\"${rootmnt}/dev/null\""
    print "exec run-init ${drop_caps} \"${rootmnt}\" \"${init}\" \"$@\" <\"${neon_con}\" >\"${neon_con}\" 2>&1"
    next } { print }' "$WORK/cpio/init" > "$WORK/cpio/init.new"
mv "$WORK/cpio/init.new" "$WORK/cpio/init"
chmod 755 "$WORK/cpio/init"
cp "$B/initrd.img-$KVER" "$F4/initrd.img"
(cd "$WORK/cpio" && echo init | cpio -o -H newc -R 0:0 --quiet) | gzip -9n >> "$F4/initrd.img"
# A bootconfig block on the end (the kernel's format: the text, NUL-padded to 4 bytes, its size and
# byte sum as little-endian 32-bit words, the magic): the serial console U-Boot cannot blank.
printf 'kernel.console = "ttyS2,1500000n8"\n' > "$WORK/bootconfig"
n=$(stat -c %s "$WORK/bootconfig")
head -c $((((n + 4) / 4) * 4 - n)) /dev/zero >> "$WORK/bootconfig"
SUM=$(od -An -v -tu1 "$WORK/bootconfig" | tr -s ' ' '\n' | awk '{ s += $1 } END { print s }')
{ cat "$WORK/bootconfig"; le32 "$(stat -c %s "$WORK/bootconfig")"; le32 "$SUM"; printf '#BOOTCONFIG\n'; } >> "$F4/initrd.img"
# boot.scr stays (owner 2026-12-20): once the eMMC holds Armbian's U-Boot (it looks at the card first, and
# finds /boot/boot.scr on partition 1), the card still boots, to write the eMMC again (a reinstall, the
# test bench). balena's U-Boot never reads it: resinOS_uEnv.txt boots from partition 4. A card left in
# after its flash does not write again: neon-flash.sh stops at neon-flash-done.txt.
[ -f "$B/boot.scr" ] || fail "no /boot/boot.scr on the card"
# Partition 1 keeps its size: the backup partition goes behind partition 4.
rm -f "$MNT/etc/systemd/system/multi-user.target.wants/armbian-resize-filesystem.service"
ln -sf /dev/null "$MNT/etc/systemd/system/armbian-resize-filesystem.service"
# A login on the serial console (the kernel's console from the bootconfig).
install -d "$MNT/etc/systemd/system/serial-getty@ttyS2.service.d"
install -m 644 "$NEBRA/serial-getty-ttyS2.conf" "$MNT/etc/systemd/system/serial-getty@ttyS2.service.d/override.conf"
ln -sf /usr/lib/systemd/system/serial-getty@.service "$MNT/etc/systemd/system/getty.target.wants/serial-getty@ttyS2.service"
install -m 755 "$NEBRA/neon-flash.sh" "$MNT/usr/local/sbin/neon-flash.sh"
install -m 644 "$NEBRA/neon-flash.service" "$MNT/etc/systemd/system/neon-flash.service"
ln -sf /etc/systemd/system/neon-flash.service "$MNT/etc/systemd/system/multi-user.target.wants/neon-flash.service"
for t in zstd sfdisk partx wipefs blkdiscard tune2fs mkfs.ext4 xz; do
    [ -e "$MNT/usr/bin/$t" ] || [ -e "$MNT/usr/sbin/$t" ] || fail "the card's Armbian has no $t (the flasher needs it)"
done
lock_root
no_wizard
umount_p1 "the card"
sed "s/@ROOT_UUID@/$CARD_UUID/" "$NEBRA/resinOS_uEnv.txt" > "$F4/resinOS_uEnv.txt"
grep -q "root=UUID=$CARD_UUID " "$F4/resinOS_uEnv.txt" || fail "resinOS_uEnv.txt"
cp "$NEBRA/balena-image-flasher" "$NEBRA/README.txt" "$NEBRA/neon.txt" "$F4/"
# The backup by default (card 11); deleting this file skips it.
: > "$F4/backup-emmc"
mv "$WORK/neon-emmc.img.xz" "$F4/neon-emmc.img.xz"

echo "==> The card's partition 4: FLASH-BOOT"
# Behind partition 1 on a 1 MiB boundary; 512 MiB as card 11, more if the files need it.
P4_START=$((((P1_START + P1_SIZE + 2047) / 2048) * 2048))
NEED=$(($(du -sb "$F4" | cut -f1) / 512 + 131072))
P4_SIZE=$(((NEED + 2047) / 2048 * 2048))
[ "$P4_SIZE" -ge 1048576 ] || P4_SIZE=1048576
truncate -s $(((P4_START + P4_SIZE) * 512)) "$IMG"
# Numbered 4 (balena's U-Boot looks there): the whole table again with the line added.
{ sfdisk -d "$IMG"; echo "${IMG}4 : start=$P4_START, size=$P4_SIZE, type=c"; } | sfdisk -q --no-reread --no-tell-kernel "$IMG"
[ "$(sfdisk -d "$IMG" | grep -c "^${IMG}[14] : start=")" = 2 ] || fail "the card's partition table"
attach "$IMG" "$P4_START" "$P4_SIZE"
P4_DEV=$LOOP_DEV
mkfs.vfat -F 32 -n FLASH-BOOT "$P4_DEV" >/dev/null
detach "$P4_DEV"
# Copied with mtools: no vfat module needed (containers often lack it).
mcopy -i "$IMG@@$((P4_START * 512))" "$F4"/* ::/
mdir -i "$IMG@@$((P4_START * 512))" -b ::/ | grep -q '/neon-emmc.img.xz$' || fail "FLASH-BOOT has no neon-emmc.img.xz"

echo "==> Image"
xz -T0 -9 -c "$IMG" > "$OUT"
(cd "$(dirname "$OUT")" && sha256sum "$(basename "$OUT")" > "$(basename "$OUT").sha256")
echo "Done: $OUT ($(stat -c %s "$OUT") bytes; the card $(stat -c %s "$IMG") bytes, the eMMC's image $EMMC_SIZE bytes)"
