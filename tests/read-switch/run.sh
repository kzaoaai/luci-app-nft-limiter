#!/bin/sh
# usage: dash tests/read-switch/run.sh
#
# NL-8: what the read-only wrapper (root/usr/libexec/nft-limiter-read) runs
# and refuses. LV-10: the switch (root/usr/libexec/nft-limiter/switch.sh) no
# longer answers "blocking" for a rule that is not loaded, and reports a
# limiter that is off or a reapply that failed. N093: every file an ACL lets a
# login run starts what it runs with an empty environment. The scripts are
# copied with their absolute paths pointed at stubs in a scratch dir; nothing touches a
# router. The config stub is tests/engine-input/functions.sh. Exit 0 when
# every check holds.
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$HERE/../../root
W=$(mktemp -d "${TMPDIR:-/tmp}/read-switch.XXXXXX") || exit 2
trap 'rm -rf "${W:?}"' EXIT
fails=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want [$2] got [$3]"; fi; }
has()  { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1: [$3] lacks [$2]" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1: [$3] holds [$2]" ;; *) ok "$1" ;; esac; }

# ---------------------------------------------------------------- wrapper
S=$W/stub; mkdir -p "$S"
for c in nft ip nft-limiter; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\necho "[%s ran]"\n' "$c" "$W" "$c" > "$S/$c"
    chmod 755 "$S/$c"
done
sed -e "s|/usr/sbin/nft|$S/nft|; s|/sbin/ip|$S/ip|; s|/usr/bin/nft-limiter|$S/nft-limiter|" \
    "$ROOT/usr/libexec/nft-limiter-read" > "$W/read"
chmod 755 "$W/read"
NL='
'
run() { : > "$W/calls"; out=$(dash "$W/read" "$@" 2>&1); rc=$?; calls=$(cat "$W/calls"); }
refuse() { # name args...
    n=$1; shift; run "$@"
    check "read: $n refused rc" 2 $rc; check "read: $n ran nothing" "" "$calls"
}
accept() { # name expected-call args... (the stubs log their own base name)
    n=$1; want=$2; shift 2; run "$@"
    check "read: $n rc" 0 $rc; check "read: $n call" "$want" "$calls"
}
accept "chain"     "nft -j list chain inet fw4 custom_qos_enforce" chain
accept "neigh"     "ip -j neigh show" neigh
accept "stats"     "nft-limiter stats" stats
accept "history today"      "nft-limiter history today" history today
accept "history yesterday"  "nft-limiter history yesterday" history yesterday
accept "history 7d"         "nft-limiter history 7d" history 7d
accept "history period"     "nft-limiter history period" history period
accept "history lastperiod" "nft-limiter history lastperiod" history lastperiod
accept "history custom"     "nft-limiter history 1765000000 1765086400" history 1765000000 1765086400
printf 'refused\twhy\n' > "$W/said"
sed "s|/var/run/nft-limiter.state|$W/said|g" "$W/read" > "$W/read.state"
check "read: state prints what the last rebuild said" "$(printf 'refused\twhy')" "$(dash "$W/read.state" state)"
rm -f "$W/said"; out=$(dash "$W/read.state" state); rc=$?
check "read: state with nothing to say" "0:" "$rc:$out"
refuse "state extra" state x
refuse "no args"
refuse "empty arg" ""
refuse "nft flush ruleset" flush ruleset
refuse "nft -j list ruleset" -j list ruleset
refuse "chain with extra args" chain flush
refuse "chain with other chain" chain inet fw4 forward
refuse "stop" stop
refuse "start" start
refuse "snapshot" snapshot
refuse "stats extra" stats x
refuse "neigh flush" neigh flush all
refuse "history live" history live
refuse "history bare" history
refuse "history from only" history 1765000000
refuse "history 3 args" history 1 2 3
refuse "history word args" history today now
refuse "history nonnumeric" history 12a 34
refuse "history negative" history -1 5
refuse "history long" history 1234567890123 5
refuse "history empty" history "" ""
refuse "history newline preset" history "today${NL}stop"
refuse "history newline custom" history "17${NL}stop" 5
refuse "history newline second" history 5 "17${NL}"
refuse "preset prefix" history todayx
refuse "chain newline" "chain${NL}flush"
refuse "option as verb" --help
[ -x "$ROOT/usr/libexec/nft-limiter-read" ] && ok "read: file is executable in the tree" || bad "read: file mode"
# the ACL grants the wrapper and none of the commands it wraps
acl=$ROOT/usr/share/rpcd/acl.d/luci-app-nft-limiter.json
python3 - "$acl" <<'PY' && ok "acl: read group execs only the wrapper" || bad "acl: read group execs more than the wrapper"
import json, sys
a = json.load(open(sys.argv[1]))["luci-app-nft-limiter"]
ex = sorted(p for p, v in a["read"]["file"].items() if "exec" in v)
sys.exit(0 if ex == ["/usr/libexec/nft-limiter-read"] else 1)
PY
python3 - "$ROOT/usr/share/rpcd/acl.d" <<'PY' && ok "acl: only the wrappers and the init script can be run" || bad "acl: an exec grant names something else"
import json, os, sys
ex = set()
for f in os.listdir(sys.argv[1]):
    for g in json.load(open(os.path.join(sys.argv[1], f))).values():
        for how in ("read", "write"):
            ex |= {p for p, v in g.get(how, {}).get("file", {}).items() if "exec" in v}
