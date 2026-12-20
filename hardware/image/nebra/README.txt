Neon flasher card for the Nebra ROCK Pi 4 Indoor (neon-atom-nebra.img.xz).

Before: if you like, edit neon.txt here (a setup password, SSH, the region; nothing is needed in Europe).

What it does: put it in the Nebra (with balenaOS on the eMMC), connect nothing but power and power on.
balena's bootloader sees balena-image-flasher here and starts the card. Armbian on partition 1 then,
without any input:
 1. because "backup-emmc" is here: creates partition 2 (NEON-BACKUP) on the rest of the card and saves the
    whole eMMC there (emmc.img.zst, its sha256 and the partition table), checked against the eMMC. Delete
    backup-emmc to skip it (a card with a backup on it already skips it too);
 2. writes neon-emmc.img.xz (Armbian Trixie minimal for the Rock Pi 4B+ with Neon's first-boot installer)
    to the eMMC and reads it back;
 3. gives the eMMC's root file system its own UUID and puts neon.txt on it;
 4. powers off (about 11 minutes with the backup, 2 without).
Then take the card out, close the lid, connect the network cable and power on: it starts from the eMMC and
installs the atom (up to 30 minutes), then open neon.directory.
neon-flash-done.txt here holds the setup code the setup page asks for (unless neon.txt gave one).
Progress: the serial console (UART2, 1500000 baud) and the HDMI screen show "neon-flash:" lines;
neon-flash.log lands here at the end (or on failure, when it stops and does not power off).

Back to Helium: write emmc.img.zst from partition 2 back to the eMMC (zstd -dc emmc.img.zst | dd of=<eMMC>)
from a stock Armbian card, which boots through the eMMC's new bootloader.

How the card starts: resinOS_uEnv.txt redefines set_os_cmdline, which balena's boot command runs after
importing this file, to load Image, the dtb and initrd.img from here. maxcpus=4: the bootloader's old BL31
crashes the A72 cores. The initrd ends in a bootconfig block naming the serial console (balena's U-Boot
blanks console=), and its /init falls back to /dev/null when /dev/console cannot be opened.
