#!/bin/sh
# Weekly token epoch on a hub (neon-epoch.timer runs it daily; nothing happens until the
# next epoch's week is over). For the epoch whose root comes next on chain it:
#   1. lists the registered hubs and their history from the chain (neon-token hubs --history),
#   2. computes the epoch from the signed day logs (neon-oracle, continuing from the
#      previous epoch's result in epochs/),
#   3. checks every proof (neon-oracle --check),
#   4. posts the root (POST=1, the admin key is on this machine) and publishes the file in
#      epochs/, where the hub hands it to stations' claim pages.
# With POST=0 (the admin is a multisig) the result goes to epochs/pending/ instead: post its
# root with the multisig, then move the file to epochs/.
#
# Runs as the hub user (neon-epoch.service: User=ne), which owns reports/epochs.
# Settings: /etc/neon/epoch.conf (NEON_EPOCH_CONF to use another file; root's, readable), KEY=VALUE:
#   LAUNCH=2026-10-12          first day of epoch 0 (a Monday)
#   TREASURY=<address>         receives the treasury share
#   NEON_TOKEN=/home/ne/NEON-token/target/release/neon-token
#   NEON_ORACLE=/home/ne/NEON/target/release/neon-oracle
#   KEYPAIR=/home/ne/.config/solana/id.json   the admin key (POST=1)
#   URL=devnet                 devnet | mainnet | localhost | an RPC URL
#   REPORTS=/var/lib/neon/reports
#   POST=1
#   IGNORE_OPERATORS=0         1: bench mode (one operator's test stations)
#   HARDWARE_FROM=YYYY-MM-DD   from this day only atoms signed by an onboarded Helium hotspot's
#                              ECC608 earn (docs/DIRECTORY.md; the hub's onboarded.json in REPORTS,
#                              kept by neond --hardware-from with the same date)
#   FORCE=0                    1: compute even if the week is not over (tests only)
#   NO_HUBS_OK=0               1: an empty hub registry is believed (tests, a network without
#                              electrodes); otherwise an empty one stops the run
#   CORE_HUBS="<peer> <peer>"  the project's own electrodes, whose word on a batch counts alone;
#                              others' batches count when electrodes of two operators logged them
#                              (third-party electrodes, owner 2026-11-08). Empty: the previous
#                              epoch's list (none before it was ever set); none: every hub's alone.
#   CLAWBACK="N:<wallet>:<amount> ..."  over-claims found, recorded with epoch N (smallest units):
#                              owed back from the wallet's later earnings (owner 2026-11-12). Name
#                              the same in hq's post.conf, or the post is refused.
#   EXCUSE="YYYY-MM-DD:<peer> ..."  days a core electrode signed no log for, let through by hand
#                              (neon-oracle --excuse; only those of the epoch being computed are
#                              passed). Name the same in the poster's post.conf, or the post is refused.
#
# With POST=0 a result waiting in epochs/pending/ is computed again every run: a registry change,
# a clawback, an excuse or a late log that changes its root replaces it (the poster computes it
# again too and posts only the same root); an unchanged one stays as it is. A result filed in
# epochs/ for the epoch the chain asks for again (its root cancelled by the guardian) is moved to
# epochs/cancelled/, so it is no longer served or in the way.
set -eu
export RUST_BACKTRACE=0
CONF=${NEON_EPOCH_CONF:-/etc/neon/epoch.conf}
[ -f "$CONF" ] || { echo "no settings: $CONF"; exit 1; }
. "$CONF"
: "${LAUNCH:?LAUNCH missing in $CONF}" "${TREASURY:?TREASURY missing in $CONF}"
: "${NEON_TOKEN:?NEON_TOKEN missing in $CONF}" "${NEON_ORACLE:?NEON_ORACLE missing in $CONF}"
URL=${URL:-devnet}
REPORTS=${REPORTS:-/var/lib/neon/reports}
POST=${POST:-1}
KEYPAIR=${KEYPAIR:-}
EPOCHS=$REPORTS/epochs
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The hub history neon-token read before, kept by systemd (CacheDirectory=): only what is new is read.
[ -n "${CACHE_DIRECTORY:-}" ] && export NEON_TOKEN_CACHE="${NEON_TOKEN_CACHE:-$CACHE_DIRECTORY}"
tok() {
    if [ -n "$KEYPAIR" ]; then
        "$NEON_TOKEN" --url "$URL" --keypair "$KEYPAIR" "$@"
    else
        "$NEON_TOKEN" --url "$URL" "$@"
    fi
}