# the init script: until its last caller uses nft-limiter-ctl (see that file)
sys.exit(0 if ex == {"/etc/init.d/nft-limiter"} | {"/usr/libexec/nft-limiter-" + n for n in ("read", "ctl", "switch")} else 1)
PY

# ------------------------------------------------- the environment (N093)
# Each wrapper, with the caller's variables set: what it starts must see none
# of them, and only the PATH the wrapper gives it.
cat > "$S/showenv" <<EOS
#!/bin/sh
echo "args: \$*" >> "$W/calls"
/usr/bin/env >> "$W/env"
EOS
chmod 755 "$S/showenv"
cp "$S/showenv" "$W/showenv.sh"
sed "s|/etc/init.d/nft-limiter|$S/showenv|g" "$ROOT/usr/libexec/nft-limiter-ctl" > "$W/ctl"
sed "s|/usr/libexec/nft-limiter/switch.sh|$W/showenv.sh|g" "$ROOT/usr/libexec/nft-limiter-switch" > "$W/switchw"
sed "s|$S/nft-limiter|$S/showenv|g; s|$S/nft|$S/showenv|g; s|$S/ip|$S/showenv|g" "$W/read" > "$W/readw"
clean() { # name script args...
    n=$1; shift; : > "$W/env"; : > "$W/calls"
    env IPKG_INSTROOT=/ CONFIG_SECTIONS='a b;echo hole;x' CONFIG_a_TYPE=device CONFIG_APPEND=1 \
        ENV=/nonexistent CLEAN= EVIL=1 dash "$@" >/dev/null 2>&1
    check "env: $n ran" 1 "$(wc -l < "$W/calls" | tr -d ' ')"
    # What sh itself sets (PWD, SHLVL, _) is not the caller's.
    check "env: $n passes nothing on" "PATH=/usr/sbin:/usr/bin:/sbin:/bin" \
        "$(grep -vE '^(PWD|OLDPWD|SHLVL|_|__CF[A-Z_]*)=' "$W/env")"
}
clean "switch" "$W/switchw" status kid
check "env: the switch gets its arguments" "args: status kid" "$(cat "$W/calls")"
for v in enabled on off reapply; do clean "ctl $v" "$W/ctl" "$v"; done
for v in chain neigh stats; do clean "read $v" "$W/readw" "$v"; done
clean "read history" "$W/readw" history today
clean "read history custom" "$W/readw" history 1 2
for v in "" start stop restart disable "on${NL}off" "enabled "; do
    : > "$W/calls"; dash "$W/ctl" "$v" >/dev/null 2>&1
    check "ctl: '$v' refused" "2:" "$?:$(cat "$W/calls")"
