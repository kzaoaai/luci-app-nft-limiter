#!/bin/sh
# usage: dash tests/bad-values/run.sh [engine file]
#
# One bad value must not stop every later rebuild, and a rebuild that is given
# up must say so (N023, N063, N065, N070, N072, R118). The engine is sourced as
# tests/engine-input does, with the same stubs; what LuCI accepts as a target
# is run in node when there is one. Nothing touches a router.
HERE=$(cd "$(dirname "$0")" && pwd)
ENGINE=${1:-$HERE/../../root/usr/bin/nft-limiter}
W=$(mktemp -d "${TMPDIR:-/tmp}/bad-values.XXXXXX") || exit 2
trap 'rm -rf "${W:?}"' EXIT
fails=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want [$2] got [$3]"; fi; }

export CFG="$W/cfg" LOG="$W/log"; : > "$LOG"
sed -e "s|^\. /lib/functions.sh|. $HERE/../engine-input/functions.sh|" \
    -e '/^# Rebuilds and snapshots never overlap/,$d' "$ENGINE" > "$W/engine.sh"
mkdir -p "$W/run"
. "$W/engine.sh"
NFT_FILE="$W/run/nft.nft"; FW4_BODY="$W/run/fw4.nft"; KEYS_FILE="$W/run/keys"
SEED_FILE="$W/run/seeded"; UNRES_FILE="$W/run/unres"; TZOFF_FILE="$W/run/tzoff"
TAGS_FILE="$W/run/tags"; HIST_DIR="$W/run/hist"; STATE_FILE="$W/run/state"
snapshot() { :; }; _snapshot_counters() { : > "$_carry_file"; }
_tc_teardown() { :; }; _tc_apply() { return 0; }; _tc_prune() { :; }
_resolve_mac() { :; }
logger() { echo "logger $*" >> "$LOG"; }
nft() {
    case "$*" in
        "-c -f "*) echo "nft-check" >> "$LOG"
            [ -z "$NFT_REFUSES" ] || { echo "$3:7:1-9: Error: Could not resolve hostname: Name does not resolve" >&2; return 1; } ;;
        "-f "*)    echo "nft-load" >> "$LOG" ;;
    esac
    return 0
}
loads() { grep -c '^nft-load$' "$LOG"; }
said()  { cat "$STATE_FILE" 2>/dev/null; }
TAB=$(printf '\t')

# --- what is an address ---------------------------------------------------
GOOD="192.0.2.8 192.0.2.0/24 0.0.0.0/0 192.0.2.8-192.0.2.12 192.0.2.8-192.0.2.8 unreserved
    2001:db8::1 :: ::1 2001:db8:: 2001:db8::/32 ::/0 2001:db8::/128 1:2:3:4:5:6:7:8 1:2:3:4:5:6:7::
    2001:DB8::a 2001:db8::1-2001:db8::9 2001:db8::9-2001:db8::a 2001:db8::ffff-2001:db8:0:0:1:: ::1-::192.0.2.8 ::ffff:192.0.2.8"
BAD="aa:bb:cc:dd:ee:01 AA-BB-CC-DD-EE-01 1:2 1:2:3:4:5:6:192.0.2.8 2001:db8::1::2 2001:db8::9-2001:db8::1 2001:db8::a-2001:db8::9 ::192.0.2.8-::192.0.2.1 ::: 2001:db8::/129 2001:db8::/ 2001:db8::/x
    1:2:3:4:5:6:7:8:9 1:2:3:4:5:6:7:8:: 12345::1 2001:db8::g /24 192.0.2 192.0.2.256 192.0.2.8/33
    192.0.2.0/24/8 192.0.2.12-192.0.2.8 192.0.2.8- -192.0.2.8 192.0.2.8-192.0.2.12/24 phone.example
    ::ffff:192.0.2.256 192.0.2.8:80 * 192.0.2.8,192.0.2.9 192.0.2.8;"
set -f
for t in $GOOD; do _target_ok "$t"; check "target $t" 0 $?; done
for t in $BAD;  do _target_ok "$t"; [ $? = 0 ] && bad "target $t taken" || ok "target $t refused"; done
set +f

