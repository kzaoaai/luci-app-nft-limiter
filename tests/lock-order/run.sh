#!/bin/sh
# usage: dash tests/lock-order/run.sh [engine file]
#
# Two locks, one order. A procd init script (USE_PROCD, as this package's
# is) holds procd's lock on its service for as long as it runs, whatever the
# command (procd.sh takes it when rc.common loads it), and runs the engine
# under it. The engine holds its own lock (the flock at its foot) for every
# command but status and stats. So the engine must never run the init
# script: up to v3.1.15 its start asked `/etc/init.d/nft-limiter enabled`
# under its own lock, and an engine that no init script had started (an
# `unresync` from procd's dhcp trigger or the dhcp hotplug, a `start` from a
# shell), racing a start, reload or reapply, left both waiting for good.
#
# Checked here, with no router and no lock: the engine names no init script
# and no service manager, and runs none from start, status or unresync; its
# lock is taken for every command but status and stats, as written here; it
# reads the two boot links rc.common's `enabled` reads, by the names START
# and STOP in the init script give them; start builds with both links there
# (dangling or not) and with nothing less, for all sixteen states. A path
# put together from parts would get past the reading.
# The engine (default root/usr/bin/nft-limiter) is sourced as
# tests/engine-input does it, with the init script's path pointed at a stub
# that logs. tests/lock-order/on-router.sh shows the waits themselves, and
# that the engine's reading equals rc.common's, with a router's own tools.
HERE=$(cd "$(dirname "$0")" && pwd)
ENGINE=${1:-$HERE/../../root/usr/bin/nft-limiter}
INIT=$HERE/../../root/etc/init.d/nft-limiter
W=$(mktemp -d "${TMPDIR:-/tmp}/lock-order.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
fails=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
check() { # name expected actual
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want [$2] got [$3]"; fi
}

# --- read, not run -------------------------------------------------------
# Comment lines and trailing comments do not count.
code() { sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]]#.*//' "$@"; }
# /etc/init.d and /etc/rc.d appear in two lines only, the names of the two
# boot links, and those names in one more, where they are read.
check "the engine names no init script, and no boot link but its two" 0 \
    "$(code "$ENGINE" | grep -E '(init|rc)\.d' | grep -cvE '^BOOT_(START|STOP)="/etc/rc\.d/[SK][0-9]+nft-limiter"$')"
check "the boot links are named once each and read in one place" 3 "$(code "$ENGINE" | grep -c 'BOOT_')"
check "the engine asks no service manager" 0 \
    "$(code "$ENGINE" | grep -cE '(^|[^a-zA-Z_.])service |rc init|reload_config|rc\.common')"
# The lock, word for word: which commands go without it is part of the
# order, so a change there is made here too.
check "the engine takes its lock for every command but status and stats" \
'case "$1" in
    status|stats) ;;
    *) if command -v flock >/dev/null; then exec 9>/var/lock/nft-limiter.lock; flock -x 9; fi ;;
esac' "$(sed -n '/^# Rebuilds and snapshots never overlap/,/^esac/p' "$ENGINE" | code)"

# --- the engine's own functions ------------------------------------------
export CFG="$W/cfg" LOG="$W/log"; : > "$CFG"; : > "$LOG"
grep -q '^case "\$1" in' "$ENGINE" || { echo "no dispatch in $ENGINE"; exit 2; }
sed -e "s|^\. /lib/functions.sh|. $HERE/../engine-input/functions.sh|" \
    -e "s|/etc/init\.d/nft-limiter|$W/init|g" \
    -e '/^# Rebuilds and snapshots never overlap/,$d' "$ENGINE" > "$W/engine.sh"
mkdir -p "$W/rc.d" "$W/run"
# Stands in for the init script: says it was run, answers `enabled` from the
# scratch links as rc.common does.
cat > "$W/init" <<EOF
#!/bin/sh
echo "init \$*" >> "$LOG"
[ -L "$W/rc.d/S99nft-limiter" ] && [ -L "$W/rc.d/K10nft-limiter" ]
EOF
chmod 755 "$W/init"
. "$W/engine.sh"

START=$(sed -n 's/^START=//p' "$INIT"); STOP=$(sed -n 's/^STOP=//p' "$INIT")
check "the init script has START and STOP" "2" "$(printf '%s\n%s\n' "$START" "$STOP" | grep -c '^[0-9][0-9]*$')"
check "boot link names are the init script's START and STOP" \
    "/etc/rc.d/S${START}nft-limiter|/etc/rc.d/K${STOP}nft-limiter" "${BOOT_START:-unset}|${BOOT_STOP:-unset}"

BOOT_START="$W/rc.d/S99nft-limiter"; BOOT_STOP="$W/rc.d/K10nft-limiter"
NFT_FILE="$W/run/nft.nft"; STATE_FILE="$W/run/state"; UNRES_FILE="$W/run/unres"
check_firewall_hook() { echo "hook" >> "$LOG"; }
build_chain() { echo "build" >> "$LOG"; }
logger() { echo "logger $*" >> "$LOG"; }
nft() { return 1; }
uci() { [ "$2" = "show" ] && [ "$3" = "nft-limiter" ] && echo "nft-limiter.cfg02.target='unreserved'"; }
_unres_lists() { echo "P 192.0.2.10-192.0.2.20"; }

links() { # links <S: link|dangling|file|none> <K: the same>
    rm -f "$W/rc.d"/* "$W/target"
    : > "$W/target"
    for l in "S99:$1" "K10:$2"; do
        case "${l#*:}" in
            link)     ln -s "$W/target" "$W/rc.d/${l%%:*}nft-limiter" ;;
            dangling) ln -s "$W/nowhere" "$W/rc.d/${l%%:*}nft-limiter" ;;
            file)     : > "$W/rc.d/${l%%:*}nft-limiter" ;;
        esac
    done
}
said() { tr '\n' ' ' < "$LOG" | sed 's/ $//'; }
# t <name> <S> <K> <what start does> <status' first answer>
t() {
    links "$2" "$3"
    : > "$LOG"; start; rc=$?
    check "$1: start" "$4|0" "$(said)|$rc"
    : > "$LOG"
    check "$1: status" "Enabled : $5" "$(status 2>/dev/null | sed -n 2p)"
    check "$1: status runs no init script" "" "$(said)"
}
# rc.common's `enabled` is -L on each name: on with two links, dangling or
# not, and off with anything less (on-router.sh asks a router's own).
for s in link dangling file none; do
    for k in link dangling file none; do
        case "$s-$k" in
            link-link|link-dangling|dangling-link|dangling-dangling) t "start $s, stop $k" "$s" "$k" "hook build" 1 ;;
            *) t "start $s, stop $k" "$s" "$k" "" 0 ;;
        esac
    done
done

# unresync is what procd's dhcp trigger and the dhcp hotplug run, with no
# init script above it: the path that met a reapply.
: > "$NFT_FILE"
links link link; rm -f "$UNRES_FILE"; : > "$LOG"; unresync
check "unresync, lists changed, enabled: rebuilds, asks no init script" "hook build" "$(said)"
links none none; : > "$LOG"; unresync
check "unresync, lists changed, disabled: nothing" "" "$(said)"
links link link; echo "P 192.0.2.10-192.0.2.20" > "$UNRES_FILE"; : > "$LOG"; unresync
check "unresync, lists as they were: nothing" "" "$(said)"

[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
