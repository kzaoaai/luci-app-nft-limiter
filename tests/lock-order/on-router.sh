#!/bin/sh
# usage: dash tests/lock-order/on-router.sh [engine file] | ssh <router> 'sh -s'
# (a few seconds; give the ssh a time limit of your own)
#
# The engine's lock and procd's, on a router with its own rc.common,
# procd.sh, flock and shell, and nothing of the router changed. This script
# prints the one to run there, with the repo's engine and init script inside
# it (or another engine file, to see an older one fail). On the router
# everything happens in a scratch root under /tmp: IPKG_INSTROOT points
# rc.common's boot links and procd's lock file there, the engine's lock file
# and state files are moved there, and the engine's build, stop and firewall
# steps, nft, tc and ip are replaced by lines in a log.
#
# Nothing here ever waits for a lock. A `flock` ahead in PATH asks for each
# lock without waiting; when one is not free it logs which, and whether the
# other lock is held at that moment, and lets the caller go on.
#
# It shows what tests/lock-order/run.sh can only assume:
# - any call of the init script (a procd one), `enabled` included, asks for
#   procd's lock;
# - the init script runs the engine with procd's lock held, so a reapply
#   waits for the engine's lock under procd's;
# - the engine's start, unresync and status, run as procd's dhcp trigger and
#   the dhcp hotplug run them, ask for procd's lock never (up to v3.1.15
#   start asked for it under the engine's own lock: the other half of a
#   wait with no end), and unresync does take the engine's own;
# - the engine's reading of the boot links is rc.common's `enabled` for
#   each of the sixteen states of the two (a link, a dangling link, a file
#   or nothing, under each name).
# The scripts under test get busybox's awk, sed and grep from wrappers ahead
# in PATH, as on a stock install. Functions set at the top of what is sent
# (awk() { busybox awk "$@"; } and the like) reach this script's own lines
# only: the engine and the init script run as processes of their own.
# The last check compares the router's own boot links, limiter config,
# staged changes, procd entry, lock files and number of loaded rules before
# and after.
HERE=$(cd "$(dirname "$0")" && pwd)
ENGINE=${1:-$HERE/../../root/usr/bin/nft-limiter}
INIT=$HERE/../../root/etc/init.d/nft-limiter
[ -r "$INIT" ] && [ -r "$ENGINE" ] || { echo "echo 'FAIL no engine or init script to send'; exit 2"; exit 2; }
for mark in NFTL_INIT_EOF NFTL_ENGINE_EOF; do
    grep -q "$mark" "$INIT" "$ENGINE" && { echo "echo 'FAIL a file to send holds $mark'; exit 2"; exit 2; }
done

cat <<'REMOTE_HEAD'
set -u
R=/tmp/nftl_lockorder_$$
# uci splits its argument at dots, so a path with one cannot name a file.
case "$R" in *.*) echo "FAIL scratch path holds a dot"; exit 2 ;; esac
[ -e "$R" ] && { echo "FAIL $R exists"; exit 2; }
mkdir -p "$R/etc/init.d" "$R/etc/rc.d" "$R/etc/config" "$R/var/lock" "$R/var/run" "$R/lib/functions" \
    "$R/usr/share/libubox" "$R/bin" "$R/save" || exit 2
