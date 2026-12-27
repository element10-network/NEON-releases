#!/bin/sh
# First boot of a Neon SD image: installs the station with setup.sh, using the settings in
# neon.txt on the boot partition. Runs at every boot until it has succeeded once; the
# outcome is written to neon-status.txt next to neon.txt (readable from any computer).
set -u

BOOT=/boot/firmware
[ -d "$BOOT" ] || BOOT=/boot
CONF=$BOOT/neon.txt
STATUS=$BOOT/neon-status.txt
LOG=/var/log/neon-firstboot.log
DONE=/opt/neon/.image-setup-done

[ -f "$DONE" ] && exit 0
exec >>"$LOG" 2>&1
echo "== $(date -u '+%F %T') Neon first boot (image $(cat /opt/neon/image/commit 2>/dev/null))"

status() {
    { echo "Neon atom setup: $1"; echo "Name: $(hostname); find it at neon.directory (no internet: http://$(hostname).local)"
      [ -n "${SETUP_PW_MADE:-}" ] && echo "Setup code (and the password of the \"Neon Setup\" Wi-Fi): $SETUP_PW_MADE"
      echo "($(date -u '+%F %T') UTC; full log: $LOG)"; echo
      tail -n 30 "$LOG"; } > "$STATUS"
    sync
    # And on the screen (a Nebra's eMMC cannot be read from a computer, and there is no wizard there).
    printf '\r\nNeon atom setup (%s): %s\r\n' "$(hostname)" "$1" > /dev/tty1 2>/dev/null || true
}

# What to do about a mistake in neon.txt. A Nebra's file is on its eMMC, which no computer reads: it is
# corrected on the flasher card (neon-flash.sh checks it there first; review 2026-12-21).
FIX="fix it and restart"
[ -s /etc/neon-device ] && FIX="fix it on the flasher card (FLASH-BOOT), delete neon-flash-done.txt there and run the card again"

# KEY=VALUE lines; only these keys. A comment after the value (# ...) and spaces around it
# are ignored; a value with other characters stops the setup (rather than installing with
# the defaults, e.g. EU868 on a US station).
get() {
    v=$(sed -n "s/^[[:space:]]*$1[[:space:]]*=//p" "$CONF" 2>/dev/null | tail -n 1 | tr -d '\r' \
        | sed 's/[[:space:]]#.*$//; s/^[[:space:]]*//; s/[[:space:]]*$//')
    # Not grep: it sees no line in an empty value (a key left empty or not in the file, which
    # is allowed) and fails.
    case "$v" in
        *[!A-Za-z0-9_./:-]*)
            status "neon.txt: $1 has characters that are not allowed: $FIX"
            exit 1
            ;;
    esac
    printf '%s' "$v"
}
for k in NEON_REGION NEON_PRESET NEON_DEVICE NEON_REF NEON_HELIUM; do
    v=$(get "$k") || exit 1
    if [ -n "$v" ]; then export "$k=$v"; fi
done
# A board image that knows its device (the Nebra's, build-nebra.sh: /etc/neon-device), unless neon.txt
# names one.
if [ -z "${NEON_DEVICE:-}" ] && [ -s /etc/neon-device ]; then
    v=$(tr -dc 'a-z0-9-' < /etc/neon-device)
    if [ -n "$v" ]; then export NEON_DEVICE="$v"; fi
fi

