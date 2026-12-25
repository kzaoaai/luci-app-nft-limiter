# luci-app-nft-limiter

LuCI app + shell engine for per-device bandwidth limits on OpenWrt 25.12+ (fw4/nftables;
24.10 ipk also built). Public repo; users install it with `install.sh` from the latest GitHub
release. Never put lab data (hostnames, LAN IPs, MACs, names) in code, docs, fixtures or
commit messages; use `192.0.2.x` placeholders.

## Layout

- `root/usr/bin/nft-limiter` — the engine (busybox ash). `start` = one atomic nft
  transaction (`build_chain`); `stop`, `stats`, `snapshot`, `history`, `tcsync`.
- `root/usr/libexec/nft-limiter-switch` — family switch command (status/on/off/hours) for a
  limited rpcd login; ACL `root/usr/share/rpcd/acl.d/luci-app-nft-limiter-switch.json`. A
  wrapper: the code is `root/usr/libexec/nft-limiter/switch.sh`, which no ACL may name
  (Invariants, "rpcd lets the caller choose the environment").
- `root/usr/libexec/nft-limiter-ctl` — `enabled|on|off|reapply` of the init script in a clean
  environment. Granted beside the init script and used by nothing here yet (same invariant).
- `root/usr/libexec/nft-limiter-read` — the one command the main ACL's `read` group may exec
  (`chain`, `neigh`, `stats`, `history <preset>|<from> <to>`, `state`); the views call it instead of
  `nft`, `ip` and `nft-limiter`, because rpcd matches the path and ignores the arguments. A new
  read call in the JS needs a verb here (tests/read-switch/run.sh).
- `root/etc/init.d/nft-limiter` (`on`/`off`/`reapply`, STOP=10 so stop runs at shutdown),
  `root/etc/hotplug.d/iface/10-nft-limiter` (WAN ifup → reapply; LAN ifup → `tcsync`),
  `root/etc/hotplug.d/ntp/30-nft-limiter` (ntpd "periodic", ~11 min: history snapshot;
  rebuild when the UTC offset changed).
- `htdocs/luci-static/resources/view/nft-limiter.js` — **stable loader**; the real view is
  `nftlimiter/app.js`, plus `nftctl.js` (header/status block).
- `contrib/make-shortcut.py` — builds the iOS Shortcut for a family switch.

## Build, test, release

- No local build. CI (`.github/workflows/build.yml`) builds apk (25.12 SDK) and ipk (24.10)
  on a `v*` tag and stamps the version into the Makefile and `nftctl.js` (`pkgVersion` in
  the repo stays a placeholder). Builds have taken from 15 min to 5 h.
- Release: commit, `git tag -a vX.Y.Z`, push tag; when CI is done make sure that tag is
  GitHub's "Latest" (`gh release edit vX.Y.Z --latest`) — a slower older build can take it
  over, and `install.sh` installs whatever is Latest.
- `gh` needs `--repo kzaoaai/luci-app-nft-limiter` (or `gh repo set-default`): a checkout
  with the `upstream` remote (the eqosplus project this forked from) otherwise resolves
  `gh run list` and `gh release list` to that repo and shows its old runs and releases.