if ! mkdir -p "$EPOCHS/pending" 2>/dev/null || [ ! -w "$EPOCHS" ] || [ ! -w "$EPOCHS/pending" ]; then
    echo "$(id -un) cannot write $EPOCHS: sudo chown -R $(id -un): $EPOCHS"
    exit 1
fi
N=$(tok next-epoch)
case "$N" in ""|*[!0-9]*) echo "the chain's next epoch is not a number: $N"; exit 1 ;; esac
# Filed, but the chain asks for this epoch again: its root was cancelled (cancelling closes the root
# account). Moved only on the chain's word that there is no such root, or another one; an RPC that
# is behind or does not answer leaves it where it is.
chk=""
[ -f "$EPOCHS/epoch-$N.json" ] && chk=$(tok check "$EPOCHS/epoch-$N.json" 2>&1 || true)
if case "$chk" in *"has no root on chain"* | *"is not the one on chain"*) true ;; *) false ;; esac; then
    mkdir -p "$EPOCHS/cancelled"
    mv "$EPOCHS/epoch-$N.json" "$EPOCHS/cancelled/epoch-$N-$(date -u +%Y%m%dT%H%M%SZ).json"
    echo "epoch $N's filed result is not the root on chain (cancelled): moved to $EPOCHS/cancelled/"
fi

OUT=$WORK/epoch-$N.json
set -- --launch "$LAUNCH" --treasury "$TREASURY" --epoch "$N" --out "$OUT"
if [ "$N" -gt 0 ]; then
    PREV=$EPOCHS/epoch-$((N - 1)).json
    # A post that reached the chain but exited with an error left its result pending: the
    # chain says that epoch is posted (it gave N), so it is the previous result.
    PENDING=$EPOCHS/pending/epoch-$((N - 1)).json
    if [ ! -f "$PREV" ] && [ -f "$PENDING" ] && [ "$POST" = 1 ]; then
        mv "$PENDING" "$PREV"
        echo "epoch $((N - 1)) was posted after all: published from pending"
    fi
    [ -f "$PREV" ] || { echo "epoch $((N - 1))'s result is missing: $PREV"; exit 1; }
    # The filed previous result must be the root on chain (review 2026-11-23: epoch N-1 cancelled and
    # posted again left the old file here, and every epoch after it was computed on it and refused by
    # the poster). Only on the chain's word; an RPC that does not answer is not taken as "no".
    chk=$(tok check "$PREV" 2>&1 || true)
    case "$chk" in
        *"has no root on chain"* | *"is not the one on chain"*)
            echo "epoch $((N - 1))'s filed result is not the root on chain (cancelled and posted again?): epoch $N not computed. Put the posted file in $PREV (the poster keeps it), then run again"
            exit 1
            ;;
    esac
    set -- "$@" --previous "$PREV"
fi
# The hub registry. An empty answer may be the RPC's (devnet's public RPC sometimes lists no
# accounts: epoch 0 was computed without the registered electrode, 2026-10-27), so it is asked
# again, and an empty one stops the run instead of computing an epoch in which no hub earns (a
# posted epoch cannot be changed); the timer tries again the next day. NO_HUBS_OK=1 believes it.
has_hubs() { jq -e '(if has("changes") then .hubs else . end) | length > 0' "$WORK/hubs.json" >/dev/null 2>&1; }
# The admin's requests read from the epoch's start less 38 days (the longest a request waits, its
# delay and the window to apply it, and a day): the same days on every machine whenever it runs (review 2026-11-16). A neon-token older
# than NEON-token 8416732 has no --since (it reads its own last 60 days); the current one finds the
# hubs through the marker address (its transactions from that day).
SINCE=$(date -u -d "$LAUNCH + $((N * 7 - 38)) days" +%F)
since() { if "$NEON_TOKEN" --help 2>/dev/null | grep -q -- '--since'; then echo "--since $SINCE"; fi; }
for try in 1 2 3; do
    # A failed call (the RPC down) is an empty answer: tried again. With its history (owner
    # 2026-11-15: from 2026-11-30 each day takes the registry as it was that day), and the hubs
    # the previous epoch had (one removed since is in the history too).
    # shellcheck disable=SC2046
    tok hubs --history $(since) ${PREV:+"$PREV"} > "$WORK/hubs.json" || : > "$WORK/hubs.json"
    has_hubs && break
    [ "$try" -lt 3 ] && sleep 20
done
# A neon-token from before the registry's history prints none: the epoch would quietly differ from
# the poster's (both must take each day's registry).
if has_hubs && ! jq -e 'has("changes")' "$WORK/hubs.json" >/dev/null; then
    echo "neon-token printed no registry history (older than NEON-token 1f07919: update it): epoch $N not computed"
    exit 1
