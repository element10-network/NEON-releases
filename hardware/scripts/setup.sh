#!/bin/sh
# One-line Neon station install, on a fresh Raspberry Pi OS Lite (64-bit):
#
#   curl -fsSL https://raw.githubusercontent.com/element10-network/NEON-releases/main/hardware/scripts/setup.sh | sudo sh
#
# element10-network/NEON-releases is public: the signed releases and these scripts (the Release
# workflow copies them there from the private source, element10-network/NEON). No token is
# needed, except to build from the source (NEON_SOURCE=1 NEON_TOKEN=...); the token is then
# kept in /opt/neon/github.token (readable by root only) for later runs.
#
# Installs the patched packet forwarder (install.sh), the newest signed neond
# release (or builds it from source if there is none), the systemd services, and
# starts the web panel on port 8080, where the first-run setup page asks for a
# station name and password. Run it again to repair or reinstall; settings stay.
# network.sh then gives the station a local name (http://<hostname>.local, port 80 leads to
# the panel) and, with Wi-Fi, the setup hotspot for when it has no network.
#
# Options, as environment variables (put them after sudo: sudo NEON_PRESET=ShortFast sh):
#   NEON_DEVICE   rak-v2 (default) | nebra-rockpi4      see hardware/devices/
#   NEON_REGION   EU868 (default) | US915; a rerun keeps the installed one
#   NEON_PRESET   the local mesh's Meshtastic preset (default LongFast; a rerun keeps the atom's,
#                 as last set in the panel); the panel can change it later
#   NEON_HELIUM   1 (default) | 0: on a hotspot with its ECC608 (rak-v2), install Helium's gateway
#                 software with the hotspot's key (helium.sh): it signs the atom's key, which
#                 photons need, and keeps the hotspot serving Helium sensors. Done once; 0 skips it
#   NEON_REF      git branch or tag to install the scripts from, unchecked (default: the newest
#                 release's tag, its scripts checked against its signed scripts.txt)
#   NEON_SOURCE=1 build neond from the private source instead of downloading the release
#   NEON_TOKEN    with NEON_SOURCE=1: GitHub token for the source (fine-grained, Contents: read-only)
set -eu
# All of it in one function run on the last line: a download cut short (curl | sh) runs nothing,
# not half the script (review 2026-11-15: one cut inside a here-document left neond.env without
# its arguments for good).
main() {
# Under systemd (the SD image's first boot) HOME is not set; rustup and cargo need it.
export HOME="${HOME:-/root}"

PREFIX=/opt/neon
# A rerun keeps the station's region and preset unless given again: the preset as the panel
# saved it (neond.toml), else the install's (NEON_PRESET in neond.env, or --preset before 0.4.126).
ENV_ARGS=$(sed -n 's/^NEOND_ARGS=//p' "$PREFIX/neond.env" 2>/dev/null || true)
OLD_PRESET=$(sed -n 's/^preset *= *"\([A-Za-z]*\)".*/\1/p' "$PREFIX/neond.toml" 2>/dev/null | head -n 1 || true)
[ -n "$OLD_PRESET" ] || OLD_PRESET=$(sed -n 's/^NEON_PRESET=\([A-Za-z]*\).*/\1/p' "$PREFIX/neond.env" 2>/dev/null | tail -n 1 || true)
[ -n "$OLD_PRESET" ] || OLD_PRESET=$(printf '%s' "$ENV_ARGS" | sed -n 's/.*--preset \([A-Za-z]*\).*/\1/p')
# The region: neond's own (--region, else the panel's in neond.toml), else the forwarder's (review
# 2026-12-21: an atom set up with install.sh has no --region, and a US one went to EU868). The same in
# helium.sh.
OLD_REGION=$(printf '%s' "$ENV_ARGS" | sed -n 's/.*--region \([A-Za-z0-9_]*\).*/\1/p')
[ -n "$OLD_REGION" ] || OLD_REGION=$(sed -n 's/^region *= *"\([A-Za-z0-9_]*\)".*/\1/p' "$PREFIX/neond.toml" 2>/dev/null | head -n 1 || true)
[ -n "$OLD_REGION" ] || OLD_REGION=$(sed -n 's/^Description=.*forwarder (.*, \([A-Z0-9]*\))$/\1/p' /etc/systemd/system/neon-forwarder.service 2>/dev/null || true)
case "$OLD_REGION" in
    US|US915) OLD_REGION=US915 ;;
    EU_868|EU868) OLD_REGION=EU868 ;;
    *) OLD_REGION="" ;;
