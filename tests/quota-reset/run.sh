#!/bin/sh
# usage: dash tests/quota-reset/run.sh [engine file]
#
# When a quota starts again and what it starts from (N058, N066, N077, N083,
# N088). The engine is sourced as tests/engine-input does. The clock is a
# variable: `date` is a stub over python3, which knows time zones and the
# "date -d" macOS lacks. nft answers from the test's own text and logs what it
# is told to reset. Nothing touches a router.
HERE=$(cd "$(dirname "$0")" && pwd)
ENGINE=${1:-$HERE/../../root/usr/bin/nft-limiter}
W=$(mktemp -d "${TMPDIR:-/tmp}/quota-reset.XXXXXX") || exit 2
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
_tc_teardown() { :; }; _tc_apply() { return 0; }; _tc_prune() { :; }; _resolve_mac() { :; }
_hist_restore() { :; }; _hist_save() { :; }; _hist_save_enabled() { return 1; }
logger() { echo "logger $*" >> "$LOG"; }
cat > "$W/date.py" <<'PY'
import datetime, sys, zoneinfo
z, now, a = zoneinfo.ZoneInfo(sys.argv[1]), int(sys.argv[2]), sys.argv[3:]
if a and a[0] == "-d":
    t = datetime.datetime.strptime(a[1], "%Y-%m-%d %H:%M").replace(tzinfo=z); a = a[2:]
else: t = datetime.datetime.fromtimestamp(now, z)
f = a[0][1:]
print(int(t.timestamp()) if f == "%s" else t.strftime(f))
PY
ZONE=UTC
date() { python3 "$W/date.py" "$ZONE" "$(cat "$W/now")" "$@"; }
at() { python3 "$W/date.py" "$ZONE" 0 -d "$1" +%s > "$W/now"; }
plus() { command echo $(( $(cat "$W/now") + $1 )) > "$W/now"; }
# The loaded rules, as far as the quota code asks: QUOTAS (nft's text) and SETS.
QUOTAS=""; SETS=""
nft() {
    case "$*" in
        "reset quota "*|"flush set "*) echo "$*" >> "$LOG" ;;
        "list quotas "*) printf '%s\n' "$QUOTAS" ;;
        "list sets "*) printf '%s\n' "$SETS" ;;
    esac
    return 0
}
_collect_values() { echo "R|192.0.2.10|d 100"; }
resets() { grep -cE "$1" "$LOG"; }
snap() { : > "$LOG"; snapshot; }
fresh() { rm -rf "$HIST_DIR"; snap; plus 60; snap; }

cat > "$CFG" <<'EOC'
nft-limiter|global|mode=police|glimit=0
device|r0|target=192.0.2.10|quota=1
device|r1|target=192.0.2.11|quota=1|quota_period=period
EOC
QUOTAS='table inet fw4 {
	quota nftlim_q_0 {
		over 1000000000 bytes used 5 bytes
	}
	quota nftlim_q_1 {
		over 1000000000 bytes used 5 bytes
	}
}'
DAY='nftlim_q_0$'; PERIOD='nftlim_q_1$'
two() { echo "$(resets "$DAY")$(resets "$PERIOD")"; }   # daily and period resets

# --- the ordinary days --------------------------------------------------
at "2026-03-10 23:50"; fresh; check "same day: no reset" 00 "$(two)"
plus 660; snap; check "next day: the daily quota only" 10 "$(two)"
plus 660; snap; check "... and once" 00 "$(two)"
at "2026-04-01 00:05"; snap; check "first of the month: both" 11 "$(two)"
at "2026-04-02 00:05"; snap; check "the day after: the daily one" 10 "$(two)"

# --- N083: numbers with a leading zero ----------------------------------
sed -i.bak 's/^nft-limiter|global|/&period_day=05|hist_months=08|/' "$CFG"; rm -f "$CFG.bak"
at "2026-05-04 23:50"; fresh
plus 1200; snap; rc=$?; check "period day 05, 8 months of history written 08: rc" 0 $rc
check "period day 05: both reset on the 5th" 11 "$(two)"
check "history kept for 8 months" 248 "$HIST_DAILY_DAYS"
for v in "01 1" "5 5" "31 28" "0 1" "x 1" "00 1" "099 28" "123 1" "010 10"; do
    set -- $v; sed "s/period_day=05/period_day=$1/" "$CFG" > "$W/c2"
    check "period day '$1' in February" "$2" "$(CFG="$W/c2"; _period_day 2026 2)"