done
dash "$W/ctl" on off >/dev/null 2>&1; check "ctl: two verbs refused" "2:" "$?:$(cat "$W/calls")"
for f in nft-limiter-ctl nft-limiter-switch; do
    [ -x "$ROOT/usr/libexec/$f" ] && ok "$f: executable in the tree" || bad "$f: file mode"
    check "$f: reads no library" 0 "$(grep -cE '^[[:space:]]*(\.|source) ' "$ROOT/usr/libexec/$f")"
done

# ----------------------------------------------------------------- switch
export CFG=$W/cfg LOG=$W/log STATE=$W/state UCI_CHANGES=$W/changes
mkdir -p "$W/bin" "$STATE"
cp "$HERE/../engine-input/functions.sh" "$W/functions.sh"
cat > "$W/bin/initd" <<EOS
#!/bin/sh
case "\$1" in
    enabled) [ -f "$STATE/enabled" ] ;;
    reapply) echo "reapply" >> "$LOG"; [ -f "$STATE/enabled" ] || exit 0; [ ! -f "$STATE/reapply_fails" ] ;;
esac
EOS
cat > "$W/bin/nft" <<EOS
#!/bin/sh
[ -f "$STATE/chain" ] && { cat "$STATE/chain"; exit 0; }
exit 1
EOS
chmod 755 "$W/bin/initd" "$W/bin/nft"
sed -e "s|^\. /lib/functions.sh|. $W/functions.sh|" \
    -e "s|/etc/init.d/nft-limiter|$W/bin/initd|g" \
    -e "s|/var/lock/|$W/|g" "$ROOT/usr/libexec/nft-limiter/switch.sh" > "$W/switch"
chmod 755 "$W/switch"
today=$(date +%u); other=$(( today % 7 + 1 ))
reset() {
    cat > "$CFG" <<CFGEOF
nft-limiter|global|mode=police
device|sw_kid|target=192.0.2.10|switch_id=kid|block=1|enable=1
device|sw_tv|target=192.0.2.11|switch_id=tv|block=1|enable=1
device|sw_late|target=192.0.2.12|switch_id=late|block=1|enable=1|week=$other
device|sw_free|target=192.0.2.13|switch_id=free|block=0|enable=1
CFGEOF
    : > "$LOG"; : > "$UCI_CHANGES"; rm -f "${STATE:?}/enabled" "${STATE:?}/chain" "${STATE:?}/reapply_fails"
    touch "$STATE/enabled"
}
chain() { # rule indexes blocked in the loaded chain (nft list text, one rule a line)
    printf 'table inet fw4 {\n\tchain custom_qos_enforce {\n' > "$STATE/chain"
    for i; do
        printf '\t\tiifname "wan" ip daddr 192.0.2.%s counter packets 0 bytes 0 drop comment "dev_%s_dl"\n' "$i" "$i"
        printf '\t\toifname "wan" ip saddr 192.0.2.%s counter packets 0 bytes 0 drop comment "dev_%s_ul"\n' "$i" "$i"
    done >> "$STATE/chain"
    printf '\t}\n}\n' >> "$STATE/chain"
}
limited() { # add a speed-limit rule (same comment, also a drop) for each index
    for i; do
        printf '\t\tiifname "wan" ip daddr 192.0.2.%s limit name "nftlim_%s_dl" counter packets 0 bytes 0 drop comment "dev_%s_dl"\n' "$i" "$i" "$i"
    done >> "$STATE/chain"
}
sw() { out=$(PATH="$W/bin:$PATH" dash "$W/switch" "$@" 2>&1); rc=$?; }

