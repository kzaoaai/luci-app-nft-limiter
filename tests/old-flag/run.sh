#!/bin/sh
# usage: dash tests/old-flag/run.sh   (SH=sh to use another shell)
#
# Since v3.1.16 the package ships nothing in /etc/uci-defaults, so that
# installing it no longer ends in a bare `uci commit`, and the old on/off
# option ("enabled" in the global section, up to v3.1.4) is carried over to
# the boot link by root/etc/init.d/nft-limiter instead. This checks both with
# no router: the init script runs under a stand-in for OpenWrt's rc.common
# whose enable, disable and enabled take the service's name from the path the
# script was called by, as the real ones do, with uci, logger and the engine
# as stubs in a work directory. The stub uci answers only the two calls the
# carry-over may make (get and delete of the option, by the config file's
# path) and records any other as BAD. What the real uci, rc.common and
# procd.sh do is checked on a router by tests/old-flag/on-router.sh.
# Exit 0 when every check holds.
set -u
SH=$(command -v "${SH:-dash}") || { echo "no such shell"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/old-flag.XXXXXX") || exit 2
trap 'rm -rf "${W:?}"' EXIT
fails=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want [$2] got [$3]"; fi; }
has()  { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1: [$3] lacks [$2]" ;; esac; }

# ------------------------------------------------------- what the package ships
check "ships nothing under /etc/uci-defaults" "" "$(cd "$REPO/root" && find . -path '*uci-defaults*')"
# A translation would make luci.mk build a luci-i18n package, which ships a
# uci-defaults file of its own and brings the bare commit back with it.
check "po/ holds only the template" "templates" "$(ls "$REPO/po" | tr '\n' ' ' | sed 's/ $//')"
INIT=$REPO/root/etc/init.d/nft-limiter
"$SH" -n "$INIT" && ok "init script parses" || bad "init script does not parse"
code=$(grep -v '^[[:space:]]*#' "$INIT")
check "init script never commits" 0 "$(printf '%s\n' "$code" | grep -c 'commit')"
check "init script reaches uci only through the option's path" 0 \
    "$(printf '%s\n' "$code" | grep 'uci ' | grep -vc '"\$OLD_FLAG"')"
# Two tripwires, not proofs: the Makefile installs nothing there, and no line
# of the package or of the Makefile runs a uci commit without naming the
# limiter's config or the firewall's.
check "Makefile installs nothing under uci-defaults" 0 "$(grep -v '^[[:space:]]*#' "$REPO/Makefile" | grep -c 'uci-defaults')"
check "every uci commit in the package names a config" 0 \
    "$(grep -rhE '(uci|UCI).*[[:space:]]"?commit' "$REPO/root" "$REPO/Makefile" | grep -v '^[[:space:]]*#' \
        | sed 's/[[:space:]]#.*//' \
        | grep -cvE '[[:space:]]commit[[:space:]]+("?\$\{?NAME\}?"?|firewall)([[:space:]]|$)')"

# ------------------------------------------------------------ the init script
CONF=$W/etc/config/nft-limiter
RC=$W/etc/rc.d
mkdir -p "$W/etc/init.d" "$RC" "$W/etc/config" "$W/bin"
sed -e "s|/etc/init.d/nft-limiter|$W/bin/initd|g" -e "s|/etc/config/nft-limiter|$CONF|g" \
    "$INIT" > "$W/etc/init.d/nft-limiter"

# rc.common's three link functions as OpenWrt 25.12 has them; procd's start,
# which runs start_service and then service_triggers; its reload trigger,
# which takes the script's name from the path it was called by; and the list
# of commands, outside which rc.common prints its help.
cat > "$W/rc.common" <<'EOF'
initscript=$1; action=$2; shift 2
RC=$W/etc/rc.d
boot() { start "$@"; }
disable() {
	name="$(basename "${initscript}")"
	rm -f "$RC"/S??$name
	rm -f "$RC"/K??$name
}
enable() {
	name="$(basename "${initscript}")"
	ln -sf "../init.d/$name" "$RC/S${START}${name##S[0-9][0-9]}"
	ln -sf "../init.d/$name" "$RC/K${STOP}${name##K[0-9][0-9]}"
}
enabled() {
	name="$(basename "${initscript}")"
	name="${name##[SK][0-9][0-9]}"
	[ -L "$RC/S${START}$name" ] && [ -L "$RC/K${STOP}$name" ]
}
. "$initscript"
procd_add_config_trigger() { { printf 'trigger'; printf ' [%s]' "$@"; echo; } >> "$W/calls"; }
procd_add_reload_trigger() {
	script=$(readlink "$initscript"); name=$(basename "${script:-$initscript}")
	for f in "$@"; do procd_add_config_trigger config.change "$f" "/etc/init.d/$name" reload; done
}
start() { start_service "$@"; service_triggers; }
reload() { start; }
help() { echo "Syntax: $initscript [command]"; }
case " start stop reload restart boot enable disable enabled $EXTRA_COMMANDS " in
*" $action "*) ;;
*) action=help ;;
esac
$action "$@"
EOF