- Install/upgrade on a router: `wget -qO- https://raw.githubusercontent.com/kzaoaai/luci-app-nft-limiter/main/install.sh | sh`.
  It refreshes package lists, installs `kmod-sched-core`, `kmod-ifb` and `tc-tiny` (unless a
  `tc` exists) first, installs the package, then runs the service's `start` when enabled (an
  atomic rebuild like `reapply`, no firewall restart, which also registers procd triggers a new
  version adds). Removes nothing; delete `/etc/config/nft-limiter.apk-new` after upgrades.
  Downloads use curl when installed, else the system wget, and fetch the package through the
  API's asset address (`Accept: application/octet-stream`) before the browser link: OpenWrt's
  own wget (uclient-fetch with ustream-mbedtls, 25.12) times out on github.com responses with
  ~5.7 KB of headers, such as the browser link's redirect, while the API's redirect (~2 KB),
  api.github.com and raw.githubusercontent.com work (seen 2026-11-12; a header-size limit in
  uclient is inferred). If both fail it prints the link and the manual commands. Up to v3.1.15
  the package's post-upgrade ended in a bare `uci commit` (the invariant on `/etc/uci-defaults`
  below), which saved whatever the uci CLI had staged in `/tmp/.uci` on that router. So from
  2026-12-18 to 2026-12-24 install.sh refused while `uci -q changes` listed anything. That
  guard went out once v3.1.16 was Latest (with `tests/install-guard` and the README's
  paragraph): v3.1.16 leaves staged changes staged at install (the one commit left on that
  path, of `firewall` when the engine removes an include from v2.0.0 or older, is skipped
  while anything is staged for `firewall`), and install.sh runs no uci command itself. Three
  things nothing covers now. A package file of v3.1.15 or older installed by hand still
  commits staged changes. So would install.sh if an older release became Latest again (a
  re-run of an old tag's release job makes it so). And so does OpenWrt's post-install of any
  dependency that ships a uci-defaults script and gets installed along with the package:
  none of this package's dependencies ships one, by the installed file lists of a 25.12.6
  router (`tc-tiny` and `nftables-nojson` were not installed there and were not read).
- Checks: `dash -n` and `ssh <router> 'sh -n' <` for shell; `node --check` for JS. Dry-run
  the engine against a router's live config: copy `nft-limiter` with `nft -f` → `nft -c -f`,
  `/var/run/nft-limiter.` → `/tmp/…`, the tc calls stubbed, and run `build_chain`
  (UCI_CONFIG_DIR + `uci -c` for a scratch config).
- Shaper test, no router needed: `dash tests/tc-stub/run.sh` (python3 for the stub). It cuts
  `_AWK_TC` to the end of `_tc_apply` out of the engine and runs `_tc_apply`, `_tc_prune`
  and `_tc_attach` against `tests/tc-stub/bin/tc`, a stub that models the tree and logs each
  write. Nine cases, each checked for its number of writes and for the next snapshot's `S`
  delta per row; a change to what a rebuild writes means new numbers in `run.sh`. The stub
  answers in iproute2 6.18's JSON; it does not have the 32-bit text-output fault. `tests/` is
  not packaged (luci.mk installs `root/`, `htdocs/`, `luasrc/`, `po/`; read, not built).
- Input and switch tests, no router: `dash tests/engine-input/run.sh` (leading-zero targets,
  a dead emit refusing the rebuild; engine sourced with stubs) and `dash tests/read-switch/run.sh`
  (the read wrapper's accept/refuse matrix, the switch's loaded-chain and error paths).
  `dash tests/old-flag/run.sh` runs the init script under a stand-in for rc.common with stub
  `uci`, `logger` and engine: the old-option carry-over from every entry point, for each
  value, through `on` and `off`, with a removal that fails, and from the boot link's name;
  the triggers a start registers; an emptied config. The stand-in has rc.common's command
  list, so a verb dropped from `EXTRA_COMMANDS` fails it. It also checks that nothing is
  shipped under `/etc/uci-defaults` (in `root/` or by the Makefile), that `po/` has no
  language, and that every `uci commit` in `root/` names its config.
  `dash tests/old-flag/on-router.sh | ssh <router> 'sh -s'` runs the carry-over with the
  router's own rc.common, procd.sh, uci and flock in a scratch root under `/tmp`
  (`IPKG_INSTROOT`), with `ubus`, `logger` and the engine stubbed, and compares the router's
  own boot links (names and targets), config, staged changes (by content) and procd entry
  before and after. Give the ssh a time limit: a nested init call that waited on procd's lock
  would never return. The script probes for that first, without waiting, and stops if a
  child shell does not get the lock from its parent.
  `dash tests/lock-order/run.sh` sources the engine as `engine-input` does, with the init
  script's path pointed at a stub that logs: the engine runs no init script from `start`,
  `status` or `unresync`, names the boot links by the init script's `START` and `STOP`, and
  builds only with both links there (sixteen states). It also reads the engine: no line of
  code names `/etc/init.d` or `/etc/rc.d` but the two boot links, none names a service
  manager, and the lock at its foot is word for word what the test holds, so a command added
  to the ones that go without the lock fails it. A path put together from parts would get
  past that reading. `dash tests/lock-order/on-router.sh [engine file] | ssh <router>
  'sh -s'` shows the waits with the router's own rc.common, procd.sh and flock in a scratch
  root, and never waits itself: a `flock` ahead in PATH asks without waiting, logs which lock
  was not free and whether the other was held, and lets the caller go on. It also compares
  the engine's reading of the boot links with rc.common's `enabled` for the same sixteen
  states. Given the v3.1.15 engine it fails with `waits for procd's lock, the engine's lock
  held`.
- Flash-save test, no router: `dash tests/quota-full/run.sh` (NL-6). The engine is sourced as
  `engine-input` does; nft answers from files written in nft's own text, `tar` is the real one,
  counted, and the counter read and `date +%s` are stubs. It checks which quotas read as used
  up (units, another package's quota, per-device elements), one save each time a quota runs out
  and none while it stays used up, the list left alone when nft or the counters cannot be read
  or no rules are loaded, the flash copy switched off and on again, a write that fails, the
  sync of a new copy before it takes the last one's name (and a sync that fails, and a busybox
  without `fsync`), the snapshot that closes a day and `stop` (one write each), and two real
  `build_chain` runs with a power cut between them (everything under the scratch `/var/run`
  deleted, the flash copy kept), after which a shared and a per-device quota are seeded at
  their size. No billing-period quota is seeded in it: `_period_start` needs the `date -d` of
  GNU or busybox, which macOS lacks.
- Bad-value test, no router: `dash tests/bad-values/run.sh`. Real `build_chain` runs with a
  stub nft: a target or MAC nft refuses is left out and noted and the other rules load; a config
  uci cannot parse, and a write that fails at each place, refuse the rebuild and leave the rules
  files alone; leading zeros in the billing day and the months kept.
- Quota-reset test, no router (python3 stands in for `date -d`, about 15 s):
  `dash tests/quota-reset/run.sh`. Both clock changes, a period that began while the router was
  off, a clock that is behind at boot, a quota whose kind changed, and the IPv6 half of a quota
  per device.
- Page test: `node tests/page-html/run.js [folder]` draws the Stats and Usage tables and the
  status box from data whose every name is markup and fails when one reaches the page as HTML.
  The rules grid and the Settings form are not in it.
- **A test on the maintainer's routers is not a stock test unless busybox's tools are
  forced.** Those routers have gawk and GNU sed as `awk` and `sed`; a stock install has
  busybox's. Put `awk() { busybox awk "$@"; }` and `sed() { busybox sed "$@"; }` at the top
  of the script sent to the router, run it both ways, and say which tools a result came from.
  Those functions reach the sent script's own lines only. A script it starts as a process of
  its own (the engine or the init script in an on-router test) takes its tools from PATH: give
  it wrappers there (`exec busybox awk "$@"`), as `tests/lock-order/on-router.sh` does for
  awk, sed and grep and `tests/old-flag/on-router.sh` for grep, the one of the three the
  init script uses.

## Invariants (the code does not say why)

- **On/off is the service's boot enable, nothing else** (since v3.1.5). Home Assistant's
  service switch, System > Startup and `rc init` only flip the boot link and call
  start/stop, so a second switch drifts: up to v3.1.4 the UCI `enabled` flag also had to be 1,
  and HA "on" left the limiter showing on with no rules. `start_service` still gates on the
  link because LuCI's apply reaches it through procd's config trigger. An old flag still in
  the config is carried over to the boot link once and removed, by `carry_old_flag` in the
  init script (next invariant).
- **The package ships nothing under `/etc/uci-defaults`, and has no translation** (since
  v3.1.16). OpenWrt's `default_postinst` (24.10, 25.12 and main alike) runs a bare
  `uci commit` whenever the installed package's file list has a line under
  `/etc/uci-defaults/`, whether or not a script ran, and that saves every config's changes
  staged in `/tmp/.uci`, other packages' included (LuCI's unsaved changes are kept per session
  under `/var/run/rpcd` and are not touched). Up to v3.1.15 two such scripts did this at every
  install and upgrade. A `po/<language>` directory would bring it back: luci.mk builds a
  `luci-i18n-*` package for each, with a uci-defaults file of its own.
  Where what the scripts did went: the `chmod` was redundant (git's modes carry into the
  package); the ucitrack entry was dead (luci-base's ucitrack reads only
  `/usr/share/ucitrack/*.json` and skips procd services; LuCI's apply sends `config.change` to
  procd, which the init script's reload trigger takes; an old `/etc/config/ucitrack` entry is
  left on routers and read by nothing); the empty-config guard is the first line of
  `start_service` (LuCI's Settings form cannot create the global section; a package install
  or upgrade calls `start`, and so does a boot with the limiter on), and it now takes a file
  with nothing but white space as empty, since a config whose sections were all deleted
  through uci is one blank line, which the old `-s` test let pass; the old-flag carry-over
  is `carry_old_flag` in the init script, called by `start_service` and `reapply` ahead of
  `enabled`, and `on` and `off` drop the flag unread. Both are in the init script because no
  install-time hook fits: the Makefile's post-install text runs after the service's start
  under apk (25.12) and before it under opkg (24.10), and never on a router flashed with an
  image that has the package built in. The Makefile is as it was (its post-install text is
  the one `rm -f /tmp/luci-*`), so this change makes the built package differ from v3.1.15's
  by the two scripts and the init script alone. (v3.1.16 as built also has the engine's
  change of the next invariant, and its own version in `nftctl.js`.)
  Three things in `carry_old_flag` are deliberate. It reads and removes the option through
  the file's path (`uci -q get /etc/config/nft-limiter.@nft-limiter[0].enabled`): libuci
  loads a package named by an absolute path without any staged change and writes the file
  directly, staging and flushing nothing, where `uci commit nft-limiter` saves whatever is
  staged for the config and `-t` does not help (`/tmp/.uci` stays on the search path). Such a
  path must hold no dot (the CLI splits its argument at dots), and the write goes through a
  temp file in `/etc/config`. It removes the option before it touches the boot link, and
  leaves the link alone when the removal fails, so it acts at most once and cannot keep
  undoing a later on or off. And it calls `/etc/init.d/nft-limiter enable|disable` by path:
  at boot the script runs as `/etc/rc.d/S99nft-limiter` and rc.common takes the name from
  that path, so its `disable` removes nothing and its `enable` makes
  `S99nft-limiter -> ../init.d/S99nft-limiter` and `K10S99nft-limiter`. The nested call does
  not wait on procd's lock: fd 1000 is inherited (next invariant).
  Two more things follow from carrying over while the service runs. `reapply` does nothing
  while disabled, except right after its own carry-over switched the limiter off (`CARRIED`):
  then it runs the engine's `stop`, so rules loaded before it do not stay in force with the
  service off. And `service_triggers` registers the config reload trigger with
  `/etc/init.d/nft-limiter` spelled out: `procd_add_reload_trigger` takes the name from the
  path the script was called by, and a boot whose carry-over has just removed
  `/etc/rc.d/S99nft-limiter` registered `/etc/init.d/S99nft-limiter reload`, a file that
  does not exist (seen with a router's procd.sh, the line broken on purpose).
  Accepted: the engine's own `start` (`nft-limiter start|add|del`, `unresync`) checks only the
  boot link and does not carry the flag over. What runs at boot, at an upgrade or from LuCI
  goes through the init script, with one exception: a firewall `script` include left by
  v2.0.0 or older runs the engine when the firewall starts, ahead of S99. A router
  sysupgraded with its config straight from such a version, option 0 and service enabled, to
  an image with this package built in therefore has the rules loaded from the firewall's
  start until the first `reapply` (WAN up) or S99, which carry the 0 over and remove them
  (read, not run; the uci-defaults script disabled the service before the firewall started).
  An option with an empty value is none: uci does not load it, so nothing is carried and the
  line stays, as with the old script. A `set` of the option still staged in `/tmp/.uci`
  survives the removal and returns it at a later `uci commit nft-limiter`, to be carried over
  again at the next start. The file is rewritten from the copy uci loaded a moment before, so
  a commit by another process landing in those milliseconds would be lost (once per router,
  at the carry-over).
  Read in base-files, luci.mk, rpcd and uci 2025.12.02; seen with the real uci, rc.common
  and procd.sh on two 25.12 routers (`tests/old-flag/on-router.sh`). 24.10 pins uci 16ff0bad:
  between that commit and 25.12's only `blob.c`, four lines of `libuci.c` (`uci_set_conf2dir`)
  and build and test files differ; its rc.common is the same file and its procd.sh differs
  by one unrelated line. So what ran on those routers is what 24.10 ships, but no 24.10
  router was used.
- **The engine never runs the init script** (since v3.1.16): two locks, one order. A procd
  init script (`USE_PROCD`, as this package's is) holds procd's lock on its service for as
  long as it runs, whatever the command: procd.sh takes it when rc.common loads it (`flock`
  on fd 1000, `/var/lock/procd_nft-limiter.lock`), for `enabled` too. The init script runs the
  engine under that lock, and the engine holds its own (fd 9, `/var/lock/nft-limiter.lock`)
  for every command but `status` and `stats`. Up to v3.1.15 the engine's `start` asked
  `/etc/init.d/nft-limiter enabled` under its own lock. Started by the init script that was
  harmless: the engine inherits fd 1000, so the nested call had procd's lock at once. Started
  without one (`unresync` from procd's dhcp trigger or the dhcp hotplug, `nft-limiter
  start|add|del` from a shell) it waited for procd's lock, while a start, reload or reapply
  in flight held that lock and waited for the engine's. Neither wait has a time limit, so
  both hung for good, and every later init call behind them. Now `_boot_enabled` in the
  engine reads the two boot links itself, exactly as rc.common's `enabled` does: `-L` on
  `/etc/rc.d/S99nft-limiter` and on `/etc/rc.d/K10nft-limiter` (a dangling link counts, a
  file does not). The numbers are the init script's `START` and `STOP`;
  `tests/lock-order/run.sh` fails if they part. `status` uses it too, so it no longer waits
  behind a rebuild. The order left is the switch's lock (`nft-limiter-switch.lock`, held
  while the switch calls the init script), then procd's, then the engine's, and nothing
  under a later one asks for an earlier one. The engine's own `start` still does not carry
  an old `enabled` option over (previous invariant, Accepted).
  What the old call gave and this does not: the reading is no longer serialised with an
  `enable` in flight. rc.common's `enable` replaces each link with `ln -sf` (busybox unlinks,
  then links), so an engine with no init script above it can read a service that is being
  enabled again as off for an instant, and skip that rebuild. Every `enable` this package
  makes is followed by a start, and an `unresync` that skipped leaves its lists file as it
  was and rebuilds at the next lease event or dhcp change (read, not run; left as it is).
  Read in rc.common and procd.sh of 24.10 and 25.12 (the same `enabled` and `procd_lock` in
  both); both waits seen with a 25.12 router's own rc.common, procd.sh and flock in a scratch
  root (`tests/lock-order/on-router.sh`, which asks for each lock without waiting). The hang
  itself was never run on a router, and none was ever reported from one. It needs a start,
  reload or reapply in flight and, at that moment, either an `nft-limiter start|add|del` from
  a shell or an `unresync` that rebuilds, which takes a rule with the `unreserved` target and
  a change of its lists.
- **rpcd lets the caller choose the environment** of `file exec` (its `env` argument), and the
  ACL sees only the path. `/lib/functions.sh` sources files through `$IPKG_INSTROOT`, so up to
  v3.1.17 a login that could run nothing but `nft-limiter-switch` could run any command as root.
  So a file an ACL lets a login run does nothing before `exec /usr/bin/env -i PATH=…`: no
  library, no variable read, no command by name. The init script cannot be made safe that way
  (`/etc/rc.common` is its interpreter and sources the library first), so it should not be
  granted either. It still is, to the main ACL's write group (LuCI's admins), because a tool
  that logs in to rpcd and calls it would lose the limiter's controls at the upgrade.
  `nft-limiter-ctl` is for such callers; once they use it, point `INIT` in `nftctl.js` at it and
  drop the init script's grant. A session keeps the rights it was given at login, so a new grant
  reaches a page that is open at the upgrade only after a new login. That is why nothing the
  page calls today needs a new one.
- **A value nft would refuse is left out and named; a rebuild that cannot be written is refused.**
  nft takes or refuses the whole transaction, so one mistyped target kept every later change out.
  `_emit_device` drops targets that fail `_target_ok` and MACs that fail `_mac_ok`, and a rule
  left with no target altogether: never emitted with an empty match, which would hit everyone.
  `_collect_dev` skips the same values when it counts a rule's addresses, or a mistyped range
  would sort a device's block after its subnet's terminal accept. A host name is left out too;
  nft resolves one while the rules load, and up to v3.1.17 one typed into the config by hand
  could work (LuCI never took it).
  The other way round, `config_load` reads a file it cannot parse as one with no rules, and nft
  takes an empty rules file, so `build_chain` stops at a failed `uci export` and unless both
  files end in `}`. Either way `/var/run/nft-limiter.state` says so (`refused<TAB>why`,
  `skipped<TAB>rule<TAB>value`) and the page shows it.
- **cgi-exec answers 200 with an empty body when the command fails** (it drops the exit
  code), so `fs.exec_direct` output must be checked for content, never for null:
  `nftctl.probe()` returns null unless the output holds a chain.
- **Every rebuild is one nft transaction** and nothing stops-then-starts: a gap gives blocked
  devices seconds of internet. fw4 includes the rules through the symlink
  `/usr/share/nftables.d/table-post/30-nft-limiter.nft` → `/var/run/nft-limiter.fw4.nft`, so
  firewall reloads keep them.
- **Shape mode (default)**: nft only tags download packets (mark top byte, `TAG_MASK`
  0xff000000: tag = rule index + 1, quota throttle + 127, global limit 255; pbr/mwan3/fw4
  use the low 24 bits). LAN-side devices (static, no gateway, not a rate-limited iface) get
  a clsact egress `fw` filter → mirred to `ifb-nftl`, whose HTB classes have fq_codel and a
  filter that **clears the tag** (LAN bridges whose port is a VLAN on another bridge would
  otherwise be shaped twice). Uploads are always policed (dropped uploads waste no ISP data).
- History keys: `R|<row key>|d|u|dd|ud|w`, `S|<row key>|d` (tc delivered, minus 14 B per
  packet), `A|<row key>|<addr>|d|u`, `I|<iface>|rx|tx`. Row key = sorted targets joined by
  commas. Waste `w` = dropped downloads + (shape) arrived − delivered, signed per interval.
- **Reading the history is cheap only if it stays this way** (measured on an MT7621, where a
  7-day `history` took 3.1 s and now 1.1-1.2 s): `_hist_records` passes only the records in
  the range; the live read (`_collect_values`) runs only when the range ends within a minute
  of now; a whole-hour bar reads the closed hourly records inside the range in place of their
  11-minute lines (an hourly record is exactly the sum of the 11-minute lines stamped in its
  hour; the first line of `hour.acc` is the open hour, still 11-minute only); the main loop
  makes one cheap test per value (per-address and tc values only add to totals); the live
  read lists every per-address set with one `nft list sets` and the interfaces with one
  `ubus` dump (a command chain per set cost 0.9 s for 12 sets). Bars are whole sizes (11, 22,
  30 min, 1, 2, 3, 6, 12 h, days), at most 180, and a record in the minute after `<to>` counts
  in the last bar as in the totals. Per-address values are about 70% of the logs; giving them
  their own log would take a further ~40% off long ranges (estimate), at the cost of a format
  change, and is not done.
- The loader reads `nftlimiter/app.js` over RPC (`fs.read`, never cached) because LuCI
  stamps module URLs with its own version. Keep the loader unchanged between releases (a
  change needs a browser cache clear), keep `LUCI_MINIFY_JS:=0` (v3.0.x loaders expect one
  `'require …'` per line), and note LuCI binds `load`/`render` before `load` runs.
- Counters carry over rebuilds via `/var/run/nft-limiter.keys` (index → row key). So in
  `_delta_line` a key missing from the last snapshot, or a counter that went down, is a
  baseline, never traffic: before v3.1.4 a stop/start or upgrade, and every firewall reload
  (fw4 re-reads the include file, whose counters are frozen at the last rebuild), re-counted
  each rule's whole total as one interval. The exception is a missing `R` or per-address `A`
  key the last build did not seed: the build lists the keys it gave a non-zero carried value in
  `/var/run/nft-limiter.seeded` (by the same tag → key mapping as `_collect_values`; `dn` goes
  with `d`), and a missing key not listed there is counted from zero, since its counter began
  at zero at the build (a new row or address, an unblocked row's pass counters, every row
  after a start) or at a firewall reload since. This holds because `build_chain` snapshots
  first, so every key of the old rules is in `last.vals` and a listed key can only go missing
  across a gap (a snapshot that found no chain). No seeded file (a build before v3.1.12):
  every missing key is a baseline.
  And every command but `status`/`stats` holds `flock` on `/var/lock/nft-limiter.lock`, so a
  snapshot never reads the new keys file against the old chain.
- **The engine never stages anything in uci for itself** (since v3.1.14). `check_firewall_hook` used to commit any staged firewall change at
  every start; it now touches uci only when an old `/usr/bin/nft-limiter` include exists, and
  with other firewall changes staged it logs one line and leaves the include for a later
  start. The police fallback in `build_chain` (shaping unavailable) used to stage
  `mode=police` in the shared `/tmp/.uci` for a whole rebuild, where any other commit made it
  permanent; it now sets the shell variable `_force_police`, read at the one place the mode is
  read (`_shape`) and cleared when the second build returns. The upgrade keep list
  `root/lib/upgrade/keep.d/luci-app-nft-limiter` holds `/etc/nft-limiter.hist.tgz` (the usage
  history, used-up quotas included), which a stock sysupgrade used to drop (NL-5).
- **The history is copied to flash at day close, at `stop`, and when a quota is first used up**
  (the last since v3.1.17). A quota with no live object is seeded from the history
  (`_quota_used`, `_quota_used_addrs`), and what is in RAM is gone after a power cut or a
  reboot that runs no `stop`. So a quota used up since the last copy came back with room, a
  daily one almost whole and a billing-period one short by that day's use, and its devices had
  traffic again until it ran out a second time. Now `snapshot` reads which quotas are used up
  (`_quota_full`: `used` at or above `over`, each with its unit) and saves when one of them is
  not in `quota.full`, a list kept in the history directory and so inside the copy.
  What that rests on. The list is the quotas that were used up at the last snapshot that could
  tell, so a quota is saved for once each time it runs out, and it leaves the list at its reset
  or when it gets room (a larger quota). There is one write a snapshot at most: the day-close
  save and the one in `stop` cover a quota found then (`_hist_no_save` is how `stop` says so),
  and at day close the quotas are read a second time, after the rollover has reset them. A
  snapshot that cannot tell leaves the list alone: with no rules loaded (the first snapshot of
  a boot is taken by `build_chain` before any rule exists, and emptying the list there would
  make every boot write the copy once more), when nft cannot list the quotas, and when the
  counters cannot be read (the snapshot returns before the list is touched). The quotas are
  read ahead of the counters, so the history that is saved holds at least what a quota had
  counted when it read as used up: every packet a quota counts also lands in one `R` counter of
  its row (the quota's rule, or the pass or drop rule after it). A write that fails is not
  tried again at the next snapshot, since the quota is on the list all the same: on a nearly
  full flash a retry every 11 minutes would write what fits each time. `_hist_save` removes its
  partial `.new` file and logs. It syncs the new file before the rename (`_sync_file`: busybox
  `fsync`, or `sync` where that is not built in): on ubifs the rename can reach the flash
  before the data, and a power cut in between can leave an empty copy in place of the last good
  one. A sync that fails counts as a failed write. With `hist_save` off nothing is read or
  written and the list is removed, so switching it on saves once for what is used up then. The
  body file fw4 loads (`FW4_BODY`) says whether the rules hold shared quotas or per-device
  sets: with none a snapshot makes no nft call for this, else one `nft list quotas` and one
  `nft list set` for each per-device set.
  Not covered: an unclean reboot before the snapshot that would have seen the quota used up (up
  to about 11 minutes; with no NTP sync only a rebuild, `stop` and the Stats page take a
  snapshot); a quota that is partly used, which is still seeded from the last copy; and two
  rules with the same targets, which share a row key and so one list entry (the carry and the
  history already hold one number for both).
- **When a quota is reset, and what it is seeded from.** `$HIST_DIR/period.start` holds the
  billing day and the start of the period the quotas count (it is in the flash copy). A later
  start is a new period, so a reset is not missed when the router is off over the first day. An
  earlier one means a clock that is behind now or was ahead then: the file is marked `odd` and
  the day of the month decides, as before v3.1.18, until the period it names comes. A start less
  than half a day away is a time zone or clock change, and so is a day start within two hours of
  the open day's: the open day keeps the start it has. The third column of `nft-limiter.keys` is what the
  quota counts (`day`, `period`, either with `,each`). When it differs from the row's now, the
  live use counted something else, so the seed comes from the history; an empty one (a build
  before v3.1.18) is taken as unchanged.
- **A quota per device is IPv4 only, and the row's IPv6 has one quota of its own** (since
  v3.1.18; before it no quota held IPv6 there at all). `nftlim_q_<idx>` on such a row is of the
  same size, used by the `dl6`/`ul6` rules alone and shared by its devices, since an address does
  not say which device it is. A reader of the quotas must not take it for the row's quota.
- **Every rebuild deletes every `nftlim_` set but the `nftlim_v6_*` ones**, in the same
  transaction, and declares them again: declaring a set that exists only adds elements, so
  before v3.1.11 a removed reservation stayed in `nftlim_res` and a per-device quota or
  throttle kept its old size or rate for the devices already in `nftlim_qe_*`/`qel_*`. Their
  state comes back from the carry (`E` lines) or the config. The transaction is checked with
  `nft -c` before `_tc_apply` touches the shaper.
- **nft's text output gives a size with a unit, and a used-up quota reads as its own size.**
  nft prints a size in the largest unit that divides it exactly (`over 9765625 kbytes` for
  10 GB; 1.1.6 goes up to `mbytes`); counters are always plain bytes, and `-j` output is
  always bytes. The kernel adds every packet to a quota's count but reports at most the quota
  (`nft_quota_do_dump`), so a used-up quota prints `used` equal to its size, and a size that
  is a multiple of 1024 bytes (every even number of GB) comes back as `kbytes`. So every
  reader of a size in nft's text takes the unit word with the number (`_AWK_SIZE`, awk's
  `b(number, unit)`). The kernel also refuses a quota created with `used` above `over`
  (`Invalid argument`), which fails the whole transaction, so `_emit_device` caps both
  seeds (the shared quota's and each per-device element's) at the quota. Either source can
  exceed it: the history counts dropped and throttled traffic too, and a quota can be
  lowered below what is already used.
- **Busybox awk prints `%d` as a 32-bit number**: 6000000000 comes out as 2147483647
  (BusyBox 1.37.0; gawk prints it whole). `print`, `%s` and string joins are whole. So awk
  prints sizes, IPv4 addresses as numbers, and anything else that can pass 2^31 with `%.0f`.
  The epochs in `history`'s first line are still `%d`, which holds until 2038.
- **A class's fq_codel leaf has the handle tag + 0x100** (`101:` to `1ff:`), never the tag's
  own number: a handle is one of a kind on the device, and tag 1 (rule 0) would ask for the
  root HTB's `1:`. Nothing reads the leaf handles; the classes stay `1:<hex tag>`.
- **A rebuild changes the shaper in place and never deletes what stays in use** (since
  v3.1.13). `_tc_apply` reads the live tree and writes only what the new tags lack, and
  every write is a `replace` (create, or change in place), so a misread tree costs a needless
  command, never a missing class. What no tag uses any more goes in `_tc_prune`, after
  `nft -f`: until the new rules are in, the old ones still tag for it, and a tagged packet
  that finds no class passes unshaped. A tag can pass to another row at a rebuild (a rule
  deleted or moved above shifts every index) while its class counts on, so `_tc_apply` writes
  the `S|` lines of `last.vals` again from the live counters, by the new tags. `_tc_attach`
  counts a redirect filter as there only if its `to_dev` is the shaper: a filter outlives the
  device it pointed at and then swallows what it matches. Read in kernel 6.12
  (`htb_change_class` only sets rate, ceil, quantum and buffers on a class that exists;
  `fw_change` swaps a filter under RCU; `htb_delete` refuses a class a filter points at;
  `mirred_device_event` leaves the action with no device and `tcf_mirred_act` then returns
  its own verdict, stolen for a redirect). Seen with the real tc on scratch devices (an
  MT7621, 6.12): a class kept its counter and its queue over a rebuild and over a change of
  its own rate, and a filter whose device was deleted reads `"to_dev":"*"`. Read only: that
  such a filter swallows packets, and that a filter replace leaves no gap.
- **Read tc's state as JSON, never its hex fields as text.** On a 32-bit target iproute2
  6.18's text output prints them wrong: an MT7621 shows every fw filter as
  `handle 0x7fe69ab0/0x30` (another number at each call) and every class as `leaf 6f:`.
  `tc -j` is right there, and both are right on aarch64. Class ids, rates, qdisc handles and
  the `Sent` lines are right in the text on both (`_tc_values` reads them).
- **An unnamed uci section's name is a position.** uci names it `cfg`, its place among all
  the package's sections (two hex digits, from 01) and a hash of its type alone, so every
  rule is `cfgNN0f15`: the parser names it at its `config` line, before any option is read
  (`uci_add_section`). The comment in libuci's `uci_fixup_section` that promises a hash of
  the options, and rejected updates after a reorder, is stale. A `uci set` is staged in
  `/tmp/.uci` under that name and replayed by name onto the file as it is at `uci commit`;
  rpcd keeps LuCI's changes per session and never reads `/tmp/.uci`. So a delete or move
  above a rule in LuCI (the grid is sortable) hands its cfg name to a neighbour, and a write
  by that name, or by `@device[N]`, lands there with no error. Anything that writes a rule
  from outside LuCI addresses it by a real section name. Both `@device[N]` and LuCI's grid
  (`cfgsections`) match on type alone, so a named rule counts and lists like the others.
  Read in uci 2025.12.02 and rpcd 2026.10.04; the names seen on three routers.

## Current state

- v3.1.18 (2026-12-25): **a family-switch login could run any command as
  root** (the invariant on the environment), **one bad value no longer stops every later change**
  (the invariant on values nft refuses), and quota resets. Also in it: a leading zero in the
  billing day (`08`) or in the months kept ended the snapshot; a clock change closed the day a
  second time and reset the daily quotas with it; a billing-period quota missed its reset when
  the router was off over the first day; a quota changed from per day to per period, or from
  shared to per device, went on from the old one's use; IPv6 traffic counted in no quota on a
  rule with a quota per device; `reapply` with procd holding no entry for the service loaded the
  rules but registered no triggers, so later changes in LuCI were not applied; the Settings form
  accepted IPv6 targets nft refuses and dropped a rule's saved MACs when one of its devices was
  not known at the time; and names from DHCP, comments and targets were put into the page as HTML.
  Reviewed by two readers; fixed from it: the order of a rule with a value left out, a clock that
  was ahead, reversed IPv6 ranges, one IPv4 address with a quota of its own beside IPv6 targets,
  and (found by the router run below) an IPv6 with a dotted quad in a non-`::` form
  (`1:2:3:4:5:6:192.0.2.8`), which is valid per RFC but nft refuses: `_ip6_ok` now takes a dotted
  quad only in a `::`-form, as nft does (LuCI's own target box already refused every dotted form).
  Tested on a Mac (dash, macOS awk and sed): the eight suites and `tests/page-html`, `dash -n`,
  `node --check`; v3.1.17 fails the new checks of `bad-values`, `quota-reset`, `read-switch`,
  `old-flag` and `page-html`.
  **Verified on a router (a Filogic, 25.12.6), read-only, nothing installed or loaded**, from a
  scratch `/tmp` copy with its paths redirected and `nft -f`/`tc`/`ip`/`ubus`/`logger` stubbed
  (the real `nft -c -f`, `nft list`, `uci`, busybox ash, and both the router's gawk/GNU tools and
  busybox's forced): engine-input, bad-values, quota-full, quota-reset, read-switch and
  FleetView's plugin-stub pass under both tool sets (read-switch's two ACL checks need python3,
  which the router lacks; they pass on the Mac), and the lock-order and old-flag on-router suites
  pass. On that router's own limiter config the new engine writes a rules body byte-identical to
  v3.1.17's (real `cmp`, both tool sets) and the real `nft -c` takes it; of 54 target forms the
  engine and the real `nft -c` now agree on every one. The N093 hole was shown closed on the
  router: through `ubus call file exec` the **old** switch wrapper, given a crafted `env`, ran the
  caller's program as root (uid=0); the new wrapper and the read wrapper run it never. That router's
  live limiter (rules, config, staged uci, counters, flash copy, boot links, procd) was byte-for-byte
  the same before and after.
  **Released 2026-12-25** (CI ~15 min; the release is Latest, both assets 3.1.18-r1, apk and ipk).
  **Installed on one Filogic router the same night** (25.12.6, from v3.1.17 with install.sh fetched from
  `main`, its md5 matched to the repo and run from the file; 33 s, `(1/1) Upgrading
  luci-app-nft-limiter (3.1.17-r1 -> 3.1.18-r1)`). All eight package files (engine, the three
  libexec wrappers, `nft-limiter/switch.sh`, the init script and the two ACLs) equal the tag's
  commit by md5. **Five other configs had uci changes staged (adblock-fast, dhcp, network, rpcd,
  wireless); they were byte-identical after** (the install commits nothing). The same before and
  after: the live config, the chain body (104 rule comments, counters aside), the 56 objects, the
  7 HTB classes, the 14 redirect filters, the boot links, the procd entry, the flash copy, and no
  quota's use gone down (q_4 rose by live traffic). Changed as intended: the keys file's third
  column appeared (was 8 blank, now 3 blank / 4 `day` / 1 `day,each`); `.apk-new` was written and
  removed. The read wrapper answered `chain` (code 0) and refused `chain flush` (code 2) through
  `ubus call file exec`, the switch's `list` ran, the service was enabled and `status` returned 0,
  and the upgrade logged nothing. The other two routers still run v3.1.17.
  **Not done:** a real rpcd login in a browser (only `ubus call file exec` as root was used), the
  pages in a browser, a used-up household quota under v3.1.18, a real power cut, and the install on
  the other two routers.
- v3.1.17 (2026-12-24): **the usage history is also copied to flash when a quota is first used
  up** (NL-6), **and a new copy is synced before it replaces the last one** (the invariant on
  the three saves has the mechanism and what it leaves open). Until now the copy was written at
  day close and at `stop` only, so after a power cut a quota used up since then was seeded from
  a copy in which it still had room. With it: `_hist_save` removes a partial `.new` file and
  logs a line when a write fails (it left the file and said nothing); the Settings text and the
  README name the third save, and the Settings text no longer says the copy is "a few hundred
  kB at most" (the sizes below).
  Tested: `tests/quota-full/run.sh`, 80 checks before the sync below was added, on a Mac (dash,
  macOS awk and sed, bsdtar) and in a scratch folder under `/tmp` on an MT7621 (25.12.7) and a
  Filogic router (25.12.6), on each under busybox ash and tar, once with the router's gawk and
  GNU sed, grep and sort and once with busybox's of all four, put ahead in PATH (21 to 27 s on
  the MT7621, 4 s on the other). The v3.1.16 engine failed 41 of those checks on all three
  machines. With the sync there are 90, all passing on the same three machines (19 to 21 s and
  4 to 5 s on the routers), where an engine without the sync fails 4. v3.1.16's engine fails 47
  of them on the Mac, and 25 deliberately broken variants of the engine each fail it: units
  ignored (run on both routers too, with the same one failure), a save at every snapshot, no
  save, no guard for a boot, the flash switch not read, two writes at day close or at `stop`,
  the quotas read after the counters, no second reading after the rollover, the per-device sets
  left out, the list kept outside the copy, a partial file left, no sync, the sync after the
  rename, a failed sync ignored, no fallback, and others. The other five suites, `dash -n` and
  `node --check` pass. For the router runs `nft`, `tc`, `uci`, `ubus` and `logger` in PATH were
  stubs that log and fail, under the suite's own; only the interface lookup of
  `_build_iface_set` reached one. The routers' limiter rules, config, flash copy, boot links
  and staged changes were the same before and after each run.
  `_quota_full` was also run read-only on both routers against the loaded rules and the real
  nft, with both tool sets: with the used-up test taken out it reads every quota nft lists (4
  shared and 27 per-device elements on the MT7621, 2 shared on the other), and as it is it
  finds none used up, which was so. It costs a snapshot 0.12 to 0.18 s on the MT7621 and 0.014
  s on the Filogic router.
  **Seen live the same day on the MT7621 router (25.12.7), through an unclean reboot.** The
  engine was put in place of v3.1.16's, with two throwaway rules at unused addresses, 1 024 000
  bytes a day and block: one with a shared quota, one with a quota per device. The rebuild
  wrote no copy. A virtual client (a veth pair, one end in the LAN bridge, the other in a
  network namespace) used up both by pinging past the WAN port; nft printed both as `over 1000
  kbytes used 1000 kbytes`, the per-device element too. The router's own next snapshot, 4
  minutes later, logged `a quota was used up`, wrote the copy once for the two (4 s from the
  snapshot's start to the file) and the copy held `quota.full` with both and 1.03 MB for each
  in the open day. `reboot -f` followed 30 s later (no `stop` ran: the boot logged an unclean
  shutdown and ubifs a recovery). After it the build seeded both at 1 024 000 bytes, 6 of 6
  pings from each address were lost while a second address of the per-device rule with room had
  6 of 6 answered, and neither the boot's snapshots nor one run by hand wrote the copy again.
  Then the config file was restored, one rebuild, and v3.1.16's engine put back: 104 rule
  lines, 41 sets and 7 classes as before.
  **Added after that run: the new copy is synced before it takes the old one's name** (the
  invariant has why; older than NL-6, which leans on the copy). Until then the data could stay
  in the page cache for up to about 35 s after the rename (`dirty_expire_centisecs` 3000,
  `dirty_writeback_centisecs` 500 on that router). Read in ubifs's own FAQ (change a file
  atomically: copy, sync, rename); an empty copy was never seen. The reboot above could not
  show it: busybox's `reboot -f` syncs first unless given `-n` (`halt.c`, 1.37).
  `/proc/meminfo` listed 0 kB dirty within seconds of that save, so the window may be shorter
  in practice. `fsync` is in OpenWrt's default busybox on 24.10 and 25.12. On all three routers
  busybox's `fsync` of the existing copy, through the overlay, answered 0, of a missing file 1,
  and a command that does not exist 127, which is what the fallback looks for. The engine with
  the sync has not run on a router's live rules, and what the sync adds to a save there was not
  timed.
  Also seen there, not new: the limiter loads last at boot (S99), so with the WAN already
  answering, a minute after the kernel started, no rule was in force yet; they were at two
  minutes. Blocks and used-up quotas do not hold in between.
  **Released 2026-12-24** (CI took 8 minutes; the release is Latest). Both published packages
  read on a Mac before any install: they are 3.1.17-r1 with v3.1.16's file list, modes,
  dependencies and install scripts; every packaged file equals the tag's commit, but for
  `nftctl.js` with the version stamped in and the small Lua controller, which is not in the
  repo and is v3.1.16's byte for byte; the apk holds the same contents as the ipk; and against
  v3.1.16 only the engine, `app.js` and `nftctl.js` (the version) differ.
  **Installed on the three routers, 2026-12-25** (two Filogic, 25.12.6, and the MT7621,
  25.12.7; all from v3.1.16) with install.sh, its copy matched to the repository's by md5 and
  run from the file: 9, 12 and 33 s, `(1/1) Upgrading luci-app-nft-limiter (3.1.16-r1 ->
  3.1.17-r1)`. 29 checks on each, all passed; the same script run first with no install failed
  the three that only an install can pass. The same before and after: the uci changes others
  had staged, `/etc/config`, the other packages, the rules (text), the sets, the quotas' sizes,
  the HTB classes, the filters, the procd entry, the boot links, the other daemons' processes,
  the firewall's state file and the flash copy; and no quota's use (shared or per device) and
  no HTB counter had gone down. The first snapshot from the ntp hook wrote the history on each,
  left the flash copy alone (no quota was used up) and logged nothing.
  **Not yet done:** a save to flash by v3.1.17 itself on a router (the live run above had no
  sync); a household quota running out under it; a real power cut.
  Measured the same day, read-only, on the three routers (all on v3.1.16): the flash copy is
  277 kB, 583 kB and 1.57 MB. The 583 kB one is on an MT7621 whose overlay `df` gives as 7568
  kB (ubifs), 4932 kB free. Packing its 3.7 MB of history to a pipe took 2.6 s there (the write
  to flash was not timed), which a save adds to that snapshot, under the engine's lock. That
  router has four shared quotas and one per-device set, so NL-6 adds a handful of writes a day
  at most. The most the code can make is one a snapshot, about 130 a day, and only with that
  many different quotas or addresses running out in different snapshots.
- v3.1.16 (2026-12-24): **installing the package no longer saves
  other packages' staged uci changes.** The two uci-defaults scripts are gone and nothing is
  shipped there, so OpenWrt's post-install no longer ends in a bare `uci commit` (the
  invariant on `/etc/uci-defaults` has the mechanism and where each thing the scripts did
  went). The Makefile is unchanged. What changes for a user: an old `enabled` option is
  carried over at the first `start` or `reapply` after an upgrade, not at install (a package
  upgrade calls `start` at once, so there it is the same moment); `on` and `off` drop it
  unread; and on a fresh install over a kept config that still says `enabled 0` the limiter
  now stays off (the old order ran the carry-over first and the package's `enable` after it).
  Reviewed twice before any release, each finding checked by a second reader. First pass,
  five readers, 13 findings, none above minor. Fixed from it: a `reapply` that carried an
  "off" over left loaded rules in force; a boot that carried one over registered the reload
  trigger for a file that does not exist; the empty-config guard had been moved to the
  Makefile's post-install text, which never runs on a router flashed with the package built
  in (it is in `start_service`, and the Makefile change was dropped); wording that said the
  install commits nothing. Left as it is: the firewall-include window in the invariant.
  Second pass, three readers on those fixes, six findings, none above minor: the guard now
  also takes a config of one blank line as empty, and four gaps in the tests are closed.
  Tested: `tests/old-flag/run.sh` (186 checks; 35 deliberately broken variants of the init
  script, the engine, the Makefile and the tree each fail it), the other four suites,
  `dash -n`. And `tests/old-flag/on-router.sh` on a Filogic router (25.12.6, with its gawk
  and GNU sed and again with busybox's forced) and an MT7621 (25.12.7, busybox's forced), 38
  checks each: with `enabled 0` in the file and `enabled=1` staged, a boot from the link's
  name disabled the service, left no link, left the staged lines as they were and registered
  the reload trigger for `/etc/init.d/nft-limiter`; an option with an empty value was not
  carried; a config with no bytes, and one emptied through uci, got its section back; the
  routers' own boot links, config, staged changes and procd entry were the same before and
  after. Two broken variants (the old trigger line, `reapply` without its stop) failed it on
  the Filogic router.
  Test build of that commit (CI on `main`, placeholder version 1.6.0-r1; the two packages
  read on a Mac, not installed anywhere): the 25.12 apk and the 24.10 ipk list the files
  v3.1.15's list, less the two `/etc/uci-defaults` scripts (and, in the ipk, that folder's
  own entry), and their install scripts are the same text. The file list the
  apk ships for itself (`/lib/apk/packages/luci-app-nft-limiter.list`, the one
  `default_postinst` reads) has 15 lines and none under `/etc/uci-defaults/`; v3.1.15's has
  those two. The init script and the engine inside both are the commit's, byte for byte.
  The lock fix below is not in that build; it is in the one that was installed (the
  paragraph after it).
  **Not yet done:** a real upgrade from v3.1.4 or older, 24.10 with opkg, an image build and
  a sysupgrade with the package built in (the last three read only).
  **Also in it: the lock-order hang the reviews found** (older than this change; the
  invariant "The engine never runs the init script" has the mechanism). The engine's `start`
  and `status` read the boot links themselves and no longer run the init script. Tested:
  `tests/lock-order/run.sh` (57 checks, 37 of which fail on the v3.1.15 engine; 30
  deliberately broken variants of the engine and the init script each fail it), the other
  five suites, and `tests/lock-order/on-router.sh` on a Filogic router (25.12.6, its harness
  with the router's own tools and again with busybox's forced) and an MT7621 (25.12.7,
  busybox's forced), 30 checks each, the engine and the init script on busybox's awk, sed and
  grep throughout: with procd's lock held elsewhere, the engine's `unresync`, `start`, `add`
  and `status` asked for no lock but their own; with the engine's lock held elsewhere, the
  init script's `reapply` and `start` asked for it with procd's held, and the engine's own
  `unresync` asked for it and for no other; and for sixteen states of the two boot links the
  engine read what that router's rc.common answered (on in four). Given the v3.1.15 engine
  five checks fail on both routers, four with `waits for procd's lock, the engine's lock
  held`. Reviewed by four readers, each finding checked by a second: seven findings, none
  above minor, six of them in the tests and the wording (the lock check in `run.sh` now holds
  the lock's text, and its reading covers `/etc/rc.d` and service managers), one accepted
  (the reading is not serialised with an `enable` in flight, in the invariant). Not run: the
  hang itself, two real processes each waiting for the other.
  **Installed with changes staged, 2026-12-24: they stayed staged.** The test build of both
  changes (CI on `main` at `a51add3`, 1.6.0-r1; every packaged file of the apk and of the
  ipk equals the commit's by md5, file lists and install scripts as in the first build) went
  onto a Filogic router (25.12.6, apk-tools 3.0.5) over v3.1.15 by hand, `apk add
  --no-network --allow-untrusted <file>`, 3 s, with 10 lines staged in `/tmp/.uci` for two
  other configs by another package. apk calls it a downgrade, the placeholder version being
  the lower one, and takes it without a flag. Afterwards the staged lines were the same
  (their hash, and the names, sizes and times of the files in `/tmp/.uci`), no file in
  `/etc/config` had been written, and the installed file list named nothing under
  `/etc/uci-defaults` (2 before). The post-upgrade's `start` did run: the rules file was
  written during the install. The same before and after: the 73 rules (text compared,
  counters aside), the sets, the 7 shaper classes with no counter gone down, the shaper and
  redirect filters, both procd triggers, the boot links, the processes of dnsmasq, rpcd,
  netifd, hostapd, uhttpd and odhcpd, and the firewall's state file. Every file of the
  package on the router matched the build by md5. 23 checks, all passed; the same script
  run first with no install failed the four that only an install can pass. Three readers
  went through the script before it ran, each finding checked by a second.
  Learned on the way. apk (3.0.5) writes `/etc/config/nft-limiter.apk-new` at every upgrade
  on a router whose config differs from the packaged default, whether or not the default
  changed: it compares the file on disk with the old package's and with the new one's, never
  those two with each other (seen in apk's output; the reason is second-hand, from
  summaries of its `database.c`, not from the file itself). Going back to v3.1.15 with
  `apk add` runs its post-upgrade and so its `uci commit`: not a way back while anything is
  staged. And an upgrade from v3.1.15 or older can meet the old hang once (read, not run):
  an old engine already rebuilding with no init script above it holds its lock and asks for
  procd's, which the new package's `start` holds while it waits for the engine's. That
  router has no rule with the `unreserved` target, and no limiter process was running when
  apk started.
  **Released 2026-12-24** (CI took 9 minutes; the release is Latest). Both published
  packages read on a Mac before any install: they are 3.1.16-r1; the apk's file list, its
  install scripts and the file list it ships for itself are the tested build's; every
  packaged file of the apk and of the ipk equals the tag's commit by md5 (`nftctl.js` with
  the version stamped in); and against the build that was installed on the router only
  `nftctl.js` differs. Before the tag: the six suites, and three readers, one on the text
  the push made public, one on the release's consistency (the workflow, README, install.sh
  and these notes against the code) and one on eight install, upgrade and removal paths,
  each finding checked by a second. Nothing held the release and the third found nothing
  new. Left from it: the Makefile's description says 25.12+ while a 24.10 package is built.
  **install.sh's guard is out, 2026-12-24** (served from `main`, no release). install.sh is
  byte for byte the script it was before the guard (the same blob as at `bbf419b^`,
  `d2dd49b`) and runs no uci command; `tests/install-guard` and the README's paragraph are
  gone.
  Run against stubs on a Mac (the removed test turned round, not kept), for apk and for
  opkg, with changes staged for three configs and with none: it installs, never calls uci,
  and ends with the rpcd restart and the service's start; the guarded script given the same
  test refuses the staged case.
  **install.sh run with changes staged, 2026-12-24: they stayed staged.** On the Filogic
  router that had the test build (25.12.6, apk-tools 3.0.5), the 10 lines still staged for
  two other configs: install.sh was fetched there with the system wget from `main` (the
  repository's by md5) and run from the file, 11 s, `(1/1) Upgrading luci-app-nft-limiter
  (1.6.0-r1 -> 3.1.16-r1)`. Afterwards the staged lines were the same (their hash, and the
  names, sizes and times of the files in `/tmp/.uci`) and no file in `/etc/config` had been
  written. Every file of the package matched the release's by md5. The other 408 installed
  packages and the rest of `/etc/apk/world` were unchanged (apk's plan was simulated first,
  and again after an `apk update`). The same before and after: the rules (text compared,
  counters aside), the sets, the shaper classes with no counter gone down, the filters, both
  procd triggers and the boot links. No other daemon was restarted and the firewall was not
  reloaded; rpcd came back on ubus and the read wrapper answered through it; the limiter
  logged nothing. 30 checks, all passed; two readers went through the script first, each
  finding checked by a second. Not shown by it: that install.sh's own `start` rebuilt as
  well as the post-upgrade's (one rebuild satisfies every check; the rules file was written
  in the second install.sh returned); the piped form `wget -qO- ... | sh`; the package's
  download through the system wget (curl is installed there); a dependency being installed.
  (This router already had the new file list; an upgrade from an older release is the next
  paragraph.) Not read: whether install.sh's rpcd restart drops a LuCI session's unsaved
  changes, which rpcd keeps per session under `/var/run/rpcd` (no session had any at the
  time).
  **From v3.1.13 with changes staged, the same day: they stayed staged.** The MT7621 router
  (25.12.7, apk-tools 3.0.5) had gone back to v3.1.13 at a firmware upgrade, when its
  boot-time reinstall took an old package file, and had 4 lines staged for another
  package's config. install.sh, fetched and run the same way, 31 s, `(1/1) Upgrading
  luci-app-nft-limiter (3.1.13-r1 -> 3.1.16-r1)`: the staged lines were the same afterwards
  and no file in `/etc/config` was written. So at an upgrade from a version that shipped
  the uci-defaults scripts, OpenWrt's post-install does go by the new package's file list
  (2 lines under `/etc/uci-defaults` in the installed list before, none after). Also the
  same before and after: the other 254 packages, the 104 rules (text), the 41 sets, the
  named limits' rates and the named quotas' sizes, the 7 HTB classes (rates, and no counter
  gone down), the filters, both procd triggers (v3.1.13's `procd_add_reload_trigger` and
  v3.1.16's spelled-out call register the same entry), the boot links. No other daemon was
  restarted, the firewall was not reloaded, the limiter logged nothing, and the read
  wrapper, new to that router, answered through rpcd. 33 checks, all passed; two readers
  went through the script and the upgrade path first, each finding checked by a second.
  The old hang (above) was possible there, the router having a rule with the `unreserved`
  target, and did not happen. Read more closely before the run: the old engine asks
  `enabled` before it builds, so one already rebuilding is harmless to the new `start`, and
  the window is the second or two in which it holds its lock and has not asked yet.
  Learned on the way. `tc -j class show` lists, besides the HTB classes, a class for each
  live flow of an fq_codel leaf (`"class":"fq_codel","handle":"102:287"`); those come and
  go with the traffic, so two reads of a shaper compare only on their `"class":"htb"`
  entries. `tc -j filter show` without `-s` read the same twice, and across both rebuilds,
  on that 32-bit router, where the text form does not (Invariants). apk gives the
  `.apk-new` it writes the packaged file's time, not the time of writing (read in apk's
  `fs_fsys.c`; the file's time was not looked at on the router), so apk's own output line
  `Installing file to etc/config/nft-limiter.apk-new` is what tells that an install wrote
  it; one left by an earlier install is written again.
  **From v3.1.15 with changes staged, the same day: they stayed staged.** The second
  Filogic router (25.12.6), 5 lines staged for two other configs: install.sh, fetched and
  run the same way, 23 s, `(1/1) Upgrading luci-app-nft-limiter (3.1.15-r1 -> 3.1.16-r1)`.
  The same 33 checks, all passed: the staged lines and `/etc/config` as before, the other
  282 packages, the 51 rules, 15 sets, the limits' rates, the quotas' sizes, the 5 HTB
  classes, the filters, the triggers and the boot links the same, no other daemon
  restarted, no firewall reload. A quota's use, read by hand before and after, was carried
  through both rebuilds and counted on (208.7 MB, then 217.7 MB a minute later). The old
  hang could not be met there, the router having no rule with the `unreserved` target: in
  the v3.1.15 engine only `start` and `status` run the init script, and of the callers
  with no init script above them (`unresync` from the dhcp hook and trigger, `tcsync` from
  a LAN ifup, `snapshot` from the ntp hook, the read wrapper) only `unresync` reaches
  `start`, and only with such a rule. Two readers went through that path and the script
  first, each finding checked by a second: no blocker. One fix to the check script came
  of it: nft prints no `used` for a quota with no use, so a comparison of quota sizes
  deletes ` used N <unit>` and does not replace it, or a quota's first traffic reads as a
  change (that router had one such quota).
  Not shown by any of the three runs: limits, blocks or quotas acting on traffic afterwards
  (rule text, rates and sizes were compared; counters were not, and quota use on the last
  router only); a boot; the LuCI pages in a browser.
  Open, same age, not fixed: the package's post-install does not reload rpcd (install.sh
  restarts it; `apk add` by hand does not), and it ends in `rm -f /tmp/luci-*`, which fails
  if a directory matches.
- A used-up quota seen across a rebuild, 2026-12-23 (no release; NL-6's check, on the MT7621
  router): **the v3.1.8 fix holds for a quota used up by traffic.** The router was running
  v3.1.13 (the engine by md5). A throwaway rule was appended to the config file: one unused
  LAN address, quota `0.001024` (1 024 000 bytes, a multiple of 1024, so nft prints it with a
  unit), block, no speeds. After the rebuild the quota read `over 1000 kbytes`. A virtual
  client at that address (a veth pair, one end in the LAN bridge, the other in a network
  namespace) pinged the gateway beyond the WAN port with 1400-byte packets until the quota
  read `over 1000 kbytes used 1000 kbytes`, which the v3.1.7 reader would have carried as
  1000 bytes; 5 of 5 pings were then lost. `nft-limiter reapply` seeded
  `over 1024000 bytes used 1024000 bytes`, the live quota read `used 1000 kbytes` again, 8 of
  8 pings were lost and the upload drop rule's counter went from 13 to 21 packets. The
  router's four other quotas were carried to the byte at each of the three rebuilds (9 to
  10 s each). Removed afterwards by restoring the config file (same md5 and mtime) and a
  third rebuild: 98 rule lines and 7 classes, as before. The traffic was a virtual client's:
  a household rule that runs out and then meets a rebuild is still not seen (none of that
  router's quotas ran out in the week before).
  Seen there, not fixed: **a rebuild never deletes the `nftlim_v6_*` set of a MAC that left
  the config.** The test rule's address had no reservation and no lease, so the engine took
  its MAC from the neighbour table and made the set; the rebuild without the rule left it in
  the table, empty and unreferenced (41 sets before the test, 42 after; deleted by hand).
  Rebuilds keep those sets on purpose (Invariants) and `stop` deletes them all, so one stays
  until a `stop` or until the table is deleted. A firewall reload should leave it too: fw4's
  `reload` only flushes the table's rules (`flush table inet fw4`) and deletes its flowtable,
  while `stop` and `restart` delete the table (read in firewall4 2025.03.17's script and
  template on that router, 2026-12-24; not run).
- v3.1.15 (2026-12-18): fixes NL-1, NL-2, NL-8 and LV-10 of the 2026-12-13 review.
  **A target with leading zeros no longer breaks rebuilds.** `$(( ))` reads `08` as a bad octal
  number and ends the shell: a `/08` prefix ended every rebuild (NL-1), and a zero-padded octet
  ended the emit loop's subshell, so that row and every later one were left out while the
  shorter ruleset still loaded (NL-2, blocks lost). The engine strips leading zeros before any
  arithmetic (`_strip0`) and writes such targets without them (`_norm4`: nft reads
  `192.0.2.08` as a host name, fails to resolve it and refuses the transaction; a `/024`
  prefix it takes). The emit loop writes a marker after its last row, and a missing marker
  refuses the rebuild before `nft -c`, so the rules in force stay. LuCI's `isIp4` and CIDR
  check refuse leading zeros. **A read-only login can no longer run nft**: the `read` ACL
  group granted exec of `/usr/sbin/nft`, `/usr/bin/nft-limiter` and `/sbin/ip`, and rpcd
  ignores the arguments, so `nft flush ruleset` was allowed (NL-8); it now execs only
  `nft-limiter-read`. **The switch no longer reports a block that never loaded** (LV-10):
  `_apply` fails with "saved, but the limiter did not load it" when reapply fails and "saved,
  but the limiter is switched off" when it is off (`off` succeeds), and `active_now` needs a
  plain drop (no `limit`) with the rule's `dev_<idx>_dl|ul` comment in `nft list chain` when
  the rule is in its hours (a speed limit's rule has the same comment and also drops).
  Tested: `dash -n`, `tests/tc-stub/run.sh`, `tests/engine-input/run.sh` (it fails on v3.1.14
  with `Illegal number: 08`) and `tests/read-switch/run.sh`, on the Mac; the last two again
  under busybox sh on a Filogic router, with its gawk/GNU sed and with busybox's forced (all
  pass but the ACL check, which needs python3). There, read-only: the wrapper against the real
  nft, ip and engine (`chain`, `neigh`, `stats`, `history today`), refusing `flush ruleset`
  and `chain flush` with exit 2, the same through `ubus call file exec`; the patched switch's
  `list` identical to v3.1.14's (no switch rules on that router). `nft -c` there: `ip daddr
  192.0.2.08` fails "Could not resolve hostname", `/024` is accepted. Not run: the wrapper
  under a real read-only login in a browser.
  Installed with install.sh on one Filogic router the same day (3.1.14-r1 to 3.1.15-r1, nothing
  staged first): the engine, the switch and the wrapper match the repo by md5, the wrapper is
  755, the same 17 limit, quota and drop rules before and after, nothing staged or logged. The
  other Filogic router waits: adblock-fast (dnsmasq.servers mode) had left two `dhcp` changes
  staged after a start that followed a failed one (`serversfile`, and the removal of an
  `addnmount` value the file no longer holds), which the package's post-upgrade `uci commit`
  would save. On closer reading that is harmless: adblock-fast commits the same `serversfile`
  itself on a normal start (`update_config`), and the first router has it in its committed
  config, adblock-fast's normal state there; the earlier worry that a saved `serversfile`
  breaks dnsmasq at boot rested on nothing (a boot with it saved was not watched). On
  2026-12-19 `uci commit dhcp` there (`uci show dhcp` and its `config.md5` line unchanged,
  dnsmasq not restarted), then install.sh (3.1.14-r1 to 3.1.15-r1): the three files match the
  repo by md5, the same 16 rules before and after, nothing staged, the wrapper `chain` exit 0
  and `flush ruleset` exit 2 through `ubus call file exec`, switch `list` `[]`. The MT7621
  router went from v3.1.13 straight to v3.1.15 the same night (install.sh, 34 s; nothing staged
  first): the three files match the repo by md5, the keep.d file is present, 30 rules, 41
  sets and 7 classes before and after with every class counter unchanged (the LAN carried
  about 1.6 KB/s at that hour and no tagging rule counted in 15 s, so the shaper was not seen
  passing traffic after the upgrade), the redirect filters still point at the shaper, both
  procd triggers registered, the wrapper and the switch as on the others. NL-6's check (a
  quota used up by real traffic across a rebuild) was not seen then; it was on 2026-12-23
  (above).
- install.sh, 2026-12-18 (no release; served from `main`): refused while uci had staged
  changes, until 2026-12-24 (Build, test, release). Tested then: `tests/install-guard/run.sh`,
  since deleted (`git show bbf419b`; it failed on the install.sh before it, which fetched and
  ran `apk update` with changes staged), and on both Filogic routers
  with the real uci and `apk`, `opkg`, `curl`, `wget` and `uclient-fetch` stubbed: with two
  `dhcp` changes staged it named `dhcp`, called no stub and left them staged; with nothing
  staged it went on to the release fetch. Taken out on 2026-12-24, once v3.1.16 was Latest
  (its entry above).
- v3.1.14 (2026-12-15): **the engine and the switch no longer commit someone else's staged uci
  changes**, and the usage history is on the package's upgrade keep list (both described
  above). `nft-limiter-switch` now takes its own `flock`, refuses an unknown switch before
  writing, and refuses with "the router has unsaved changes to the limiter rules" while
  `uci changes nft-limiter` is not empty. Checked before the release: `dash -n`,
  `tests/tc-stub/run.sh`, and a stub test of the refusals and the police fallback; the
  switch's success path has not run outside a router. Installed with install.sh on the two
  Filogic routers the same day (3.1.13-r1 to 3.1.14-r1, nothing staged on either first): both
  files match the repo by md5, the keep.d file is present, and the one router counted
  before had the same number of limit and quota rules after (16). The MT7621 router still
  runs v3.1.13, held for its used-up-quota check (NL-6: saving the history when a quota is
  first used up waits for that too). The check was seen on 2026-12-23 (above), and NL-6
  is in v3.1.17.
- v3.1.13 (2026-11-29; before the release, installed by hand on one router): **a rebuild no
  longer takes the shaper down.** Up to v3.1.12 `_tc_apply` deleted the IFB root qdisc and
  added every class again, and `_tc_attach` deleted and re-added every redirect filter on
  every LAN device, at every rebuild (`tcsync` did the second at every LAN ifup). Shaped
  downloads ran unshaped meanwhile (about 0.1 s on a Filogic router, 0.5 s on an MT7621 with
  9 classes; estimated from the time of read-only tc calls, not measured) and the packets
  queued in the classes were dropped. Blocks were not affected. Now see the two invariants
  on the shaper. Also new: with no shaped row left the redirect filters are removed (they
  stayed, pointing at an empty shaper).
  Tested: the engine's own functions, cut out and run under dash and macOS awk against a
  stub `tc` that keeps a model of the tree (queues, counters, the refusals of `add` on what
  exists and of a class delete with a filter bound), four classes and two LAN devices.
  Writes per rebuild, v3.1.12 then the fix: unchanged tags 26 (root delete, 20 queued
  packets lost) and 0; one rate changed 26 and 1; a class added 31 and 7 (three on the
  shaper, the hook and a filter per LAN device); a class removed 26 and 4, all four after
  the rules load; a first start 27 and 25. With the first rule deleted (every tag moves a
  row) the fix changes two rates and removes one class, and the next snapshot's `S` delta
  of every row is exactly the traffic since, as in the other cases. The same functions
  write-free on an MT7621 (mips) and a Filogic router (aarch64), each with gawk, GNU sed and
  GNU grep and again with busybox's forced, `tc` a shell function that answers `show` from
  the stub's output and prints the rest: identical to macOS for the five cases, and with
  unreadable `show` output every command is issued, each a `replace`. Read-only against
  both routers' live trees (9 and 5 classes, two LAN devices each, real `tc ... show` only):
  nothing to write, nothing to attach or prune, class and redirect tags equal the tags file;
  all of a rebuild's reads take about 1 s on the MT7621 (the LAN device list included) and
  0.15 s on the Filogic one. `dash -n`, and `sh -n` on both.
  With the real tc, on two scratch IFB devices on the MT7621 (6.12.112, tc-tiny 6.18, its
  gawk), pings tagged into a 2 kbit class so that it holds a queue: the same tags again
  wrote nothing and the class kept its counter and its 10 queued packets; a change of that
  class's own rate, and of another's, was two `class replace` and it kept counter and queue
  (22 packets by then); a class added was 5 commands, one removed 3, and class and filters
  were gone; v3.1.12's `_tc_apply` on that tree wrote 20 commands with the root delete and
  left the class at 0 bytes with nothing queued (4326 B and 33 packets before). With the
  shaper device deleted the redirect filters read `"to_dev":"*"`, counted as missing, and
  the next rebuild replaced each on its existing handle. All 21 checks passed.
  One real rebuild on the MT7621 the same day, the patched engine run once from `/tmp`
  (`start`; not installed, the router still has v3.1.12): exit 0 in 14 s, the nine classes
  kept counting through it (the busiest from 15569914246 to 15571223731 B, where v3.1.12
  restarts each at 0), every redirect and shaper filter still showed the install time of the
  rebuild 14 hours before, so none was written, and the `S|` lines of `last.vals` were
  rewritten to values between the counters read before and after.
  Then installed on that MT7621 by copying the engine over v3.1.12's (its package still
  says 3.1.12; the next release's install.sh overwrites it) and one row's rate changed from
  4 to 5 Mbit and back, each a 14 s rebuild: the class showed the new rate with its counter
  and its leaf's counter unchanged, the other eight classes kept counting, no filter was
  written (install times unchanged), and the snapshots around the rebuilds held ordinary
  intervals (the changed row's first was 88130321 B for 11 minutes, exactly the live counter
  less the value the rebuild before had stored).
  Seen there, not fixed: what a class passes between a rebuild's snapshot and `_tc_apply`'s
  rewrite of the `S|` lines is in no interval (387 B that time; at most the rate times those
  seconds, about ten on an MT7621). v3.1.12 loses the same bytes by deleting the classes (read
  in its code, not measured). **Decided 2026-12-06 (AA): not fixed.** The rule counters lose
  the same window and more: `_snapshot_counters` reads the carry (counters and quota use)
  right after the rebuild's snapshot, and what the old rules count from then until `nft -f`
  goes with them, so `R|<row>|d`, the per-address keys and the quotas' `used` miss the whole
  rebuild (read in the code, not measured). Waste is `d - dn - S` and nothing else reads `S`,
  so today both sides miss nearly the same seconds; keeping the `S` bytes alone (the fix
  first proposed here: rewrite only the keys whose set of classes changed) would book each
  rebuild as negative waste of the rate times the whole rebuild. Fixing both means reading
  the carry again just before `nft -f` and writing the seeds again, in the seed and quota
  carry that v3.1.8 repaired, for at most the rate times about ten seconds per rebuild on
  an MT7621. The stub test does not show the gap: `rebuild` in `tests/tc-stub/run.sh`
  passes no traffic between its snapshot and `_tc_apply`.
  The release went onto that router with install.sh the same evening (3.1.12-r1 to
  3.1.13-r1, 39 s): the nine classes kept counting through the package upgrade and its
  `start`, and no filter was written. Its post-upgrade `uci commit` saved another
  package's staged options, as the install note above says it does.
  Then onto the two Filogic routers, whose shapers v3.1.12 had built (14 and 16 s): their
  classes (5 and 15) kept counting and no filter was written, so the new engine's first
  rebuild leaves an old tree as it is. All three routers ran v3.1.13 until v3.1.14.
  A class added and removed on the live MT7621 the same evening: a row for an unused
  address appended, rebuilt, deleted, rebuilt (10 s each), the engine's tc calls logged by a
  pass-through `tc` put ahead in PATH. The add wrote the class, its leaf, the shaper filter
  and one redirect filter per LAN device (two there), and a `qdisc add ... clsact` per LAN
  device that tc refuses because the hook is there; the remove wrote four deletes (the two
  redirect filters, the shaper filter, the class; the leaf goes with it). Through both, the
  other nine classes and leaves kept counting and their 27 filters kept their actions and
  install times; the config file was byte-identical afterwards. The deleted row's `R|`
  lines stayed in `last.vals` at 0 until the next snapshot (a rebuild's snapshot reads the
  rules before they are replaced) and left no record.
- v3.1.12 (2026-11-29): **missing history keys are judged per key, not per
  row.** The build wrote the rows it carried no counter to (`nft-limiter.fresh`), so a row
  unblocked after a snapshot taken while it was blocked (its row key carried by the block's
  drop counter) lost its first interval of passed traffic, and a new address in an existing
  row lost its first interval in the per-address history. The build now lists the keys it
  seeded (`nft-limiter.seeded`, the invariant above), and `_delta_line` counts any other
  missing `R`/`A` key from zero. Since that would book a key's whole total if a snapshot read
  nothing while the counters ran on, `_collect_values` now fails when `nft list` does while
  rules are in force (keys file not empty), and `snapshot` then stores nothing and logs
  "history snapshot skipped" (the next delta covers both intervals); `history`'s live bar is
  left out the same way. A seed awk that fails leaves no seeded file. Tested on synthetic
  snapshots (macOS awk, busybox awk on an MT7621): unblock, a new address after a gap, no seeded file, an empty one, a counter that
  went down, waste with and without a seeded `dn`. Dry build against that router's live config
  with busybox tools: rc 0; 109 seeded keys (31 `R` counting `dn`, 78 `A`), every one but `dn`
  live, every live non-zero `R`/`A` key seeded and no zero one. Dry snapshots there: a failing
  `nft list` left `last.vals` and `fine.log` unchanged and logged once; with no keys file the
  snapshot still ran. Installed the same day on all three routers (install.sh, then `reapply`):
  rule, set and class counts unchanged, both triggers registered, the seeded file written and
  the old fresh file gone, nothing logged. Not yet seen live: an unblock or a new device
  counted in its first interval. Open, older than this: after a firewall reload `R|<row>|d` goes down
  and is a baseline while the tc class counters run on, so that interval's waste is about
  minus what the classes delivered (range sums understate waste; the UI clamps only the sum).
- v3.1.11 (2026-11-28): fixes from an outside review, each checked
  against the code. **The family-switch login could write nft statements**: `hours` checked
  its values with `echo | grep -qE '^HH:MM$'`, which passes a value with a newline when any
  line matches, and the engine pasted the value into `meta hour "..."`. The switch and the
  engine now check hours (and the engine the week's days) with whole-value `case` patterns;
  anything else is logged and read as all day, and `status`/`list` read stored values the same
  way. **Old set elements outlived rebuilds** (see the invariant on sets). **A refused rebuild
  left rows unshaped**: the shaper was rebuilt before `nft -f`, so the old rules tagged for
  classes that were gone; `nft -c` now runs first and tc class failures are logged. **A
  throttle of 0** made a limit nft refuses and a 0kbit class; it is now a block, and LuCI asks
  for more than 0. **Equal hours are all day** everywhere (were a window like
  `"12:00"-"12:00"`), and **an empty hour is 00:00** in the engine as LuCI and the switch show
  it (a start with no end was all day). **`on` goes through procd's `start`**, so a router
  booted with the limiter off gets its triggers (dhcp, config reload) when it is turned on.
  **The iface hotplug waits run in the background**: netifd runs those scripts one at a time,
  so the 5 s sleep held `20-firewall` back on every WAN ifup. **install.sh** no longer says a
  failed kmod install leaves policing: the package depends on them, so its install fails.
  Tested: syntax (`dash -n`, `node --check`), and a four-lens review of the diff. Under dash
  on macOS, and with busybox sh, awk and sed on an MT7621 (25.12.6): the hours and days check
  (newline values, 24:00, equal and empty hours, `*` in week, which no longer globs). On that
  router, the patched switch run from `/tmp`: `list` and `status` on its live config, and
  refusals of a newline hour, equal hours and a bad name before any write (nothing staged).
  Also there: `uci set` stores a value with a newline (scratch `-c`/`-t` directory), and nft
  refuses it inside `meta hour` (`Can't parse trailing input`), so before the fix the switch
  login could fail every rebuild (statement injection itself was not shown). The kernel
  refuses `limit rate over 0` (`Invalid argument`). nft folds `meta hour "12:00"-"12:00"` into
  `meta hour "12:00"`, a single second of the day. In a scratch table, declaring an existing
  interval set, and a dynamic set with a quota element, kept the old elements and the old
  quota size; delete and declare in one transaction replaced both. The v3.1.10 and the patched
  `build_chain` were dry-run against that router's live config (`nft -f` as `nft -c`,
  `/var/run` under `/tmp`, tc and ip stubbed, nft writes blocked, busybox awk and sed). nft
  accepted both. The bodies (counters, quota use and set elements normalized) and the tags were
  identical, and the new transaction also deletes `nftlim_res`/`nftlim_unres`. Live on that
  router after the upgrade (install.sh, 3.1.10 → 3.1.11): rule, set and class counts
  unchanged by the upgrade and by a `reapply` (10 s, of which the `nft -c` is about 0.3 s),
  nothing logged. With procd's registration removed (`ubus call service delete`, the rules
  left in place), `on` registered both triggers again. A temporary static host at a free
  pool address entered `nftlim_res` 17 s after `uci commit dhcp; reload_config` (folded with
  a neighbour into a /31, so a check must use `nft get element`, not the listing) and left it
  10 s after the host was deleted; v3.1.10 would have kept it. Installed the same day on all
  three routers (one MT7621, two Filogic): counts unchanged by the upgrade and a `reapply`,
  both triggers registered. Not yet run: LuCI's `quota_rate` check in a browser, and a stock
  install with busybox's own tools throughout.
  Open from the same review, judged low and not fixed:
  - `nft-limiter-switch` took no lock, and uci stages in the shared `/tmp/.uci`, so two
    switch commands at once could have one `uci commit` carry the other's half-staged change.
    Fixed in v3.1.14: a write command
    now holds `flock` on `/var/lock/nft-limiter-switch.lock` (not the engine's lock file: its
    `reapply` takes that one and would wait on the switch), and refuses with the usual
    `{"error":...,"text":...}` reply when `uci changes nft-limiter` is not empty, before
    staging anything.
  - The switch ACL grants `file.exec` under `read` as under `write`, so a login given only
    `read` can still switch. The README's setup grants both, so only a hand-made read-only
    login is affected.
  - LuCI's global schedule toggle (`gschedule` `cfgvalue` in `nftlimiter/app.js`) still
    treats only 00:00/00:00 as no window; cosmetic, the engine reads a missing flag as on.
  - Invalid hours are logged twice per rebuild for a rule (`_collect_dev` and
    `_emit_device` both call `_time_and_day_expr`).