done
sed -i.bak 's/period_day=05|hist_months=08|//' "$CFG"; rm -f "$CFG.bak"

# --- N088: off over the first day of the period -------------------------
at "2026-06-28 12:00"; fresh
at "2026-07-03 09:00"; snap; check "back two days into the period: both reset" 11 "$(two)"
at "2026-07-04 00:05"; snap; check "... the period quota once" 10 "$(two)"
# At boot the clock can still be in the old period; what the build seeds then
# goes when the time arrives.
at "2026-07-31 12:00"; fresh; plus 300; snap; check "boot in the old period: nothing yet" 00 "$(two)"
at "2026-08-02 09:00"; snap; check "... the time arrives: both reset" 11 "$(two)"
# Behind by a month and back: the start kept is not taken back.
at "2026-07-15 00:05"; snap; at "2026-08-03 09:00"; snap
check "a clock that was wrong resets no period quota" 0 "$(resets "$PERIOD")"
# Ahead by nine months for one day, and back: each period still resets, once.
at "2027-05-12 00:05"; snap; at "2026-08-04 09:00"; snap
seen=""
for d in "2026-08-31" "2026-09-01" "2026-09-02" "2026-10-01" "2026-10-02"; do at "$d 00:05"; snap; seen="$seen $(two)"; done
check "a clock that was far ahead: one reset a period" " 10 11 10 11 10" "$seen"
# Ahead by one: the period kept is the next one, and its first day comes.
at "2026-11-03 00:05"; snap; at "2026-10-04 09:00"; snap; seen=""
for d in "2026-10-31" "2026-11-01" "2026-11-02" "2026-12-01"; do at "$d 00:05"; snap; seen="$seen $(two)"; done
check "a clock that was a month ahead: the same" " 10 11 10 11" "$seen"
# Another period day is a new way of counting, not a new period.
sed -i.bak 's/^nft-limiter|global|/&period_day=10|/' "$CFG"; rm -f "$CFG.bak"
at "2026-08-20 00:05"; snap; check "period day changed: no reset" 10 "$(two)"
at "2026-09-10 00:05"; snap; check "... until it comes round" 11 "$(two)"
sed -i.bak 's/period_day=10|//' "$CFG"; rm -f "$CFG.bak"
# The first snapshot of this version can be the one that closes the day.
at "2026-09-30 23:50"; fresh; rm -f "$HIST_DIR/period.start"
plus 1200; snap; check "nothing kept yet, on the first day: both" 11 "$(two)"
check "... and now it is kept" 1 "$([ -s "$HIST_DIR/period.start" ] && echo 1)"

# --- N077: clock changes ------------------------------------------------
# Every half hour from 22:00 to 04:00 over three nights: one daily reset at
# each midnight. Each zone is a process of its own; it prints what it saw.
walk() { # zone, "day day day" (each night's first day)
    ZONE=$1; at "$2 12:00"; fresh; days=""
    for d in $2 $3 $4; do
        at "$d 22:01"; n=0
        while [ $n -lt 13 ]; do
            snap; [ "$(resets "$DAY")" = 0 ] || days="$days $(date '+%d')"
            plus 1800; n=$((n + 1))
        done
    done
    echo "${days# }"
}
zone() { # name, zone, days: its own copy of everything the walk writes
    name=$1; shift; mkdir -p "$W/$name"; cp "$W/now" "$W/$name/now"
    ( command cp "$W/date.py" "$W/$name/"; W="$W/$name"; HIST_DIR="$W/hist"; LOG="$W/log"
      TZOFF_FILE="$W/tzoff"; walk "$@" > "$W/seen" ) &
}
zone spring Europe/Berlin 2026-03-28 2026-03-29 2026-03-30
zone autumn Europe/Berlin 2026-10-24 2026-10-25 2026-10-26
zone beirut Asia/Beirut 2026-10-24 2026-10-25 2026-10-26
zone plain UTC 2026-10-24 2026-10-25 2026-10-26
wait
check "clocks go forward: one reset a day" "29 30 31" "$(cat "$W/spring/seen")"
check "clocks go back: one reset a day" "25 26 27" "$(cat "$W/autumn/seen")"
check "clocks go back at midnight: one reset a day" "25 26 27" "$(cat "$W/beirut/seen")"
check "no change: one reset a day" "25 26 27" "$(cat "$W/plain/seen")"