# The name: always the three-word name the board gets from its serial number (atom-name.sh:
# amber-quiet-otter). Not chosen by hand (owner 2026-11-05): NEON_NAME in an older neon.txt and a
# hostname set in Raspberry Pi Imager are ignored. The setup page asks for the person's name.
# Set now, so every status line says where the panel will be.
rename() {
    hostnamectl set-hostname "$1" 2>/dev/null || echo "$1" > /etc/hostname
    hostname "$1" 2>/dev/null || true
    if grep -q '^127\.0\.1\.1' /etc/hosts; then
        sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$1/" /etc/hosts
    else
        printf '127.0.1.1\t%s\n' "$1" >> /etc/hosts
    fi
    # A card customised in Raspberry Pi Imager (cloud-init) would write its own name back into
    # /etc/hosts at every boot: cloud-init leaves the name and /etc/hosts alone from now on (verify).
    if [ -d /etc/cloud/cloud.cfg.d ]; then
        printf 'preserve_hostname: true\nmanage_etc_hosts: false\n' > /etc/cloud/cloud.cfg.d/99-neon-hostname.cfg
    fi
    # Imager's own user-data on the card wins over that file: its name and hosts handling go too.
    if [ -f "$BOOT/user-data" ]; then
        sed -i -e "s/^hostname:.*/hostname: $1/" -e 's/^manage_etc_hosts:.*/manage_etc_hosts: false/' "$BOOT/user-data" 2>/dev/null || true
        # cloud-init reads the card's user-data again only without its own copy. That goes once cloud-init's
        # last stage has run: without the copy that stage does nothing in this start, and what Imager wrote
        # for it (SSH on) would run at the next one, perhaps after SSH was turned off in the panel **(verify)**.
        systemd-run --quiet --no-block -p After=cloud-final.service rm -f /var/lib/cloud/instance/obj.pkl 2>/dev/null \
            || rm -f /var/lib/cloud/instance/obj.pkl
    fi
}
NEW=$(sh /opt/neon/image/atom-name.sh 2>/dev/null) || NEW=
if [ -z "$NEW" ]; then
    MAC=$(cat /sys/class/net/eth0/address /sys/class/net/end0/address /sys/class/net/wlan0/address 2>/dev/null | head -n 1 | tr -d ':\n')
    NEW="atom-$(printf '%s' "${MAC:-0000}" | tail -c 4)"
fi
[ "$NEW" = "$(hostname)" ] || rename "$NEW"
status "starting"

# Wi-Fi from neon.txt: the name and password as written (spaces and symbols allowed). A raw
# WPA2 key (64 hex digits) goes the same way: NetworkManager takes it as the key itself.
raw() { sed -n "s/^[[:space:]]*$1[[:space:]]*=//p" "$CONF" 2>/dev/null | tail -n 1 | tr -d '\r'; }
WIFI_SSID=$(raw NEON_WIFI_SSID)
WIFI_PASSWORD=$(raw NEON_WIFI_PASSWORD)
WIFI_COUNTRY=$(get NEON_WIFI_COUNTRY) || exit 1
# "pl" as PL: raspi-config and the kernel's list know the codes in capitals only.
WIFI_COUNTRY=$(printf '%s' "$WIFI_COUNTRY" | tr 'a-z' 'A-Z')
# None given: the region's (owner 2026-11-04: nobody should have to edit the card, and the setup
# hotspot cannot start without a country). EU868: PL (2.4 GHz Wi-Fi is the same in every EU
# country, so the hotspot works across Europe); US915: US. The panel's Wi-Fi card changes it.
# A country already set (Raspberry Pi Imager) stays.
if [ -z "$WIFI_COUNTRY" ] && command -v raspi-config >/dev/null; then
    WIFI_COUNTRY=$(raspi-config nonint get_wifi_country 2>/dev/null | tr -d '[:space:]') || WIFI_COUNTRY=
    [ -n "$WIFI_COUNTRY" ] && status "Wi-Fi country $WIFI_COUNTRY as already set"
fi
if [ -z "$WIFI_COUNTRY" ]; then
    case "${NEON_REGION:-EU868}" in
        US*) WIFI_COUNTRY=US ;;
        *) WIFI_COUNTRY=PL ;;
    esac
    status "Wi-Fi country $WIFI_COUNTRY by default (NEON_WIFI_COUNTRY in neon.txt sets another)"
fi
# The country alone too (a station on a cable): the setup hotspot needs it to start later.
if [ -n "$WIFI_COUNTRY" ] && command -v raspi-config >/dev/null; then
    raspi-config nonint do_wifi_country "$WIFI_COUNTRY" || true
fi
if [ -n "$WIFI_SSID" ] && command -v nmcli >/dev/null; then
    status "joining Wi-Fi $WIFI_SSID"
    rfkill unblock wifi 2>/dev/null || true
    n=0
    joined=no
    while [ "$n" -lt 6 ]; do
        n=$((n + 1))
        nmcli device wifi rescan >/dev/null 2>&1
        sleep 5
        if [ -n "$WIFI_PASSWORD" ]; then
            # Without the profile an earlier try left (a wrong password): nmcli would only change its
            # password, which NetworkManager 1.50 to 1.54 refuse.
            nmcli connection delete id "$WIFI_SSID" >/dev/null 2>&1
            nmcli device wifi connect "$WIFI_SSID" password "$WIFI_PASSWORD" name "$WIFI_SSID" && { joined=yes; break; }
        else
            nmcli device wifi connect "$WIFI_SSID" && { joined=yes; break; }
        fi
    done
    # Joined: NetworkManager keeps the password (root only), so it leaves the card's open
    # partition now, whatever happens below. Not joined: it stays for the next boot's try.
    # "100 (connected)" only: "30 (disconnected)" contains "connected" too. (A flag, not the try
    # count: the sixth try's join counted as a failure, review 2026-11-19; the Wi-Fi device by type,
    # not wlan0.)
    jdev=$(nmcli -t -f DEVICE,TYPE device 2>/dev/null | awk -F: '$2 == "wifi" { print $1; exit }')
    # (Connected to that network, not another one Imager set up: review 2026-11-19.)
    if [ "$joined" = yes ] || { [ -n "$jdev" ] && nmcli -g GENERAL.STATE device show "$jdev" 2>/dev/null | grep -q '^100' \
        && [ "$(nmcli -e no -g GENERAL.CONNECTION device show "$jdev" 2>/dev/null)" = "$WIFI_SSID" ]; }; then
        sed -i 's/^\([[:space:]]*NEON_WIFI_PASSWORD[[:space:]]*=\).*/\1/' "$CONF"
    fi