reset; chain 0 1
sw status kid;  has "switch: loaded rule is active" '"active_now":true' "$out"
sw status tv;   has "switch: second rule found by its place" '"active_now":true' "$out"
reset; chain 1
sw status kid;  has "switch: blocked but not in the chain is not active" '"active_now":false' "$out"
has "switch: ... and says why" "has not loaded this rule" "$out"
has "switch: ... and is still blocked" '"blocked":true' "$out"
sw status tv;   has "switch: the loaded one still is" '"active_now":true' "$out"
reset
sw status kid;  has "switch: no chain at all is not active" '"active_now":false' "$out"
reset; chain 0; rm -f "${STATE:?}/enabled"
sw status kid;  has "switch: limiter off is not active" '"active_now":false' "$out"
reset; chain 0 1
sw status late; has "switch: out of hours: plain not-blocking text" "Not blocking right now." "$out"
hasnt "switch: out of hours is not a failure" "has not loaded" "$out"
sw status free; has "switch: unblocked rule is simply not blocked" '"blocked":false' "$out"
sw list;        has "switch: list reads each rule" '"name":"tv"' "$out"
reset; chain 1
sw list;        has "switch: list marks an unloaded rule" '"name":"kid","label":"kid","blocked":true,"active_now":false' "$out"

# writes
reset; chain 0 1
sw off kid;  check "switch: off ok" 0 $rc; has "switch: off reports not blocked" '"blocked":false' "$out"
check "switch: off reapplied once" 1 "$(grep -c reapply "$LOG")"
reset; chain 0 1
sw on free;  check "switch: on, rule absent from the chain: rc" 0 $rc
has "switch: ... not active until the chain holds it" '"active_now":false' "$out"
has "switch: ... and says it is not loaded" "has not loaded this rule" "$out"
reset; chain 0 1 2 3
sw on free;  has "switch: on, loaded, is active" '"active_now":true' "$out"
reset; chain 0 1; limited 2 3
sw on free;  has "switch: on, chain holds only its speed limit: not active" '"active_now":false' "$out"
has "switch: ... and says it is not loaded" "has not loaded this rule" "$out"
reset; chain 0 1; touch "$STATE/reapply_fails"
sw on free;  check "switch: reapply failing is an error rc" 1 $rc
has "switch: ... saying it was saved but not loaded" "saved, but the limiter did not load it" "$out"
reset; chain 0 1; rm -f "${STATE:?}/enabled"
sw on free;  check "switch: limiter off, on is an error rc" 1 $rc
has "switch: ... saying the limiter is off" "saved, but the limiter is switched off" "$out"
check "switch: ... and reapply was never run" 0 "$(grep -c reapply "$LOG")"
reset; chain 0 1; rm -f "${STATE:?}/enabled"
sw off kid;  check "switch: limiter off, off is fine" 0 $rc
has "switch: ... and reports not blocked" '"blocked":false' "$out"
reset; chain 0 1; echo "nft-limiter.sw_tv.download=1" > "$UCI_CHANGES"
sw on free;  check "switch: staged changes still refuse (rc)" 1 $rc
has "switch: staged changes still refuse (text)" "unsaved changes" "$out"
check "switch: ... and nothing was committed" 0 "$(grep -c '^commit' "$LOG")"
sw frobnicate kid; check "switch: unknown command refused" 1 $rc
sw on "kid;x"; has "switch: odd name refused" "unknown switch" "$out"
grep -q '8>&-' "$ROOT/usr/libexec/nft-limiter/switch.sh" && ok "switch: reapply still runs with fd 8 closed" || bad "switch: 8>&- gone"
grep -q 'flock -x 8' "$ROOT/usr/libexec/nft-limiter/switch.sh" && ok "switch: flock on fd 8 kept" || bad "switch: flock gone"

[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