fi
if has_hubs; then
    set -- "$@" --hubs "$WORK/hubs.json"
elif [ "${NO_HUBS_OK:-0}" = 1 ]; then
    echo "no registered hubs on chain: every signed log counts, hubs earn nothing (NO_HUBS_OK=1)"
else
    echo "the hub registry or its history could not be read three times: epoch $N not computed (an RPC fault, or a history neon-token refused: see its messages above; NO_HUBS_OK=1 in $CONF if there really are no hubs). The timer tries again; or check: $NEON_TOKEN --url $URL hubs --history"
    exit 1
fi
[ "${IGNORE_OPERATORS:-0}" = 1 ] && set -- "$@" --ignore-operators
if [ -n "${HARDWARE_FROM:-}" ]; then
    [ -f "$REPORTS/onboarded.json" ] || { echo "HARDWARE_FROM set but $REPORTS/onboarded.json is missing (neond --hardware-from keeps it)"; exit 1; }
    set -- "$@" --hardware-from "$HARDWARE_FROM" --onboarded "$REPORTS/onboarded.json"
fi
if [ "${CORE_HUBS:-}" = none ]; then
    echo "[]" > "$WORK/core-hubs.json"
    set -- "$@" --core-hubs "$WORK/core-hubs.json"
elif [ -n "${CORE_HUBS:-}" ]; then
    # Separated by spaces or commas; neon-oracle refuses anything that is not a registered hub.
    printf '%s\n' "$CORE_HUBS" | tr ', \t' '\n\n\n' | awk 'BEGIN { printf "[" } NF { printf "%s\"%s\"", (n++ ? "," : ""), $1 } END { print "]" }' > "$WORK/core-hubs.json"
    set -- "$@" --core-hubs "$WORK/core-hubs.json"
fi
# Over-claims named for this epoch only (a line left in the file is not recorded again).
# Every entry N:<wallet>:<amount> (a malformed one is refused, not skipped: it would be lost with
# its epoch), the amount above 0 without leading zeros, one per wallet and epoch.
cb="" wallets=" "
# (The same checks as neon-post.sh's: change both together; eu1 and hq must refuse the same entries.)
for x in ${CLAWBACK:-}; do
    case "$x" in
        *[!0-9A-Za-z:]* | *:*:*:* | :* | *: | *::*) echo "CLAWBACK in $CONF: $x is not N:<wallet>:<amount>"; exit 1 ;;
        [0-9]*:*:[1-9]*) ;;
        *) echo "CLAWBACK in $CONF: $x is not N:<wallet>:<amount> (the amount above 0)"; exit 1 ;;
    esac
    e=${x%%:*} rest=${x#*:}
    w=${rest%%:*} a=${rest#*:}
    case "$e$a" in *[!0-9]*) echo "CLAWBACK in $CONF: $x: the epoch and the amount are numbers"; exit 1 ;; esac
    # No leading zeros (01 would pass as text and never equal the epoch: lost, not refused).
    case "$e" in 0?*) echo "CLAWBACK in $CONF: $x: the epoch without leading zeros"; exit 1 ;; esac
    [ "$e" = "$N" ] || continue
    case "$wallets" in *" $w "*) echo "CLAWBACK in $CONF: $w named twice for epoch $N"; exit 1 ;; esac
    wallets="$wallets$w "
    cb="$cb${cb:+,}\"$w\":$a"
done
if [ -n "$cb" ]; then
    printf '{%s}\n' "$cb" > "$WORK/clawback.json"
    set -- "$@" --clawback "$WORK/clawback.json"
fi
# Excused days of this epoch only (its week, the day before and the day after: rules v16 read them;
# epoch 0 counts every day before it too), each DATE:PEER; a malformed entry is refused, not skipped.
first=$(date -u -d "$LAUNCH + $((N * 7 - 1)) days" +%F)
last=$(date -u -d "$LAUNCH + $((N * 7 + 7)) days" +%F)
for x in ${EXCUSE:-}; do
    case "$x" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]:12D3KooW*) ;;
        *) echo "EXCUSE in $CONF: $x is not YYYY-MM-DD:<peer ID>"; exit 1 ;;
    esac
    case "${x#*:}" in *[!0-9A-Za-z]*) echo "EXCUSE in $CONF: $x: not a peer ID"; exit 1 ;; esac
    d=${x%%:*}
    # (Epoch 0 counts the days before the launch too.)
    { { [ "$N" -gt 0 ] && [ "$d" \< "$first" ]; } || [ "$d" \> "$last" ]; } && continue
    set -- "$@" --excuse "$x"
