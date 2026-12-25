# luci-app-nft-limiter

<p>
<a href="https://github.com/kzaoaai/luci-app-nft-limiter/actions/workflows/build.yml"><img alt="Build" src="https://github.com/kzaoaai/luci-app-nft-limiter/actions/workflows/build.yml/badge.svg"></a>
<a href="https://github.com/kzaoaai/luci-app-nft-limiter/releases"><img alt="GitHub release" src="https://img.shields.io/github/v/release/kzaoaai/luci-app-nft-limiter"></a>
<a href="https://github.com/kzaoaai/luci-app-nft-limiter/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/kzaoaai/luci-app-nft-limiter/total"></a>
<a href="https://openwrt.org"><img alt="OpenWrt" src="https://img.shields.io/badge/OpenWrt-%E2%89%A525.12-ff0000?logo=openwrt&logoColor=white"></a>
</p>

Fast, minimal-CPU per-device bandwidth control for OpenWrt using native **nftables / fw4** rate limiting.

## Features

- **Shaping by default** — each rule's downloads are queued in their own HTB + fq_codel class instead of dropped, so senders slow down rather than having data thrown away. On a set of real devices this cut wasted ISP data from 8.8% to 3.3% of limited downloads (QUIC-heavy phones: 20% → 3%). nftables still does all the matching (targets, schedules, quotas) and only tags packets; untagged and LAN-to-LAN traffic is never touched. Policing (`limit rate over … drop`, lowest CPU) stays available in Settings; uploads are always policed, since dropped uploads never reach the ISP
- **Waste counter** — downloaded data that reached the router but not the device (it still counts against the ISP quota), per rule and per billing period
- **Selectable Interfaces** — Select interface(s) where traffic is shaped (wan, wan2, VPN, etc...)
- **Flexible targets** — single IP, CIDR subnet, IP range (`192.168.1.10-192.168.1.50`), or any mix of them in one rule (multi-select picker with your devices, hostnames and LAN/VLAN subnets); all of a rule's targets share its one limit
- **Unreserved devices** — the target `unreserved` covers every device on the router's DHCP pools that has no reservation (a name-only reservation counts as reserved, by its current lease), kept current as leases come and go; IPv4 only. With a per-device quota it gives, for example, every unknown device its own daily allowance
- **Overlap hints** — an "i" badge on rules that other rules also match, listing them in checking order and highlighting them in the grid
- **Block toggle** — drop a device's WAN traffic outright (both directions), optionally on its schedule
- **IPv6 aware** — a single-IPv4 device with a known MAC is also matched on IPv6 (upload by MAC, download by its learned global addresses), sharing one limit across both families; IPv6 addresses and prefixes work as targets too
- **Usage history** — tiered history kept on the router (≈11-minute detail for 7 days, hourly for 45 days, daily for 13 months; saved to flash daily, at shutdown and when a quota is first used up) with a range picker (today, yesterday, 7 days, this/last billing period, custom), per-rule trends, per-device breakdowns and per-uplink totals to compare with your ISP's counter
- **Quotas** — per-rule data allowance per day or per billing period, then block or throttle; a quota-only rule (no block, no speeds) leaves the device under the global limit or a broader rule until its quota is used up; a rule covering several devices can give each device its own quota (quota per device; the devices' IPv6 traffic then shares one further quota of the same size, since an IPv6 address does not say which device it is)
- **Family switches** — give a rule a switch name and a limited login (e.g. an iOS Shortcut on someone's phone) can see its state, turn its block on or off and change its hours, and nothing else. See *Family switches* below.
- **Time scheduling** — time-of-day and day-of-week windows, both per-rule and for the global default limit
- **Live stats** — current speed per rule, totals that survive rule changes, dropped traffic, a tint on rules that are limiting right now, and a per-device breakdown for subnet/range/multi-device rules and for the global limit (top talkers)
- **Self-healing** — hooks into `firewall4` include so rules survive interface reloads
- **Modern UI** — sortable GridSection with live device picker (hostname + IP from DHCP/ARP)
- **APK + IPK** — CI builds packages for OpenWrt 25.12+ (apk) and 24.10 (ipk); both are supported

## Installation

Script will automatically detect whether your router uses opkg or apk, and select the correct file to install.
Run via SSH on your router:

```sh
wget -qO- https://raw.githubusercontent.com/kzaoaai/luci-app-nft-limiter/main/install.sh | sh
```

Then open **LuCI → Network → NFT Limiter**.

The limiter is on when its service is enabled, and that is the only switch: the Enable/Disable buttons in LuCI, System → Startup, `/etc/init.d/nft-limiter on|off` and a Home Assistant service switch all turn it on or off. (Before v3.1.5 a separate `enabled` option also had to be set; the first start after an upgrade carries its value over and removes it.)

## UCI config reference

```
config nft-limiter
    option period_day 1           # day (1-31) the ISP billing period starts; shorter
                                  # months use their last day
    option hist_months 13         # months of daily history kept (default 13)
    option hist_save  1           # copy history to flash: daily, at shutdown and when
                                  # a quota is first used up (0: RAM only, quotas start
                                  # from zero after a reboot)
    option mode       shape       # downloads: shape (queue, default) | police (drop)
    option burst      2           # burst allowance in seconds of each limit (uploads; downloads when policing)
    option iface     'wan'        # interface(s) to rate-limit (space-separated). Include
                                  # every uplink (failover WAN, VPN tunnels that carry
                                  # policy-routed traffic): traffic leaving through an
                                  # unlisted one skips all limits and blocks
    option glimit    1            # enable the global default (catch-all) limit
    option download  200          # Mbit/s, ONE cap shared by all devices without
                                  # their own rule, not per device (0 = unlimited)
    option upload    100
    option gschedule 0            # restrict the global limit to a window/days
    option timestart 00:00        # global window (only when gschedule = 1)
    option timeend   00:00
    option week      0            # global days, comma-separated (0 = every day)

config device
    option enable    1
    option target    192.168.1.10          # IP, CIDR, IP range, unreserved, or a list of these
                                           # (list target ...), sharing one limit
    option download  40
    option upload    10
    option timestart 08:00
    option timeend   22:00
    option week      1,2,5             # Mon-Tue-Fri (0 = every day)
    option comment   'My Laptop'
    option quota     5                 # GB allowance (optional)
    option quota_period day            # day | period (billing period)
    option quota_action throttle       # block | throttle
    option quota_rate 1                # Mbit/s once used up (throttle)
    option quota_only 1                # no block or speeds: until used up, the next rule or the global limit applies
    option quota_each 1                # several devices: each its own quota and throttle
                                       # (IPv4; their IPv6 shares one quota of the same size)
    option mac       aa:bb:cc:dd:ee:01 # optional; LuCI fills it on save. Enables IPv6 matching
                                       # (otherwise looked up in static DHCP, leases, neighbours)

config device
    option enable    1
    option target    192.168.1.30
    option block     1                 # drop all WAN traffic (download/upload ignored)
    option timestart 00:00
    option timeend   07:00
    option comment   'Overnight cutoff'

config device
    option enable    1
    option target    192.168.1.12-192.168.1.20
    option download  50
    option upload    15
    option timestart 07:00
    option timeend   13:00
    option comment   'Media Devices'

config device
    option enable    1
    option target    192.168.1.16/28
    option download  15
    option upload    15
    option comment   'Guests'
```

## Family switches

Let someone without the router's login turn one rule's block on or off, or change its hours, e.g. from an iOS Shortcut.

1. In the rule's Edit dialog, set **Switch Name** (e.g. `phone`).
2. Create a login that may only run the switch command (the router asks for its password; nothing else is reachable with it from v3.1.18 on: in earlier versions such a login could run any command on the router, so upgrade before you hand one out, and log it out or restart rpcd after the upgrade):

```sh
uci add rpcd login
uci set rpcd.@login[-1].username='family'
printf 'Password: '; stty -echo; read -r p; stty echo; echo
uci set rpcd.@login[-1].password="$(uhttpd -m "$p")"; unset p
uci add_list rpcd.@login[-1].read='luci-app-nft-limiter-switch'
uci add_list rpcd.@login[-1].write='luci-app-nft-limiter-switch'
uci commit rpcd && /etc/init.d/rpcd restart
```

3. The client logs in and runs the command over JSON-RPC (`POST http://<router>/ubus`):

```json
{"jsonrpc":"2.0","id":1,"method":"call","params":["00000000000000000000000000000000","session","login",{"username":"family","password":"<password>"}]}
{"jsonrpc":"2.0","id":2,"method":"call","params":["<ubus_rpc_session>","file","exec",{"command":"/usr/libexec/nft-limiter-switch","params":["status","phone"]}]}
```

`contrib/make-shortcut.py` builds an iOS/macOS Shortcut that does this (status, then block on/off or change hours); see its header for usage and signing.

Commands: `status <name>`, `on <name>`, `off <name>`, `hours <name> <HH:MM> <HH:MM>`, `hours <name> allday`, and `list`. Each prints the rule's state as JSON (`blocked`, `active_now`, `from`, `to`, `allday`, `text`), or `error` and `text` when it changed nothing.

The first change made through a switch gives its rule a section name of its own (`nft-limiter.sw_<name>` in `uci show`), so the switch keeps reaching that rule when rules above it are deleted or moved.

