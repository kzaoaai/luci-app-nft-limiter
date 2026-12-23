#!/bin/sh
# usage: dash tests/old-flag/on-router.sh | ssh <router> 'sh -s'
# (about ten seconds; give the ssh a time limit of your own)
#
# The carry-over of the old on/off option (root/etc/init.d/nft-limiter), run
# on a router with its own rc.common, procd.sh, uci, flock and shell, and
# nothing of the router changed. This script prints the one to run there,
# with the repo's init script inside it. On the router everything happens in
# a scratch root under /tmp: IPKG_INSTROOT points rc.common's boot links and
# procd's lock file there, `ubus`, `logger` and the engine are stubs ahead in
# PATH, and uci is given the scratch config and save directories.
#
# It shows what tests/old-flag/run.sh can only assume:
# - uci, given the config file's path, reads the file and not a staged
#   change, removes the option, and leaves what is staged as it was;
# - enable and disable called by the /etc/init.d path make and remove the
#   right links while the script runs from its boot link;
# - such a call from inside a running init script does not wait on procd's
#   lock. A wait would never end, so what it rests on (a child shell inherits
#   the lock's descriptor) is probed first, without waiting, and the script
#   stops there if it does not hold;
# - uci does not load an option with an empty value;
# - the config reload trigger names /etc/init.d/nft-limiter after a boot that
#   removed the link it ran by.
# The last check compares the router's own boot links (names and targets),
# limiter config, staged changes (by content) and procd entry before and after.
HERE=$(cd "$(dirname "$0")" && pwd)
INIT=$HERE/../../root/etc/init.d/nft-limiter
[ -r "$INIT" ] || { echo "echo 'FAIL no init script to send'; exit 2"; exit 2; }

cat <<'REMOTE_HEAD'
set -u
R=/tmp/nftl_oldflag_$$
# uci splits its argument at dots, so a path with one cannot name a file.
case "$R" in *.*) echo "FAIL scratch path holds a dot"; exit 2 ;; esac
[ -e "$R" ] && { echo "FAIL $R exists"; exit 2; }
mkdir -p "$R/etc/init.d" "$R/etc/rc.d" "$R/etc/config" "$R/var/lock" "$R/lib/functions" \
    "$R/usr/share/libubox" "$R/bin" "$R/save" || exit 2