# --- N066, N058: what a rebuild takes over ------------------------------
ZONE=UTC; at "2026-11-20 12:00"
snapshot() { :; }
CARRY=""; _snapshot_counters() { printf "$CARRY" > "$_carry_file"; }
_quota_used() { [ "$2" = day ] && echo 700 || echo 9000; }
_quota_used_addrs() { [ "$2" = day ] && printf '192.0.2.20 300\n2001:db8::5 40\n' || printf '192.0.2.20 4000\n2001:db8::5 400\n'; }
used()  { sed -n "s/.*quota nftlim_q_0 { over [0-9]* bytes used \([0-9]*\) bytes.*/\1/p" "$FW4_BODY"; }
useds() { sed -n 's/.*set nftlim_qe_0 .*elements = { \(.*\) };.*/\1/p' "$FW4_BODY" | sed 's/quota over [0-9]* bytes used //g; s/ bytes//g'; }
build() { # the row's options; the live values come from CARRY
    printf 'nft-limiter|global|mode=police|glimit=0\ndevice|r0|%s\n' "$1" > "$CFG"; build_chain; }
one='target=192.0.2.10|quota=1'; K=192.0.2.10
rm -f "$KEYS_FILE"
build "$one"; check "first build: from the history" 700 "$(used)"
CARRY="Q\t$K\t650\n"
build "$one"; check "rebuild: the live use" 650 "$(used)"
build "$one|quota_period=period"; check "daily to billing period: from the history" 9000 "$(used)"
CARRY="Q\t$K\t9100\n"
build "$one|quota_period=period"; check "... then the live use again" 9100 "$(used)"
build "$one"; check "billing period to daily: from the history" 700 "$(used)"
printf '0\t%s\n' "$K" > "$KEYS_FILE"
build "$one"; check "keys file of an older version: the live use" 9100 "$(used)"

many='target=192.0.2.20~192.0.2.21|quota=1'; K=192.0.2.20,192.0.2.21
rm -f "$KEYS_FILE"; CARRY="Q\t$K\t650\n"; build "$many"
build "$many|quota_each=1"; check "shared to per device: each from the history" "192.0.2.20 300" "$(useds)"
check "IPv4 only: no quota for IPv6" "" "$(used)"
CARRY="E\t$K\t192.0.2.20\t310\nE\t$K\t192.0.2.21\t5\n"
build "$many|quota_each=1"; check "rebuild: each device's live use" "192.0.2.20 310, 192.0.2.21 5" "$(useds)"

six='target=192.0.2.20~192.0.2.21|mac=aa:bb:cc:dd:ee:20|quota=1|quota_each=1'
rm -f "$KEYS_FILE"; CARRY=""
build "$six"; check "per device with IPv6: IPv6 use from the history" 400 "$(used)"
check "... beside each device's own" "192.0.2.20 300" "$(useds)"
q() { grep "comment \"dev_0_$1_q\"" "$FW4_BODY" | grep -c "$2"; }
for t in dl ul; do
    check "IPv4 $t counts for the device" 1 "$(q $t 'update @nftlim_qe_0')"
    check "... and not for the shared quota" 0 "$(q $t 'quota name')"
done
for t in dl6 ul6; do check "IPv6 $t counts for the shared quota" 1 "$(q $t 'quota name "nftlim_q_0"')"; done
CARRY="Q\t$K\t450\nE\t$K\t192.0.2.20\t310\n"
build "$six"; check "rebuild: the live IPv6 use" "450/192.0.2.20 310" "$(used)/$(useds)"
build "$six|quota_action=throttle|quota_rate=1"
check "throttle: IPv6 has its own limits" 2 "$(grep -c 'limit nftlim_qlim_0_[du]l' "$FW4_BODY")"
check "no quota name is declared twice" "" "$(grep -oE '^ *(quota|limit|set) nftlim_[a-z0-9_]*' "$FW4_BODY" | sort | uniq -d)"

[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