esac
# The device the last install found its radio on (review 2026-11-16: run again without NEON_DEVICE,
# a Nebra was set up as a RAK and its forwarder stopped for good).
OLD_DEVICE=$(tr -cd 'a-z0-9-' 2>/dev/null < "$PREFIX/device" || true)
DEVICE=${NEON_DEVICE:-${OLD_DEVICE:-rak-v2}}
REGION=${NEON_REGION:-${OLD_REGION:-EU868}}
PRESET=${NEON_PRESET:-${OLD_PRESET:-LongFast}}
REF=${NEON_REF:-}
REPO=$PREFIX/src/NEON
# The public releases and scripts; the private source (NEON_SOURCE=1 only).
GH_REPO=element10-network/NEON-releases
SRC_REPO=element10-network/NEON
BIN=/usr/local/bin/neond
TOKEN_FILE=$PREFIX/github.token

die() { echo "ERROR: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }

[ "$(id -u)" = 0 ] || die "run as root (curl ... | sudo sh)"
# A device name only (review 2026-11-23: a "../" in it sourced a file outside the checked scripts).
case "$DEVICE" in "" | *[!a-z0-9-]*) die "unknown device '$DEVICE' (NEON_DEVICE: a name of hardware/devices/)" ;; esac
command -v apt-get >/dev/null || die "this installer needs Raspberry Pi OS or another Debian system"

