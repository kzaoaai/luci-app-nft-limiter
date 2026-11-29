#!/bin/sh
# usage: dash tests/tc-stub/run.sh [engine file]
#
# Cuts the shaper functions (_AWK_TC to the end of _tc_apply) out of the
# engine, default root/usr/bin/nft-limiter, and runs _tc_apply, _tc_prune and
# _tc_attach against the stub tc in bin/ through a sequence of rebuilds. The
# stub (Python 3) keeps a model of the tree and logs every command that
# writes. Each case prints those commands and checks their number, and that
# the next history snapshot's S delta of every row is the traffic passed
# since the rebuild and no more. Exit 0 when every check holds.
#
# Nothing here touches a real tc: run it anywhere with a POSIX shell, awk and
# python3 (written under dash and macOS awk; the engine runs on busybox ash).
HERE=$(cd "$(dirname "$0")" && pwd)
ENGINE=${1:-$HERE/../../root/usr/bin/nft-limiter}
W=$(mktemp -d "${TMPDIR:-/tmp}/tc-stub.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT

awk '/^_AWK_TC=/ { p = 1 } p { print } p && /^_tc_apply\(\)/ { f = 1 } f && /^}/ { exit }' "$ENGINE" > "$W/fn.sh"
grep -q '^_tc_apply()' "$W/fn.sh" || { echo "no _AWK_TC ... _tc_apply in $ENGINE"; exit 2; }
. "$W/fn.sh"

export TC_STATE="$W/state"; mkdir -p "$TC_STATE" "$W/hist"
PATH="$HERE/bin:$PATH"
SHAPE_DEV=ifb-nftl; TAG_MASK=0xff000000; TAGS_FILE="$W/run.tags"; HIST_DIR="$W/hist"
fails=0

# What the engine takes from the router, stubbed (after the cut is read, so
# these replace its own _lan_devs).
_lan_devs() { printf 'lan-a\nlan-b\n'; }
ip() {
    case "$1 $2" in
        "link show") [ -f "$W/ifb" ] ;;
        "link add")  : > "$W/ifb"; echo "ip $*" >> "$TC_STATE/log" ;;
        *) : ;;
    esac
}
modprobe() { :; }
logger() { echo "logger $*" >> "$TC_STATE/log"; }

# What a snapshot reads for the S keys (the engine's own awk, _tc_values).
svals() {
    [ -s "$TAGS_FILE" ] || return 0
    _tc_values
}
classes() {
    python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
d = s["devs"].get("ifb-nftl", {"classes": {}})
for h, c in sorted(d["classes"].items(), key=lambda kv: int(kv[0], 16)):
    print("    1:%-3s %6d kbit  leaf %-4s made #%-2d sent %7d B  queued %d p" % (h, c["kbit"], c["leaf"], c["gen"], c["bytes"], c["backlog"]))
print("    queued packets lost so far: %d" % s["dropped"])
for n in ("lan-a", "lan-b"):
    e = s["devs"].get(n, {"egress": {}, "clsact": False})
    print("    %s redirect filters: %s" % (n, " ".join("%s>%s" % (t, to) for t, to in sorted(e["egress"].items(), key=lambda kv: int(kv[0]))) or "none"))
print("    shaper filters: %s" % " ".join(sorted(d.get("ifbf", {}), key=int)))
' "$TC_STATE/state.json"
}
# 150000 B in 100 packets through every class, 5 packets left queued in each.
traffic() {
    for h in $(python3 -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1]))["devs"]["ifb-nftl"]["classes"]))' "$TC_STATE/state.json"); do
        tc __traffic "$SHAPE_DEV" "$h" 150000 100 5
    done
}
# writes <expected>: print the logged commands and check their number
writes() {
    n=$(grep -c . "$TC_STATE/log")
    if [ "$n" = "$1" ]; then echo "  commands that write: $n (as expected)"
    else echo "  commands that write: $n  !! expected $1"; fails=$((fails + 1)); fi
    sed 's/^/    /' "$TC_STATE/log"
}