trap 'rm -rf "${R:?}"' EXIT
fails=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want [$2] got [$3]"; fi; }
has()  { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1: [$3] lacks [$2]" ;; esac; }
live() {
	{
		ls -l /etc/rc.d
		md5sum /etc/config/nft-limiter 2>&1
		md5sum /tmp/.uci/* 2>&1
		ubus call service list '{"name":"nft-limiter"}' 2>&1
	} | md5sum
}
before=$(live)

cat > "$R/init.src" <<'NFTL_INIT_EOF'
REMOTE_HEAD
cat "$INIT"
cat <<'REMOTE_TAIL'
NFTL_INIT_EOF
CONF=$R/etc/config/nft-limiter
RC=$R/etc/rc.d
sed -e "s|/etc/init.d/nft-limiter|$R/etc/init.d/nft-limiter|g" -e "s|/etc/config/nft-limiter|$CONF|g" \
    "$R/init.src" > "$R/etc/init.d/nft-limiter"
chmod 755 "$R/etc/init.d/nft-limiter"
ln -s /lib/functions.sh "$R/lib/functions.sh"
ln -s /lib/functions/service.sh /lib/functions/procd.sh "$R/lib/functions/"
ln -s /usr/share/libubox/jshn.sh "$R/usr/share/libubox/jshn.sh"

UCI=$(command -v uci)
cat > "$R/bin/uci" <<EOF
#!/bin/sh
echo "uci \$*" >> "$R/calls"
[ -e "$R/delete-fails" ] && [ "\$2" = "delete" ] && exit 1
exec $UCI -c "$R/etc/config" -t "$R/save" "\$@"
EOF
# This engine asks the init script whether the service is enabled: a second
# init script inside the first, as the carry-over's enable and disable are.
# (The real engine did that up to v3.1.15; it reads the boot links itself now.)
cat > "$R/bin/nft-limiter" <<EOF
#!/bin/sh
if "$R/etc/init.d/nft-limiter" enabled < /dev/null; then e=on; else e=off; fi
echo "engine \$* (service \$e)" >> "$R/calls"
EOF
cat > "$R/bin/ubus" <<EOF
#!/bin/sh
echo "ubus \$*" >> "$R/calls"
EOF
cat > "$R/bin/logger" <<EOF
#!/bin/sh
echo "logger \$*" >> "$R/calls"
EOF
# The init script's own grep is busybox's, as on a stock install, whatever
# grep this router has.
cat > "$R/bin/grep" <<EOF
#!/bin/sh
exec busybox grep "\$@"
EOF
chmod 755 "$R/bin/"*

conf() { # conf <value of the old option, or - for none>
	{
		echo "config nft-limiter"
		[ "$1" = "-" ] || echo "	option enabled '$1'"
		echo "	option iface 'wan'"
		echo
		echo "config device"
		echo "	option enable '1'"
		echo "	option target '192.0.2.10'"
	} > "$CONF"
	: > "$R/save/nft-limiter"
}
link() { # link on|off
	rm -f "$RC"/*
	[ "$1" = "off" ] && return 0
	ln -s ../init.d/nft-limiter "$RC/S99nft-limiter"
	ln -s ../init.d/nft-limiter "$RC/K10nft-limiter"
}
links() {
	l=$(cd "$RC" && for f in *; do [ -L "$f" ] && printf '%s>%s ' "$f" "$(readlink "$f")"; done)
	case "$l" in
	"") echo off ;;
	"K10nft-limiter>../init.d/nft-limiter S99nft-limiter>../init.d/nft-limiter ") echo on ;;
	*) echo "odd: $l" ;;
	esac
}
go() { # go init|rcd <action>: as procd and a shell run it
	case "$1" in
	init) p=$R/etc/init.d/nft-limiter ;;
	rcd)  p=$RC/S99nft-limiter ;;
	esac
	: > "$R/calls"
	PATH="$R/bin:$PATH" IPKG_INSTROOT="$R" /bin/sh /etc/rc.common "$p" "$2" < /dev/null > "$R/out" 2>&1
	rc=$?
}
said() { sed -n "s/^$1 //p" "$R/calls" | tr '\n' ' ' | sed 's/ $//'; }
state() { echo "$(links)|$(said engine)|$(grep -c 'option enabled' "$CONF")"; }

echo "uci: $(apk list -I 2>/dev/null | grep '^uci-[0-9]' | cut -d' ' -f1) $(opkg list-installed 2>/dev/null | grep '^uci ')"

# procd.sh takes its lock on descriptor 1000 when it is loaded, trying
# `flock -n 1000` before it opens the lock file and waits. The carry-over
# runs the init script again from inside itself: that second one gets the
# lock at once only if it inherits the descriptor.
( exec 1000> "$R/var/lock/probe"; flock 1000; /bin/sh -c 'flock -n 1000' ) < /dev/null > /dev/null 2>&1 \
    || { echo "FAIL a child shell does not get procd's lock from its parent: the nested call would wait for ever. Stopped."; exit 1; }
ok "a child shell gets procd's lock from its parent"
# What procd was asked to register, without JSON's backslashes and spaces.
registered() { grep '^ubus call service set' "$R/calls" | tr -d '\\ \t'; }

conf -; link on; m=$(md5sum < "$CONF"); go init start
check "no option, on, start" "on|start (service on)|0" "$(state)"
check "no option: config untouched" "$m" "$(md5sum < "$CONF")"
check "no option: nothing logged, one uci call" "|1" "$(said logger)|$(grep -c '^uci ' "$R/calls")"
has "start still registers with procd" "ubus call service set" "$(cat "$R/calls")"
has "the reload trigger names the /etc/init.d path" "\"$R/etc/init.d/nft-limiter\",\"reload\"" "$(registered)"
has "the dhcp trigger is registered" "\"/usr/bin/nft-limiter\",\"unresync\"" "$(registered)"
check "no option: quiet" "0|" "$rc|$(cat "$R/out")"

# The file says 0, a staged change says 1: the file decides, the staged
# change stays staged.
conf 0; link on
PATH="$R/bin:$PATH" uci -q set "nft-limiter.@nft-limiter[0].enabled=1" < /dev/null
PATH="$R/bin:$PATH" uci -q set "nft-limiter.@device[0].target=192.0.2.99" < /dev/null
check "by name uci shows the staged value" "1" "$(PATH="$R/bin:$PATH" uci -q get "nft-limiter.@nft-limiter[0].enabled" < /dev/null)"
staged=$(md5sum < "$R/save/nft-limiter")
go rcd boot
check "option 0 (1 staged), on, boot from the link" "off|stop (service off)|0" "$(state)"
check "boot from the link: no link left, none odd" "" "$(ls "$RC")"
# That boot removed the link it ran by; the trigger must not follow its name.
has "boot from the link: the reload trigger still names the /etc/init.d path" "\"$R/etc/init.d/nft-limiter\",\"reload\"" "$(registered)"
case "$(registered)" in *init.d/S99nft-limiter*) bad "boot from the link: a trigger names /etc/init.d/S99nft-limiter" ;; *) ok "boot from the link: no trigger names /etc/init.d/S99nft-limiter" ;; esac
check "staged changes left as they were" "$staged" "$(md5sum < "$R/save/nft-limiter")"
check "the file keeps its other values" "1|1|1" \
    "$(grep -c "option iface 'wan'" "$CONF")|$(grep -c "option enable '1'" "$CONF")|$(grep -c "option target '192.0.2.10'" "$CONF")"
has "option 0: logged" "the limiter is disabled" "$(said logger)"
check "option 0: quiet" "0|" "$rc|$(cat "$R/out")"
check "no stray file beside the config" "nft-limiter" "$(ls -A "$R/etc/config" | tr '\n' ' ' | sed 's/ $//')"

conf 1; link off; go init reapply
check "option 1, off, reapply" "on|start (service on)|0" "$(state)"
has "option 1: logged" "the limiter is enabled" "$(said logger)"
conf 1; link on; go rcd boot
check "option 1, on, boot from the link" "on|start (service on)|0" "$(state)"
# reapply does nothing while disabled, except right after carrying an "off" over.
conf 0; link on; go init reapply
check "option 0, on, reapply: disabled and the rules removed" "off|stop (service off)|0" "$(state)"
go init reapply
check "option 0: the next reapply does nothing" "off||0" "$(state)"
conf 0; link off; go init on
check "option 0, off, on" "on|start (service on)|0" "$(state)"
conf 1; link on; go init off
check "option 1, on, off" "off|stop (service off)|0" "$(state)"
go init start
check "off, then start: stays off" "off|stop (service off)|0" "$(state)"

: > "$R/delete-fails"
conf 0; link on; go init start
check "cannot remove, option 0, on, start: link left alone" "on|start (service on)|1" "$(state)"
has "cannot remove: logged" "could not be removed" "$(said logger)"
rm -f "$R/delete-fails"

# An option with an empty value is none to uci: nothing carried, the line stays.
printf "config nft-limiter\n\toption enabled ''\n\toption iface 'wan'\n" > "$CONF"
: > "$R/save/nft-limiter"; link on; go init start
check "empty option, on, start: as with no option" "on|start (service on)|1" "$(state)"
check "empty option: nothing logged" "" "$(said logger)"

# An emptied config gets its global section back at a start.
: > "$CONF"; : > "$R/save/nft-limiter"; link on; go init start
check "empty config, on, start: global section written, started" "config nft-limiter|on|start (service on)" "$(cat "$CONF")|$(links)|$(said engine)"
check "empty config: uci reads the section" "nft-limiter" "$(PATH="$R/bin:$PATH" uci -q get "nft-limiter.@nft-limiter[0]" < /dev/null)"
check "empty config: quiet" "0|" "$rc|$(cat "$R/out")"
# A config emptied through uci itself is one blank line, not zero bytes.
conf -; : > "$R/save/nft-limiter"
PATH="$R/bin:$PATH" uci -q delete "nft-limiter.@device[0]" < /dev/null
PATH="$R/bin:$PATH" uci -q delete "nft-limiter.@nft-limiter[0]" < /dev/null
PATH="$R/bin:$PATH" uci -q commit nft-limiter < /dev/null
check "uci leaves an emptied config as one blank line" "1" "$(wc -c < "$CONF" | tr -d ' ')"
link on; go init start
check "config emptied by uci, on, start: global section written, started" "config nft-limiter|on|start (service on)" "$(cat "$CONF")|$(links)|$(said engine)"

# A config written by hand: quoted type, named section, quoted option.
printf "config 'nft-limiter' 'main'\n  option 'enabled' \"0\"\n\toption iface wan\n\nconfig device\n\toption enable '1'\n" > "$CONF"
: > "$R/save/nft-limiter"; link on; go init start
check "hand-written config, option 0, on, start" "off|stop (service off)|0" "$(state)"
check "hand-written config keeps its section name and values" "1|1|1" \
    "$(grep -c "^config nft-limiter 'main'" "$CONF")|$(grep -c "option iface 'wan'" "$CONF")|$(grep -c "option enable '1'" "$CONF")"

# Why the script goes by the /etc/init.d path (shown, not judged): this
# rc.common's own enable and disable, called from the boot link's name.
link on
PATH="$R/bin:$PATH" IPKG_INSTROOT="$R" /bin/sh /etc/rc.common "$RC/S99nft-limiter" disable < /dev/null > /dev/null 2>&1
echo "note rc.common disable from the boot link's name leaves: $(links)"
link off
PATH="$R/bin:$PATH" IPKG_INSTROOT="$R" /bin/sh /etc/rc.common "$R/etc/init.d/nft-limiter" enable < /dev/null > /dev/null 2>&1
mv "$RC/S99nft-limiter" "$RC/keep"; rm -f "$RC/K10nft-limiter"; ln -s ../init.d/nft-limiter "$RC/S99nft-limiter"; rm -f "$RC/keep"
PATH="$R/bin:$PATH" IPKG_INSTROOT="$R" /bin/sh /etc/rc.common "$RC/S99nft-limiter" enable < /dev/null > /dev/null 2>&1
echo "note rc.common enable from the boot link's name makes: $(links)"

check "the router's own boot links, config, staged changes and procd entry are as before" "$before" "$(live)"
[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
REMOTE_TAIL