# The script by its /etc/init.d path, as the carry-over calls it.
cat > "$W/bin/initd" <<'EOF'
#!/bin/sh
echo "initd $*" >> "$W/calls"
exec "$SH" "$W/rc.common" "$W/etc/init.d/nft-limiter" "$@"
EOF
# The engine, which also notes whether the boot link was there when called.
cat > "$W/bin/nft-limiter" <<'EOF'
#!/bin/sh
echo "engine $*" >> "$W/calls"
[ -L "$W/etc/rc.d/S99nft-limiter" ] && l=on || l=off
echo "engine-at $* with the link $l" >> "$W/calls"
[ ! -e "$W/engine-fails" ]
EOF
cat > "$W/bin/logger" <<'EOF'
#!/bin/sh
echo "logger $*" >> "$W/calls"
EOF
# ubus: only procd's list of the service, as the file ubus.says holds it; with
# none there (every case but its own) it fails, as with no ubus at all.
cat > "$W/bin/ubus" <<'EOF'
#!/bin/sh
[ "$1 $2 $3 $4" = 'call service list {"name":"nft-limiter"}' ] || echo "BAD ubus $*" >> "$W/calls"
cat "$W/ubus.says" 2>/dev/null
EOF
# uci: "-q get|delete <config file>.@nft-limiter[0].enabled" and nothing else.
# The option is the one in the first section of type nft-limiter. One with an
# empty value is none: uci does not load it (seen on a router by on-router.sh).
cat > "$W/bin/uci" <<'EOF'
#!/bin/sh
echo "uci $*" >> "$W/calls"
CONF=$W/etc/config/nft-limiter
if [ $# -ne 3 ] || [ "$1" != "-q" ] || [ "$3" != "$CONF.@nft-limiter[0].enabled" ]; then
	echo "BAD uci $*" >> "$W/calls"; exit 1
fi
SEC='$1 == "config" { t = $2; gsub(/\047/, "", t); if (t == "nft-limiter") n++; in1 = (t == "nft-limiter" && n == 1) }'
case "$2" in
get)
	awk "$SEC"'
		in1 && $1 == "option" && $2 == "enabled" { v = $3; gsub(/\047/, "", v); if (v != "") found = 1 }
		END { if (!found) exit 1; print v }' "$CONF" 2>/dev/null ;;
delete)
	[ -e "$W/delete-fails" ] && exit 1
	awk "$SEC"'
		in1 && $1 == "option" && $2 == "enabled" && $3 != "\047\047" { found = 1; next }
		{ print }
		END { exit found ? 0 : 1 }' "$CONF" > "$CONF.new" 2>/dev/null || { rm -f "$CONF.new"; exit 1; }
	mv "$CONF.new" "$CONF" ;;