step "Packages"
# On a first boot apt-daily may hold the lock for a while: wait for it.
apt_get() { DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@" </dev/null; }
# A power cut in an earlier install left dpkg interrupted, and every later one refused to start for
# good (review 2026-12-21): what was unpacked is configured, a package cut in half unpacked again.
DEBIAN_FRONTEND=noninteractive dpkg --force-confdef --force-confold --configure -a </dev/null || true
# (Package lists cut short: fetched again from nothing.)
apt_get update -q || { rm -rf /var/lib/apt/lists/*; apt_get update -q; }
apt_get -f install -y -q || true
# (A download cut short that apt takes for whole: thrown away, once more.)
apt_get install -y -q git build-essential curl ca-certificates openssl jq || {
    apt-get clean || true
    apt_get install -y -q git build-essential curl ca-certificates openssl jq
}

# GitHub token, for the private source only: given now (kept for later), or kept from an earlier
# run. Without NEON_SOURCE a token kept from the time the code had to be read with one is
# removed (the releases are public now).
mkdir -p "$PREFIX"
TOKEN=""
if [ "${NEON_SOURCE:-}" = 1 ]; then
    if [ -n "${NEON_TOKEN:-}" ]; then
        (umask 077 && printf '%s\n' "$NEON_TOKEN" > "$TOKEN_FILE")
        chmod 600 "$TOKEN_FILE"
    fi
    TOKEN=$(cat "$TOKEN_FILE" 2>/dev/null || true)
    FROM=$SRC_REPO
else
    rm -f "$TOKEN_FILE"
    FROM=$GH_REPO
fi
# The newest release, read once: its scripts and its neond are one release. REL is removed on exit
# (on_exit below takes over this trap).
REL=$(mktemp -d)
trap 'rm -rf "$REL"' EXIT
trap 'exit 1' INT TERM HUP
# signed FILE SIG: whether SIG is a release key's Ed25519 signature of FILE. The keys built into
# this script (as into neond), not read from the clone it downloads with the release: whoever
# could change that repository could otherwise sign with a key of their own (release.rs checks
# this list matches hardware/release-keys.txt).
keys="3uHOV7U6pfQy7JZS9oIVexR8+kdWJLvPlLEDz5ZnJhE="
signed() {
    for key in $keys; do
        # An Ed25519 public key in DER: fixed prefix + the 32 raw bytes.
        { printf '\060\052\060\005\006\003\053\145\160\003\041\000'; echo "$key" | base64 -d; } > "$REL/key.der"
        if openssl pkeyutl -verify -pubin -keyform DER -inkey "$REL/key.der" -rawin \
            -in "$1" -sigfile "$2" >/dev/null 2>&1; then
            return 0
        fi
    done
    return 1
}
# The newest release's description (once); fails if there is none.
latest_release() {
    [ -s "$REL/latest.json" ] || curl -fsSL -H "Accept: application/vnd.github+json" -o "$REL/latest.json" \
        "https://api.github.com/repos/$GH_REPO/releases/latest" && return 0
    # The API refuses an address after 60 requests an hour (many homes can share one): the newest tag from
    # github.com's own redirect then. The checks below stay the same.
    rm -f "$REL/latest.json"
    tag=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$GH_REPO/releases/latest") || return 1
    case "$tag" in "https://github.com/$GH_REPO/releases/tag/v"*) ;; *) return 1 ;; esac
    jq -n --arg t "${tag##*/}" --arg u "https://github.com/$GH_REPO/releases/download/${tag##*/}" \
        '{tag_name: $t, download: $u}' > "$REL/latest.json"
}
# asset NAME FILE: download a file of the newest release, from github.com (not the API: one API
# call per install, its limit is 60 an hour per address).
asset() {
    url=$(jq -r --arg n "$1" 'if .download then "\(.download)/\($n)" else [.assets[]? | select(.name == $n) | .browser_download_url][0] // empty end' "$REL/latest.json")
    [ -n "$url" ] || { echo "the release has no $1"; return 1; }
    curl -fsSL --retry 3 -o "$2" "$url"
}
# vle A B: whether version A is at most B (x.y.z).
vle() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]; }
# An older release is never installed from here: making an old release the newest cannot bring back
# its unchecked scripts or fixed bugs. Raised with each stable release (the one before it).
MIN_RELEASE=0.16.10
# The scripts run as root: unless a branch or tag is given (or the private source is used), they
# come from the newest release's tag and must match the tree hash its signed scripts.txt names.
# Every failure stops the install (a download that fails is not "an older release").
CHECK_SCRIPTS=""
VERSION=""
if [ -z "$REF" ] && [ "$FROM" = "$GH_REPO" ]; then
    latest_release || die "no release found in $GH_REPO (GitHub may limit requests from this address: try again in an hour)"
    REF=$(jq -r '.tag_name // empty' "$REL/latest.json")
    case "$REF" in
        v[0-9]*.[0-9]*.[0-9]*) ;;
        *) die "the newest release's tag is not a version: $REF" ;;
    esac
    case "$REF" in *[!v0-9.]*) die "the newest release's tag is not a version: $REF" ;; esac
    VERSION=${REF#v}
    vle "$MIN_RELEASE" "$VERSION" || die "the newest release ($VERSION) is older than $MIN_RELEASE: not installed"
    asset scripts.txt "$REL/scripts.txt" || die "could not download the release's scripts.txt: not installed"
    asset scripts.sig "$REL/scripts.sig" || die "could not download the release's scripts.sig: not installed"
    signed "$REL/scripts.txt" "$REL/scripts.sig" || die "the release's scripts.txt is not signed by a release key: not installed"
    # A scripts list, not another file the same key signs (review 2026-11-23; as release.txt's below).
    [ "$(head -n 1 "$REL/scripts.txt")" = neon-scripts/1 ] || die "the release's scripts.txt is not a scripts list: not installed"
    [ "$(sed -n 's/^version //p' "$REL/scripts.txt")" = "$VERSION" ] ||
        die "the release's scripts.txt is for another version: not installed"
    CHECK_SCRIPTS=$(sed -n 's/^tree \([0-9a-f]\{64\}\)$/\1/p' "$REL/scripts.txt")
    [ -n "$CHECK_SCRIPTS" ] || die "the release's scripts.txt names no tree: not installed"
elif [ "$FROM" = "$GH_REPO" ]; then
    echo "NEON_REF=$REF: the scripts are not checked against a release"
fi
# The stable branch (main is retired, frozen at 0.4.207).
[ -n "$REF" ] || REF=stable
case "$REF" in -*) die "NEON_REF may not start with -" ;; esac
# git with the token as an HTTP header (not stored in the repository's config).
git_gh() {
    if [ -n "$TOKEN" ]; then
        # Through the environment, not the command line (which every local user can see).
        GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.https://github.com/.extraheader \
            GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$TOKEN" | base64 -w0)" \
            git "$@"
    else
        git "$@"
    fi
}
step "Scripts ($FROM, $REF) in $REPO"
mkdir -p "$PREFIX/src"
# A copy cloned from elsewhere (the old enzyme42/NEON, or the other of the two) is replaced.
if [ -d "$REPO/.git" ] && [ "$(git -C "$REPO" remote get-url origin 2>/dev/null)" != "https://github.com/$FROM.git" ]; then
    rm -rf "$REPO"