fi

# SSH from neon.txt (owner, 2026-10-27): a user with a password hash (openssl passwd -6) and/or a
# public key, and SSH on, before the install, so it can be followed from another computer. The
# image has no user of its own. Empty: SSH stays as it is (off, unless Raspberry Pi Imager set it).
SSH_USER=$(get NEON_SSH_USER) || exit 1
SSH_HASH=$(raw NEON_SSH_HASH | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
SSH_KEY=$(raw NEON_SSH_KEY | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
if [ -n "$SSH_USER" ]; then
    if ! printf '%s' "$SSH_USER" | grep -Eq '^[a-z_][a-z0-9_-]{0,31}$'; then
        status "neon.txt: NEON_SSH_USER must be lowercase letters, digits, - and _ (at most 32): $FIX"
        exit 1
    fi
    case "$SSH_HASH" in ''|'$6$'*|'$5$'*|'$y$'*) ;; *)
        status "neon.txt: NEON_SSH_HASH must be a password hash from: openssl passwd -6 (it starts with \$6\$): $FIX"
        exit 1 ;;
    esac
    case "$SSH_KEY" in ''|ssh-ed25519\ *|ssh-rsa\ *|ecdsa-sha2-*\ *|sk-ssh-ed25519@openssh.com\ *|sk-ecdsa-sha2-*\ *) ;; *)
        status "neon.txt: NEON_SSH_KEY must be a public key line (ssh-ed25519 AAAA...): $FIX"
        exit 1 ;;
    esac
    # (A run after an earlier one that applied the hash and took it out of neon.txt: the user
    # already exists, with its password. The image's own "pi" exists too, with none.)
    can_login() {
        case "$(getent shadow "$1" 2>/dev/null | cut -d: -f2)" in '$'*) return 0 ;; esac
        [ -s "$(getent passwd "$1" | cut -d: -f6)/.ssh/authorized_keys" ]
    }
    if [ -z "$SSH_HASH" ] && [ -z "$SSH_KEY" ] && ! can_login "$SSH_USER"; then
        status "neon.txt: NEON_SSH_USER needs NEON_SSH_HASH or NEON_SSH_KEY (else nobody could log in): $FIX"
        exit 1
    fi
    # ("Neon login" marks it as made by neon: a reset from the panel removes it with its home.)
    id "$SSH_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo -c "Neon login" "$SSH_USER"
    # Raspberry Pi OS's "pi" waits for its first-boot dialog with no shell to log in to **(verify)**.
    case "$(getent passwd "$SSH_USER" | cut -d: -f7)" in */nologin|*/false) usermod -s /bin/bash "$SSH_USER" ;; esac
    ! [ -x /usr/bin/cancel-rename ] || /usr/bin/cancel-rename "$SSH_USER" >/dev/null 2>&1 || true
    usermod -aG sudo "$SSH_USER"
    [ -z "$SSH_HASH" ] || usermod -p "$SSH_HASH" "$SSH_USER"
    sync
    # Applied to the user: the hash leaves the card's open partition now, whatever happens below.
    sed -i 's/^\([[:space:]]*NEON_SSH_HASH[[:space:]]*=\).*/\1/' "$CONF"
    case "$(getent shadow "$SSH_USER" 2>/dev/null | cut -d: -f2)" in '$'*) HAS_PASSWORD=1 ;; *) HAS_PASSWORD= ;; esac
    if [ -n "$SSH_KEY" ]; then
        home=$(getent passwd "$SSH_USER" | cut -d: -f6)
        install -d -m 700 -o "$SSH_USER" -g "$SSH_USER" "$home/.ssh"
        grep -qxF "$SSH_KEY" "$home/.ssh/authorized_keys" 2>/dev/null || printf '%s\n' "$SSH_KEY" >> "$home/.ssh/authorized_keys"
        chown "$SSH_USER:$SSH_USER" "$home/.ssh/authorized_keys"; chmod 600 "$home/.ssh/authorized_keys"
    fi
    # With a key only there is no password for sudo: it asks for none (like the image's old pi user).
    # Written aside and checked by visudo first (a broken sudoers file stops sudo for everyone); with
    # a password since (NEON_SSH_HASH added before a restart), the rule goes again (review 2026-11-23).
    rule="/etc/sudoers.d/010-neon-$SSH_USER"
    if [ -z "$HAS_PASSWORD" ]; then
        printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$SSH_USER" > "/etc/sudoers.d/.010-neon-$SSH_USER.tmp"
        chmod 440 "/etc/sudoers.d/.010-neon-$SSH_USER.tmp"
        if ! command -v visudo >/dev/null || visudo -cf "/etc/sudoers.d/.010-neon-$SSH_USER.tmp" >/dev/null; then
            mv -f "/etc/sudoers.d/.010-neon-$SSH_USER.tmp" "$rule"
        else
            rm -f "/etc/sudoers.d/.010-neon-$SSH_USER.tmp"
            echo "the sudo rule for $SSH_USER was refused by visudo: not written"
        fi
    else
        rm -f "$rule"
    fi
    systemctl enable --now ssh 2>/dev/null || systemctl enable --now sshd 2>/dev/null || true
    echo "SSH on for $SSH_USER"
