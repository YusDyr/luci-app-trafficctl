# API Reference

All backend functionality is exposed through the `/usr/sbin/trafficctl` CLI, written in ucode. Up to 1.30.x it was a set of shell scripts, `/usr/libexec/trafficctl/trafficctl-<command>.sh`; from 2.0.0 they are gone, and `trafficctl <command>` takes the same arguments. The LuCI frontend calls them via JSON-RPC through the rpcd plugin at `/usr/share/rpcd/ucode/luci.trafficctl.uc`, a ucode script that rpcd-mod-ucode runs inside rpcd: it handles the settings, their validation, the activity log and the device names itself, and runs `trafficctl <command>` for everything else through rpcd's `file.exec`, as an argument list (no shell) with the caller (`TCTL_VIA`, `TCTL_SRC`, `TCTL_USER`) in the environment. Releases up to 1.30.x shipped it as an exec plugin at `/usr/libexec/rpcd/luci.trafficctl`.

---

## Common Conventions

- **Input validation**: commands that take an address validate it with regex + octet range (0–255, no leading zeros: `010.0.0.1` is refused) via `lib.valid_ip`; `lib.valid_target` additionally accepts a CIDR (prefix length without a leading zero) or `all`.
- **Error format**: `{"ok":false,"msg":"Human-readable error message"}`
- **Success format (actions)**: `{"ok":true,"msg":"Human-readable success message"}`
- **Rate units**: All rate values are in **kbit/s** (kilobits per second).
- **Exit codes**: 0 on success, 1 on input validation failure.
- **Label sanitization**: `block`, `unblock`, `ratelimit` and `shape_add` strip their label to `[a-zA-Z0-9_.-]`.
- **Labels do not identify rules.** A label is recorded in the activity log only. Firewall rule comments are derived from the target (`tctl_block_<slug>`, `rl_ratelimit_<slug>`), so a control created from one surface can be removed from another — a label-derived comment made a block placed in LuCI un-removable from the Telegram bot. Rules written before v1.13.2 still carry such a comment (`tctl_block_tg`, `rl_ratelimit_tg`), shared by every target given that label; `unblock` and `ratelimit` with rate 0 remove one only when it names the exact target (`ip saddr`, and `ip daddr` for a download limit), so other targets keep theirs.
- **`log_file` is constrained** to `/tmp/trafficctl/*` or `/var/log/*`, and `max_lines` to 20–100000. The path is both an append target and a `tail`/rewrite target, so an unconstrained value was an arbitrary root read and truncate.

---

## Address family coverage (IPv6)