fi
if ! { [ -d "$REPO/.git" ] && git_gh -C "$REPO" fetch -q --depth 1 origin -- "$REF" && git_gh -C "$REPO" checkout -q -f FETCH_HEAD; }; then
    # None yet, or one a power cut left broken (git's lock files, empty objects), which failed every
    # later install for good (review 2026-12-21): made anew beside it, then put in its place.
    rm -rf "$REPO.new"
    git_gh clone -q --depth 1 --branch "$REF" "https://github.com/$FROM.git" "$REPO.new" \
        || die "could not clone $FROM${NEON_SOURCE:+ (the private source: give NEON_TOKEN)}"
    rm -rf "$REPO"
    mv "$REPO.new" "$REPO"
fi
if [ -n "$CHECK_SCRIPTS" ]; then
    # Nothing but the release's files under hardware/ (a file left there by hand would change the
    # hash, and is not the release's).
    git -C "$REPO" clean -q -ffdx -- hardware
    # As the Release workflow hashes them: every file under hardware/, by name.
    # Files and folders only: a link is outside the hash and could point anywhere (review 2026-11-19).
    [ -z "$(cd "$REPO" && find hardware ! -type f ! -type d | head -n 1)" ] || die "the scripts at $REF hold a link: not installed"
    tree=$(cd "$REPO" && find hardware -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1)
    [ "$tree" = "$CHECK_SCRIPTS" ] || die "the scripts at $REF do not match the release's signed scripts.txt: not installed"
    echo "scripts checked against $REF's signed scripts.txt"
fi

if ! ls /dev/spidev* >/dev/null 2>&1 && command -v raspi-config >/dev/null; then
    step "Turning SPI on"
    raspi-config nonint do_spi 0 || true
    ls /dev/spidev* >/dev/null 2>&1 || die "SPI is still off: reboot, then run this again"
fi
# I2C too: the concentrator's temperature sensor (the SX1302 HAL does not start without it on
# a RAK2287) and the ECC608 are on it. Raspberry Pi OS images leave it off.
if ! ls /dev/i2c-* >/dev/null 2>&1 && command -v raspi-config >/dev/null; then
    step "Turning I2C on"
    raspi-config nonint do_i2c 0 || true
    modprobe i2c-dev 2>/dev/null || true
    ls /dev/i2c-* >/dev/null 2>&1 || die "I2C is still off: reboot, then run this again"
fi
# Without raspi-config (Armbian on a Nebra's ROCK Pi 4): the I2C device nodes come from the i2c-dev
# module, loaded now and at every boot (the bus itself is the board's overlay) (verify on a Nebra).
if ! command -v raspi-config >/dev/null; then
    modprobe i2c-dev 2>/dev/null || true
    [ -f /etc/modules-load.d/i2c-dev.conf ] || echo i2c-dev > /etc/modules-load.d/i2c-dev.conf