fi
# The setup password (owner 2026-11-08): the setup Wi-Fi's password, and the setup code the
# panel's setup page asks for. Optional (owner 2026-12-21: someone else on the network taking the
# panel first is too rare to make every owner read a code off the card): empty
# means an open setup Wi-Fi and no code, as before 2026-11-10 (a key backup is then restored only
# after the setup). A first boot run again (an install that failed, a power cut) finds
# neon.txt's field emptied below and takes the kept one.
SETUP_PW=$(raw NEON_SETUP_PASSWORD | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
if [ -z "$SETUP_PW" ] && [ -s /opt/neon/setup-code ]; then
    SETUP_PW=$(cat /opt/neon/setup-code)
    [ -e /opt/neon/setup-code.made ] && SETUP_PW_MADE=$SETUP_PW
fi
if [ -n "$SETUP_PW" ]; then
    case ${#SETUP_PW} in
        [8-9] | [1-5][0-9] | 6[0-3]) ;;
        *) status "neon.txt: NEON_SETUP_PASSWORD needs 8 to 63 characters: $FIX"; exit 1 ;;
    esac
    # Printable ASCII only, as a Wi-Fi password (the setup page sends it in a header, which
    # carries nothing else).
    if printf '%s' "$SETUP_PW" | LC_ALL=C grep -q '[^ -~]'; then
        status "neon.txt: NEON_SETUP_PASSWORD may have letters, digits, spaces and the usual signs only (no accented letters): $FIX"
        exit 1
    fi
    mkdir -p /opt/neon
    (umask 077 && printf '%s\n' "$SETUP_PW" > /opt/neon/setup-code)
    if [ -n "${SETUP_PW_MADE:-}" ]; then : > /opt/neon/setup-code.made; else rm -f /opt/neon/setup-code.made; fi
    # The installed atom's setup Wi-Fi (neon-hotspot.sh) keeps the same password.
    q=$(printf '%s' "$SETUP_PW" | sed "s/'/'\\\\''/g")
    (umask 077 && printf "HOTSPOT_PASSWORD='%s'\n" "$q" > /opt/neon/hotspot.conf)
    sync
    # Kept on the atom now: not left readable on the card's open partition (a password reused
    # elsewhere; neon-status.txt shows the code for the setup page).
    sed -i 's/^\([[:space:]]*NEON_SETUP_PASSWORD[[:space:]]*=\).*/\1/' "$CONF"
fi
# What Raspberry Pi OS's first-boot dialog (switched off in our image) undoes at its end: a warning at every SSH
# login that no user is set up, and no login prompt on the first console **(verify)**.
if [ -e /etc/ssh/sshd_config.d/rename_user.conf ]; then
    rm -f /etc/ssh/sshd_config.d/rename_user.conf
    systemctl try-reload-or-restart ssh 2>/dev/null || true