- v3.1.10 (2026-11-28): **a family switch can no longer change the wrong rule.** `nft-limiter-switch` found its rule by position and wrote by position, so a rule
  deleted or moved above it in LuCI between the read and the write, or before the commit,
  sent `on`/`off`/`hours` to a neighbour (see the invariant on uci names). It now reads the
  config once (`config_load`), finds the rule by its switch name, and on the first write
  gives it a section name of its own with `uci rename` (`sw_<switch name>`, `-` as `_`,
  `_2` and up when taken). The rename still goes by the cfg name, so the rule is read again
  and must carry the new name, else the command stops with "try again"; a neighbour that
  got the name keeps it and nothing else. Every write is then by that name; if the rule is
  deleted between two writes, what was staged is reverted. `status` and `list` write nothing.
  Errors now carry `text` too (`Error: ...`), the key the Shortcut shows, which was empty
  for an error before. Commands, output and ACL otherwise unchanged.
  Tested: `list`, `status` and the error paths, read-only on an MT7621 with its real uci:
  output identical to v3.1.9's, nothing staged. On a Filogic router, both switch scripts
  run unchanged but for `NAME`, the reapply call and a `uci` wrapper (`-c`/`-t` into a
  `mktemp` directory), with its real uci and `/lib/functions.sh`, on a throwaway package of
  five rules; a second save directory standing in for LuCI deleted the first rule right
  before a chosen uci call of the switch. The fix changed the right rule with the delete
  before its write or its commit, stopped with "try again" and changed no option with it
  before the rename or the rename's commit (the neighbour got the name; the retry named the
  rule `sw_kid_1_2`), and with the rule itself deleted between its two writes stopped and
  left nothing staged. v3.1.9, and a write by the cfg name read before the delete, changed
  the neighbour every time. Live, on an MT7621 after the upgrade: `hours` with the rule's
  own hours renamed it `sw_<name>` in place (still `@device[7]`, its nft rules still
  `dev_7`, the neighbours' cfg names unchanged), the rebuild kept every rule, nothing was
  left staged, and rpcd's `uci get` (what LuCI loads) lists it in order with `.anonymous`
  false. Accepted, inferred and not tried: a LuCI page opened before a rule's rename cannot
  save that rule until it is reloaded.
- v3.1.9 (2026-11-27): three faults older than v3.1.8, found while installing it.
  **Sizes above 2 GB under busybox awk.** Five `%d` prints carried numbers that pass 2^31,
  which busybox awk cuts to 2147483647: the history's totals and bars, the quota seeds taken
  from the history (`_quota_used`, `_quota_used_addrs`), and the DHCP pool bounds of the
  `unreserved` target, so a pool in a 192.168 network came out as 127.255.255.255 and the
  target matched nothing of the LAN. A router with gawk as `awk` never showed it. Now `%.0f`.
  **Rule 0 had no fq_codel in shape mode.** Its class `1:1` asked for a leaf with handle
  `1:`, the root's, and tc refused it (`Cannot move an existing qdisc to a different
  parent`, printed at every rebuild and seen only when one runs in a terminal), so the class
  kept its rate but queued in HTB's plain default queue. Leaf handles are now tag + 0x100.
  **`sed: couldn't flush stdout: Broken pipe` during a package upgrade** came from the MAC
  lookup, where `sed` fed `head -n1`: with an address on more than one dhcp host section
  and GNU sed, under apk (which appears to run scripts with SIGPIPE ignored). Harmless; the
  reader is now an awk that reads to the end.
  Tested: the engine's own functions with their callers stubbed (`_unres_lists`,
  `_quota_used`, `_quota_used_addrs`, `history`, `_resolve_mac`), on macOS awk and on an
  MT7621 and a Filogic router with gawk and again with busybox awk and sed forced. v3.1.8
  fails under busybox awk (pool 127.255.255.255, every size 2147483647) and prints the sed
  line under GNU sed; the fix passes all four ways. `_tc_apply` with a stub `tc`: v3.1.8
  asks for `parent 1:1 handle 1:`, the fix for `handle 101:`. On a scratch IFB device on the
  Filogic router (6.12) tc refuses the first with that error and takes the second, and a
  real rebuild there gave rule 0's class its leaf (`fq_codel 101: parent 1:1`, five leaves
  for five classes). Not yet done: a stock install without gawk.