fi

# neond's region name (backbone topic, channel links) for the forwarder's region.
case "$REGION" in
    US915) NEOND_REGION=US ;;
    *) NEOND_REGION=EU_868 ;;
esac

# neond starts with the panel open (no password) until the setup page has saved settings.
# (Written aside, then put in place: a power cut never leaves half of it; one left empty before this is
# made again. Review 2026-12-21.)
if [ ! -s "$PREFIX/neond.env" ]; then
    mkdir -p "$PREFIX"
    (umask 077 && cat > "$PREFIX/neond.env.new") <<EOF
# neond options. Settings made in the web panel are in $PREFIX/neond.toml;
# options in NEOND_ARGS override them (and are locked in the panel). NEON_PRESET is only the
# starting preset: the panel can change it.
NEON_PRESET=$PRESET
NEOND_ARGS=--region $NEOND_REGION --web 0.0.0.0:8080
EOF
    sync
    mv -f "$PREFIX/neond.env.new" "$PREFIX/neond.env"
elif grep -q -- '^NEOND_ARGS=.*--region ' "$PREFIX/neond.env"; then
    # A rerun (perhaps with another region): neond follows it (install.sh updates the preset).
    # Only on the NEOND_ARGS line (the template's comments mention --region too).
    sed -i "/^NEOND_ARGS=/s/--region [A-Za-z0-9_]*/--region $NEOND_REGION/" "$PREFIX/neond.env"
else
    sed -i "s/^NEOND_ARGS=/NEOND_ARGS=--region $NEOND_REGION /" "$PREFIX/neond.env"
fi
# Root's only: NEOND_ARGS may carry a panel or MQTT password.
chmod 600 "$PREFIX/neond.env"

# The concentrator probe needs the SPI device to itself; both start again at the end, and
# also if a step fails on the way (a repair run must not leave the station down).
on_exit() {
    rm -rf "$REL"
    [ -n "${tmp:-}" ] && rm -rf "$tmp"
    if [ -n "${STOPPED:-}" ]; then
        systemctl start neon-forwarder neond 2>/dev/null || true
    fi
}
trap on_exit EXIT
# (dash runs the EXIT trap on a signal only through an exit: Ctrl-C or a dropped SSH must not leave
# the station stopped.)
trap 'exit 1' INT TERM HUP
STOPPED=1
systemctl stop neond neon-forwarder 2>/dev/null || true

step "Packet forwarder ($DEVICE, $REGION, $PRESET)"
sh "$REPO/hardware/scripts/install.sh" "$DEVICE" "$REGION" auto "$PRESET"

# The target triple of this system, as release files name it. The userland decides, not
# the kernel: 32-bit Pi OS runs a 64-bit kernel on a Pi 4.
case "$(dpkg --print-architecture 2>/dev/null || uname -m)" in
    arm64|aarch64) TARGET=aarch64-unknown-linux-gnu ;;
    armhf|armv7l) TARGET=armv7-unknown-linux-gnueabihf ;;
    amd64|x86_64) TARGET=x86_64-unknown-linux-gnu ;;
    *) TARGET=unknown ;;
esac