Every device here is identified by its IPv4 address, and most enforcement
matches on that address. **IPv6 coverage is partial, and this section is the
complete statement of it** (issue #67).

| Control | IPv4 | IPv6 | Match |
|---|:---:|:---:|---|
| `cut` (all devices) | ✅ | ✅ | `fib daddr . iif oifname` / `oifname` — no address at all |
| `macfilter_add` (WiFi) | ✅ | ✅ | MAC, at association |
| `block` / `unblock` | ✅ | ✅ | `ip saddr` **+** `meta nfproto ipv6 ether saddr <mac>` |
| `ratelimit` — upload | ✅ | ✅ | `ip saddr` **+** `meta protocol ip6 ether saddr <mac>` |
| `ratelimit` — download | ✅ | ✅ | `ip daddr` **+** `meta protocol ip6 ip6 daddr @tctl_v6_<slug>`, a set fed by `ether saddr <mac>` at LAN ingress |
| `shape_add` (tc/HTB) | ✅ | ❌ | `u32 match ip src`/`dst`; the `mirred` redirect into the IFB is itself `protocol ip` |
| `portfw` pause/limit | ✅ | ❌ | `ip daddr` |
| `bytes`, `totals`, `summary`, metrics | ✅ | ❌ | conntrack rows parsed as IPv4 |

**Why MAC and not `ip6 saddr`.** A client's IPv6 addresses are not stable:
SLAAC with privacy extensions gives it several at once and rotates them on a
timer. A rule written against one stops matching when it rotates, silently —
the same bypass as having no rule, reached more slowly. A MAC does not rotate.

**Where a MAC is not usable.**

- **Download** is not matched on the MAC directly. On the LAN egress hook the
  outgoing L2 header does not exist yet — the destination MAC a packet carries
  there is the previous hop's — so `ether daddr` is not the client. It is
  matched on the client's addresses, `ip6 daddr @tctl_v6_<slug>`, and the set
  is filled by the data path rather than from a neighbour-table snapshot: at LAN
  ingress, where the frame is still the client's own, the `_v6` rule
  `meta protocol ip6 ether saddr <mac> ip6 saddr != fe80::/10 update
  @tctl_v6_<slug> { ip6 saddr }` adds each source address with a one-hour
  timeout (`flags dynamic,timeout`) that every packet renews. A rotated privacy
  address is in the set from its first packet and the old one ages out, so the
  set cannot go stale. Not covered: download that no packet from the client ever
  preceded (unsolicited inbound), which for TCP does not exist. The feed rule
  sits before the upload policer, so a packet that policer drops still renews
  its address. If the set cannot be created, neither rule is installed and the
  reply says so.
- **A client with no DHCP lease and no neighbour entry** (`extra_subnets`, a
  static route, anything behind a downstream router) has no MAC visible to this
  router. `net.lookup_mac` **fails** rather than guessing; the IPv4 rules are
  applied unchanged and the reply carries `"ipv6":false` plus an explicit
  *"IPv4 only: no MAC known…"* in `msg`. Installing nothing and reporting
  success is the failure this issue was about.
- **A downstream router** is excluded even when its MAC *is* known
  (`net.ip_is_nexthop`): its MAC is the source of every packet it forwards, so
  a MAC-keyed rule would hit every client behind it. Reported the same way,
  naming the reason.

**The IPv6 scope expression differs by family.** The block lives in `inet fw4
forward` and uses `meta nfproto ipv6`. The limiter's chains are in the **netdev**
family, where nft rejects that outright — *"meta nfproto is only useful in the
inet family"* — so those rules use `meta protocol ip6`. Same intent; using the
wrong one does not under-match quietly, the rule fails to load. Scoping at all
is required: an unscoped `ether saddr` rule would match a dual-stack client's
IPv4 as well and police it twice, halving the ceiling it was given.

**Comment suffixes.** The v6 rules carry no address, so their comment is the
only handle on them: `tctl_block_<slug>_mac` for a block, and
`rl_ratelimit_<slug>_ul6` (upload), `_dl6` (download) and `_v6` (the set feed)
for a limit. The set `tctl_v6_<slug>` is deleted after those rules, since nft
refuses to delete a set that a rule still references. Removal matches comments **in
full, closing quote included** — `_ul` is a prefix of `_ul6` and `<slug>` of a
longer slug, so a substring match would delete another device's rules (this
already happened once: unblocking `192.168.1.1` removed `192.168.1.10`'s rule).

---

## rpcd Methods

The frontend calls these via `rpc.declare()`:

Every method is listed here. The ACL group is `luci-app-trafficctl`
(`/usr/share/rpcd/acl.d/luci-app-trafficctl.json`): read-only methods sit under
`read`, everything that changes state under `write`. `activity_log` is a **write**
method because it returns the contents of the configured log file.

"Script" is what `trafficctl <command>` runs; "(in plugin)" methods run inside the plugin.

| Method | Script | Params | ACL |
|--------|--------|--------|-----|
| `summary` | `trafficctl summary` (ucode) | (none) | read |
| `device` | `trafficctl device` (ucode) | `ip`, `proto` | read |
| `bytes` | `trafficctl totals` (ucode) | (none) | read |
| `ifaces` | `trafficctl ifaces` (ucode) | (none) | read |
| `rdns` | `trafficctl rdns` (ucode) | `ip` | read |
| `ratelimit_stats` | `trafficctl ratelimit-stats` (ucode) | (none) | read |
| `subnets` | `trafficctl subnets` (ucode) | (none) | read |
| `shape_stats` | `trafficctl shape-stats` (ucode) | (none) | read |
| `shape_status` | `trafficctl shape status` (ucode) | `ip` | read |
| `names_list` | (in plugin) | (none) | read |
| `portfw_list` | `trafficctl portfw list` (ucode) | (none) | read |
| `rules_list` | `trafficctl rules list` (ucode) | (none) | read |
| `netify_status` | `trafficctl netify status` (ucode) | (none) | read |
| `netify_list` | `trafficctl netify list` (ucode) | (none) | read |
| `config_get` | (in plugin) | (none) — returns `enabled`, `default_mode`, `offload_mode`, `nss`, `sw`, `hw`, `poll_interval`, `avg_window`. `nss` is the Qualcomm ECM state from its debugfs knobs: `absent`, `stopped`, `active` (a missing knob counts as active), or `unknown` when a knob is there but cannot be read (debugfs under kernel lockdown); the Settings warning shows only for `active` | read |
| `telegram_config_get` | (in plugin) | (none) — `bot_token` is masked as `***`; `bot_running` comes from procd (`ubus call service list`) | read |
| `logging_config_get` | (in plugin) | (none) | read |
| `newdevice_config_get` | (in plugin) | (none) — returns `enabled`, `limit_kbit`, `limit_mode`, plus `seeded` and `seen_count` describing the seen-MAC ledger | read |
| `version` | (in plugin) | (none) — the installed `luci-app-trafficctl` version, read from the opkg status file or the apk database; `dev` when neither lists it | read |
| `cut_status` | `trafficctl cut status` (ucode) | (none) | **write** — see below |
| `cut_set` | `trafficctl cut engage`/`release` (ucode) | `active` (bool), `duration` (seconds, `0` = indefinite), `persist` (bool) | write |
| `block` | `trafficctl block` (ucode) | `ip`, `label` | write |
| `unblock` | `trafficctl unblock` (ucode) | `ip`, `label` | write |
| `ratelimit` | `trafficctl ratelimit` (ucode) | `ip` (host, CIDR or `all`), `rate_kbit`, `label`, `mode` (`each`\|`shared`) | write |
| `shape_add` | `trafficctl shape add` (ucode) | `ip`, `rate_kbit`, `label`, `rate_kbit_up` | write |
| `shape_remove` | `trafficctl shape remove` (ucode) | `ip`, `label` | write |
| `macfilter_add` | `trafficctl macfilter-add` (ucode) | `ip` | write |
| `macfilter_remove` | `trafficctl macfilter-remove` (ucode) | `ip` or `mac` (`mac` wins when both are sent) | write |
| `name_set` | (in plugin) | `ip`, `name` (empty `name` clears the alias) | write |
| `name_clear` | (in plugin) | `ip` | write |
| `portfw_ctl` | `trafficctl portfw` (ucode) | `action`, `scope`, `proto`, `ip`, `port`, `rate_kbit` | write |
| `netify_collect` | `trafficctl netify collect` (ucode) | `secs` (1–30, default 3) | write |
| `config_set` | (in plugin) | `enabled`, `default_mode`, `sw`, `hw`, `poll_interval`, `avg_window` (all optional) | write |
| `telegram_config_set` | (in plugin) | `enabled`, `bot_token`, `chat_id`, `poll_interval`, `notify_new_device`, `notify_known_device`, `control_enabled`, `notify_template`, `btn_block_inet`, `btn_block_wifi`, `btn_limiter`, `btn_shaper` | write |
| `telegram_test` | `trafficctl telegram-test` (ucode) | `bot_token`, `chat_id`, `message` — the token goes to the plugin's wrapping shell on stdin, which exports it as `TCTL_TG_TOKEN` for the command; it is never in an argument list | write |
| `notify_config_get` | (in plugin) | (none) — the Notifications tab: `enabled`, `scan`, `scan_interval`, `scan_wanted`, `events`, `types`, `msmtp`, `hotplug_scripts`, `bot_token_set`, `bot_chat_id`, `senders` (secrets as `***` plus `<option>_set`) | read |
| `notify_config_set` | (in plugin) | `sender` (a type or a section name; empty = the global options), `enabled`, `events`, `scan`, `scan_interval`, and the sender's own options (see [Notifications](#notifications)) | write |
| `notify_test` | `trafficctl notify test` (ucode) | `sender` | write |
| `logging_config_set` | (in plugin) | `enabled`, `log_file`, `max_lines`, `syslog`, `log_blocks`, `log_ratelimits`, `log_shapes`, `log_telegram`, `log_config`, `persist_rules` (stored as `main.persist_rules`) | write |
| `newdevice_config_set` | (in plugin) | `enabled`, `limit_kbit`, `limit_mode` (`limiter`\|`shaper`) | write |
| `activity_log` | (in plugin) | `lines` (default 50, capped at 1000) | write |

`notify_config_set` runs `trafficctl notify migrate` first, validates every
value before it writes any, refuses to switch on a sender that lacks what it
needs (`telegram needs a bot token and a chat id`, `mail needs msmtp`, ...),
then commits, enables `/etc/init.d/trafficctl-notify` and restarts it. Since
1.31 `telegram_config_get` reads `notify_new_device`, `notify_known_device` and
`notify_template` back from the `notify_telegram` sender once it exists, and
`telegram_config_set` writes them there.

`telegram_config_set` keeps `/etc/init.d/trafficctl-telegram` enabled in rc.d
while `telegram.enabled` is 1 and disabled while it is 0, then reloads the bot.
Boot starts only what rc.d enables, so a reload alone left a bot switched on
from the UI running until the next reboot. The package postinst applies the same
rule on install and upgrade, for the bot and for `history.enabled`.

Setting `newdevice.enabled` to true seeds the seen-MAC ledger
(`/etc/trafficctl/seen_macs`) from the current DHCP leases and neighbour table, so
switching the feature on does not classify the devices already on the network as
new. The ledger is authoritative: the hotplug hook applies nothing at all on a run
that finds no ledger, because a missing one cannot distinguish "new device" from
"router has not noticed this device yet".

`poll_interval` and `avg_window` are the dashboard defaults for a browser that
has not chosen its own; the Poll and Window chips still override them per
browser. Both are bounded: `poll_interval` is 0 (polling off) or 1–300 seconds,
`avg_window` is 2–3600. The bounds are not cosmetic — `avg_window / poll_interval`
is how many samples every open browser keeps *per device*, and each poll costs
the router a conntrack read.

`port` accepts a single port or a `lo-hi` range.

`history_config_set` takes a `dir` below `/etc/trafficctl`, `/mnt`, `/media`,
`/srv` or `/tmp`, at least one level down, and every component a name: no
empty, `.` or `..` component. `/mnt/.` or `/mnt//` would otherwise pass the
prefix check and make a mount root the store, whose prune deletes inside it.
The keeper's own check (`trafficctl history validate-dir`, `history.uc`)
applies to the stored value, which `uci` can set past the plugin: it refuses
`..`, quoting characters and any path that names a bare root once `//` and
`/./` fold away (`/mnt/.`, `/mnt/./`), and accepts `/mnt//x` and `/mnt/./x`,
as v1.30.0 did. A refused value falls back to `/etc/trafficctl/history`.
The check is on the path as written: a symlink in it is not resolved, so a
store dir that is a symlink is written through, and prune deletes period
files wherever it points. `prune` deletes only files named like a period
(`2026-11.tsv`, `2026-11-11.tsv`, `2026-W46.tsv` and their `.if.tsv`).

**Failures.** A setter whose commit fails (a read-only or full overlay)
replies `{"ok":false,"msg":"could not save the trafficctl settings"}` (or
`firewall`), logs nothing and leaves nothing staged in `/tmp/.uci`; `cut_set`
then engages nothing.

**Types.** rpcd checks every call against the types the plugin declares
(`ubus -v list luci.trafficctl`) before the method runs: a string for an int,
a string for a bool, a double, a `null`, an argument the method does not
declare, or an int beyond 32 bits fails the whole call with `Invalid argument`
(ubus status 2), and an unknown method with `Method not found`. The exec plugin
of 1.30.x read the raw JSON and answered those with `ok:false` or coerced
them. Leave an argument out to leave it unchanged (the views pass
`undefined`, which LuCI drops, never `null`).

**Delegated commands** run through rpcd's `file.exec`, as a deferred reply:
rpcd keeps serving other calls meanwhile. When a command is still running
after 60 s (`TCTL_CLI_TIMEOUT_MS`, at most 110 s) the plugin stops waiting and
replies `{"ok":false,"msg":"trafficctl <command> did not finish within 60 s"}`.
That does not stop the command: it runs on until rpcd's exec timeout
(`rpcd -t`, 120 s by default), where rpcd kills it. A write can therefore still
complete after the timeout reply: read the state back before repeating it.
rpcd also gives the plugin's own call that exec timeout: with a `-t` shorter
than the plugin's limit the caller gets `Request timed out` (status 7) instead.
Only the CLI process is killed: on 22.03 nothing can give it a process group of its own
(busybox has no `setsid`, ash no job control without a terminal), so what it
started runs to its end. `file.exec` takes at most 256 KiB of output: a longer
reply is `{"ok":false,"msg":"trafficctl <command> printed more than rpcd takes
(256 KiB)"}`, and `device` caps its connection list below that (see `device`).
A method that answers `{"result": ...}` keeps that key on an error
(`{"result":null,"ok":false,"msg":...}`), an internal one included.

The plugin asks rpcd's session for the login name, for the activity log, only
on the `write` methods; the `read` methods are the dashboard's polls. The
lookup is a deferred call too: rpcd serves its own session object, and a
plugin that waited on it in process would wait on itself. The plugin and the
trafficctl modules it imports are loaded once, when rpcd starts: installing or
upgrading either package restarts rpcd.

---

## Query Commands

`trafficctl --version` (or `version`) prints `trafficctl <release>` as plain
text, not JSON.

`/usr/sbin/trafficctl
subnets|names|rdns|rdns-refresh|ifaces|bytes|totals|ratelimit-stats|shape-stats|rules|summary|device|metrics|netify`
takes the arguments of v1.30's `/usr/libexec/trafficctl/trafficctl-<command>.sh`
and prints the same bytes (differences listed under each command). Those
scripts are gone from 2.0.0. The metrics CGI (`/www/cgi-bin/trafficctl-metrics`)
checks the token, then execs `trafficctl metrics`. `bytes-nft` is gone too (see
`trafficctl bytes` below). The byte commands print their arrays
sorted by address, where the shell printed awk hash order.

### trafficctl summary

Returns a summary of all active LAN devices with traffic control status and connection type.

**Arguments:** None

**Output:** JSON array of device objects.

```json
[
  {
    "ip": "192.168.0.111",
    "name": "MacBookPro",
    "mac": "06:2b:92:a8:bd:8c",
    "conn_type": "5G",
    "conns": 42,
    "total": 1958278,
    "tcp": 1900000,
    "udp": 58278,
    "blocked": false,
    "block_bytes": 0,
    "wifi_blocked": false,
    "wifi_block_pending": false,
    "rate_limit_kbit": 0,
    "rate_limit_kbit_up": 0,
    "shape_kbit": 10000,
    "shape_kbit_up": 2000
  }
]
```

**Fields:**

| Field | Type | Description |
|-------|------|-------------|
| `ip` | string | Device LAN IP address |
| `name` | string | Hostname from DHCP lease, or `*` if unknown |
| `mac` | string | MAC address (lowercase), empty if not resolved |
| `conn_type` | string | `"2.4G"`, `"5G"`, `"6G"`, `"lan2"`, `"lan3"`, `"lan4"`, or `"ethernet"` |
| `conns` | number | Active connection count (unique dst IPs) |
| `total` | number | Total bytes in conntrack (reply direction = download) |
| `tcp` | number | TCP bytes |
| `udp` | number | UDP bytes |
| `blocked` | boolean | Whether internet is blocked |
| `block_bytes` | number | Bytes matched by the block rule (cumulative) |
| `wifi_blocked` | boolean | Whether MAC is in WiFi deny list |
| `wifi_block_pending` | boolean | MAC is on a WiFi deny list **and the device is associated on a radio right now**, so the running hostapd ACL does not carry the block. A device in this state is not blocked, however the deny list reads |
| `rate_limit_kbit` | number | Active policer rate in kbit/s (0 = not limited). The download ceiling |
| `rate_limit_kbit_up` | number | The policer's upload ceiling in kbit/s, read from its own rule. Equal to `rate_limit_kbit` for a symmetric limit, different for a split one, 0 if there is no upload rule |
| `shape_kbit` | number | Active shaper rate in kbit/s (0 = not shaped). The download class on the LAN device |
| `shape_kbit_up` | number | The shaper's upload ceiling in kbit/s: the class with the same classid on the IFB device. 0 with `shape_kbit` set means upload is not shaped (no `kmod-ifb`) |

---

### trafficctl device

Returns detailed connection information for a single device.

**Arguments:**

| Position | Required | Description |
|----------|----------|-------------|
| 1 | Yes | IPv4 address |
| 2 | No | Protocol filter: `tcp`, `udp`, or `all` (default: `all`) |

**Output:**

```json
{
  "ip": "192.168.0.111",
  "name": "MacBookPro",
  "mac": "06:2b:92:a8:bd:8c",
  "conn_type": "5G",
  "timestamp": 1779742529,
  "blocked": false,
  "block_packets": 0,
  "block_bytes": 0,
  "wifi_blocked": false,
  "wifi_block_pending": false,
  "wifi_filter": "full",
  "shaping": "full",
  "total": 101,
  "protocols": {"tcp": 91, "udp": 10, "other": 0},
  "tcp_states": {"established": 22, "time_wait": 3, "syn_sent": 63, "close_wait": 0},
  "connections": [
    {
      "proto": "tcp",
      "dst": "140.82.121.3",
      "host": "",
      "port": 443,
      "service": "https",
      "bytes": 17261,
      "state": "ESTABLISHED",
      "oif": "wan2",
      "oif_dev": "eth2"
    }
  ],
  "rate_limit_kbit": 0,
  "rate_limit_kbit_up": 0,
  "shape_kbit": 10000,
  "shape_kbit_up": 2000
}
```

`wifi_filter` says what a WiFi block can do on this router, router-wide:
`"full"` (hostapd_cli is installed, blocks go into the running ACL),
`"temporary"` (WiFi exists but `hostapd-utils`, from `trafficctl-wifi`, is not installed,
so a block is a timed hostapd ban over ubus and `macfilter_add` reports
`"enforcement":"ban"`), or `"none"` (no wifi-iface in uci, e.g. a wired-only
build; `macfilter_add` answers `"no wifi interfaces found"`). The LuCI view
hides the WiFi block button for `"none"` and marks it for `"temporary"`.

`shaping` says what the shaper can do on this router, router-wide:
`"full"` (tc, the HTB qdisc and kmod-ifb: both directions), `"download"`
(no kmod-ifb: download only), `"nohtb"` (tc but no HTB qdisc, from
`kmod-sched-core`; `shape_add` fails and names the package) or `"none"` (no
tc; `shape_add` answers `traffic shaping needs tc, which is not installed:
install trafficctl-shaper`). `trafficctl-shaper` brings all three. The LuCI
view hides the Shaper mode for `"none"` unless the device still has a shape,
and puts the reason on the Shaper button otherwise.

Each connection's `oif` is the egress interface, resolved via
`ip route get <dst> mark <mark>` from the connection's conntrack fwmark. It is
only populated for **policy-routed** connections (a non-zero connmark, e.g.
mwan3, which restores the routing mark). For connections with mark `0` (plain
single-WAN, or policy-routing that doesn't restore the connmark such as podkop)
`oif` is empty. The LuCI connections table exposes it as an optional, hidden-by-default
"Iface" column.

`oif` is the **uci interface name** (`wan2`, `Finland`) — what the user called the
network — and `oif_dev` is the kernel device the route resolved to (`eth2`, `awg3`).
The name comes from the role map `trafficctl ifaces` memoizes in
`/tmp/trafficctl_ifroles`; a device with no uci interface gets its device name in
both fields. The table shows the device next to the name only when they differ.

---

### trafficctl bytes

Returns raw byte counters for bandwidth speed calculation. These are a *sample*,
not a lifetime total — see `trafficctl totals` below.

**Arguments:** None

**Output:**

```json
[
  {"ip": "192.168.0.111", "bytes_in": 456789012, "bytes_out": 12345678,
   "bytes_tcp": 460000000, "bytes_udp": 9134690, "src": "ct"}
]
```

| Field | Type | Description |
|-------|------|-------------|
| `ip` | string | Device IP |
| `bytes_in` | number | Bytes received (download = conntrack reply direction) |
| `bytes_out` | number | Bytes sent (upload = conntrack original direction) |
| `bytes_tcp` | number | TCP bytes, both directions |
| `bytes_udp` | number | UDP bytes, both directions |
| `src` | string | Always `ct` (conntrack). Releases up to 1.30.x could also report `nft` |
| `degraded` | bool | `true` when these counters are **frozen** for offloaded flows — see below |

`degraded` is about *trust*; `src` is about *magnitude*. They are separate
fields because conntrack counters are continuous across a change in trust, so
folding the two together would make a trust change look like a source change
and throw away a real delta.

`degraded` is `true` when the router has **uncountered** flow offload (plain
`hardware` or `software`: fw4 on OpenWrt 22.03, or a custom flowtable declared
without `counter`). The counters then stop moving for every offloaded flow while
traffic continues, so any total built from them is a lower bound that stalls.
Consumers must refuse to present it as a total. The first such sample per
offload mode also logs a warning to syslog (tag `trafficctl`) that says to
disable flow offloading or upgrade to 23.05 or later.

The sample always comes from conntrack. With a counter-flagged flowtable (fw4
from 23.05 on, modes `software-counter` and `hardware-counter`) offloaded byte
counts are synced back to conntrack, so it stays accurate. Without the flag
nothing else can count offloaded packets: the flowtable hooks netdev ingress,
so they never reach an inet forward chain at any priority, and counting
downloads where they leave the router would need a netdev egress hook (kernel
5.16+). Releases up to 1.30.x tried nftables counter maps on a forward chain
at priority `-200` (`trafficctl bytes-nft`); no OpenWrt kernel accepted their
map type, offloaded packets would have bypassed the chain anyway, and the path
was removed.

Counters are 64-bit integers end to end: a value past 2^53 comes out exact.

`-1` in a protocol field means "not measurable", never "zero". A consumer that
renders it as 0 is claiming the device sent no TCP at all. A sample from
conntrack always has the split; `-1` comes from `totals` (below).

---

### trafficctl totals

Wraps `trafficctl bytes` with a **monotonic per-device accumulator** — the
lifetime totals behind both the LuCI Bytes / TCP / UDP columns and the
`trafficctl_device_bytes_total` metric. Neither raw source is a lifetime total:
conntrack reports only flows that still exist (so a device's number collapses
when they expire — [#26](https://github.com/YusDyr/luci-app-trafficctl/issues/26)).

**Arguments:** `--all` (optional) — also emit devices that have left the sample
but still carry a total. Used by the exporter so a Prometheus series does not
vanish and reappear every time an idle device's last flow expires.

**Output:** the `trafficctl bytes` array, extended per element:

```json
[
  {"ip": "192.168.0.111", "bytes_in": 456789012, "bytes_out": 12345678,
   "bytes_tcp": 460000000, "bytes_udp": 9134690, "src": "ct",
   "bytes_in_total": 8123456789, "bytes_out_total": 91234567,
   "bytes_tcp_total": 8100000000, "bytes_udp_total": 114691346,
   "total_since": 1789000000, "live": true}
]
```

| Field | Type | Description |
|-------|------|-------------|
| `bytes_in_total` | number | Lifetime bytes received |
| `bytes_out_total` | number | Lifetime bytes sent |
| `bytes_tcp_total` | number | Lifetime TCP bytes, or `-1` without a protocol baseline (a state line from before the split, or from 1.30.x on its nft maps) |
| `bytes_udp_total` | number | Lifetime UDP bytes, or `-1` likewise |
| `total_since` | number | Unix time accumulation began for this device |
| `live` | bool | Whether the device was in this sample (always `true` without `--all`) |

When `live` is `false` (only reachable under `--all`) the device was not in this
sample, so there is no current reading: `bytes_in`, `bytes_out`, `bytes_tcp` and
`bytes_udp` are all `-1`. The `*_total` fields are unaffected — those are
accumulated history and stay exact.

**Semantics worth knowing before you build on it:**

- **Only positive movement counts.** A drop in the raw counter means flows
  expired; their bytes were accumulated while they lived, so the drop rebaselines
  and adds nothing.
- **A source switch rebaselines.** The source is stored per device and a
  change starts a fresh baseline. The sampler only reads conntrack now, but a
  state file written by 1.30.x can record `nft` (counter maps, cumulative since
  their table was built, a magnitude unrelated to conntrack): the first sample
  after the upgrade rebaselines that device instead of adding the difference.
- **Totals reset on reboot.** The store is `/tmp/trafficctl_totals.state`, i.e.
  tmpfs. Deliberate: it is rewritten on every LuCI poll (2–10 s) and every
  scrape, and that write volume into flash would wear the router out. Surviving
  a reboot would mean a much coarser periodic flush into `/etc/trafficctl`
  (kept across sysupgrade by `lib/upgrade/keep.d`).
- **Totals advance only while something samples.** The LuCI page polling, or a
  Prometheus scrape, is what drives accumulation. With the page closed and no
  scraper configured, the counters stand still. There is no background tick.
- **Concurrent samplers are serialised** with an atomic `mkdir` lock, so a LuCI
  poll and a scrape landing together cannot discard one another's delta. The
  lock is `/tmp/trafficctl_totals.lock.d`, an empty directory, as the 1.30.x
  shell writer held it: either writer takes it over from the other after about
  3 s, so an upgrade or a downgrade with a sampler running loses nothing. A
  holder that does not let go is waited for about 3 s; then the sample is
  accumulated anyway. The lock is released on an error inside the locked
  section too.
- **A failed sample is an empty one**, as the shell's empty pipe was: nothing
  is accumulated, and `totals --all` still lists every stored device with
  `live: false`, so no Prometheus series vanishes for that scrape.
- **The store format is the shell's**, one line per device:
  `ip rx_acc tx_acc rx_last tx_last seen tcp_acc udp_acc tcp_last udp_last src
  since degraded`. Lines of 5, 6, 10 and 12 fields from older versions load
  too, and 1.30.x reads what this one writes.
- **`degraded` is sticky per device.** A total accumulated from frozen counters
  stays understated for the rest of its life, so one tainted sample marks it
  until the counter resets. Clearing the flag as soon as a later sample looked
  healthy would re-present that same understated number as trustworthy. The
  exporter surfaces it as `trafficctl_device_bytes_degraded`, and the LuCI
  columns show `⚠` instead of a number — a counter that silently stalls reads
  as an idle device, which is how this failure hides.

---

### trafficctl ifaces

Returns per-interface byte counters from `/proc/net/dev`, with a role map, for
the global (bmon-style) overview. Rates are **not** computed here — the frontend
diffs two samples the same way it does for `trafficctl bytes`, so the command
is stateless and one sample is cheap.

**Arguments:** None

**Output:**

```json
[
  {"dev":"eth1","label":"wan","role":"wan","tunnel":false,"primary":true,
   "defroute":false,"enslaved":false,"up":true,"rx_bytes":5368709120,"tx_bytes":1234567890}
]
```

| Field | Type | Description |
|-------|------|-------------|
| `dev` | string | Kernel device name |
| `label` | string | uci/ubus interface name for that L3 device, or `dev` if it has none. Several interfaces routinely share one `l3_device` (`wan`, `wan6` and `wan6_alias0` on a dual-stack uplink); the plain name wins over a v6 or alias name, ties breaking on length then lexically, so the choice never depends on ubus dump order |
| `role` | string | `wan`, `lan`, `vpn` or `other` |
| `tunnel` | bool | Device name matches a tunnel pattern (WireGuard, AmneziaWG, GRE, …). `ppp*` is deliberately excluded — `pppoe-wan` is an uplink, not a VPN |
| `primary` | bool | The one interface the overview graphs. Exactly one per response |
| `defroute` | bool | Currently carries a v4 or v6 default route |
| `enslaved` | bool | Device is a bridge port (`/sys/class/net/<dev>/master` exists). Its bytes are also counted by its bridge, so it is forced to role `other` and the UI collapses it |
| `up` | bool | `operstate` is `up` or `unknown` |
| `rx_bytes` | number | Bytes received **by the interface** since boot |
| `tx_bytes` | number | Bytes sent **by the interface** since boot |

`rx`/`tx` are interface-relative, not client-relative: on the WAN `rx` is your
download, on `br-lan` `rx` is what the LAN sent upstream. Counters are 64-bit
and routinely exceed 2 GiB, so they are formatted with `%.0f` — never `%d`,
which busybox awk evaluates through a 32-bit int (see `tests/test_byte_overflow.sh`).

**Role rules**, in priority order — the ordering is what keeps a full-tunnel
router correct:

0. A bridge port is `other`, whatever else it looks like. `lan2`, `lan3` and
   `phy0-ap0` are ports of `br-lan` and report the very same bytes the bridge
   reports; naming cannot tell them apart from top-level devices, so
   enslavement is read from `/sys/class/net/<dev>/master`.
1. A device trafficctl already monitors as a LAN (`net.lan_devices`) is `lan`.
2. A tunnel-named device is `vpn`, **even when it holds the default route**.
   On a WireGuard/AmneziaWG full-tunnel setup the default route is via `awg0`
   while the physical uplink still carries every byte encapsulated; calling the
   tunnel "the WAN" would hide the real uplink under `other` and count the same
   traffic twice in any WAN total. `defroute` records who actually holds the route.
3. The uci network named `wan`/`wan6`, or any other default-route device, is `wan`.
4. Everything else is `other` (bridge ports, ifb mirrors, dummy devices).
5. If that leaves no `wan` at all — a router whose only default route is a
   tunnel and which has no uci `wan` — the route holder is promoted, so the
   overview always has something to graph.

`primary` picks the uci `wan` first, then a default-route WAN, then the first
WAN. Multi-WAN responses are **not** summed by the frontend: on a failover pair
that double-counts, and on two independent uplinks the sum describes neither
link (see issue #28).

**Caching:** the role map is the expensive part (`net.lan_subnets` asks ubus
and uci about every network), so it is memoized in `/tmp/trafficctl_ifroles` with a 60 s TTL and the
poll path reads only `/proc/net/dev` plus that file. An interface missing from a
still-fresh cache triggers one rebuild and a re-emit inside the same invocation,
so a tunnel coming up is classified on the next poll rather than up to a minute
later. Overridable for testing via `TCTL_IFROLE_CACHE`, `TCTL_IFROLE_TTL`,
`TCTL_PROC_NET_DEV` and `TCTL_SYSFS_NET`.

---

### trafficctl ratelimit-stats

`trafficctl ratelimit-stats`. Returns drop counters from the nftables
rate-limiter.

**Arguments:** None

**Output:**

```json
[
  {"ip": "192.168.0.100", "mode": "shared", "rate_kbit": 5000, "packets": 1423, "bytes": 2134567},
  {"ip": "192.168.20.0/24", "mode": "each", "rate_kbit": 5000, "packets": 88, "bytes": 12000}
]
```

`ip` is the limit's target, so it may be a CIDR block rather than a host, and
`mode` is the bucket layout (`each`/`shared`) read back from the live rule — an
nft meter keyed on the address is what makes a bucket per-device. The rules are
read from `nft -j list table netdev tm_ratelimit`; of the expressions only
matches, limits, meters, counters and the verdict are read, so the meter's
name does not matter (`tctl_m_<slug>_<chain>` since 1.30.5, one per target
before). nftables 1.1 (OpenWrt 25.12) lists a meter as a named set the rule
adds to; the v1.30.0 shell reader looked for the word `meter` and reported
those limits as `shared`, the CLI reports `each`. `pass_packets`/`pass_bytes`
are always 0, as before.

One entry per target: the download rule is installed on every LAN device's
egress chain, so a router with several bridges holds several copies of the same
limit, and their counters are summed here. Only the copy on the device the
target sits behind ever matches.

Returns `[]` if no rate limits are active.

---

### trafficctl shape-stats

`trafficctl shape-stats`. Returns tc/HTB class statistics for all shaped
devices, read from the text of `tc -s class show` and `tc -s qdisc show` (one
call each) on the LAN device: iproute2 5.15 (OpenWrt 22.03) prints `tc -j
class` as text, and its JSON qdisc stats give the fq_codel target in kernel
microseconds (4999 for `5ms`). Classes are mapped to addresses through
`shapes.json`, parsed as JSON. The shell reader printed a class listed before
the root or default class twice; the CLI prints it once.

**Arguments:** None

**Output:**

```json
[
  {"ip": "192.168.0.111", "rate_kbit": 10000, "bytes": 45678901, "packets": 32456, "backlog": 4096}
]
```

Returns `[]` if tc is not installed or no HTB qdisc exists. All 15 fields:
`ip`, `rate_kbit`, `bytes`, `packets`, `backlog`, `drops`, `overlimits`,
`requeues`, `lended`, `borrowed`, `ecn_mark`, `new_flows`, `old_flows`
(always 0: iproute2 prints `new_flows_len`), `target_us`, `memory_used`.

---

### trafficctl rdns

Reverse DNS lookup for a single IP. Used by the Telegram bot and the rpcd `rdns` ubus
method. The LuCI frontend uses `network.rrdns.lookup` directly for batch resolution.

**Arguments:** `<ip>`

**Output:**

```json
{"ip": "140.82.121.3", "host": "lb-140-82-121-3-iad.github.com"}
```

Uses `ubus call network.rrdns lookup` (rpcd-mod-rrdns, ships with rpcd) with BusyBox
`nslookup` as a fallback. No `bind-dig` required.

---

### trafficctl rules

`trafficctl rules [list]`. Every restriction the app holds, whether or not the device is online: internet
blocks, speed limits (subnets and `all` included), shapes and WiFi deny-list
entries. This feeds the **Rules** tab. The device table is built from live
conntrack entries, so a device that goes offline drops out of it while its
restrictions keep applying.

**Arguments:** `list` (the default)

**Output:**

```json
{"fw":"nft","persist_rules":true,"wifi_allow_ifaces":0,"rules":[
  {"type":"block","target":"192.168.1.50","ip":"192.168.1.50","mac":"aa:aa:aa:aa:aa:50","name":"kid-tablet","online":false,"applied":true,"persisted":true},
  {"type":"ratelimit","target":"10.0.20.0/24","ip":"","mac":"","name":"","online":null,"applied":true,"persisted":false,"rate_kbit":2000,"rate_kbit_up":2000,"mode":"each"},
  {"type":"shape","target":"192.168.1.70","ip":"192.168.1.70","mac":"","name":"Console","online":false,"applied":false,"persisted":true,"rate_kbit":3000,"rate_kbit_up":3000},
  {"type":"wifi","target":"aa:aa:aa:aa:aa:99","ip":"","mac":"aa:aa:aa:aa:aa:99","name":"","online":null,"applied":false,"persisted":true,"enforcement":"none"}
]}
```

Each restriction is read from where it is enforced and from where it is saved,
and the two are merged:

| `type` | Live state | Saved state |
|--------|------------|-------------|
| `block` | drop rules in `inet fw4 forward` on an `ip saddr` whose comment starts with `tctl_block_` (`tctl_block_<slug>`, or the caller's label on a block written before v1.13.2), or whose comment is exactly `tctl_block_<slug>_mac` (the IPv6 rule, folded into the same record) | `rules.json`, only while `persist_rules` is on |
| `ratelimit` | `ratelimit-stats` (download) and the `ip saddr` rule (upload) | `rules.json`, only while `persist_rules` is on |
| `shape` | HTB classes on the LAN device and on `tctl-ifb0`, mapped through `shapes.json` | `shapes.json` (always written) |
| `wifi` | hostapd's running deny ACL, or a ubus ban | uci `maclist` of `macfilter=deny` interfaces |

- The nft rules are read from `nft -j`. A rule's handle is carried along, not
  matched on. An each-mode limit reads `each` on nftables 1.1 as well (see
  `ratelimit-stats`).
- Unblocking a block written before v1.13.2 (`tctl_block_tg` from Telegram,
  `tctl_block_block_<ip>` or a typed label from LuCI) works with any label,
  the empty one the Rules tab sends included: `trafficctl unblock` also
  removes every drop rule on that exact `ip saddr` whose comment starts with
  `tctl_block_`. It no longer removes rules by the label alone: v1.30.x
  deleted every rule commented `tctl_block_<label>`, so unblocking one device
  with the bot's label `tg` also lifted every other device's Telegram block.
- `applied`: in the kernel or on the radio now. `persisted`: survives a reboot.
  A saved record that is not applied is restored at the next `ifup lan`; a live
  rule that is not saved is lost at the next reboot. Live rates win over saved ones.
- With `persist_rules` off the restore hook ignores `rules.json`, so its records
  are not listed: they restrict nothing.
- `online` is `null` for a CIDR target and for a WiFi entry with no known address. Otherwise it is true when the address
  has a conntrack entry or a REACHABLE/DELAY/PROBE/PERMANENT neighbour entry.
- `name` follows the usual order: alias, DHCP lease, cached PTR.
- `wifi` records are keyed on the MAC, and `enforcement` uses the words of
  `trafficctl macfilter-add` (below), plus `unknown` when the radio state
  cannot be read (`applied` is `null` then) and `filter-off` when the MAC is
  in the `maclist` of an interface whose `macfilter` is unset or `disable`: the
  radio ignores that list, so `applied` is false. `filter-off` is reported with
  no AP running and next to an allow-list radio too, and gives way only to
  `acl` or `ban`: a MAC in the running ACL or under a ubus ban is kept off
  whatever the list says. The device table counts such a MAC as WiFi-blocked
  and not applied.
- A radio with `macfilter=allow` blocks every device missing from its list, which
  cannot be enumerated: only their number is reported, in `wifi_allow_ifaces`.
- Port-forward pauses (own tab) and the global cut (own control) are not listed.

---

## Action Commands

### trafficctl block / trafficctl unblock

Block/unblock a device's internet access. The reply, the rule text
and the `rules.json` record are those of v1.30.0 (`tests/equiv.sh`).

**Arguments:** `<ip> [label]`

**Output:**
```json
{"ok":true,"ipv6":true,"msg":"internet blocked for 192.168.0.100"}
{"ok":true,"ipv6":false,"msg":"internet blocked for 10.0.5.20 — IPv4 only: no MAC known for 10.0.5.20 (no DHCP lease, no neighbour entry), so IPv6 is not covered"}
```

`ipv6` says whether the IPv6 half of the block is live. It is `false` only when
no MAC can be keyed on — see [Address family coverage](#address-family-coverage-ipv6);
`msg` names the reason, and LuCI and the Telegram bot both surface it.

**Side effects (block):**
- Inserts a drop rule matching `ip saddr` in `inet fw4 forward`.
- Inserts a second drop rule matching `meta nfproto ipv6 ether saddr <mac>`
  when the device has a resolvable MAC and is not a routed next hop. `insert`,
  not `add`: fw4's forward chain accepts established and offloaded flows near
  the top, and a rule below that never fires.
- Kills existing conntrack entries for the device — IPv4 by address, and IPv6
  for every address the neighbour table currently maps to that MAC
  (`conntrack -D -f ipv6`). Without the second pass an established v6 flow
  survives the block, and under flow offload it is never re-evaluated against
  the new rule at all.
- The IPv6 rule goes in only after the IPv4 one: when nft refuses the IPv4
  rule the block fails with nothing inserted, so no lone IPv6 rule makes the
  next attempt answer "already blocked".

**Already blocked** means a rule `trafficctl unblock` removes: a drop on that
exact `ip saddr` whose comment starts with `tctl_block_`, or the IPv6 rule by
its whole comment `tctl_block_<slug>_mac`. A drop of the operator's own on the
address (a fw4 rule for one port, a comment-less rule) is not a block, and
the block goes in next to it.

**Persistence.** With `persist_rules` on, the block is saved to `rules.json`
and the unblock removes the record. A save or removal that fails (the file
cannot be read or rewritten) leaves the action `ok` — the rule is in force or
gone — and appends a warning to `msg`, also logged to syslog:

```
… — WARNING: rules.json could not be written: this block will not be restored on the next ifup lan
… — WARNING: rules.json could not be written: the saved block is still there and comes back on the next ifup lan
```

`trafficctl ratelimit` and `trafficctl portfw pause|resume|limit` warn the same
way. A `rules.json` that exists but cannot be read is never rewritten from an
empty list.

Labels are saved JSON-escaped and the writer tells records apart with a scan
that knows JSON strings, so a label holding `},{`, quotes or a newline stays
one record and comes back whole.

**Unreadable rules.json or shapes.json.** `trafficctl restore` restores nothing
from a store that is not a JSON array, leaves the file as it is, and reports
it once per run to syslog (`rules.json is not a JSON array, nothing restored
from it: <path>`) and to the activity log (`action=restore_error`, category
config). A missing or blank file is no error.

**Locks.** Every writer of a state file holds that file's mkdir lock from its
read to its rename and releases it on every path, an error included
(`lib.with_lock`): `rules.json` (`/tmp/trafficctl_rules.lock.d`, shared with
v1.30.x), `shapes.json` (`/tmp/trafficctl_shapes.lock.d`),
`telegram_known.json` (`/tmp/.trafficctl_known.lock`, the empty ledger
included), `seen_macs` (`/tmp/trafficctl_seen.lock.d`) and `names`
(`/tmp/trafficctl_names.lock.d`).

---

### trafficctl cut

Cut internet access for **every** device at once while the LAN keeps working.
`trafficctl/files/usr/share/ucode/trafficctl/cut.uc`. Ruleset text, state files and replies are
those of v1.30.0's shell script, so a cut engaged by either is seen and
released by the other (`tools/ci/live-cut.sh` checks this on a real kernel).

**Arguments:** `engage <seconds|0> [persist]` · `release` · `status` · `restore` · `tick` · `keeper`

`seconds` is `0` (indefinite) or 60–604800. `persist` is `0`/`1`.

**Output (`status`, and the reply to `engage`/`release`):**
```json
{"ok":true,"active":true,"rule_present":true,"supported":true,"coverage":"full",
 "expires_at":1700000900,"remaining":845,"started_at":1700000000,
 "persist":false,"keeper_running":true,"lan_devices":"br-lan br-guest",
 "default_duration":900,"default_persist":false,"msg":""}
```

`active` is what the state file says; **`rule_present` is what the kernel
says**, and the UI renders the control as ON only when both hold. The two can
disagree, and when they do the honest answer is "switched on but not in force",
never a plain ON.

**Mechanism.** Two chains in its **own** table, loaded as one atomic `nft -f`
transaction:

```
table inet tctl_cut {
    chain cut_prerouting {
        type filter hook prerouting priority -300; policy accept;
        fib daddr type { local, broadcast, multicast } accept
        ip6 daddr fe80::/10 accept
        iifname != { "br-lan", … } accept
        fib daddr . iif oifname { "br-lan", … } accept
        counter drop comment "tctl_cut"
    }
    chain cut_forward {
        type filter hook forward priority -190; policy accept;
        oifname != { "br-lan", … } counter drop comment "tctl_cut"
    }
}
```

- **Own table, not `inet fw4`.** fw4 tears down and rebuilds its own table on
  every reload, and the `ifup lan` restore hook does not fire for that — a bare
  `fw4 reload` would drop a rule placed there with nothing to put it back. Our
  table survives a firewall rebuild structurally. (Same reasoning as
  `inet tctl_pfw` and `netdev tm_ratelimit`.)
- **Prerouting is the primary hook, not `forward`.** A forward rule only sees
  traffic the router *forwards*. On a router running a transparent proxy —
  podkop/sing-box, passwall, homeproxy — TPROXY intercepts at prerouting and
  delivers the packet **locally**; the proxy then originates its own outbound
  connections. Neither leg is forwarded (client→router is `input`,
  router→internet is `output`), so a forward-only cut misses all of it while
  reporting success. Priority **−300** (`raw`) is ahead of conntrack (−200),
  `mangle` (−150) and `dstnat` (−100), where those proxies hook. The forward
  chain at −190 is kept as a second layer; it is after DNAT and before fw4's
  flowtable rule at filter priority 0, so an offloaded flow cannot bypass it.
- **The router's own traffic is never touched** — locally-originated packets go
  `output`→`postrouting` and do not traverse prerouting. The proxy's outbound
  path, the router's VPN tunnels and its DNS all keep working.
- **Rule order is a safety property.** `fib daddr type local` is first, before
  anything that depends on the LAN device list being correct: whatever else is
  wrong, LuCI, SSH, DNS, DHCP and a VPN terminating *on* the router are
  accepted. A prerouting drop without that escape hatch would be a total LAN
  lockout, which is also why the install is atomic (see below). After the
  load the chain is listed back, and unless its **first** rule is that accept
  it is taken down again and the forward-only fallback is used (v1.30 only
  checked that the accept was somewhere in the table).
- **Interface matching, not addresses.** IPv4 *and* IPv6 are cut by the same
  rules — an address-keyed cut would let a device walk out over a SLAAC
  address. (The per-device block reaches the same end differently: a second
  rule keyed on the client's MAC. Neither can be keyed on a v6 address,
  because those rotate.) LAN↔LAN, VLAN
  ↔VLAN and downstream routed subnets all resolve to a LAN device and are
  spared; same-subnet traffic is bridged and reaches neither hook. At
  prerouting there is no `oifname` yet, so the same question is put to the FIB:
  `fib daddr . iif oifname` is the interface the packet would leave by.
- **Atomic install.** The ruleset is applied with a single `nft -f`. Adding the
  rules one at a time would, on a kernel without `nft_fib`, apply the accepts
  that parse *and* the final drop — black-holing the LAN. All-or-nothing means
  such a kernel gets nothing, and the fallback below is taken deliberately.
- **Coverage and the fallback.** `status` reports `coverage`: `full` once the
  prerouting chain is in place, `forward` when only the forward chain could be
  installed (no `nft_fib`). `forward` is correct on a plain router and the UI
  says so explicitly — but if a transparent proxy is detected in the ruleset
  (`tproxy`), `engage` **refuses** rather than installing a cut that would miss
  the traffic it claims to stop.
- **Inbound is deliberately not cut.** WAN→LAN flows through a port forward
  keep working; those exist only where the operator created them, and
  `portfw_ctl pause` is the control for them.
- `conntrack -D` is issued per monitored subnet on engage (established and
  offloaded flows outlive a new drop rule), never as a global `conntrack -F`.

**Persistence.** The engaged state lives in `/var/run/trafficctl/cut.state`
(tmpfs), so a reboot always clears it. This is the one control that can lock out
its own operator, and the remedy must never become "be physically present".
Ticking *Keep after reboot* additionally writes `/etc/trafficctl/cut.state`,
restored on `ifup lan` by `trafficctl cut restore` — guarded on that file's
own `persist=1`, **not** on the global `persist_rules` flag, and honouring the
original absolute deadline rather than restarting the clock. It is deliberately
absent from `trafficctl/files/lib/upgrade/keep.d/trafficctl`: a cut outliving a *firmware upgrade* is
strictly worse than one outliving a reboot.

**Auto-revert.** `/etc/init.d/trafficctl-cut` has procd run
`/usr/sbin/trafficctl cut keeper`, one ucode process that ticks every 5s: it
enforces the deadline and re-asserts the rule if the table went missing (a
wholesale `nft flush ruleset` still takes it). An exception in a tick is
logged and the loop goes on, because the auto-revert depends on it. `status`
reconciles independently — it releases a cut whose deadline has passed and
starts a replacement keeper if one died — which is why it is a **write** method
despite reading like one, the same reasoning that makes `activity_log` a write
method. Whether the keeper runs is asked of procd (`ubus call service list`),
not of the process list. `engage`, `release`, `status`, `restore` and each tick
hold `/var/run/trafficctl/cut.lock`, so a tick cannot re-install a rule a
release has just removed; the lock is waited for, never required.

**Upgrade and removal.** The postinst restarts the keeper when a cut is
engaged, so a keeper started by an older release stops running its code. The
prerm runs `trafficctl cut release`, then removes both state files and the
table itself: a cut left behind by a removed package is a lockout with no UI
to undo it, and the release needs every ucode module to load.

**By hand.** If `trafficctl cut release` itself fails (a broken ucode
install, a module that no longer loads), the router stays reachable over SSH,
because traffic addressed to it is accepted ahead of the drop. Two commands
end the cut without any of this code:

```sh
/etc/init.d/trafficctl-cut stop
nft delete table inet tctl_cut; rm -f /var/run/trafficctl/cut.state /etc/trafficctl/cut.state
```

Removing the state files matters as much as the table: a keeper or the next
`ifup lan` would otherwise put the cut back.

---

### trafficctl portfw

Inbound control of port forwards and open ports (the "Port Forwards" tab).
`trafficctl/files/usr/share/ucode/trafficctl/portfw.uc`.

**Arguments:** `list` · `pause|resume <forward|input> <tcp|udp|tcpudp> <ip|-> <port>` ·
`limit <forward|input> <tcp|udp|tcpudp> <ip|-> <port> <rate_kbit>`

`port` is a port or a range `lo-hi`. `rate_kbit` `0` removes the limit; any
other rate goes through the same check as the per-device limiter (no leading
zero, at most 100000000).

`list` returns one entry per DNAT redirect and per `ACCEPT` rule from a wan
zone with a destination port and no destination zone (an open port on the
router itself, `kind: "open"`, `ip: "-"`), with its connections, distinct
clients and bytes from conntrack, `paused` and `limit_kbit`.

Rules live in the own table `inet tctl_pfw`, chains at forward/input priority
−190 (after DNAT, before fw4's flowtable rule). Their comment,
`tctl_pfw_<pause|limit>_<proto>_<ip|local>_<port>`, is the only record of the
state, and it is matched whole, quotes included: v1.30 matched a substring,
so a paused port 8080 also listed port 80 as paused. An open port's rules are
commented `local`; v1.30 wrote the `-` it was given and then looked for
`local`, so such a pause never showed and could not be resumed. Rules in that
form are still read, and removed by a resume or a new limit.

---

### trafficctl ratelimit

Set or remove a rate limit (policer, both directions). The ucode CLI,
`trafficctl/files/usr/share/ucode/trafficctl/limit.uc`. It takes the
arguments of v1.30's `trafficctl-ratelimit.sh`.

**Arguments:** `<target> <rate_kbit> [label] [each|shared] [upload_kbit]`

Rate of `0` removes the limit.

`target` is a host (`10.0.20.122`), a **CIDR block** (`10.0.20.0/24`), or `all`
(every address, equivalent to `0.0.0.0/0`).

`mode` decides how many buckets the block gets, and the two readings of
"5 Mbit for the IoT VLAN" are easy to swap:

| Mode | Meaning |
|------|---------|
| `each` | every address inside the target gets its **own** bucket — "5 Mbit **each**" |
| `shared` | the whole target shares **one** bucket — "5 Mbit **between them**", an aggregate cap |

The default is `each` for a block wider than `/32` and `shared` for a single
host (where the two are identical). `each` is the default deliberately: one
device cannot then starve the rest of a subnet. An aggregate VLAN cap — the
usual reason to limit a subnet at all — must ask for `shared` explicitly.

```sh
# 20 Mbit shared by the whole IoT VLAN
trafficctl ratelimit 192.168.20.0/24 20000 "iot-cap" shared
# 5 Mbit for each device on the guest VLAN
trafficctl ratelimit 10.0.0.0/24 5000 "guest-cap" each
# remove (mode is irrelevant when removing)
trafficctl ratelimit 192.168.20.0/24 0 "iot-cap"
```

**Output:**
```json
{"ok": true, "msg": "rate limit 5000 kbit/s for 192.168.0.100 (both directions, shared)"}
```

**Two constraints worth knowing before relying on a subnet limit:**

- **The subnet has to be one this router monitors.** The policing hooks are
  attached to the devices that `net.lan_subnets` resolves, which skips
  `wan`/`wan6` and any zone other than `lan` with `masq=1`. A guest VLAN
  isolated with `masq 1` is therefore not covered: the rule is accepted and
  never matches a packet. `trafficctl subnets` lists what is covered, and
  the dashboard warns when a target falls outside it.

**Partial results are kept and reported.** The download rule goes on the
egress chain of every LAN device (`dl_<dev>`) and the upload rule on the
ingress chain of every bridge port (`ul_<port>`). A device that refuses its
rule (a port hostapd is re-creating during the boot restore, say) does not
take the others down with it: the rules that went in stay, the failure is
logged with the device and nft's reason, and the result says which devices
the limit misses. `partial` is `true` whenever some device is missing a rule;
the `ipv6_*` flags and the IPv6 note describe the v6 rules that are actually
loaded:

```json
{"ok": true, "partial": true, "ipv6_upload": false, "ipv6_download": false, "nss": "none", "persist": true, "msg": "rate limit 5000 kbit/s for 10.0.20.0/24 (both directions, each) — PARTIAL: upload rule failed on lan2: Operation not supported [IPv4 only]"}
```

When a direction went in on no device at all, the message says `UPLOAD ONLY`
or `DOWNLOAD ONLY` with the reason. `ok` is `false` only if nothing went in, in
either direction. Applying the limit again (or the next `ifup lan`) replaces
the rules and fills the missing device in. The restore (`trafficctl
restore`, run by the `ifup lan` hook) logs
`Restored ratelimit for <target> (<rate>kbit) PARTIALLY: ...` for a partial
restore and `Failed to restore ratelimit ...` when nothing went in. A saved
record with an invalid rate or target is skipped with a `Not restoring
ratelimit for ...` line, and the records after it are still restored. A rate
saved as anything but a string or a number (`true`, an object) is an invalid
rate too. The blocks and the limits are restored independently: an error in
one is logged (`restore: blocks failed: ...`) and counted, and the other still
runs.

**Device names are checked.** A LAN device, bridge port or WAN device whose
name the kernel could not have made (more than 15 characters, a space, a `/`,
anything but letters, digits and `._@-`) never reaches nft: it is skipped,
named with the odd characters masked in the result (`lan2?x: invalid device
name`) and in syslog.

**Zero-padded masks from 1.30.x.** Releases up to 1.30.6 accepted
`10.0.0.0/024` and kept it as typed, in `rules.json` and in the rule comment
(`rl_ratelimit_10_0_0_0_024`). The target is now read in its normal form,
`10.0.0.0/24`: setting or removing a limit in either spelling also removes the
padded rules and record, and the restore puts a padded record back as
`10.0.0.0/24` (the record itself is left as it is).

**Meters are per chain.** In `each` mode every chain gets its own meter,
`tctl_m_<target slug>_<chain>` (`tctl_m_10_0_20_0_24_ul_lan1`). Releases up to
1.30.4 used one name per target in every chain: nftables 1.0 (OpenWrt 22.03)
binds a meter to the one rule that declares it and refused the second port's
rule with `Could not process rule: Resource busy`, so clients on `lan2` and
later uploaded unlimited while the limit was reported as applied. nftables 1.1
turns a meter into a named set that outlives its rules; removing a limit now
deletes the meters its rules used, including those old per-target names, so a
new rate does not meet the buckets of the old one.

**Persistence:** with `persist_rules` on, the target, rate **and mode** are
written to `/etc/trafficctl/rules.json` and restored on `ifup lan`. Records
written before the mode was stored fall back to the same default the CLI would
have picked for that target. A restore that finds the limit already in the
kernel (an `ifup` without a reboot) replaces it rather than adding a copy; it
looks for the target's exact comments, so restoring `192.168.1.1` leaves the
limit on `192.168.1.10` alone.

---

### trafficctl subnets

Lists the subnets a limit can actually be enforced on: directly connected LANs,
plus subnets routed via a LAN next-hop and any `trafficctl.main.extra_subnets`.
Backs the dashboard's target picker and its "this subnet is not monitored"
warning.

**Arguments:** None

**Output:**

```json
[
  {"cidr": "192.168.1.0/24", "device": "br-lan", "kind": "lan"},
  {"cidr": "10.0.5.0/24", "device": "br-lan", "kind": "routed"}
]
```

`kind` is `lan` for a directly connected subnet and `routed` for one reached
through a next-hop. A zone excluded from monitoring (see above) appears in
neither.

---

### trafficctl shape

Set, remove or show a shape (tc/HTB, a queue, both directions). The ucode CLI,
`trafficctl/files/usr/share/ucode/trafficctl/shape.uc`. It takes the
arguments of v1.30's `trafficctl-shape.sh`.

**Arguments:** `<add|remove|status> <ip> [rate_kbit] [label] [upload_kbit]`

A host only (no CIDR, no `all`). Download is an HTB class on the LAN device
(`match ip dst`), upload a class with the same classid on the IFB device
`tctl-ifb0`, fed by `mirred` from the ingress of every LAN port (`match ip
src`). `upload_kbit` empty or absent is the download rate; without `kmod-ifb`
only download is shaped and the message says so. The label is accepted and
not used.

**Output (add):**
```json
{"ok": true, "nss": "absent", "msg": "shape 8000 kbit/s down, 1000 kbit/s up applied to 192.168.0.50 both directions (class 1:2)"}
```

**Output (status):**
```json
{"ok": true, "ip": "192.168.0.50", "classid": "1:2", "info": "8Mbit"}
```

Errors are `{"ok": false, "msg": "..."}` with exit status 1: an invalid
address or rate (whole kbit/s, 1 to the limiter's maximum), no free classid,
a root qdisc another QoS setup owns (SQM's cake, HFSC, any root that is not
HTB or a default qdisc: declined, never torn down), or `tc setup failed for
<ip> on <dev>`. An HTB root is taken for the shaper's own, as the shell did: one
with a class `1:1` is reused, one without is replaced. A shape applied whose
record cannot be written stays `ok`, and `msg` ends in a warning that the
restore will not know it; a remove whose record cannot be written warns that
the shape comes back on the next `ifup lan`.

**Persistence:** `/etc/trafficctl/shapes.json`, written on every add and
remove whatever `persist_rules` says, in the bytes the shell shaper wrote
(`{"ip":...,"rate_kbit":...,"classid":"1:<hex>"[,"rate_kbit_up":...]}`, one
array, mode 0644, replaced atomically) and under the same mkdir lock,
`/tmp/trafficctl_shapes.lock.d` (taken over after 5 s). An add holds the lock
from the read of the file through the classid pick and the tc calls to the
write, so concurrent adds get distinct classids. A record the shell's
pattern would not have matched is dropped on the next write, as before.
`trafficctl restore` (the `ifup lan` hook) applies every record again and
counts them in its `restored`/`failed`; a record it cannot apply is logged as
`Failed to restore shape for <ip> (<rate>kbit)` (a record whose apply dies
too, and the next record is still applied), and nothing is written to the
activity log. A `shapes.json` that is not a JSON array restores nothing and is
left as it is; that one is logged to syslog and the activity log (see
"Unreadable rules.json or shapes.json" under `trafficctl block`). The hook no
longer has a shape loop of its own.

**Differences from the shell shaper (v1.30.6):**

- A shape's u32 filters are deleted by their handle. The shell deleted by prio
  (`tc filter del ... prio 10 ... match ip dst <ip>/32`), and with no handle
  the kernel deletes every filter of that prio on the device, whatever the
  match: each shape added or removed took the filters of all the other shapes
  with it, so only the last one applied was in force while the others' classes
  stayed and the UI showed them shaped. On a restore this left one shape of
  all those saved.
- stdout is the JSON reply only; the shell printed tc's error text before the
  `tc setup failed` reply.
- `remove` of an address with no record touches no class. The shell fell back
  to the classid derived from the address (`1:<hex(o3*256+o4)>`) whenever no
  classid was recorded, so removing an address never shaped (192.168.0.4, 1:4)
  tore down the device that had been allocated 1:4. The derived classid is
  used only for a record written before classids were allocated.
- The classid pick and the record's write are under one lock; the shell took
  the lock for the write only, so two adds at once could pick the same classid.
- The restore takes each record as it is (two records for one address are both
  applied, the last wins), skips a record with an empty address, and logs a
  record with an invalid rate, which the shell handed to the shaper and
  dropped without a word. Its exit status is 1 when a record failed.
- The default limit for new devices (`trafficctl newdevice`, mode `shaper`)
  applies the shape in process instead of running v1.30's `trafficctl-shape.sh`.

---

### trafficctl router

```
trafficctl router [status]
trafficctl router check-password    # the password on stdin
```

`status`: `uplink` (`interface`, `device`, `ip`, `uptime`, and for a WiFi client
`wifi` with `ssid`, `bssid`, `signal`, `channel`; null without one), `travelmate`
(`status`, `last_run`; null when it is not installed or off) and `temps`
(`name`, `celsius`, from `/sys/class/thermal` and `/sys/class/hwmon`; empty on a
router without a sensor). Travelmate's interface comes before the default route,
which a VPN on top of it takes. `check-password` checks the root password
through rpcd: `{"ok":true}`, or `reason` `wrong` or `unset`.

rpcd: `router_status` (read).

### trafficctl group

```
trafficctl group status [ip|mac]
trafficctl group set <silver|gold|platinum> <ip|mac>
trafficctl group limit <silver|gold> <down kbit> [up kbit]   # 0: no limit
trafficctl group link <down kbit> [up kbit]
trafficctl group load
```

Every device is in Silver unless it was moved to Gold or Platinum, so a new one
starts there. All devices of a group together stay under its limit. Platinum has
no limit and goes before the others; each group keeps a twentieth of the line,
so nobody is cut off, and what a group leaves unused the others may take, up to
their own limit. When the line is full Gold goes before Silver.

MACs and limits are in uci, section `trafficctl.groups`. Table
`inet tctl_group` marks the flows (conntrack and packet mark bits 28-29), and
SQM queues them with the script `trafficctl_groups.qos`: an HTB tree per
direction with cake in each group. Needs sqm-scripts and, for download,
`kmod-sched-ctinfo`. `link` points SQM at the interface the internet comes
through now and sets its speed: run it again when a repeater joins another
network. `limit` and `link` restart SQM. `load` loads the marking rules; the SQM
script calls it.

`active` is what the kernel does now: `both`, `upload`, `download` or `none`,
with the missing part in `reason` (`status`) or `msg`. Flow offloading bypasses
the groups. The router's own traffic has no group and no limit. Devices behind a
downstream router share its MAC and stay in Silver.

rpcd: `group_status {ip}` (read), `group_set {ip, group}`,
`group_limit {group, down, up}`, `group_link {down, up}` (write).

### trafficctl macfilter-add / trafficctl macfilter-remove

Block/unblock a device from WiFi (MAC filter).

**Arguments:** `<ip>`; `macfilter-remove` also takes `<mac>`. A device that has
been offline long enough has no lease or neighbour entry left to find its MAC
by, and the deny list is keyed on the MAC.

**Output:**
```json
{"ok":true,"enforcement":"acl","msg":"MAC 06:2b:92:a8:bd:8c blocked on wifi for 192.168.1.50"}
```

A WiFi block has two halves: the uci `maclist`, which survives a reboot, and
hostapd's running ACL, which decides whether the device is on the air right
now. `enforcement` reports how far the runtime half actually got, and `ok` is
true only when the operator's intent is in force:

| `enforcement` | `ok` | Meaning |
|---------------|------|---------|
| `acl` | `true` | The running ACL was changed, and the change was read back from hostapd. |
| `no-radio` | `true` | ubus answered and no AP is running, so there is nothing to program; the `maclist` applies when wifi next starts. |
| `ban` | `false` | No usable `hostapd_cli`, so hostapd's ubus `del_client` deauthenticated and banned the client instead. That ban **expires by itself** (one hour) and is not an ACL entry. |
| `none` | `false` | Nothing could be applied or verified on the running radio. The `maclist` is written and takes effect at the next wifi restart; until then the device stays online. |

`msg` always names the remedy for the `ban` and `none` cases (install
`hostapd-utils`, or restart wifi -- which disconnects every client on the
radio, so it is never done automatically).

**Side effects:**
- Sets `macfilter=deny` on all wifi-iface sections that have no policy yet or have `macfilter=disable` (whose list hostapd ignores); an existing `allow` (whitelist) policy is respected, and blocking there means dropping the MAC from the accept list.
- Adds/removes MAC from `maclist`.
- Applies at runtime via `hostapd_cli deny_acl`/`accept_acl` + `deauthenticate` (no wifi reload -- only the target client is affected), then reads the ACL back with `deny_acl SHOW` / `accept_acl SHOW` to confirm. An exit status of 0 is not treated as proof.
- Runs the runtime half **unconditionally**, even when uci already listed the MAC, so that a block which was previously only written to config can be repaired by repeating the action.
- Where `hostapd_cli` is unavailable, falls back to `ubus call hostapd.<iface> del_client` with `ban_time`, confirmed via `list_bans`. hostapd's ubus object exposes no ACL method, so this is a timed ban, never a substitute for the durable `maclist` entry.
- Every `hostapd_cli` call has a 3 s timeout; an AP whose hostapd does not answer in time is treated as one without `hostapd_cli` and gets the ubus ban.
- With several APs, `enforcement` is the weakest outcome of any of them (`none`, then `ban`, then `acl`).

**Requires:** `hostapd-utils` (from `trafficctl-wifi`, which `trafficctl-full` and with it `luci-app-trafficctl` depend on). Without it only the
degraded `ban` path is available and every block reports `ok:false`.

---

## Notifications

`trafficctl.notify` (`/usr/share/ucode/trafficctl/notify.uc`) turns what
happens on the router into events, and hands each event to three consumers:

1. **ubus**: event `trafficctl.notify` with `{ "event", "time", ...fields }`,
   always (`ubus listen trafficctl.notify`).
2. **hotplug**: every script in `/etc/hotplug.d/trafficctl/` through
   `hotplug-call trafficctl`, with `ACTION=<event>`, `TIME=<epoch>` and each
   field upper-cased (`IP`, `MAC`, `RATE_KBIT`, ...), always.
3. **senders**: each enabled sender subscribed to the event, unless
   `notify.enabled` is `0` (that switch silences the senders only).

Steps 2 and 3 run in a detached `trafficctl notify dispatch`: the command that
caused the event never waits on the network.

| Event | Emitted by | Fields |
|-------|------------|--------|
| `new_device` | the device scan, the DHCP hotplug | `mac`, `ip`, `name`, `link` |
| `known_device` | the device scan (a known MAC back online) | `mac`, `ip`, `name`, `link` |
| `limit_applied` | `trafficctl ratelimit` (`limit.uc`), `trafficctl shape add` (`shape.uc`; not its restore) | `ip`, `rate_kbit`, `rate_kbit_up`, `mode` (`limiter`\|`shaper`) |
| `block_applied` | `trafficctl block`, `trafficctl macfilter-add` (when the deny took) | `ip`, `mac`, `kind` (`internet`\|`wifi`) |
| `cut_engaged` | `trafficctl cut engage` (not its boot restore) | `duration` (seconds left, `0` = indefinite), `persist` |

Putting saved rules back is not an event: the `ifup lan` restore hook sets
`TCTL_NOTIFY=0`, which `notify.emit_action` honours, so a
reboot sends no "Limit applied" per device. A block already in place, an
unblock and a refused action send nothing either.

Every event also carries `via` (`luci`, `telegram`, `cli`) and `src` (the
caller's address or `local`). Unknown fields are dropped, and so is a text
field with a control character or over 256 bytes, or a number field that is
not a number.

### Senders

One uci section per sender, of type `notify_<type>`, each with `enabled` and
`list events` (unset: every event):

```
config notify 'notify'
	option enabled '1'          # 0: senders off; ubus and hotplug still get every event
	option scan 'auto'          # 1, 0, or auto: only when something wants new_device/known_device
	option scan_interval '30'   # seconds, 0 or 10..86400

config notify_telegram 'notify_telegram'
	option enabled '1'
	list events 'new_device'
	option template ''          # new_device message, {{ name }} {{ ip }} ... ; empty = built-in
	# bot_token, chat_id: optional, default to the bot's (trafficctl.telegram)

config notify_ntfy 'notify_ntfy'
	option server 'https://ntfy.sh'
	option topic 'my-router'
	option token ''             # optional access token
	option priority '3'         # 1..5

config notify_webhook 'notify_webhook'
	option url 'https://example.com/hook'
	option auth ''              # optional Authorization header value

config notify_mail 'notify_mail'
	list to 'me@example.com'
	option from ''
	option account ''           # msmtp account, needs msmtp and /etc/msmtprc
```

- **telegram**: `sendMessage` with HTML; values are HTML-escaped. Sends only:
  the bot is a separate service.
- **ntfy**: a JSON publish (`topic`, `title`, `message`, `priority`, `tags`).
- **webhook**: a JSON POST of `event`, `time`, `router`, `title`, `text` and the
  event's fields; any 2xx is success.
- **mail**: a plain-text message through `msmtp`.

Tokens and URLs go to curl as a config file on stdin, never in an argument
list (`ps` shows argv to every local user). The LuCI ACL grants no direct uci
access: the views read the settings through `luci.trafficctl`, which shows
every token and `auth` as `***`.

Delivery is one attempt per event and sender: there is no retry, rate limit or
coalescing, so a sender that answers 429 (Telegram's flood limit, ntfy's
quota) loses that message, and a burst of events is a burst of requests. The
scan sends synchronously; a config change restarts `trafficctl-notify`, and a
send in flight at that moment is lost with it.

### The device scan

`new_device` and `known_device` come from a scan of the neighbour table, the
DHCP leases and the WiFi station lists every `scan_interval` seconds, run by
`/etc/init.d/trafficctl-notify` (`trafficctl notify watch`). The service starts
only when `trafficctl notify wanted` says something listens: `scan '1'`, or
`auto` with a sender taking either event, or a hotplug script. The DHCP hotplug
(`/etc/hotplug.d/dhcp/99-trafficctl-newdevice`) reports a new lease at once
through `trafficctl notify dhcp`. The scan keeps the bot's state files:
`/etc/trafficctl/telegram_known.json` (the known-device ledger; a missing or
empty one is seeded from what is on the network, so switching notifications on
does not report the whole LAN) and `/tmp/trafficctl_tg_online`. The scan and
`notify dhcp` see a new device at the same time; each checks the ledger again
under `/tmp/.trafficctl_known.lock` before adding it, and only the one that
added it sends `new_device`. When the lock cannot be had within 10 s nothing
is written, and the device is reported at its next sighting.

### CLI

```
trafficctl notify emit <event> [key=value...]      # ubus now, the rest in the background
trafficctl notify dispatch <event> [key=value...]  # hotplug and senders now: [{sender,type,ok,msg}]
trafficctl notify scan                             # one scan pass: {ok,new,online,devices}
trafficctl notify watch                            # scan forever (the service)
trafficctl notify wanted                           # exit 0 when the scan is needed
trafficctl notify dhcp <mac> [ip] [name]           # new_device for an unknown MAC
trafficctl notify migrate                          # the bot's old options to notify_telegram
trafficctl notify test <sender>                    # a test message through one sender
```

The action code emits through `notify.emit_action(ev, fields)`, which adds
`via` and `src` (`TCTL_VIA`, `TCTL_SRC`) and never fails the action.

### Migration

Up to 1.30 the bot's section held `notify_new_device`, `notify_known_device`
and `notify_template`. `trafficctl notify migrate` (run by the postinst and by
`/etc/uci-defaults/80_trafficctl-notify`, and by `notify_config_set`) creates
the `notify` section once and, when there is no `notify_telegram` yet, moves
those options into one: the events that were on, `enabled` as the bot's
`enabled` (off when no event was on), the template. It removes the old
options. Until it has run, the old options act as a Telegram sender, so
notifications keep working mid-upgrade.

A downgrade to 1.30.x does not move them back: 1.30's bot finds no
`notify_new_device`, `notify_known_device` or `notify_template` and sends no
device notifications, with the built-in message, until they are set again
(`uci set trafficctl.telegram.notify_new_device=1`, and the template copied
from `notify_telegram.template`).

---

## Telegram Bot

### trafficctl telegram (package `trafficctl-telegram`)

```
trafficctl telegram
```

Bot daemon using Telegram long polling, in ucode (`trafficctl.telegram`,
`/usr/share/ucode/trafficctl/telegram.uc`). It is its own process,
`/usr/libexec/trafficctl/trafficctl-telegram.uc`, which imports only `lib` and
the bot, so the resident bot does not load the CLI's other modules; procd runs
that file (`/etc/init.d/trafficctl-telegram`), and `trafficctl telegram` runs
it too. Without the package, `trafficctl telegram`
replies `{"ok":false,"msg":"trafficctl-telegram is not installed"}`, exit 1.

It reads `trafficctl.telegram` (`enabled`, `bot_token`, `chat_id`,
`control_enabled`, `btn_*`) at start and every
60 s, exits 0 when `enabled` is not 1 and 1 without a token or chat id. The
token is in the request URL, which goes to curl in a config on stdin, never in
argv. The poll offset is `/tmp/trafficctl_tg_offset`; the device list is the
summary, cached in `/tmp/trafficctl_tg_devices.json` for 5 s (30 s for the
menus) or until the bot changes something. Actions run the
CLI with `TCTL_VIA=telegram`, `TCTL_SRC=telegram:<chat_id>`,
`TCTL_USER=telegram-bot`.

A quiet poll stays open for 25 s, under curl's 30 s; Telegram answers it as soon
as there is an update. `poll_interval` is no longer read. What an update makes
the bot send goes out in the same curl as the next poll, over one connection. A refused or unanswered poll is retried every 5 s and logged once when
the outage starts and once when it ends. The loop runs `gc()` every 20 polls.

Updates are authorised by chat: a message or a button press is obeyed when
it comes from `chat_id`, whoever sent it. In a group chat every member
controls the router, as in 1.30.x.

Downgrading to 1.30.x: remove `trafficctl-telegram` first; 1.30.x ships the
bot inside its single package and would conflict with the file owner.

**Commands:**
- `/devices` -- inline keyboard with all active devices
- `/status` -- text summary of blocked/limited devices
- `/blocked` -- every internet and WiFi block with a button to lift it, from
  `trafficctl rules`, so offline devices are listed too (at most 50)
- `/router` -- uptime, load, memory, free flash and `trafficctl router`: the
  WiFi network a repeater is connected to, Travelmate's status, temperatures
- `/usage [period]` -- download and upload per device of a History period (the
  current one by default, flushed first), with a button per earlier period
- `/groups` -- the device groups, their limits and devices, whether it works, and
  buttons to set the limits and the uplink speed
- `/alerts [off|new|known|all]` -- the `new_device` and `known_device` events of
  the first `notify_telegram` sender; its other events are left alone
- `/reboot` -- asks for the router's login password and reboots only when it is
  right; a wrong one is asked for again, with no limit on the tries
- `/cancel` -- drops an open question (rename, custom speed, reboot)
- `/help` -- usage

The commands are registered for this chat (`setMyCommands`) after the first
successful poll. With `control_enabled` 0, nothing that changes the router is
accepted: `/reboot` is refused, `/alerts` and `/blocked` only show.

Rename and custom speed ask a question; the next plain message within 2 minutes
answers it. Speeds are Mbit/s, `10 5` (down, up) or one number for both, with
up to three decimals. In a group, answer by replying to the question. Names
are the aliases LuCI uses, stored per IP address.

The poll offset is in tmpfs, so a reboot is preceded by a `getUpdates` that
confirms the message to Telegram, and does not happen when that call fails: an
unconfirmed one would be delivered again after the boot. The bot deletes the
message with the password; in a group it needs the admin right to delete
messages, and says so when it could not.

Only messages and callbacks from `chat_id` are answered.

**Callback data format:** `act:<verb>:<ip>[:<param>]`

| Callback | Action |
|----------|--------|
| `act:menu:<ip>` | Show device action buttons |
| `act:block:<ip>` | Block internet (`trafficctl block <ip> tg`) |
| `act:unblock:<ip>` | Unblock internet (`trafficctl unblock <ip> tg`) |
| `act:wblock:<ip>` | Block WiFi (`trafficctl macfilter-add <ip>`) |
| `act:wunblock:<ip>` | Unblock WiFi (`trafficctl macfilter-remove <ip>`) |
| `act:limit:<ip>:<rate>` | Apply limiter, rate in kbit/s (`trafficctl ratelimit <ip> <rate> tg`) |
| `act:unlimit:<ip>` | Remove limiter (`trafficctl ratelimit <ip> 0 tg`) |
| `act:shape:<ip>:<rate>` | Apply shaper (`trafficctl shape add <ip> <rate> tg`) |
| `act:unshape:<ip>` | Remove shaper (`trafficctl shape remove <ip>`) |
| `act:kick:<ip>` | Disconnect from WiFi once, no ban (hostapd `del_client` over ubus) |
| `act:asklimit:<ip>`, `act:askshape:<ip>` | Ask for a speed, then `trafficctl ratelimit` / `shape add` |
| `act:rename:<ip>` | Ask for a name, then `trafficctl names set` (`-`: `names remove`) |
| `act:lift:<ip>` | Unblock internet from `/blocked` |
| `act:liftwifi:<mac without colons>` | Unblock WiFi from `/blocked` |
| `act:askgroup:<silver\|gold\|link>` | Ask for a speed, then `trafficctl group limit` / `link` |
| `act:tosilver:<mac without colons>` | An offline device back to Silver, from `/groups` |
| `act:usage:<period>` | Show another period in `/usage` |
| `act:alerts:<mode>` | Set the device alerts |
| `act:silver:<ip>`, `act:gold:<ip>`, `act:platinum:<ip>` | `trafficctl group set` |
| `act:back` | Return to device list |

The address must be dotted digits and the rate digits (`invalid IP`,
`invalid param`), anything else is refused before a command is built. The
toast is the action's `msg`, cut to 196 bytes on a character boundary.

Differences from the v1.30.0 shell bot: device names are HTML-escaped (a `<`
used to break `parse_mode=HTML`) and sent with their backslashes as they are
(printf `%b` used to interpret them); the toast is cut on a UTF-8 boundary; an
empty device list gives a keyboard that is valid JSON (v1.30.0 built `[]]}`);
a garbage or empty offset file means offset 0; callback data with a control
character is refused; a summary that is not JSON reads as no devices.

**Known devices file:** `/etc/trafficctl/telegram_known.json` -- tracks MACs
for new device notifications. Since 1.31 the scan behind those notifications
is `trafficctl notify watch` (see [Notifications](#notifications)); the bot no
longer runs it, and notifications do not need the bot package.

### trafficctl telegram-test

```
trafficctl telegram-test <token> <chat_id> [message]
TCTL_TG_TOKEN=<token> trafficctl telegram-test - <chat_id> [message]
```

Validates token format and chat_id, sends a test message (`message` is a
template, filled with sample values). Returns `{"ok":true,"msg":"..."}`, exit 0
either way. Differences from
v1.30.0: `{{ wan_ip }}` reads the WAN interface (v1.30.0's lookup was a
jsonfilter syntax error and always fell back to the route's source address),
the request body goes to curl on stdin instead of argv, and an API error text
is JSON-escaped in the reply.

---

## rpcd ACL

The ACL file at `/usr/share/rpcd/acl.d/luci-app-trafficctl.json` grants execution permissions. The rpcd plugin at `/usr/share/rpcd/ucode/luci.trafficctl.uc` (rpcd-mod-ucode) handles method dispatch and parameter validation; rpcd checks the argument types first.

Outside `luci.trafficctl`, the read grant also covers `luci-rpc getDHCPLeases` (the
DHCPv4 and DHCPv6 leases). The device view names private destinations from it and
from `names_list`, re-read at most once a minute, never on every poll (#172).
It also covers `network.rrdns lookup`, which the device view calls for host names,
so a user without the luci-mod-status grant still sees them.
