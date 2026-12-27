Neon flasher card for the Nebra ROCK Pi 4 Indoor (neon-atom-nebra.img.xz).

Before: if you like, edit neon.txt here (a setup password, SSH, the region; nothing is needed in Europe).

What it does: put it in the Nebra (with balenaOS on the eMMC), connect nothing but power and power on.
balena's bootloader sees balena-image-flasher here and starts the card. Armbian on partition 1 then,
without any input:
 0. checks neon.txt: with a mistake in it, it stops before it writes anything (the reason is on the HDMI
    screen and in neon-flash.log here). Correct neon.txt and run the card again;
 1. because "backup-emmc" is here: creates partition 2 (NEON-BACKUP) on the rest of the card and saves the
    whole eMMC there (emmc-<its number>.img.zst, its sha256 and the partition table), checked against the eMMC. Delete
    backup-emmc to skip it (a card with this Nebra's backup on it already skips it too);
 2. writes neon-emmc.img.xz (Armbian Trixie minimal for the Rock Pi 4B+ with Neon's first-boot installer)
    to the eMMC and reads it back;
 3. gives the eMMC's root file system its own UUID and puts neon.txt on it;
 4. powers off (about 11 minutes with the backup, 2 without).
Then take the card out, close the lid, connect the network cable and power on: it starts from the eMMC and
installs the atom (up to 30 minutes), then open neon.directory and finish its setup page AT ONCE: until it
is saved the atom is open to anyone on your network, and whoever saves it first owns it. If the page will
not let you (it asks to log in, or says it is set up, and it was not you), someone else did: delete
neon-flash-done.txt here and run the card again. NEON_SETUP_PASSWORD in neon.txt prevents it.
neon-flash-done.txt here says when the eMMC was written.
Left in, the card starts again (the eMMC's new bootloader looks at the card first), sees neon-flash-done.txt
and only powers off: take it out. To install again later (a reinstall), delete neon-flash-done.txt here,
put the card in and power on: it writes the eMMC again.
Progress: the serial console (UART2, 1500000 baud) and the HDMI screen show "neon-flash:" lines;
neon-flash.log lands here at the end (or on failure, when it stops and does not power off).

Back to Helium: write emmc-<number>.img.zst from partition 2 back to the eMMC (zstd -dc emmc-*.img.zst | dd of=<eMMC>)
from a stock Armbian card, which boots through the eMMC's new bootloader.

How the card starts: resinOS_uEnv.txt redefines set_os_cmdline, which balena's boot command runs after
importing this file, to load Image, the dtb and initrd.img from here. maxcpus=4: the bootloader's old BL31
crashes the A72 cores. The initrd ends in a bootconfig block naming the serial console (balena's U-Boot
blanks console=), and its /init falls back to /dev/null when /dev/console cannot be opened.