# --- a bad target costs that target only ----------------------------------
cat > "$CFG" <<'EOC'
nft-limiter|global|mode=police|glimit=0
device|r0|target=192.0.2.10|block=1
device|r1|target=aa:bb:cc:dd:ee:01|block=1
device|r2|target=192.0.2.11~2001:db8::1::2~2001:db8::5|block=1
device|r3|target=192.0.2.12|block=1|mac=AA:BB:CC:DD:EE:02~AA-BB-CC-DD-EE-03
EOC
: > "$LOG"; build_chain; check "bad rows: the rebuild goes through" 0 $?
check "bad rows: rules loaded" 1 "$(loads)"
check "a rule whose only target is bad is left out whole" 0 "$(grep -c 'comment "dev_1_' "$FW4_BODY")"
for i in 0 2 3; do
    check "row $i has its rules" 1 "$(grep -q "comment \"dev_${i}_dl\"" "$FW4_BODY" && echo 1 || echo 0)"
done
check "row 2 keeps its good IPv6 address" 1 "$(grep -q 'ip6 daddr 2001:db8::5 ' "$FW4_BODY" && echo 1 || echo 0)"
check "no bad value reaches nft" 0 "$(grep -ciE 'aa:bb:cc:dd:ee:01|::1::2|ee-03' "$FW4_BODY")"
check "a MAC in capitals is written in lower case" 1 "$(grep -q 'ether saddr aa:bb:cc:dd:ee:02 ' "$FW4_BODY" && echo 1 || echo 0)"
check "what was left out is kept for the page, by rule number" \
    "skipped${TAB}2${TAB}aa:bb:cc:dd:ee:01
skipped${TAB}3${TAB}2001:db8::1::2
skipped${TAB}4${TAB}AA-BB-CC-DD-EE-03" "$(said | sort)"
check "... and logged" 3 "$(grep -c 'was left out' "$LOG")"

# --- refusals say why, and the next good rebuild clears it ----------------
cp "$FW4_BODY" "$W/before"
NFT_REFUSES=1; : > "$LOG"; build_chain 2>/dev/null; check "nft refuses: rc" 1 $?
check "nft refuses: nothing loaded" 0 "$(loads)"
check "nft refuses: kept for the page" "refused${TAB}nft: Could not resolve hostname: Name does not resolve" "$(said)"
check "nft refuses: logged with nft's reason" 1 "$(grep -c 'rebuild refused: nft: Could not resolve' "$LOG")"
NFT_REFUSES=
printf 'nft-limiter|global|mode=police|glimit=0\ndevice|r0|target=192.0.2.10|block=1\n' > "$CFG"
build_chain; check "a good rebuild clears it" "0:" "$?:$(said)"

: > "$CFG.broken"; cp "$FW4_BODY" "$W/before"; : > "$LOG"
build_chain; check "a config that does not parse: rc" 1 $?
check "... nothing loaded" 0 "$(loads)"
check "... the body stays" "" "$(cmp "$FW4_BODY" "$W/before" 2>&1)"
check "... kept for the page" 1 "$(said | grep -c '^refused.*syntax error')"
rm -f "$CFG.broken"

# A full /tmp: the writes fail. Each file of the rebuild in turn.
full() { # name
    check "full /tmp, $1: rc" 1 $?
    check "full /tmp, $1: nothing loaded" 0 "$(loads)"
    check "full /tmp, $1: kept for the page" 1 "$(said | grep -c '^refused.*full')"
}
: > "$LOG"; ( FW4_BODY="$W/none/fw4.nft"; build_chain 2>/dev/null ); full "the body"
: > "$LOG"; ( NFT_FILE="$W/none/nft.nft"; build_chain 2>/dev/null ); full "the transaction"
: > "$LOG"; ( printf() { case "$1|$4" in '%s\t%s\t%s\n|0') return 1 ;; esac; command printf "$@"; }; build_chain 2>/dev/null ); full "the list of rows"
# An empty file can still be made on a full tmpfs, and cat says nothing.
: > "$LOG"; ( tail() { command tail "$@" | sed 's/}$//'; }; build_chain 2>/dev/null ); full "a file cut short"
: > "$LOG"; ( echo() { [ "$*" = ok ] || command echo "$@"; }; build_chain 2>/dev/null ); full "the marker"

