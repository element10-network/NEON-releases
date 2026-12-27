#!/bin/sh
# Tries again what an install could not finish (a download that failed): the local name and setup
# Wi-Fi (network.sh), and Helium's gateway software (helium.sh), without which the hotspot's chip never
# signs the atom's key. setup.sh leaves network.todo or helium.todo and starts neon-finish.service,
# which runs this until both are done, also after a restart (review 2026-12-27: they stayed undone for
# good, and the atom got no certificate).
set -u
PREFIX=${NEON_PREFIX:-/opt/neon}
HERE=$(cd "$(dirname "$0")" && pwd)
pause=120
while :; do
    left=
    if [ -e "$PREFIX/network.todo" ]; then
        # What setup.sh does before its packages: a power cut left dpkg interrupted, lists out of date.
        export DEBIAN_FRONTEND=noninteractive
        dpkg --force-confdef --force-confold --configure -a </dev/null || true
        apt-get -o DPkg::Lock::Timeout=300 update -q </dev/null || true
        apt-get -o DPkg::Lock::Timeout=300 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
            -f install -y -q </dev/null || true
        if sh "$HERE/network.sh"; then rm -f "$PREFIX/network.todo"; else left=1; apt-get clean || true; fi
    fi
    if [ -e "$PREFIX/helium.todo" ]; then
        own=$(sed -n 's/^lorawan *= *"\([^"]*\)".*/\1/p' "$PREFIX/neond.toml" 2>/dev/null | tail -n 1)
        read -r device region asked < "$PREFIX/helium.todo" || true
        # Turned off since, or the owner's own LoRaWAN server in the settings (unless Helium was asked for by
        # name, NEON_HELIUM=1): left out, as setup.sh does.
        if [ -e "$PREFIX/helium.off" ] || { [ -z "${asked:-}" ] && [ -n "$own" ] && [ "$own" != 127.0.0.1:1680 ]; }; then
            rm -f "$PREFIX/helium.todo"
        elif sh "$HERE/helium.sh" "${device:-}" "${region:-}"; then
            rm -f "$PREFIX/helium.todo"
        else
            left=1
        fi
    fi
    [ -n "$left" ] || break
    echo "not finished yet: again in $((pause / 60)) minutes"
    sleep "$pause"
    [ "$pause" -ge 1800 ] || pause=$((pause * 2))
done
echo "the install is finished"
systemctl disable neon-finish.service 2>/dev/null || true
