#!/bin/sh
# usage: dash tests/engine-input/run.sh [engine file]
#
# NL-1 / NL-2: leading-zero numbers in a target, and a rebuild whose emit
# step dies. The engine (default root/usr/bin/nft-limiter) is sourced with
# its main dispatch removed and its state paths moved into a scratch dir;
# uci, nft, logger and the history/shaper steps are stubs. Nothing touches a
# router. Exit 0 when every check holds.
HERE=$(cd "$(dirname "$0")" && pwd)
ENGINE=${1:-$HERE/../../root/usr/bin/nft-limiter}
W=$(mktemp -d "${TMPDIR:-/tmp}/engine-input.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
fails=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
check() { # name expected actual
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want [$2] got [$3]"; fi
}

export CFG="$W/cfg" LOG="$W/log"; : > "$LOG"
sed -e "s|^\. /lib/functions.sh|. $HERE/functions.sh|" \
    -e '/^# Rebuilds and snapshots never overlap/,$d' "$ENGINE" > "$W/engine.sh"
# The engine must still end in its dispatch, or the cut above removed nothing.
grep -q '^case "\$1" in' "$ENGINE" || { echo "no dispatch in $ENGINE"; exit 2; }

mkdir -p "$W/run"
. "$W/engine.sh"
NFT_FILE="$W/run/nft.nft"; FW4_BODY="$W/run/fw4.nft"; KEYS_FILE="$W/run/keys"
SEED_FILE="$W/run/seeded"; UNRES_FILE="$W/run/unres"; TZOFF_FILE="$W/run/tzoff"
TAGS_FILE="$W/run/tags"; HIST_DIR="$W/run/hist"; STATE_FILE="$W/run/state"
# Work files go to /tmp by name in the engine; keep them out of the way.
snapshot() { :; }; _snapshot_counters() { : > "$_carry_file"; }
_tc_teardown() { :; }; _tc_apply() { return 0; }; _tc_prune() { :; }
_resolve_mac() { :; }
logger() { echo "logger $*" >> "$LOG"; }
nft() {
    case "$*" in
        "-c -f "*) echo "nft-check" >> "$LOG"; return 0 ;;
        "-f "*)    echo "nft-load" >> "$LOG"; return 0 ;;
    esac
    return 0
}

# --- unit: the arithmetic helpers ---------------------------------------
check "ip4 192.0.2.8"        3221225992 "$(_ip4_to_int 192.0.2.8)"
check "ip4 192.0.2.08 = .8"  3221225992 "$(_ip4_to_int 192.0.2.08)"
check "ip4 010.0.0.1 = 10.0.0.1" 167772161 "$(_ip4_to_int 010.0.0.1)"
check "ip4 000.000.000.000"  0 "$(_ip4_to_int 000.000.000.000)"
check "ip4 192.0.2.009"      3221225993 "$(_ip4_to_int 192.0.2.009)"
_ip4_to_int 256.0.0.1 >/dev/null; check "ip4 256 refused" 1 $?
_ip4_to_int 0000.0.0.1 >/dev/null; check "ip4 4-digit octet refused" 1 $?
_ip4_to_int 192.0.2.0x >/dev/null; check "ip4 junk refused" 1 $?
check "count /8"          16777216 "$(_target_addr_count 198.51.100.0/8)"
check "count /08 = /8"    16777216 "$(_target_addr_count 198.51.100.0/08)"
check "count /010 = /10"   4194304 "$(_target_addr_count 198.51.100.0/010)"
check "count /00 = /0"   4294967296 "$(_target_addr_count 198.51.100.0/00)"
check "count /32"                1 "$(_target_addr_count 198.51.100.0/32)"
check "count /033 unparseable" 4294967296 "$(_target_addr_count 198.51.100.0/033)"
check "count /33 unparseable"  4294967296 "$(_target_addr_count 198.51.100.0/33)"
check "count range 08"           5 "$(_target_addr_count 192.0.2.08-192.0.2.012)"
check "count bad range"  4294967296 "$(_target_addr_count 192.0.2.08-192.0.2.x)"
check "count host"               1 "$(_target_addr_count 192.0.2.08)"
check "norm4 host"        192.0.2.8 "$(_norm4 192.0.2.08)"
check "norm4 zeros"         0.0.0.0 "$(_norm4 000.00.0.000)"
check "norm4 cidr"  198.51.100.0/24 "$(_norm4 198.051.100.000/024)"
check "norm4 range" 192.0.2.8-192.0.2.10 "$(_norm4 192.0.2.08-192.0.2.010)"
check "norm4 plain"     203.0.113.5 "$(_norm4 203.0.113.5)"
check "norm4 ipv6"   2001:db8::0010 "$(_norm4 2001:db8::0010)"
check "norm4 unreserved" unreserved "$(_norm4 unreserved)"

# --- build_chain over a config with bad rows ----------------------------
cat > "$CFG" <<'CFGEOF'
nft-limiter|global|mode=police|glimit=0
device|r0|target=192.0.2.08|block=1
device|r1|target=198.51.100.0/08|block=1
device|r2|target=203.0.113.5|block=1
device|r3|target=010.0.0.1|block=1
CFGEOF
: > "$LOG"; build_chain; rc=$?
check "build_chain with leading-zero rows returns 0" 0 $rc
for i in 0 1 2 3; do
    check "row $i has its rules in the body" 1 "$(grep -q "comment \"dev_${i}_dl\"" "$W/run/fw4.nft" && echo 1 || echo 0)"
done
check "no zero-padded address reaches nft" 0 "$(grep -cE '(^|[^0-9])0[0-9]' "$W/run/fw4.nft")"
check "192.0.2.08 written as 192.0.2.8" 1 "$(grep -q '192\.0\.2\.8[^0-9]' "$W/run/fw4.nft" && echo 1 || echo 0)"
check "rules were loaded" 1 "$(grep -c '^nft-load$' "$LOG")"

# --- an emit that dies refuses the rebuild ------------------------------
echo "OLD" > "$FW4_BODY"
: > "$LOG"
_emit_device() { [ "$1" = 1 ] && exit 3; echo "    rule comment \"dev_${1}_dl\""; }
build_chain; rc=$?
check "dead emit: build_chain returns 1" 1 $rc
check "dead emit: nft never loaded" 0 "$(grep -c '^nft-load$' "$LOG")"
check "dead emit: nft never even checked" 0 "$(grep -c '^nft-check$' "$LOG")"
check "dead emit: old body untouched" OLD "$(cat "$FW4_BODY")"
check "dead emit: reason logged" 1 "$(grep -c 'rebuild refused: a rule could not be written' "$LOG")"
check "dead emit: no work files left" 0 "$(ls /tmp/nft-limiter-*.$$ 2>/dev/null | wc -l | tr -d ' ')"

[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
