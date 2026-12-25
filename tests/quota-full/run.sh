#!/bin/sh
# usage: dash tests/quota-full/run.sh [engine file]
#
# NL-6: the usage history is copied to flash when a quota is first used up,
# so a power cut cannot seed that quota from an older copy in which it
# still had room. The engine (default root/usr/bin/nft-limiter) is sourced
# as tests/engine-input does: its main dispatch removed, its state paths
# moved into a scratch dir. nft answers from files written here, in nft's
# own text; uci is the flat config of tests/engine-input/functions.sh; the
# counter read, the clock (date +%s), logger and the shaper are stubs; tar
# is the real one, counted. Nothing touches a router. Exit 0 when every
# check holds.
HERE=$(cd "$(dirname "$0")" && pwd)
ENGINE=${1:-$HERE/../../root/usr/bin/nft-limiter}
W=$(mktemp -d "${TMPDIR:-/tmp}/quota-full.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
fails=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
check() { # name expected actual
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want [$2] got [$3]"; fi
}

export CFG="$W/cfg" LOG="$W/log"; : > "$LOG"
sed -e "s|^\. /lib/functions.sh|. $HERE/../engine-input/functions.sh|" \
    -e '/^# Rebuilds and snapshots never overlap/,$d' "$ENGINE" > "$W/engine.sh"
# The engine must still end in its dispatch, or the cut above removed nothing.
grep -q '^case "\$1" in' "$ENGINE" || { echo "no dispatch in $ENGINE"; exit 2; }

mkdir -p "$W/run" "$W/flash"
. "$W/engine.sh"
NFT_FILE="$W/run/nft.nft"; FW4_BODY="$W/run/fw4.nft"; KEYS_FILE="$W/run/keys"
STATE_FILE="$W/run/state"; SEED_FILE="$W/run/seeded"; UNRES_FILE="$W/run/unres"; TZOFF_FILE="$W/run/tzoff"
TAGS_FILE="$W/run/tags"; HIST_DIR="$W/run/hist"; HIST_SAVE="$W/flash/hist.tgz"
LIST="$HIST_DIR/quota.full"
TAB=$(printf '\t')

# --- stubs --------------------------------------------------------------
_tc_teardown() { :; }; _tc_apply() { return 0; }; _tc_prune() { :; }
_resolve_mac() { :; }
logger() { echo "logger $*" >> "$LOG"; }
# The clock the engine stamps and sums by; every other date call is real.
date() { if [ "$1" = "+%s" ]; then echo "$NOW"; else command date "$@"; fi; }
# Each archive written or read, one line each; TAR_FAIL makes a write fail
# part way, as a full flash does.
tar() {
    echo "$1" >> "$W/tarlog"
    if [ "$1" = -czf ] && [ -n "$TAR_FAIL" ]; then echo partial > "$2"; return 1; fi
    command tar "$@"
}
saves() { grep -c '^-czf$' "$W/tarlog" 2>/dev/null; }
# Each sync, with what the flash held at that moment: the file synced, the
# copy under its final name, and whether the new file is a whole archive.
# The real fsync runs where there is one; FSYNC_RC stands for an answer of
# it (1 = an I/O error, 127 = a busybox without it).
fsync() {
    echo "fsync $1 $(sum "$HIST_SAVE") $(command tar -tzf "$1" >/dev/null 2>&1 && echo whole || echo partial)" >> "$W/synclog"
    [ -z "$FSYNC_RC" ] || return "$FSYNC_RC"
    [ -x /bin/fsync ] || return 0
    command fsync "$1"
}
sync() { echo "sync" >> "$W/synclog"; }
# The counters the snapshot reads: "key<TAB>value" lines from $W/vals, none
# while no rules are loaded (as the real one), a failure on demand.
_collect_values() {
    echo "collect" >> "$W/nftlog"
    [ -z "$COLLECT_FAIL" ] || return 1
    [ -s "$KEYS_FILE" ] || return 0
    cat "$W/vals"
}
nft() {
    echo "nft $*" >> "$W/nftlog"
    case "$*" in
        "list quotas table inet fw4") [ -z "$NFT_FAIL" ] || return 1; cat "$W/quotas" ;;
        "list sets table inet fw4") cat "$W"/set.* 2>/dev/null; return 0 ;;
        "list set inet fw4 "*) cat "$W/set.$5" 2>/dev/null ;;
        "reset quota inet fw4 "*)   # the quota's use goes back to nothing
            awk -v n="$5" '$1 == "quota" { q = $2 } q == n { sub(/ used .*/, "") } { print }' "$W/quotas" > "$W/quotas.new" \
                && mv "$W/quotas.new" "$W/quotas" ;;
        "flush set inet fw4 "*) qeset "$5" "" ;;
        *) return 0 ;;
    esac
}
# quotas <name> <over> <used or -> ... -- what "nft list quotas" prints.
quotas() {
    { printf 'table inet fw4 {\n'
      while [ $# -ge 3 ]; do
          if [ "$3" = - ]; then printf '\tquota %s {\n\t\tover %s\n\t}\n' "$1" "$2"
          else printf '\tquota %s {\n\t\tover %s used %s\n\t}\n' "$1" "$2" "$3"; fi
          shift 3
      done
      printf '}\n'; } > "$W/quotas"
}
# qeset <set> <elements> -- what "nft list set" prints for a per-device
#   quota set; nft breaks a long element list over lines.
qeset() {
    { printf 'table inet fw4 {\n\tset %s {\n\t\ttype ipv4_addr\n\t\tsize 4096\n\t\tflags dynamic\n' "$1"
      [ -n "$2" ] && printf '\t\telements = { %s }\n' "$2"
      printf '\t}\n}\n'; } > "$W/set.$1"
}
vals() { : > "$W/vals"; while [ $# -ge 2 ]; do printf '%s\t%s\n' "$1" "$2" >> "$W/vals"; shift 2; done; }
# One snapshot, 11 minutes after the last; $n is the flash writes it made.
snap() { NOW=$((NOW + 660)); : > "$W/tarlog"; : > "$W/synclog"; : > "$LOG"; : > "$W/nftlog"; snapshot; n=$(saves); }
hist_save() { sed "s/hist_save=[01]/hist_save=$1/" "$CFG" > "$CFG.new" && mv "$CFG.new" "$CFG"; }
# A checksum, to tell whether a file changed. OpenWrt has md5sum and no
# cksum; with neither, two empty answers would compare as equal.
if command -v md5sum >/dev/null; then SUM=md5sum
elif command -v cksum >/dev/null; then SUM=cksum
else echo "no md5sum and no cksum"; exit 2; fi
sum() { [ -f "$1" ] && $SUM < "$1" || echo "no file $1"; }

# Local noon today, so no snapshot below closes a day unless it means to.
NOW=$(command date +%s); NOW=$(( NOW - (NOW + $(_tz_seconds)) % 86400 + 43200 ))
# A billing-period start that is not today: the rollover then resets the
# daily quotas only.
PD=1; [ "$(command date +%d)" = 01 ] && PD=2

# Three rules as a build leaves them: a daily quota, a billing-period
# quota, and a subnet with a quota per device.
loaded() {
    cat > "$CFG" <<CFGEOF
nft-limiter|global|mode=police|glimit=0|hist_save=1|period_day=$PD
device|r0|target=192.0.2.10|quota=0.001024
device|r1|target=192.0.2.20~192.0.2.21|quota=2|quota_period=period
device|r2|target=198.51.100.0/24|quota=0.001024|quota_each=1
CFGEOF
    rm -rf "$W/run" "$W/flash" "$W"/set.*; mkdir -p "$W/run" "$W/flash"
    printf '0\t192.0.2.10\n1\t192.0.2.20,192.0.2.21\n2\t198.51.100.0/24\n' > "$KEYS_FILE"
    cat > "$FW4_BODY" <<'BODYEOF'
    quota nftlim_q_0 { over 1024000 bytes used 0 bytes }
    quota nftlim_q_1 { over 2000000000 bytes used 0 bytes }
    set nftlim_qe_2 { type ipv4_addr; flags dynamic; size 4096; }
chain custom_qos_enforce {
        meta iifname { "wan" } ip daddr 192.0.2.10 quota name "nftlim_q_0" counter drop comment "dev_0_dl_q"
        meta iifname { "wan" } ip daddr 198.51.100.0/24 update @nftlim_qe_2 { ip daddr quota over 1024000 bytes } counter drop comment "dev_2_dl_q"
}
BODYEOF
    quotas nftlim_q_0 "1000 kbytes" - nftlim_q_1 "1953125 kbytes" -
    qeset nftlim_qe_2 ""
    vals 'R|192.0.2.10|d' 1000
    unset NFT_FAIL COLLECT_FAIL TAR_FAIL FSYNC_RC
}

# --- unit: which quotas read as used up ---------------------------------
loaded
check "nothing used: no line, and it can tell" "0:" "$(_quota_full; echo "$?:")"
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" -
check "used up, printed with its unit" "Q|192.0.2.10" "$(_quota_full)"
quotas nftlim_q_0 "1024000 bytes" "1024000 bytes" nftlim_q_1 "1953125 kbytes" -
check "used up, printed in bytes" "Q|192.0.2.10" "$(_quota_full)"
# The line an MT7621 printed for a quota a tenth used: a unit on the size
# only, so the two numbers alone would read as used up.
quotas nftlim_q_0 "1000 kbytes" "999 kbytes" nftlim_q_1 "9765625 kbytes" "1267614584 bytes"
check "a unit on the size only, not used up" "" "$(_quota_full)"
quotas nftlim_q_0 "1000 kbytes" - nftlim_q_1 "1953125 kbytes" "2000000000 bytes"
check "a unit on the size only, used up" "Q|192.0.2.20,192.0.2.21" "$(_quota_full)"
quotas nftlim_q_0 "1000 kbytes" - nftlim_q_1 "1907 mbytes" "1999634432 bytes"
check "size in mbytes, used up" "Q|192.0.2.20,192.0.2.21" "$(_quota_full)"
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" "1953125 kbytes"
check "two used up" "Q|192.0.2.10 Q|192.0.2.20,192.0.2.21" "$(_quota_full | tr '\n' ' ' | sed 's/ $//')"
quotas other_quota "5 mbytes" "5 mbytes" nftlim_q_7 "1 kbytes" "1 kbytes" nftlim_q_0 "1000 kbytes" -
check "another package's quota and an unknown index are not ours" "" "$(_quota_full)"
quotas nftlim_q_0 "1000 kbytes" - nftlim_q_1 "1953125 kbytes" -
qeset nftlim_qe_2 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes, 198.51.100.6 quota over 1000 kbytes used 524 bytes,
			     198.51.100.7 quota over 1000 kbytes, 198.51.100.8 quota over 1000 kbytes used 1000 kbytes"
check "per-device: the addresses used up" "E|198.51.100.0/24|198.51.100.5 E|198.51.100.0/24|198.51.100.8" \
    "$(_quota_full | tr '\n' ' ' | sed 's/ $//')"
NFT_FAIL=1
check "nft cannot list: it cannot tell" 1 "$(_quota_full >/dev/null; echo $?)"
unset NFT_FAIL
mv "$KEYS_FILE" "$KEYS_FILE.away"
check "no rules loaded: it cannot tell" 1 "$(_quota_full >/dev/null; echo $?)"
mv "$KEYS_FILE.away" "$KEYS_FILE"
grep -v 'quota nftlim_q_\|set nftlim_qe_' "$FW4_BODY" > "$FW4_BODY.new" && mv "$FW4_BODY.new" "$FW4_BODY"
: > "$W/nftlog"
check "rules without a quota: nothing, and it can tell" "0:" "$(_quota_full; echo "$?:")"
check "rules without a quota: nft not called" 0 "$(grep -c '^nft ' "$W/nftlog")"

# --- snapshots: one save each time a quota runs out ---------------------
loaded
snap; check "first snapshot: no save" 0 "$n"
vals 'R|192.0.2.10|d' 5000
snap; check "nothing used up: no save" 0 "$n"
check "nothing used up: no list" 0 "$([ -e "$LIST" ] && echo 1 || echo 0)"
check "nothing used up: no flash copy yet" 0 "$([ -e "$HIST_SAVE" ] && echo 1 || echo 0)"

quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" -
vals 'R|192.0.2.10|d' 1100000
snap; check "a quota runs out: one save" 1 "$n"
check "a quota runs out: listed" "Q|192.0.2.10" "$(cat "$LIST")"
check "a quota runs out: logged" 1 "$(grep -c 'a quota was used up' "$LOG")"
check "the copy holds the list" 1 "$(command tar -tzf "$HIST_SAVE" | grep -c 'quota\.full$')"
check "the copy holds the snapshot that saw it" 1 \
    "$(command tar -xzOf "$HIST_SAVE" ./fine.log | grep -c 'R|192\.0\.2\.10|d=1095000')"
check "the quotas were read ahead of the counters" "nft list quotas table inet fw4" "$(head -n 1 "$W/nftlog")"
check "the counters were read" 1 "$(grep -c '^collect$' "$W/nftlog")"
snap; check "still used up: no second save" 0 "$n"
snap; check "still used up: nor a third" 0 "$n"

quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" "1953125 kbytes"
snap; check "a second quota runs out: one save" 1 "$n"
check "both listed" 2 "$(grep -c . "$LIST")"
qeset nftlim_qe_2 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes, 198.51.100.6 quota over 1000 kbytes used 524 bytes"
snap; check "a device of the per-device quota runs out: one save" 1 "$n"
check "it is listed by address" 1 "$(grep -c '^E|198\.51\.100\.0/24|198\.51\.100\.5$' "$LIST")"
snap; check "per-device, still used up: no save" 0 "$n"
qeset nftlim_qe_2 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes, 198.51.100.6 quota over 1000 kbytes used 1000 kbytes"
snap; check "a second device runs out: one save" 1 "$n"
check "four listed" 4 "$(grep -c . "$LIST")"

# A quota with room again (its reset, a larger quota) leaves the list.
quotas nftlim_q_0 "2000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" "1953125 kbytes"
snap; check "a quota raised: no save" 0 "$n"
check "a quota raised: off the list" 0 "$(grep -c '^Q|192\.0\.2\.10$' "$LIST")"
quotas nftlim_q_0 "2000 kbytes" "2000 kbytes" nftlim_q_1 "1953125 kbytes" "1953125 kbytes"
snap; check "it runs out again: one save" 1 "$n"

# What must leave the list alone.
before=$(sum "$LIST")
quotas nftlim_q_0 "2000 kbytes" - nftlim_q_1 "1953125 kbytes" -
NFT_FAIL=1; snap; unset NFT_FAIL
check "nft cannot list: no save" 0 "$n"
check "nft cannot list: the list is as it was" "$before" "$(sum "$LIST")"
mv "$KEYS_FILE" "$KEYS_FILE.away"; snap; mv "$KEYS_FILE.away" "$KEYS_FILE"
check "no rules loaded: no save" 0 "$n"
check "no rules loaded: the list is as it was" "$before" "$(sum "$LIST")"
quotas nftlim_q_0 "2000 kbytes" "2000 kbytes" nftlim_q_1 "1953125 kbytes" "1953125 kbytes"
qeset nftlim_qe_2 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes, 198.51.100.6 quota over 1000 kbytes used 1000 kbytes, 198.51.100.9 quota over 1000 kbytes used 1000 kbytes"
COLLECT_FAIL=1; snap; unset COLLECT_FAIL
check "the counters cannot be read: no save" 0 "$n"
check "the counters cannot be read: the list is as it was" "$before" "$(sum "$LIST")"
snap; check "the next good snapshot saves for the new one" 1 "$n"
check "five listed" 5 "$(grep -c . "$LIST")"

# "Save history to flash" off: no list, nothing written; on again: one save.
hist_save 0
copy=$(sum "$HIST_SAVE")
snap; check "flash copy off: nothing written" 0 "$n"
check "flash copy off: no list" 0 "$([ -e "$LIST" ] && echo 1 || echo 0)"
check "flash copy off: nft not asked for the quotas" 0 "$(grep -c '^nft list' "$W/nftlog")"
check "flash copy off: a snapshot leaves the old copy" "$copy" "$(sum "$HIST_SAVE")"
hist_save 1
snap; check "flash copy on again: one save for what is used up" 1 "$n"
check "flash copy on again: five listed" 5 "$(grep -c . "$LIST")"
snap; check "flash copy on again: then none" 0 "$n"

# A write that fails: tried once, the last good copy kept, no partial file.
copy=$(sum "$HIST_SAVE")
qeset nftlim_qe_2 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes, 198.51.100.6 quota over 1000 kbytes used 1000 kbytes, 198.51.100.9 quota over 1000 kbytes used 1000 kbytes, 198.51.100.11 quota over 1000 kbytes used 1000 kbytes"
TAR_FAIL=1; snap
check "a failed write: tried once" 1 "$n"
check "a failed write: the last good copy is kept" "$copy" "$(sum "$HIST_SAVE")"
check "a failed write: no partial file" 0 "$(ls "$W/flash" | grep -c '\.new$')"
check "a failed write: logged" 1 "$(grep -c 'usage history not saved to flash' "$LOG")"
check "a failed write: nothing to sync" 0 "$(grep -c . "$W/synclog")"
snap; check "a failed write: not tried again at the next snapshot" 0 "$n"
unset TAR_FAIL

# --- the copy is on flash before it takes the last good one's name -------
loaded
snap; snap
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" -
snap; check "sync, before: a first copy" 1 "$n"
copy=$(sum "$HIST_SAVE")
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" "1953125 kbytes"
snap; check "a save syncs once: the new file, whole, the last copy still in place" \
    "fsync $HIST_SAVE.new $copy whole" "$(cat "$W/synclog")"
check "then the new copy takes the name" 1 "$([ "$copy" != "$(sum "$HIST_SAVE")" ] && [ ! -e "$HIST_SAVE.new" ] && echo 1 || echo 0)"
copy=$(sum "$HIST_SAVE")
qeset nftlim_qe_2 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes"
FSYNC_RC=1; snap; unset FSYNC_RC
check "the sync fails: the last good copy is kept" "$copy" "$(sum "$HIST_SAVE")"
check "the sync fails: no new file left" 0 "$(ls "$W/flash" | grep -c '\.new$')"
check "the sync fails: logged" 1 "$(grep -c 'usage history not saved to flash' "$LOG")"
check "the sync fails: no second kind of sync" 0 "$(grep -c '^sync$' "$W/synclog")"
qeset nftlim_qe_2 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes, 198.51.100.6 quota over 1000 kbytes used 1000 kbytes"
FSYNC_RC=127; snap; unset FSYNC_RC
check "no fsync in busybox: sync in its place" 1 "$(grep -c '^sync$' "$W/synclog")"
check "no fsync in busybox: the copy is saved, all four listed" 4 "$(command tar -xzOf "$HIST_SAVE" ./quota.full | grep -c .)"

# The only used-up quota gets room again: the list goes, and its next
# run-out saves.
loaded
snap; snap
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" -
snap; check "one quota used up: one save" 1 "$n"
quotas nftlim_q_0 "1000 kbytes" - nftlim_q_1 "1953125 kbytes" -
snap; check "it is reset: no save" 0 "$n"
check "it is reset: no list" 0 "$([ -e "$LIST" ] && echo 1 || echo 0)"
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" -
snap; check "it runs out once more: one save" 1 "$n"

# --- the snapshot that closes a day: its one save, after the rollover ----
loaded
snap; snap
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" -
snap; check "day close, before: the daily quota's save" 1 "$n"
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" "1953125 kbytes"
qeset nftlim_qe_2 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes"
NOW=$((NOW + 86400 - 660))
snap; check "day close with two more used up: one save, not two" 1 "$n"
check "day close: the rollover reset the daily quota and no other" 1 "$(grep -c 'used' "$W/quotas")"
check "day close: the list holds what is used up after the rollover" "Q|192.0.2.20,192.0.2.21" "$(cat "$LIST")"
check "day close: the copy holds that list" "Q|192.0.2.20,192.0.2.21" "$(command tar -xzOf "$HIST_SAVE" ./quota.full)"
check "day close: no extra log line" 0 "$(grep -c 'a quota was used up' "$LOG")"
snap; check "the day after: no save" 0 "$n"
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" "1953125 kbytes"
snap; check "the daily quota runs out again the next day: one save" 1 "$n"

# --- stop: one save -----------------------------------------------------
loaded
snap; snap
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes" nftlim_q_1 "1953125 kbytes" -
NOW=$((NOW + 300)); : > "$W/tarlog"; : > "$LOG"
stop
check "stop with a quota just used up: one save" 1 "$(saves)"
check "stop: the copy lists it" "Q|192.0.2.10" "$(command tar -xzOf "$HIST_SAVE" ./quota.full)"

# --- end to end: boot, traffic, a power cut, boot ------------------------
# Real builds over a config with a daily quota and a per-device one. A
# power cut is the loss of everything under /var/run; the flash copy stays.
power_cut() { rm -rf "$W/run"; mkdir -p "$W/run"; }
cat > "$CFG" <<CFGEOF
nft-limiter|global|mode=police|glimit=0|hist_save=1|period_day=$PD
device|r0|target=192.0.2.10|quota=0.001024
device|r1|target=198.51.100.0/24|quota=0.001024|quota_each=1
CFGEOF
rm -rf "$W/run" "$W/flash" "$W"/set.*; mkdir -p "$W/run" "$W/flash"
quotas; : > "$W/vals"
NOW=$((NOW + 660)); build_chain; rc=$?
check "boot: the build returns 0" 0 $rc
check "boot: the quota starts unused" 1 "$(grep -c 'quota nftlim_q_0 { over 1024000 bytes used 0 bytes }' "$FW4_BODY")"
check "boot: the per-device set starts empty" 1 "$(grep -c 'set nftlim_qe_1 { type ipv4_addr; flags dynamic; size 4096; }' "$FW4_BODY")"
quotas nftlim_q_0 "1000 kbytes" "292 kbytes"
qeset nftlim_qe_1 "198.51.100.5 quota over 1000 kbytes used 195 kbytes"
vals 'R|192.0.2.10|d' 300000 'R|198.51.100.0/24|d' 200000 'A|198.51.100.0/24|198.51.100.5|d' 200000
snap; check "traffic, quotas with room: no save" 0 "$n"
_hist_save    # the copy of the day: both quotas still have room in it
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes"
qeset nftlim_qe_1 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes"
vals 'R|192.0.2.10|d' 1100000 'R|198.51.100.0/24|d' 1050000 'A|198.51.100.0/24|198.51.100.5|d' 1050000
snap; check "both run out: one save" 1 "$n"
power_cut
quotas; rm -f "$W"/set.*
NOW=$((NOW + 120)); : > "$W/tarlog"; build_chain; rc=$?
check "boot after a power cut: the build returns 0" 0 $rc
check "after a power cut the quota is seeded used up" 1 \
    "$(grep -c 'quota nftlim_q_0 { over 1024000 bytes used 1024000 bytes }' "$FW4_BODY")"
check "after a power cut the device's own quota is seeded used up" 1 \
    "$(grep -c 'elements = { 198.51.100.5 quota over 1024000 bytes used 1024000 bytes }' "$FW4_BODY")"
check "the boot kept the list" 2 "$(grep -c . "$LIST")"
quotas nftlim_q_0 "1000 kbytes" "1000 kbytes"
qeset nftlim_qe_1 "198.51.100.5 quota over 1000 kbytes used 1000 kbytes"
vals 'R|192.0.2.10|d' 0
snap; check "the first snapshot after that boot: no save" 0 "$n"

[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