rebuild() {   # <label> <expected writes>; the new tags on stdin
    echo; echo "=== $1"
    cat > "$W/new.tags"
    unset _tc_lans                       # each rebuild is a process of its own
    : > "$TC_STATE/log"
    # build_chain takes a snapshot first: last.vals holds the S values by the old tags
    { printf 'R|x|d\t1\n'; svals; } > "$HIST_DIR/last.vals"
    cp "$W/new.tags" "$W/want.tags"      # _tc_apply moves new.tags away
    _tc_apply "$W/new.tags" || { echo "  !! _tc_apply returned 1"; fails=$((fails + 1)); }
    # (nft -f loads the new rules here)
    _tc_prune
    writes "$2"
    echo "  tree afterwards:"; classes
    # Every class then passes traffic; the next snapshot's S delta per row must be that
    # traffic and no more: (150000 - 14 * 100) B for each class the row has.
    traffic
    svals | sort > "$W/s.now"
    grep '^S|' "$HIST_DIR/last.vals" | sort > "$W/s.last"
    echo "  next snapshot, S delta per row (148600 per class):"
    awk -F '\t' -v lf="$W/s.last" -v tf="$W/want.tags" '
        BEGIN { while ((getline l < lf) > 0) { split(l, a, "\t"); last[a[1]] = a[2] }
                while ((getline l < tf) > 0) { split(l, a, " "); want["S|" a[3] "|d"] += 148600 } }
        { p = ($1 in last) ? last[$1] : 0; d = ($2 >= p) ? $2 - p : $2; seen[$1] = 1
          ok = (d == want[$1]); if (!ok) bad = 1
          printf "    %-28s %d%s\n", $1, d, ok ? "" : "  !! expected " want[$1] + 0 }
        END { for (k in want) if (!seen[k]) { printf "    %-28s none  !! expected %d\n", k, want[k]; bad = 1 }
              exit bad }' "$W/s.now" || fails=$((fails + 1))
}

rebuild "(e) first start, no device, no tree" 25 <<EOF
1 8000 192.0.2.10
2 4000 192.0.2.20,192.0.2.21
129 1000 192.0.2.20,192.0.2.21
255 16000 default
EOF
rebuild "(a) the same tags again" 0 <<EOF
1 8000 192.0.2.10
2 4000 192.0.2.20,192.0.2.21
129 1000 192.0.2.20,192.0.2.21
255 16000 default
EOF
rebuild "(b) one class's rate changed: tag 2, 4000 to 2000 kbit" 1 <<EOF
1 8000 192.0.2.10
2 2000 192.0.2.20,192.0.2.21
129 1000 192.0.2.20,192.0.2.21
255 16000 default
EOF
rebuild "(c) a class added: tag 3" 7 <<EOF
1 8000 192.0.2.10
2 2000 192.0.2.20,192.0.2.21
129 1000 192.0.2.20,192.0.2.21
3 1000 192.0.2.30
255 16000 default
EOF
rebuild "(d) a class removed: tag 129" 4 <<EOF
1 8000 192.0.2.10
2 2000 192.0.2.20,192.0.2.21
3 1000 192.0.2.30
255 16000 default
EOF
rebuild "(f) the first rule deleted: every tag moves up one row" 6 <<EOF
1 2000 192.0.2.20,192.0.2.21
2 1000 192.0.2.30
255 16000 default
EOF

echo; echo "=== (g) lan-b restarted (no clsact, no filters), then tcsync"
tc __wipe lan-b; unset _tc_lans; : > "$TC_STATE/log"
_tc_attach
writes 4

echo; echo "=== (h) lan-a's filters point at a device that is gone, then tcsync"
tc __dead lan-a; unset _tc_lans; : > "$TC_STATE/log"
_tc_attach
writes 4
echo "  tree afterwards:"; classes

rebuild "(i) no shaped row left: empty tags" 12 < /dev/null

echo
if [ "$fails" = 0 ]; then echo "ALL PASS"; else echo "$fails check(s) FAILED"; exit 1; fi