*)	echo "BAD uci $*" >> "$W/calls"; exit 1 ;;
esac
EOF
chmod 755 "$W/bin/"*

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
	cp "$CONF" "$W/conf.before"
}
link() { # link on|off
	rm -f "$RC"/S??nft-limiter "$RC"/K??nft-limiter "$RC"/*
	[ "$1" = "off" ] && return 0
	ln -s ../init.d/nft-limiter "$RC/S99nft-limiter"
	ln -s ../init.d/nft-limiter "$RC/K10nft-limiter"
}
links() { # on, off, or the odd links found
	l=$(cd "$RC" && for f in *; do [ -L "$f" ] && printf '%s>%s ' "$f" "$(readlink "$f")"; done)
	case "$l" in
	"") echo off ;;
	"K10nft-limiter>../init.d/nft-limiter S99nft-limiter>../init.d/nft-limiter ") echo on ;;
	*) echo "odd: $l" ;;
	esac
}
go() { # go init|rcd <action>: by the /etc/init.d path, or by the boot link
	case "$1" in
	init) p=$W/etc/init.d/nft-limiter ;;
	rcd)  p=$RC/S99nft-limiter ;;
	esac
	(env -i PATH="$W/bin:/usr/bin:/bin" W="$W" SH="$SH" "$SH" "$W/rc.common" "$p" "$2") > "$W/out" 2>&1
	rc=$?
}
said() { sed -n "s/^$1 //p" "$W/calls" | tr '\n' ' ' | sed 's/ $//'; }
# t <name> <option|-> <link> <init|rcd> <action> -> <links> <engine calls> <enable/disable calls>
t() {
	n=$1; conf "$2"; link "$3"; : > "$W/calls"
	go "$4" "$5"
	check "$n: exit code" 0 "$rc"
	check "$n: nothing printed" "" "$(cat "$W/out")"
	check "$n: boot links" "$6" "$(links)"
	check "$n: engine" "$7" "$(said engine)"
	check "$n: enable/disable by path" "$8" "$(said initd)"
	check "$n: no other uci call" 0 "$(grep -c '^BAD' "$W/calls")"
	if [ "$2" = "-" ]; then
		cmp -s "$CONF" "$W/conf.before" && ok "$n: config untouched" || bad "$n: config changed"
		check "$n: nothing logged" "" "$(said logger)"
	else
		grep -v "option enabled" "$W/conf.before" | cmp -s - "$CONF" \
			&& ok "$n: only the old option left the config" || bad "$n: config is not the old one less the option"
	fi
}

# No old option: the boot link alone decides, and nothing is written.
t "no option, on, start"      - on  init start   on  "start" ""
t "no option, off, start"     - off init start   off "stop"  ""
t "no option, on, reapply"    - on  init reapply on  "start" ""
t "no option, off, reapply"   - off init reapply off ""      ""
t "no option, on, boot"       - on  rcd  boot    on  "start" ""
check "no option, on, boot: both triggers registered" \
    "[config.change] [nft-limiter] [$W/bin/initd] [reload] [config.change] [dhcp] [/usr/bin/nft-limiter] [unresync]" "$(said trigger)"
check "no option: one read of the config, by its path" "-q get $CONF.@nft-limiter[0].enabled" "$(said uci)"

# reapply registers the triggers when procd says it has no entry for the
# service (stopped in System > Startup and still enabled, N049), and only then.
n_reg() { grep -c '^trigger' "$W/calls"; }
reg() { # name, what ubus prints, triggers wanted
	printf '%s' "$2" > "$W/ubus.says"
	conf -; link on; : > "$W/calls"; go init reapply
	check "reapply, $1: one rebuild, $3 triggers" "start|$3|0|0" "$(said engine)|$(n_reg)|$rc|$(grep -c '^BAD' "$W/calls")"
	: > "$W/engine-fails"; : > "$W/calls"; go init reapply
	check "reapply, $1: a refused rebuild is told on" "start|1" "$(said engine)|$rc"
	rm -f "$W/engine-fails"
}
reg "no entry in procd" "$(printf '{\n\t\n}')" 2
reg "an entry in procd" "$(printf '{\n\t"nft-limiter": {\n\t\t\n\t}\n}')" 0
reg "ubus says nothing" "" 0
printf '{\n\t\n}' > "$W/ubus.says"
conf -; link off; : > "$W/calls"; go init reapply
check "reapply, no entry, disabled: nothing" "|0" "$(said engine)|$(n_reg)"
rm -f "$W/ubus.says"

# Old option 0 with the service enabled: what a v3.1.4 install was until its
# owner turned the limiter on. No path may load the rules.
t "option 0, on, start"       0 on  init start   off "stop"  "disable"
has "option 0: says what it did" "the limiter is disabled" "$(said logger)"
# reapply does nothing while disabled, except right after it has carried an
# "off" over: rules an earlier start loaded must not outlive that.
t "option 0, on, reapply"     0 on  init reapply off "stop"  "disable"
: > "$W/calls"; go init reapply
check "option 0: the next reapply does nothing" "off||" "$(links)|$(said engine)|$(said initd)"
t "option 0, off, reapply"    0 off init reapply off "stop"  "disable"
t "option 0, on, reload"      0 on  init reload  off "stop"  "disable"
t "option 0, on, restart"     0 on  init restart off "stop"  "disable"
t "option 0, on, boot"        0 on  rcd  boot    off "stop"  "disable"
# That boot has just removed the link it runs by. The reload trigger must
# still name the script in /etc/init.d, not /etc/init.d/S99nft-limiter.
has "option 0, on, boot: reload trigger names the /etc/init.d path" \
    "[config.change] [nft-limiter] [$W/bin/initd] [reload]" "$(said trigger)"
t "option 0, off, start"      0 off init start   off "stop"  "disable"

# Old option 1.
t "option 1, off, start"      1 off init start   on  "start" "enable"
has "option 1: says what it did" "the limiter is enabled" "$(said logger)"
t "option 1, off, reapply"    1 off init reapply on  "start" "enable"
t "option 1, on, start"       1 on  init start   on  "start" "enable"
t "option 1, on, boot"        1 on  rcd  boot    on  "start" "enable"

# Only "1" ever meant on.
t "option 'on', on, start"    on on init start   off "stop"  "disable"
# An empty value is no option to uci: nothing is carried, the line stays.
conf ""; link on; : > "$W/calls"; go init start
check "empty option, on, start: as with no option" "on|start|" "$(links)|$(said engine)|$(said initd)"
cmp -s "$CONF" "$W/conf.before" && ok "empty option: config untouched" || bad "empty option: config changed"

# on and off are the user's word: the old option is dropped unread.
t "option 0, off, on"         0 off init on      on  "start" ""
has "on goes through start, which registers the triggers" "[nft-limiter] [$W/bin/initd] [reload]" "$(said trigger)"
t "option 0, on, on"          0 on  init on      on  "start" ""
t "option 1, on, off"         1 on  init off     off "stop"  ""
# Disabled first, so a reapply racing the off cannot load the rules again.
check "off: the link is gone before the rules are" "stop with the link off" "$(said engine-at)"
t "option 1, off, off"        1 off init off     off "stop"  ""
: > "$W/calls"; go init start
check "off, then start: stays off" "off|stop|" "$(links)|$(said engine)|$(said initd)"

# It acts once: an enable made after it is not undone by the next start.
conf 0; link on; : > "$W/calls"; go init start
W="$W" SH="$SH" "$W/bin/initd" enable; : > "$W/calls"; go init start
check "carried over once: a later enable and start stay on" "on|start|" "$(links)|$(said engine)|$(said initd)"

# A rule's own option, and an option of that name in another section, are not it.
conf -; printf "\toption enabled '0'\n" >> "$CONF"; cp "$CONF" "$W/conf.before"; link on; : > "$W/calls"; go init start
cmp -s "$CONF" "$W/conf.before" && ok "an 'enabled' in a rule's section is left alone" || bad "a rule's option was removed"
check "an 'enabled' in a rule's section changes nothing" "on|start|" "$(links)|$(said engine)|$(said initd)"

# The option cannot be removed (a read-only file system): the boot link is
# left alone, so an on or off made later is never undone.
: > "$W/delete-fails"
conf 0; link on; : > "$W/calls"; go init start
check "cannot remove, option 0, on, start: link left alone" "on|start|" "$(links)|$(said engine)|$(said initd)"
has "cannot remove: says so" "could not be removed" "$(said logger)"
conf 1; link off; : > "$W/calls"; go init start
check "cannot remove, option 1, off, start: link left alone" "off|stop|" "$(links)|$(said engine)|$(said initd)"
conf 0; link off; : > "$W/calls"; go init on
check "cannot remove, option 0, off, on: turned on" "on|start|" "$(links)|$(said engine)|$(said initd)"
rm -f "$W/delete-fails"

# A reapply right after the removal failed must not unload anything either.
: > "$W/delete-fails"
conf 0; link on; : > "$W/calls"; go init reapply
check "cannot remove, option 0, on, reapply: link left alone" "on|start|" "$(links)|$(said engine)|$(said initd)"
conf 0; link off; : > "$W/calls"; go init reapply
check "cannot remove, option 0, off, reapply: nothing done" "off||" "$(links)|$(said engine)|$(said initd)"
rm -f "$W/delete-fails"

# ----------------------------------------------------------- an emptied config
# LuCI's Settings form cannot create the global section, so start puts it
# back in a config that is missing or has nothing in it, and leaves any other
# alone (every "no option" case above checks "config untouched"). A config
# whose sections were all deleted through uci is one blank line.
rm -f "$CONF"; link on; : > "$W/calls"; go init start
check "no config, on, start: global section written" "config nft-limiter" "$(cat "$CONF" 2>&1)"
check "no config, on, start: started, quiet" "on|start|0|" "$(links)|$(said engine)|$rc|$(cat "$W/out")"
: > "$CONF"; link off; : > "$W/calls"; go init start
check "empty config, off, start: global section written" "config nft-limiter" "$(cat "$CONF" 2>&1)"
check "empty config, off, start: stays off" "off|stop|" "$(links)|$(said engine)|$(said initd)"
printf '\n' > "$CONF"; link on; : > "$W/calls"; go init start
check "config of one blank line, on, start: global section written" "config nft-limiter" "$(cat "$CONF" 2>&1)"
printf '# kept\n' > "$CONF"; link on; : > "$W/calls"; go init start
check "config with only a comment: left alone" "# kept" "$(cat "$CONF" 2>&1)"

# -------------------------------------------------------------- unknown command
conf -; link on; : > "$W/calls"; go init nosuchcommand
has "the stand-in refuses a command the script does not list" "Syntax:" "$(cat "$W/out")"

[ "$fails" = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