# Download the signed release: check release.sig against the keys in the source
# (hardware/release-keys.txt), then the binary's size and SHA-256 against release.txt.
download_release() {
    tmp=$(mktemp -d)   # removed on exit (on_exit)
    latest_release || { echo "no release found"; return 1; }
    asset release.txt "$tmp/release.txt" || return 1
    asset release.sig "$tmp/release.sig" || return 1
    # A release that fails its checks is refused, not replaced by a build from source (return 2);
    # only no release, no keys yet or no binary for this target falls back (return 1).
    [ -n "$keys" ] || { echo "no release keys yet"; return 1; }
    signed "$tmp/release.txt" "$tmp/release.sig" || { echo "release signature not valid"; return 2; }
    # A release list, not another file the same key signs (tools.txt has version and file lines
    # too: review 2026-11-19).
    [ "$(head -n 1 "$tmp/release.txt")" = neon-release/1 ] || { echo "release.txt is not a release list"; return 2; }
    # The neond of the same release as the scripts checked above (not an older signed release.txt
    # put in its place).
    if [ -n "$VERSION" ] && [ "$(sed -n 's/^version //p' "$tmp/release.txt")" != "$VERSION" ]; then
        echo "release.txt is not for $VERSION"; return 2
    fi
    # Never older than MIN_RELEASE, whichever way the release was chosen (NEON_REF installs too:
    # an old signed release marked latest must not go on a fresh card).
    vle "$MIN_RELEASE" "$(sed -n 's/^version //p' "$tmp/release.txt")" || { echo "release older than $MIN_RELEASE: refused"; return 2; }
    line=$(grep "^file $TARGET neond-$TARGET " "$tmp/release.txt") || { echo "no release binary for $TARGET"; return 1; }
    name=$(echo "$line" | cut -d' ' -f3)
    size=$(echo "$line" | cut -d' ' -f4)
    sha=$(echo "$line" | cut -d' ' -f5)
    asset "$name" "$tmp/neond" || return 1
    [ "$(wc -c < "$tmp/neond")" = "$size" ] || { echo "size mismatch"; return 2; }
    echo "$sha  $tmp/neond" | sha256sum -c --quiet - || { echo "SHA-256 mismatch"; return 2; }
    # A newer neond already here (a development atom running setup.sh again): kept, not put back a
    # version (atoms never install a lower one; NEON_DOWNGRADE=1 to do it anyway).
    new_v=$(sed -n 's/^version //p' "$tmp/release.txt")
    cur_v=$("$BIN" --version 2>/dev/null | awk '{print $NF}'); cur_v=${cur_v%%+*}
    if [ -n "$cur_v" ] && [ "$cur_v" != "$new_v" ] && vle "$new_v" "$cur_v" && [ "${NEON_DOWNGRADE:-0}" != 1 ]; then
        echo "keeping neond $cur_v (newer than release $new_v; NEON_DOWNGRADE=1 to install it anyway)"
        return 0
    fi
    # It takes the old one's place only once it runs here (a binary built for another libc
    # or target would otherwise leave the atom with no working neond).
    install -m 755 "$tmp/neond" "$BIN.new" || return 1
    "$BIN.new" --version >/dev/null 2>&1 || { echo "the release binary does not run here"; rm -f "$BIN.new"; return 1; }
    if hash_kept && ! reads_hash "$BIN.new"; then
        echo "release $new_v cannot read the panel password kept as a hash in $PREFIX/neond.toml: refused"
        rm -f "$BIN.new"; return 2
    fi
    mv -f "$BIN.new" "$BIN" || return 1
    forget_update_guard
    echo "installed release $(sed -n 's/^version //p' "$tmp/release.txt")"
}

# A panel password kept as a hash (0.7.12 and newer) is read only by 0.7.12 and newer: an older
# neond would take the hash for the password and nobody could log in (review 2026-11-12).
HASH_FROM=0.7.12
hash_kept() { grep -q '^web_password *= *"\$argon2' "$PREFIX/neond.toml" 2>/dev/null; }
reads_hash() { v=$("$1" --version 2>/dev/null | awk '{print $NF}'); v=${v%%+*}; [ -n "$v" ] && vle "$HASH_FROM" "$v"; }

# A binary installed here is no update on probation: the guard's files go (else a later crash
# would put an older neond.prev back over it and call this release a failure).
forget_update_guard() {
    rm -f "$BIN.prev" /opt/neon/update.json /opt/neon/update.attempts /opt/neon/update.alive /opt/neon/update.boot
}