- v3.1.8 (2026-11-26): **a used-up shared quota no longer comes back to life at a
  rebuild.** The carry of a shared quota's use (`_snapshot_counters`, the `Q` lines) took the
  number after `used` and dropped its unit, so a quota of an even number of GB that was used
  up (`used 1953125 kbytes` for 2 GB) was seeded with 1/1024 of that at the next rebuild, and
  the devices it had blocked or throttled were let go until they used the quota again. Any
  other quota had the same fault whenever its count was an exact multiple of 1024 bytes. The
  per-device reader (`_qe_elements`) already applied the unit; both now share `_AWK_SIZE`.
  Tested: the three reader functions cut from the engine, run on sample nft output with a
  stub `nft` (macOS awk, and on an MT7621 and a Filogic router with gawk at the release and
  with busybox awk and sed the day after): v3.1.7 carries
  1953125 for a used-up 2 GB quota, the fix 2000000000. The print rule was read in nftables
  1.1.6, seen on three routers for `over`, and seen for `used` on an MT7621: a quota object
  made in a scratch table with `used` at its size prints `over 1953125 kbytes used 1953125
  kbytes`, from which the v3.1.7 reader takes 1953125 and the fix 2000000000. The report
  limit was read in kernels 6.6 and 6.12. The patched engine then ran one real rebuild on
  that MT7621: its three quotas' use was carried unchanged, the seeds written in bytes.
  Seen on a router on 2026-12-23, with a virtual client's traffic (its entry above): a
  quota used up, across a rebuild.
  Also: **a seed above the quota no longer fails the rebuild.** The seeds were not limited
  to the quota, and the kernel refuses `used` above `over`. With a seed from the history
  (boot, or a start after a stop) in a period in which the quota was used up, no rules
  loaded until a rebuild after that period ended; with a quota lowered below what was used,
  the old rules stayed in force and that apply and every later one failed until the quota's
  reset. Both seeds are now min(used, quota). Tested: the engine's own `_emit_device` with
  its helpers stubbed, eight rows (macOS awk, and gawk then busybox awk on the same two
  routers), the
  statements then given to `nft -c` there (6.12): v3.1.7 writes five seeds above their quota
  and the kernel refuses all five, shared and per-device; the fix writes none and all are
  accepted, values under the quota unchanged. Not reproduced on a router: a boot or a
  lowered quota with the real build. A quota lowered below its use and raised again in the
  same period counts on from the lower figure: the rebuild knows no more than the kernel
  reports, and that is at most the quota.
  Found the same day: `_tc_apply` rebuilt the whole shaper at every rebuild (fixed in
  v3.1.13, the first entry above).

