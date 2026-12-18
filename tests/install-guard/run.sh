#!/bin/sh
# install.sh's staged-changes guard, no router needed. install.sh runs with
# its /tmp and /etc/init.d/ moved into a work directory and stub uci, apk,
# curl and wget first in PATH; nothing is downloaded or installed.
# Run: dash tests/install-guard/run.sh   (SH=sh to use another shell)
set -u
SH=${SH:-dash}
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/tmp" "$W/initd"
sed -e "s|/tmp|$W/tmp|g" -e "s|/etc/init.d/|$W/initd/|g" "$REPO/install.sh" > "$W/install.sh"

# uci: answers "-q changes" with $W/staged.<call number>, else $W/staged.
cat > "$W/bin/uci" <<EOF
#!/bin/sh
[ "\$*" = "-q changes" ] || exit 0
n=\$(cat "$W/uci.n" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$W/uci.n"
if [ -f "$W/staged.\$n" ]; then cat "$W/staged.\$n"; elif [ -f "$W/staged" ]; then cat "$W/staged"; fi
exit 0
EOF
cat > "$W/bin/apk" <<EOF
#!/bin/sh
echo "apk \$*" >> "$W/log"
case "\$1" in list) echo "luci-app-nft-limiter-9.9.9-r1 noarch" ;; esac
exit 0
EOF
# curl: the release JSON for the API address, a package body for the rest.
cat > "$W/bin/curl" <<EOF
#!/bin/sh
echo "curl \$*" >> "$W/log"
out=""; url=""
while [ \$# -gt 0 ]; do
	case "\$1" in -o) out=\$2; shift ;; -H|--max-time) shift ;; -*) ;; *) url=\$1 ;; esac
	shift
done
case "\$url" in
*/releases/latest) printf '%s' '{"assets":[{"name":"luci-app-nft-limiter-9.9.9-r1.apk","browser_download_url":"https://example.invalid/luci-app-nft-limiter-9.9.9-r1.apk","url":"https://api.example.invalid/asset/1"}]}' > "\$out" ;;
*) printf 'PKGDATA' > "\$out" ;;
esac
EOF
cat > "$W/bin/wget" <<EOF
#!/bin/sh
echo "wget \$*" >> "$W/log"
exit 1
EOF
chmod 755 "$W/bin/"*

fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

run() {
	rm -f "$W/log" "$W/uci.n" "$W/staged" "$W/staged."*
	: > "$W/log"
}
go() {
	(cd "$W" && env -i PATH="$W/bin:/usr/bin:/bin" HOME="$W" "$SH" "$W/install.sh") > "$W/out" 2>&1
	rc=$?
}

# 1. Staged at the start: refused before anything is fetched; the configs
#    are named once each, sorted (an option, a delete, a list removal, a
#    section add).
run
printf '%s\n' "dhcp.cfg01411c.serversfile='/x'" "-firewall.cfg02.opt" \
	"dhcp.cfg01411c.addnmount-='/y'" "wireless.radio0=wifi-device" > "$W/staged"
go
[ "$rc" = 1 ] && ok "staged at start: exit 1" || bad "staged at start: exit $rc"
grep -q "unsaved changes in: dhcp firewall wireless\$" "$W/out" && ok "names dhcp firewall wireless" || bad "names: $(grep unsaved "$W/out")"
grep -q "Nothing was installed" "$W/out" && ok "says nothing was installed" || bad "no 'Nothing was installed'"
[ -s "$W/log" ] && bad "fetched or installed: $(cat "$W/log")" || ok "no curl, wget or apk call"

# 2. Clean at the start, staged by the time of the first install: the
#    download runs, nothing is installed and the package lists are not
#    refreshed.
run
printf '%s\n' "network.lan.ipaddr='192.0.2.1'" > "$W/staged.2"
go
[ "$rc" = 1 ] && ok "staged before install: exit 1" || bad "staged before install: exit $rc"
grep -q "unsaved changes in: network\$" "$W/out" && ok "names network" || bad "names: $(grep unsaved "$W/out")"
grep -q "^curl " "$W/log" && ok "the release was fetched" || bad "no fetch"
grep -q "^apk " "$W/log" && bad "apk ran: $(grep '^apk ' "$W/log")" || ok "no apk call"

# 3. Nothing staged: installs as before.
run
go
[ "$rc" = 0 ] && ok "clean: exit 0" || bad "clean: exit $rc: $(tail -3 "$W/out")"
grep -q "^apk add --allow-untrusted ./luci-app-nft-limiter-9.9.9-r1.apk\$" "$W/log" && ok "package installed" || bad "no package install: $(cat "$W/log")"
grep -q "unsaved" "$W/out" && bad "refused while clean" || ok "no refusal"
[ "$(cat "$W/uci.n")" = 2 ] && ok "checked twice" || bad "uci changes read $(cat "$W/uci.n") times"

[ "$fail" = 0 ] && echo "ALL PASS" || { echo "SOME FAILED"; exit 1; }