build_from_source() {
    if ! command -v cargo >/dev/null && [ ! -x "$HOME/.cargo/bin/cargo" ]; then
        curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal
    fi
    PATH="$HOME/.cargo/bin:$PATH"
    (cd "$REPO" && cargo build --release --locked -p neond)
    install -m 755 "$REPO/target/release/neond" "$BIN.new"
    "$BIN.new" --version >/dev/null
    if hash_kept && ! reads_hash "$BIN.new"; then
        rm -f "$BIN.new"; die "this neond cannot read the panel password kept as a hash in $PREFIX/neond.toml"
    fi
    built=$("$BIN.new" --version | awk '{print $NF}'); built=${built%%+*}
    vle "$MIN_RELEASE" "$built" || { rm -f "$BIN.new"; die "neond $built from $REF is older than $MIN_RELEASE: not installed"; }
    # A newer neond already here is kept, as with a release (review 2026-11-23: a development atom
    # built again from stable went back a version; NEON_DOWNGRADE=1 to install it anyway).
    cur_v=$("$BIN" --version 2>/dev/null | awk '{print $NF}'); cur_v=${cur_v%%+*}
    if [ -n "$cur_v" ] && [ "$cur_v" != "$built" ] && vle "$built" "$cur_v" && [ "${NEON_DOWNGRADE:-0}" != 1 ]; then
        rm -f "$BIN.new"
        echo "keeping neond $cur_v (newer than $built from $REF; NEON_DOWNGRADE=1 to install it anyway)"
        return 0
    fi
    mv -f "$BIN.new" "$BIN"
    forget_update_guard
}

step "neond"
if [ "${NEON_SOURCE:-}" = 1 ]; then
    build_from_source
else
    rc=0
    download_release || rc=$?
    if [ "$rc" = 2 ]; then
        die "the release did not pass its checks (signature, size or SHA-256): not installed. Try again later."
    elif [ "$rc" != 0 ]; then
        die "no usable release for this atom ($TARGET). The source is private: NEON_SOURCE=1 NEON_TOKEN=... builds from it."
    fi
fi
"$BIN" --version
# A neond before 0.4.126 does not read NEON_PRESET (a newer setup.sh, as on the SD image, with
# an older release): the preset goes on its command line, locked in the panel as before (a
# rerun once neond reads it moves it out), or it would run LongFast.
if ! "$BIN" --help 2>/dev/null | grep -q NEON_PRESET; then
    grep -q -- '^NEOND_ARGS=.*--preset ' "$PREFIX/neond.env" ||
        sed -i "s/^NEOND_ARGS=/NEOND_ARGS=--preset $PRESET /" "$PREFIX/neond.env"
fi

step "Local name and Wi-Fi setup"
if sh "$REPO/hardware/scripts/network.sh"; then rm -f "$PREFIX/network.todo"; else
    : > "$PREFIX/network.todo"
    echo "local name / hotspot not set up yet: tried again by itself (the panel works by address)"
fi

# A setup code (owner 2026-11-08): until the setup page has saved settings, only whoever has it
# can set the atom up. Optional since 2026-12-21 (owner: someone else on the network taking the
# panel first is too rare to make every owner type a code): none is made here; the SD card's first
# start keeps the one its neon.txt sets (NEON_SETUP_PASSWORD), and the setup page asks only then.
[ -f "$PREFIX/setup-code" ] && chmod 600 "$PREFIX/setup-code"
# The setup Wi-Fi's password is the code, when there is one (without: an open setup Wi-Fi, as before 2026-11-10).
# Only before the setup (an atom set up long ago keeps its recovery Wi-Fi as it was, not locked
# with a code its owner forgot). network.sh above started the hotspot before this file existed:
# started again, it has the password at once.
if [ ! -f "$PREFIX/neond.toml" ] && [ -s "$PREFIX/setup-code" ] && [ ! -s "$PREFIX/hotspot.conf" ]; then
    pw=$(sed "s/'/'\\\\''/g" "$PREFIX/setup-code" | head -n 1)
    (umask 077 && printf "HOTSPOT_PASSWORD='%s'\n" "$pw" > "$PREFIX/hotspot.conf")
    systemctl try-restart neon-hotspot 2>/dev/null || true
fi

step "Services"
systemctl daemon-reload
systemctl enable -q neon-forwarder neond
systemctl restart neon-forwarder neond
STOPPED=""