done
[ "${FORCE:-0}" = 1 ] && set -- "$@" --force

if ! out=$("$NEON_ORACLE" "$@" "$REPORTS" 2>&1); then
    case "$out" in
        *"is not over"*) echo "$out" | head -n 1 | sed 's/^Error: //'; exit 0 ;;
    esac
    echo "$out"
    exit 1
fi
echo "$out"
"$NEON_ORACLE" --check "$OUT"

if [ "$POST" = 1 ]; then
    # Kept before posting: a post that sends but exits with an error (an RPC timeout) must not
    # lose the result, or the next epoch could never find it.
    mkdir -p "$EPOCHS/pending"
    install -m 644 "$OUT" "$EPOCHS/pending/epoch-$N.json"
    # From epoch 1, neon-token checks that the result this one builds on is the root on chain.
    if ! tok post "$OUT" ${PREV:+--previous "$PREV"}; then
        echo "post failed; the checked result is at $EPOCHS/pending/epoch-$N.json (check the chain for epoch $N before posting it again)"
        exit 1
    fi
    mv "$EPOCHS/pending/epoch-$N.json" "$EPOCHS/epoch-$N.json"
    echo "epoch $N posted and published: $EPOCHS/epoch-$N.json"
else
    mkdir -p "$EPOCHS/pending"
    old="$EPOCHS/pending/epoch-$N.json"
    # The poster may have posted epoch N while this one computed (review 2026-11-19): a pending
    # file written now would wait for an epoch already on chain. Asked again; an existing pending
    # file stays (the poster's `done` files it once it has posted).
    # (Review 2026-11-23: an RPC error was taken as "not posted", and a pending file the poster had
    # posted could be replaced: one waiting is now left as it is unless the chain answers.)
    now_next=$(tok next-epoch 2>/dev/null) || now_next=""
    case "$now_next" in
        "" | *[!0-9]*)
            if [ -f "$old" ]; then
                echo "epoch $N: the chain's next epoch could not be read again: the pending file left as it is (the timer tries again)"
                exit 1
            fi
            now_next=$N
            ;;
    esac
    # (Also when one is pending: the poster posted it and files it with the hash it fetched, so
    # it must not be replaced now, review 2026-11-19.)
    if [ "$now_next" != "$N" ]; then
        echo "epoch $N was posted while it was computed (the chain now waits for epoch $now_next): the pending file left as it is"
        exit 0
    fi
    # Nor one already on chain (posted between the question above and here). Replaced only on the
    # chain's word that it is not (review 2026-11-23: a failed check was taken as "not posted").
    if [ -f "$old" ]; then
        chk=$(tok check "$old" 2>&1 || true)
        case "$chk" in
            *"the file is the one on chain"*)
                echo "epoch $N: the pending file is the one on chain (posted): left as it is"
                exit 0
                ;;
            *"has no root on chain"* | *"is not the one on chain"*) ;;
            *)
                echo "epoch $N: the pending file could not be checked with the chain ($chk): left as it is (the timer tries again)"
                exit 1
                ;;
        esac
    fi
    # The whole result, not only the root: the poster compares all of it (what the root does not
    # cover, such as the hubs and the inputs, is carried to the next epoch). Replaced by a rename,
    # never written in place (the poster may be fetching it).
    if [ -f "$old" ] && [ "$(jq -S -c . "$old")" = "$(jq -S -c . "$OUT")" ]; then
        echo "epoch $N computed again: the same result, it waits to be posted ($old)"
    elif [ -f "$old" ]; then
        # The one replaced is kept by its hash (review 2026-11-23): the poster may have fetched and
        # posted it meanwhile, and its `done N H` then files that one (neon-epoch-remote.sh).
        h=$(jq -S -c . "$old" | sha256sum | cut -c1-64)
        mkdir -p "$EPOCHS/pending/replaced"
        cp "$old" "$EPOCHS/pending/replaced/epoch-$N-$h.json"
        # (Two lines: set -e does not see the first of an "&&" fail, a full disk was reported as done.)
        install -m 644 "$OUT" "$old.new"
        mv -f "$old.new" "$old"
        echo "epoch $N computed again with another result (a registry change, a clawback, an excuse or a late log): $old replaced"
    else
        # (Two lines: set -e does not see the first of an "&&" fail, a full disk was reported as done.)
        install -m 644 "$OUT" "$old.new"
        mv -f "$old.new" "$old"
        echo "epoch $N computed: post its root with the multisig, then move $old to $EPOCHS/"
    fi
fi