trap 'rm -rf "${R:?}"' EXIT
fails=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want [$2] got [$3]"; fi; }
live() {
	{
		ls -l /etc/rc.d
		md5sum /etc/config/nft-limiter 2>&1
		md5sum /tmp/.uci/* 2>&1
		ubus call service list '{"name":"nft-limiter"}' 2>&1
		ls /var/lock | grep nft-limiter
		nft list chain inet fw4 custom_qos_enforce 2>/dev/null | grep -c ' comment "'
	} | md5sum
}
before=$(live)

cat > "$R/init.src" <<'NFTL_INIT_EOF'
REMOTE_HEAD
cat "$INIT"
cat <<'REMOTE_MID'
NFTL_INIT_EOF
cat > "$R/engine.src" <<'NFTL_ENGINE_EOF'
REMOTE_MID
cat "$ENGINE"
cat <<'REMOTE_TAIL'
NFTL_ENGINE_EOF
CONF=$R/etc/config/nft-limiter
RC=$R/etc/rc.d
PLOCK=$R/var/lock/procd_nft-limiter.lock
ELOCK=$R/var/lock/nft-limiter.lock
sed -e "s|/etc/init.d/nft-limiter|$R/etc/init.d/nft-limiter|g" -e "s|/etc/config/nft-limiter|$CONF|g" \
    "$R/init.src" > "$R/etc/init.d/nft-limiter"
# The engine: its lock file and the init script's path moved here, and the
# replacements below loaded after its own functions, ahead of its lock.
sed -e "s|/var/lock/nft-limiter\.lock|$ELOCK|g" -e "s|/etc/init\.d/nft-limiter|$R/etc/init.d/nft-limiter|g" "$R/engine.src" \
    | awk -v line=". $R/replace.sh" '/^# Rebuilds and snapshots never overlap/ { print line } { print }' > "$R/bin/nft-limiter"
[ "$(grep -c "^\. $R/replace.sh" "$R/bin/nft-limiter")" = 1 ] && [ "$(grep -c "exec 9>$ELOCK" "$R/bin/nft-limiter")" = 1 ] \
    || { echo "FAIL the engine's lock line or its foot is not where this test puts its hands. Stopped."; exit 2; }
cat > "$R/replace.sh" <<EOF
NFT_FILE=$R/var/run/nft-limiter.nft
UNRES_FILE=$R/var/run/nft-limiter.unres
# Both names are unset in an engine up to v3.1.15, which has no use for them.
BOOT_START=$RC/S99nft-limiter
BOOT_STOP=$RC/K10nft-limiter
check_firewall_hook() { :; }
build_chain() { echo "engine build" >> "$R/calls"; }
stop() { echo "engine stop" >> "$R/calls"; }
snapshot() { :; }
_unres_lists() { echo "P 192.0.2.10-192.0.2.20"; }
nft() { echo "nft \$*" >> "$R/calls"; return 1; }
tc() { echo "tc \$*" >> "$R/calls"; }
ip() { echo "ip \$*" >> "$R/calls"; }
EOF
ln -s /lib/functions.sh "$R/lib/functions.sh"
ln -s /lib/functions/service.sh /lib/functions/procd.sh "$R/lib/functions/"
ln -s /usr/share/libubox/jshn.sh "$R/usr/share/libubox/jshn.sh"

UCI=$(command -v uci)
FLOCK=$(command -v flock) || { echo "FAIL this router has no flock: the engine takes no lock here, and there is nothing to test"; exit 2; }
cat > "$R/bin/uci" <<EOF
#!/bin/sh
exec $UCI -c "$R/etc/config" -t "$R/save" "\$@"
EOF
# Asks without waiting. A lock that is not free: one line saying which, and
# whether the other one is held just then; the caller goes on without it.
cat > "$R/bin/flock" <<EOF
#!/bin/sh
case " \$* " in *" -n "*) exec $FLOCK "\$@" ;; esac
$FLOCK -n "\$@" 2>/dev/null && exit 0
for fd; do :; done
case "\$fd" in
1000) mine="procd's"; other=$ELOCK; its="the engine's" ;;
9)    mine="the engine's"; other=$PLOCK; its="procd's" ;;
*)    echo "flock \$*: not a lock this test knows" >> "$R/calls"; exit 0 ;;
esac
if ( exec 5>>"\$other"; $FLOCK -n 5 ) 2>/dev/null; then held=free; else held=held; fi
echo "waits for \$mine lock, \$its lock \$held" >> "$R/calls"
exit 0
EOF
for stub in ubus logger; do
	printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$stub" "$R" > "$R/bin/$stub"
done
# The awk, sed and grep of the scripts under test are busybox's, as on a
# stock install, whatever this router has.
for tool in awk sed grep; do
	printf '#!/bin/sh\nexec busybox %s "$@"\n' "$tool" > "$R/bin/$tool"
done
chmod 755 "$R/bin/"* "$R/etc/init.d/nft-limiter"

{
	echo "config nft-limiter"
	echo "	option iface 'wan'"
	echo
	echo "config device"
	echo "	option enable '1'"
	echo "	option target 'unreserved'"
} > "$CONF"
: > "$R/save/nft-limiter"
: > "$R/var/run/nft-limiter.nft"

links() { # links <S: link|dangling|file|none> <K: the same>
	rm -f "$RC"/*
	for l in "S99:$1" "K10:$2"; do
		case "${l#*:}" in
		link)     ln -s ../init.d/nft-limiter "$RC/${l%%:*}nft-limiter" ;;
		dangling) ln -s ../init.d/nowhere "$RC/${l%%:*}nft-limiter" ;;
		file)     : > "$RC/${l%%:*}nft-limiter" ;;
		esac
	done
}
# As procd's triggers, a hotplug script or a shell run them: no init script
# above, so no lock handed down.
engine() {
	: > "$R/calls"
	PATH="$R/bin:$PATH" IPKG_INSTROOT="$R" "$R/bin/nft-limiter" "$@" < /dev/null > "$R/out" 2>&1
	rc=$?
}
init() {
	: > "$R/calls"
	PATH="$R/bin:$PATH" IPKG_INSTROOT="$R" /bin/sh /etc/rc.common "$R/etc/init.d/nft-limiter" "$@" < /dev/null > "$R/out" 2>&1
	rc=$?
}
said() { grep -v -e '^ubus ' -e '^logger ' "$R/calls" | tr '\n' ';' | sed 's/;$//'; }
# Someone else holds a lock: this shell, on a descriptor of its own, which
# is closed for what it starts (7 and 6 are kept out of the children).
hold()    { eval "exec $1>>\"$2\""; "$FLOCK" -n "$1" || { echo "FAIL cannot take $2. Stopped."; exit 2; }; }
release() { eval "exec $1>&-"; }

# What the checks below rest on: this flock refuses a lock held through
# another descriptor, at once.
hold 7 "$PLOCK"
( exec 5>>"$PLOCK"; "$FLOCK" -n 5 ) 2>/dev/null && { echo "FAIL a held lock can be taken again here: nothing below would mean anything. Stopped."; exit 2; }
ok "a lock held on one descriptor is refused on another"

# 1. Any call of the init script asks for procd's lock, `enabled` too.
links link link
init enabled 7>&-
check "init enabled, procd's lock held elsewhere: it asks for that lock" "waits for procd's lock, the engine's lock free|0" "$(said)|$rc"

# 2. The engine, started with no init script above it, while procd's lock is
#    held elsewhere (a reapply, a reload or a start in flight).
rm -f "$R/var/run/nft-limiter.unres"
engine unresync 7>&-
check "unresync under a reapply in flight: rebuilds, asks for no lock but its own" "engine build|0" "$(said)|$rc"
engine start 7>&-
check "start under a reapply in flight: the same" "engine build|0" "$(said)|$rc"
engine add 0 7>&-
check "add under a reapply in flight: the same" "engine build|0" "$(said)|$rc"
engine status 7>&-
check "status under a reapply in flight: answers, asks for no lock" "Enabled : 1|nft list chain inet fw4 custom_qos_enforce" "$(sed -n 2p "$R/out")|$(said)"
links none none
engine unresync 7>&-
check "unresync, service off, under a reapply in flight: nothing, no lock asked" "|0" "$(said)|$rc"
release 7

# 3. The one order left: the init script, holding procd's lock, runs the
#    engine, which asks for its own.
links link link
hold 6 "$ELOCK"
init reapply 6>&-
check "reapply with the engine busy: waits for the engine's lock under procd's" \
    "waits for the engine's lock, procd's lock held;engine build|0" "$(said)|$rc"
init start 6>&-
check "start with the engine busy: the same" \
    "waits for the engine's lock, procd's lock held;engine build|0" "$(said)|$rc"
# The engine alone, with its lock held elsewhere: unresync asks for it (and
# for no other); status goes without.
engine unresync 6>&-
check "unresync with the engine busy: waits for the engine's lock, asks for no other" \
    "waits for the engine's lock, procd's lock free;engine build|0" "$(said)|$rc"
engine status 6>&-
check "status with the engine busy: answers without a lock" "Enabled : 1|nft list chain inet fw4 custom_qos_enforce" "$(sed -n 2p "$R/out")|$(said)"
release 6
init reapply
check "reapply with both locks free: no wait" "engine build|0" "$(said)|$rc"

# 4. The engine's reading of the boot links is rc.common's, state by state.
on=0
for s in link dangling file none; do
	for k in link dangling file none; do
		links "$s" "$k"
		init enabled; want=$rc
		engine status; got=$(sed -n 2p "$R/out")
		engine start; built=$(said)
		case "$want" in 0) e="Enabled : 1|engine build"; on=$((on + 1)) ;; *) e="Enabled : 0|" ;; esac
		check "start $s, stop $k: rc.common says $want, the engine agrees" "$e" "$got|$built"
	done
done
check "rc.common calls four of the sixteen states enabled" 4 "$on"

check "the router's own boot links, config, staged changes, procd entry, lock files and rule count are as before" "$before" "$(live)"
[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
REMOTE_TAIL