# --- what is left out does not count for the order ------------------------
# The single address goes ahead of its subnet, whose accept is terminal.
cat > "$CFG" <<'EOC'
nft-limiter|global|mode=police|glimit=0
device|r0|target=192.0.2.0/24|download=10
device|r1|target=192.0.2.5~192.0.2.9-192.0.2.1~192.0.2.0/33|block=1
EOC
build_chain; check "order: rebuild rc" 0 $?
check "order: the block before the subnet" "dev_1 dev_0" \
    "$(grep -o 'comment "dev_[0-9]*_dl' "$FW4_BODY" | sed 's/.*"//; s/_dl//' | uniq | tr '\n' ' ' | sed 's/ $//')"

# --- one IPv4 address with its own quota beside IPv6 ----------------------
cat > "$CFG" <<'EOC'
nft-limiter|global|mode=police|glimit=0
device|r0|target=192.0.2.20~2001:db8::5|quota=1|quota_each=1
device|r1|target=192.0.2.30|quota=1|quota_each=1
EOC
build_chain; check "one IPv4 with IPv6: rebuild rc" 0 $?
check "one IPv4 with IPv6: its use is recorded by address" 1 "$(grep -c 'ip daddr 192.0.2.20 .*update @nftlim_acct_0_dl ' "$FW4_BODY")"
check "one address alone: as before, no record and one quota" "0 0 1" \
    "$(grep -c 'nftlim_acct_1_' "$FW4_BODY") $(grep -c 'nftlim_qe_1' "$FW4_BODY") $(grep -c 'quota nftlim_q_1 {' "$FW4_BODY")"

# --- per-device quota: IPv6 use in the history (N065) ---------------------
cat > "$CFG" <<'EOC'
nft-limiter|global|mode=police|glimit=0
device|r0|target=192.0.2.20~192.0.2.21~2001:db8::/64|quota=1|quota_each=1
EOC
_quota_used_addrs() { printf '192.0.2.20 5000\n2001:db8::5 200\n'; }
_quota_used() { echo 5200; }
build_chain; check "IPv6 history: rebuild rc" 0 $?
check "IPv6 history: only IPv4 in the per-device set" "192.0.2.20 quota over 1000000000 bytes used 5000 bytes" \
    "$(sed -n 's/.*set nftlim_qe_0 .*elements = { \(.*\) };.*/\1/p' "$FW4_BODY")"

# --- the same answers in LuCI ---------------------------------------------
if command -v node >/dev/null; then
    cat > "$W/t.js" <<'JS'
var fs = require('fs'), src = fs.readFileSync(process.argv[2], 'utf8');
function cut(name) {
    var i = src.indexOf('function ' + name + '('), j = src.indexOf('\n}\n', i);
    if (i < 0) throw new Error('no function ' + name);
    return src.slice(i, j + 3);
}
eval(cut('ip4ToInt') + cut('isIp4') + cut('isIp6') + cut('validateTarget') + cut('parseStats') +
    ';global.v=validateTarget;global.p=parseStats');
var good = process.argv[3].split(/\s+/).filter(Boolean), bad = process.argv[4].split(/\s+/).filter(Boolean);
// Forms the engine takes from a hand-written config and the page does not offer.
var hand = [ '2001:db8::1-2001:db8::9', '2001:db8::9-2001:db8::a', '2001:db8::ffff-2001:db8:0:0:1::', '::1-::192.0.2.8', '::ffff:192.0.2.8' ];
var wrong = good.filter(function(t) { return v(t) !== (hand.indexOf(t) < 0); })
    .concat(bad.filter(function(t) { return v(t); }));
console.log(wrong.length ? 'targets: ' + wrong.join(' ') : 'targets ok');
console.log(p('null\n{"nftables":[]}\n') === null ? 'no chain ok' : 'no chain: read as loaded');
console.log(p('{"nftables":[{"chain":{}}]}\n') !== null ? 'chain ok' : 'chain: read as not loaded');
JS
    check "LuCI agrees" "targets ok
no chain ok
chain ok" "$(node "$W/t.js" "$HERE/../../htdocs/luci-static/resources/nftlimiter/app.js" "$GOOD" "$BAD" 2>&1)"
else echo "skip LuCI checks: no node"; fi

[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