fi
systemctl enable getty@tty1 2>/dev/null && systemctl start --no-block getty@tty1 2>/dev/null || true
# SSH chosen in Raspberry Pi Imager: its own setup turns it on only after the install (cloud-init's last
# stage waits for this one), so the install could not be followed over it; and Imager 2.0.0 to 2.0.8 write
# only "enable_ssh: true", which cloud-init does not know **(verify)**.
if grep -Eq '^enable_ssh: *true|systemctl, enable, --now, ssh' "$BOOT/user-data" 2>/dev/null; then systemctl enable --now ssh 2>/dev/null || true; fi
status "waiting for the network"
# No network after 2 minutes: the atom opens its setup Wi-Fi, "Neon Setup XXXX" (the same as the
# installed atom's, neon-hotspot.sh), and a phone that joins it is shown neon-firstwifi.py's page:
# choose the Wi-Fi, and the atom joins it and installs (owner 2026-11-05: not everyone can use a
# cable). A cable plugged in meanwhile works too: the hotspot closes once the internet is there.
CON=neon-setup
RUN=/run/neon
mkdir -p "$RUN"
WDEV=$(nmcli -t -f DEVICE,TYPE device 2>/dev/null | awk -F: '$2 == "wifi" { print $1; exit }')
SETUP_SSID="Neon Setup $(hostname | tr -d '\n' | sha256sum | cut -c1-4 | tr 'a-f' 'A-F')"
ap_on() { nmcli -t -f NAME connection show --active 2>/dev/null | grep -qx "$CON"; }
ap_start() {
    rfkill unblock wifi 2>/dev/null || true
    # The networks around, for the page (the radio cannot scan while it is the access point).
    nmcli device wifi rescan ifname "$WDEV" >/dev/null 2>&1
    sleep 5
    nmcli -t -f SSID,SIGNAL,SECURITY device wifi list ifname "$WDEV" > "$RUN/wifi-scan.txt.tmp" 2>/dev/null \
        && mv "$RUN/wifi-scan.txt.tmp" "$RUN/wifi-scan.txt"
    # Every name on the hotspot leads to the atom, so phones open the page by themselves.
    mkdir -p /etc/NetworkManager/dnsmasq-shared.d
    echo 'address=/#/10.42.0.1' > /etc/NetworkManager/dnsmasq-shared.d/neon-captive.conf
    nmcli connection delete "$CON" >/dev/null 2>&1
    nmcli connection add type wifi ifname "$WDEV" con-name "$CON" autoconnect no ssid "$SETUP_SSID" \
        802-11-wireless.mode ap 802-11-wireless.band bg ipv4.method shared ipv6.method ignore >/dev/null \
        && { [ -z "$SETUP_PW" ] || nmcli connection modify "$CON" wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$SETUP_PW"; } \
        && nmcli connection up "$CON" >/dev/null
}
ap_stop() { nmcli connection delete "$CON" >/dev/null 2>&1; }
# A Wi-Fi it knows besides its own (neon.txt, Imager, one chosen on the page): worth stepping aside for.
knows_wifi() { nmcli -t -f TYPE,NAME connection show 2>/dev/null | grep '^802-11-wireless:' | grep -vqx "802-11-wireless:$CON"; }
# Without iw it cannot tell: never aside then (a phone on it would be dropped).
nobody_on() { command -v iw >/dev/null && [ -z "$(iw dev "$WDEV" station dump 2>/dev/null)" ]; }
offline_since=$(date +%s)
ap_since=0
PAGE_PID=
i=0
# Waits as long as it takes (a cable plugged in later, a router still starting, the page's Wi-Fi).
until getent hosts api.github.com >/dev/null 2>&1; do
    i=$((i + 1))
    now=$(date +%s)
    # A join from the page that never finished (the page was killed): forgotten after 10 minutes.
    if [ -f "$RUN/joining" ] && [ $((now - $(stat -c %Y "$RUN/joining" 2>/dev/null || echo 0))) -ge 600 ]; then
        rm -f "$RUN/joining"
    fi
    if [ -z "$WDEV" ] || ! command -v python3 >/dev/null \
        || systemctl is-enabled -q neon-hotspot 2>/dev/null; then
        # (An install cut short already set up the installed hotspot: that one runs it.)
        # Without NetworkManager (a Nebra) there is only the cable (review 2026-12-21).
        if [ "$i" -eq 24 ] && command -v nmcli >/dev/null; then
            status "no network yet: the first start needs one (connect the network cable, or Wi-Fi in neon.txt or Raspberry Pi Imager with its country); still waiting"
        elif [ "$i" -eq 24 ]; then
            status "no network yet: the first start needs one (connect the network cable); still waiting"
        fi
    elif [ -f "$RUN/joined" ]; then
        # Just joined from the page: 3 minutes for the internet before the hotspot opens again.
        rm -f "$RUN/joined"
        # That one counts now, not neon.txt's (tried again after a restart, it would take its place).
        sed -i 's/^\([[:space:]]*NEON_WIFI_\(SSID\|PASSWORD\)[[:space:]]*=\).*/\1/' "$CONF" || true
        offline_since=$((now + 60))
        joined_wait=1
        status "joined the Wi-Fi chosen on the setup page; waiting for the internet"
    elif [ -f "$RUN/joining" ]; then
        :
    elif ap_on; then
        # The page behind it, should it have stopped.
        if [ -z "$PAGE_PID" ] || ! kill -0 "$PAGE_PID" 2>/dev/null; then
            python3 /opt/neon/image/neon-firstwifi.py "$WDEV" &
            PAGE_PID=$!
        fi
        # A minute aside for a known Wi-Fi (a router that was off): every 10 minutes with nobody
        # on it, every 30 in any case (a phone that saved this network stays on it).
        if knows_wifi && { { [ $((now - ap_since)) -ge 600 ] && nobody_on; } || [ $((now - ap_since)) -ge 1800 ]; }; then
            ap_stop
            offline_since=$((now - 60))
        fi
    elif [ $((now - offline_since)) -ge 120 ]; then
        if [ "${joined_wait:-}" = 1 ]; then
            echo "No internet came through on the network chosen: check the router, or choose another network." > "$RUN/firstwifi-status"
            joined_wait=
        fi
        if [ -z "$PAGE_PID" ] || ! kill -0 "$PAGE_PID" 2>/dev/null; then
            python3 /opt/neon/image/neon-firstwifi.py "$WDEV" &
            PAGE_PID=$!
        fi
        if ap_start; then
            ap_since=$now
            status "no network: join the Wi-Fi \"$SETUP_SSID\" with a phone and choose the network there (or connect the network cable)"
        else
            status "no network, and the setup Wi-Fi did not start (Wi-Fi country?): connect the network cable; again in 10 minutes"
            offline_since=$((now + 480))
        fi
    fi
    sleep 5
done
# Online: the first start's hotspot and page give way to the install (neond's own take over).
if [ -n "$PAGE_PID" ]; then kill "$PAGE_PID" 2>/dev/null || true; fi
ap_on && ap_stop

status "installing (the packet forwarder is built here: up to 30 minutes)"
tries=0
# (setup.sh first repairs what a power cut in an earlier try left of the packages and the scripts.)
# (Only this try's part of the log names the reason.)
from=$(wc -l < "$LOG")
until NEON_FIRSTBOOT=1 sh /opt/neon/image/setup.sh; do
    # As long as it takes (review 2026-12-27: it gave up after three quick tries, and an atom whose internet
    # was away for a few minutes stayed dead until someone unplugged it): a minute apart twice, then 5, 10,
    # 20 and every 30 minutes, each time once the internet is there.
    tries=$((tries + 1))
    case $tries in 1 | 2) pause=1 ;; 3) pause=5 ;; 4) pause=10 ;; 5) pause=20 ;; *) pause=30 ;; esac
    why=$(tail -n +$((from + 1)) "$LOG" | grep -aE '^(ERROR|E|fatal): ' | tail -n 1)
    status "the install did not finish${why:+ (${why#*: })}; trying again in $pause min"
    sleep $((pause * 60))
    until getent hosts api.github.com >/dev/null 2>&1; do sleep 10; done
    status "installing again (try $((tries + 1)))"
    from=$(wc -l < "$LOG")
done

# (What was installed is on the disk before the mark that says so: review 2026-12-21.)
sync
touch "$DONE"
# Installed (over a cable, with the Wi-Fi not joined): the password does not stay on the card.
sed -i 's/^\([[:space:]]*NEON_WIFI_PASSWORD[[:space:]]*=\).*/\1/' "$CONF"
IP=$(hostname -I 2>/dev/null | cut -d' ' -f1)
status "done. Open neon.directory to finish the setup (no internet: http://$(hostname).local, or http://${IP:-<the atom's address>}:8080)"
systemctl disable neon-firstboot.service 2>/dev/null || true