- v3.1.7 (2026-11-12): **quota-only rules** (UCI `quota_only`, LuCI "Quota Only" in the Edit dialog).
  A rule with no block and no speeds normally exempts its targets from everything after it (its
  terminal `accept`), the global limit included; with `quota_only` its pass rules count and carry no
  verdict, so until the quota is used up the next rule, else the global limit, applies. Past the
  quota the throttle (or block) works as for any quota. `coverageMap` no longer calls the rules after
  such a rule "never reached". Checked with a dry build (`nft -c`) against an MT7621's live config.
  Also: **per-device quotas** (`quota_each`): a dynamic set `nftlim_qe_<idx>` whose elements
  carry their own quota (`update @set { ip daddr quota over N bytes }`; kernel and nft 1.1.6 count each
  element and honour a seeded `used`, tested on loopback), plus per-device throttle limit sets
  `nftlim_qel_<idx>_dl|ul`, so a throttle is policed per device even in shape mode. IPv4 only. Seeded from
  the live set's elements across rebuilds (carry `E` lines), else the history's per-address `A` records;
  flushed at the quota rollover; `history` prints them as a third line. And the **`unreserved` target**:
  `nftlim_unres` (the DHCP pools: start/limit of each dhcp section with an interface, not ignored) less
  `nftlim_res` (static hosts' ip, name-only hosts' current lease, the router's own address). `unresync`
  rebuilds only when those lists changed (`/var/run/nft-limiter.unres`); it runs from the dhcp hotplug hook
  and a procd config trigger on dhcp. dnsmasq calls hotplug.d/dhcp only if a script there existed when it
  started, so on a router with none the hook works after dnsmasq's next restart (the rebuild on a dhcp
  config change works at once). Accepted: a firewall reload restores per-device quota use as of the last
  rebuild, as it does for the shared quota objects.
  Also (0c202ed): **waste in shape mode** was d - S, so a row whose downloads pass without a
  class tag (no speed limit: a quota-only rule, or a no-limit rule with a throttle quota, which v3.1.6 had
  too) showed every byte under its quota as waste. Unmarked download passes are now counted apart (`dn`,
  kept in `last.vals`, never in the history) and waste is d - dn - S; the interval in which `dn` first
  appears gets no class waste. Seen on an MT7621's two quota-only rules, whose stored `w` entries were
  removed by hand the same day. Also: **a new row's first interval** was a baseline, so
  what a new rule counted before its first snapshot never reached the history (that
  router's unreserved rule: about 1.2 GB in its quota, missing from its usage). The build now writes the row
  keys it carried nothing to (`/var/run/nft-limiter.fresh`) and `_delta_line` counts their missing
  keys from zero. Tested on synthetic snapshots (macOS awk and busybox) and read-only on that router:
  with no fresh file the delta is identical to before, and a reload there now marks no row fresh.
  A new address in an existing multi-address row is still a baseline for its first interval.

- v3.1.6 (2026-11-07): the faster `history` above (live read in one pass, one test per
  value, only the records in range, closed hours for whole-hour bars, whole-size bars, the
  last bar keeps the minute after `<to>`). Checked side by side against v3.1.5 on three
  routers (an MT7621 and two Filogic), each on a frozen copy of its own history in `/tmp`:
  identical totals for every closed range tried (seven per router), bars that add up to the
  totals, the same live values. MT7621: today 1.2 to 0.6 s, 7 days 3.1 to 1.2 s, this
  period 3.2 to 1.1 s, 45 days 4.5 to 2.7 s, the live read (also every snapshot) 0.9 to 0.3 s.

- v3.1.5 released 2026-10-23: boot enable is the only on/off switch, LuCI's probe sees an
  unloaded chain. The flag migration has run on real upgrades with the flag at 1; the
  flag-0 branch (disable on upgrade) has only run against a scratch config. No open bugs.
- Since v3.1.4: shape mode, waste counter, family switches, stable loader, history that
  survives stop/start and firewall reloads.
- Shape mode is proven on slow MIPS routers (MT7621): ~2.5% CPU at ~41 Mbit/s under load,
  and in daily use since v3.0 (4.7 and 7.4 GB through HTB, load average near 0, checked
  2026-10-12). Shaping
  wastes ≈3× less than policing (measured on real devices).
- Accepted limits, by design, not to fix unless a user asks:
  - Waste for traffic arriving through WireGuard tunnels reads ~0.6% low (per-packet
    overhead not corrected; cosmetic).
  - Quota resets land at the first snapshot after midnight (≤ ~11 min late), since there
    is no cron; history and DST rebuilds ride the ntpd hotplug (`history` takes a
    snapshot itself if none for 15 min).
  - A billing day past the month's end (29-31) falls on the month's last day.
- `contrib/make-shortcut.py` Shortcut works on iOS and macOS (status, menu, change hours).
  An If only offers a text operand when its variable holds Text, so values from "Get
  Dictionary Value" go through a Text action first; the error otherwise is "Please choose a
  value for each parameter in this action". Open the generated file in the Shortcuts
  editor (or press Show on that error) to see which action is incomplete. Times go out
  as ISO 8601 and are cut to HH:MM (a custom "HH:mm" follows the phone's 12-hour setting).
  The time pickers start at the rule's current hours: a Time picker reads its start only
  from `WFAskActionDefaultAnswerTime` holding a Date action's output.
- Ideas not requested yet: days of the week in the family-switch hours; translations
  (`po/templates/nft-limiter.pot` is kept in sync, no languages); "block/allow for N
  minutes" from the Shortcut, deferred: it belongs on the router (a switch command storing
  an override with an absolute end, rendered as an nft rule with `meta time <` so it ends
  on time with no timer, shown in status/LuCI, cleared by the next explicit change), not in
  the Shortcut, which cannot run later to undo it.

## Cloud and web sessions

A session that runs in a cloud sandbox (Claude Code on the web, a scheduled routine, an `ultra`
review) does not load the maintainer's global instructions and cannot reach the lab: no LAN or
tailnet route, no memory notes, no vault. These rules stand in for the global ones there. All
but the branch rule bind local sessions too.

- **No AI attribution** in commit messages, PR bodies or comments: no `Co-Authored-By: Claude`
  trailer, no "Generated with Claude Code" footer. This overrides the harness's own attribution
  reminder.
- **In the cloud, work on a branch and open a draft PR. Never push to `main`, never merge.** The
  maintainer validates on real hardware before anything lands.
- **Sanitize before the first push.** Grep the diff, any new fixtures and the commit messages for
  private and tailnet addresses (`192.168.`, `10.x.x.x`, `172.16-31.`, `100.64-127.`), `.home`,
  `.lan`, `ts.net`, MAC addresses, and anything that looks like a real hostname, domain, SSID or
  person's name. Use `192.0.2.x` / `198.51.100.x`, `aa:bb:cc:dd:ee:NN` and generic names. A
  force-push does not take a leak back: GitHub keeps the old commit reachable.
- **PR bodies and comments: one paragraph per line.** GitHub renders a single newline as a line
  break, so hard-wrapped prose arrives broken mid-sentence.
- **Nothing can be deployed or tested live from the cloud.** Skip deploy steps, and say in the PR
  what still needs checking on a real install.