# Helium's gateway software with the hotspot's own key (ECC608), once: without it the atom's
# key is not chip-signed and earns no photons (docs/DIRECTORY.md). Not fatal: the atom works
# without it, and helium.sh can be run again later. Kept off after `helium.sh --remove`; done again when
# it was cut before its end (helium.installing).
# NEON_HELIUM=0 is remembered (helium.off) until a run with NEON_HELIUM=1; and the owner's own LoRaWAN server
# in the settings is never replaced by a run that does not ask for Helium.
case "${NEON_HELIUM:-}" in
    0) : > "$PREFIX/helium.off" ;;
    "") own=$(sed -n 's/^lorawan *= *"\([^"]*\)".*/\1/p' "$PREFIX/neond.toml" 2>/dev/null | tail -n 1 || true)
        if [ -e "$PREFIX/helium.off" ]; then NEON_HELIUM=0
        elif [ -n "$own" ] && [ "$own" != 127.0.0.1:1680 ]; then
            NEON_HELIUM=0
            echo "LoRaWAN goes to $own (Settings): Helium's gateway is left out (NEON_HELIUM=1 installs it)"
        fi ;;
    *) rm -f "$PREFIX/helium.off" ;;
esac
if [ "${NEON_HELIUM:-1}" != 0 ] && grep -q '^NEON_ECC_I2C_BUS=' "$REPO/hardware/devices/$DEVICE.env" \
    && { [ ! -f /etc/systemd/system/helium-gateway.service ] || [ -e "$PREFIX/helium.installing" ]; }; then
    step "Helium gateway (the hotspot's key signs the atom's)"
    # On the SD card's first start a few times (nobody can run it later there, and without it the chip
    # never signs the atom's key).
    helium_tries=1
    [ "${NEON_FIRSTBOOT:-0}" != 1 ] || helium_tries=4
    helium_ok=
    while [ "$helium_tries" -gt 0 ]; do
        helium_tries=$((helium_tries - 1))
        sh "$REPO/hardware/scripts/helium.sh" "$DEVICE" "$REGION" && { helium_ok=1; break; }
        [ "$helium_tries" = 0 ] || sleep 30
    done
    if [ -n "$helium_ok" ]; then rm -f "$PREFIX/helium.todo"; else
        # (Asked for by name: also when the settings still name another LoRaWAN server.)
        echo "$DEVICE $REGION${NEON_HELIUM:+ asked}" > "$PREFIX/helium.todo"
        echo "Helium gateway not set up yet: tried again by itself (now: sudo sh $REPO/hardware/scripts/helium.sh $DEVICE $REGION)"
    fi
fi
[ "${NEON_HELIUM:-1}" != 0 ] || rm -f "$PREFIX/helium.todo"
# What did not download is tried again until it does, also after a restart (neon-finish.sh).
if [ -e "$PREFIX/network.todo" ] || [ -e "$PREFIX/helium.todo" ]; then
    install -m 644 "$REPO/hardware/systemd/neon-finish.service" /etc/systemd/system/neon-finish.service &&
        systemctl daemon-reload && systemctl enable -q neon-finish && systemctl restart --no-block neon-finish || true
fi

IP=$(hostname -I 2>/dev/null | cut -d' ' -f1)
CODE=""
# Not on the SD card's first start: the code is the password its owner wrote (not in a log). Also while a setup
# begun is not saved yet (setup-pending: the panel still asks for the code, review 2026-12-08).
{ [ ! -f "$PREFIX/neond.toml" ] || [ -f "$PREFIX/setup-pending" ]; } && [ -s "$PREFIX/setup-code" ] && [ "${NEON_FIRSTBOOT:-0}" != 1 ] && CODE=$(cat "$PREFIX/setup-code")
cat <<EOF

Neon is installed. Open the panel to finish the setup:

    http://$(hostname).local       (or http://${IP:-<this station's address>}:8080)
${CODE:+
The setup page asks for this setup code (it proves the atom is yours):

    $CODE
}
Logs: journalctl -u neond -f      (forwarder: journalctl -u neon-forwarder -f)
EOF
}
main "$@"
