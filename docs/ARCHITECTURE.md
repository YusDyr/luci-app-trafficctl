# Architecture

This document describes the internal architecture of luci-app-trafficctl.

---

## Design Principles

1. **On-demand by default** -- Monitoring and control run when called. The background services do work only for a feature that is switched on: `trafficctl-notify` and `trafficctl-telegram` start only when a sender or the bot is configured, `trafficctl-cut` only while an internet cut is engaged, and `trafficctl-history` idles until history is enabled.
2. **No compiled code** -- A ucode backend, a few shell scripts (init, hotplug, CGI) and JavaScript. Runs on any architecture without compilation.
3. **Minimal dependencies** -- Packages that ship with every OpenWrt image or that the packages declare. The optional parts are packages of their own that only pull in their tools: `trafficctl-shaper` (tc, kmod-sched-core, kmod-ifb), `trafficctl-wifi` (iw, hostapd-utils), `trafficctl-telegram` (the bot, with curl); `trafficctl-full` pulls in all three, and `luci-app-trafficctl` depends on it. Their code stays in `trafficctl`, which checks for the tools at run time, because ucode's `require()` cannot load a module that a package may lack.

---

## Component Diagram

```mermaid
graph TD
    subgraph "Browser (Client)"
        JS["view/trafficctl/*.js<br/>LuCI view.extend()<br/>+ trafficctl/common.js (shared)"]
        LS["localStorage<br/>(preferences, poll, recent devices)"]
        JS <--> LS
    end

    subgraph "Router (Server)"
        subgraph "rpcd + uhttpd"
            ACL["luci-app-trafficctl.json<br/>(ACL definitions)"]
            RPC["/usr/share/rpcd/ucode/luci.trafficctl.uc<br/>(JSON-RPC dispatch in rpcd)"]
        end

        subgraph "Queries — /usr/sbin/trafficctl (ucode)"
            SUM["trafficctl summary<br/>(all active devices)"]
            DEV["trafficctl device<br/>(per-device connections)"]
            TOT["trafficctl totals<br/>(monotonic lifetime totals)"]
            BYT["trafficctl bytes<br/>(conntrack byte counters)"]
            IFA["trafficctl ifaces<br/>(per-interface counters + role map)"]
            RLS["trafficctl ratelimit-stats<br/>(nft drop counters)"]
            SHS["trafficctl shape-stats<br/>(tc class stats)"]
            RDNS["trafficctl rdns<br/>(reverse DNS — Telegram/CLI)"]
            HIST["trafficctl history<br/>(usage history store + keeper)"]
        end

        subgraph "Actions — /usr/sbin/trafficctl (ucode)"
            BLK["trafficctl block"]
            UBK["trafficctl unblock"]
            RL["trafficctl ratelimit"]
            SH["trafficctl shape"]
            MFA["trafficctl macfilter-add"]
            MFR["trafficctl macfilter-remove"]
            CUT["trafficctl cut<br/>(global cut, procd keeper)"]
            PFW["trafficctl portfw<br/>(port-forward pause/limit)"]
        end

        subgraph "Kernel Subsystems"
            NFT["nftables<br/>(inet fw4 forward,<br/>netdev tm_ratelimit,<br/>inet tctl_cut, inet tctl_pfw)"]
            TC["tc<br/>(HTB on br-lan and tctl-ifb0)"]
            CTMOD["/proc/net/nf_conntrack"]
            IW["iw + brctl<br/>(WiFi/bridge detection)"]
            HOSTAPD["hostapd_cli<br/>(WiFi deny ACL + deauth)"]
        end

        subgraph "Persistence"
            SHAPES["/etc/trafficctl/shapes.json"]
            HOTPLUG["/etc/hotplug.d/iface/<br/>99-trafficctl-shapes"]
        end
    end

    JS -->|"HTTP POST<br/>JSON-RPC"| RPC
    RPC -->|"ACL check"| ACL
    RPC --> SUM & DEV & TOT & RLS & SHS & RDNS
    RPC --> BLK & UBK & RL & SH & MFA & MFR
    RPC --> CUT & PFW

    SUM --> CTMOD
    SUM --> IW
    DEV --> CTMOD
    DEV --> IW
    TOT --> BYT
    BYT --> CTMOD

    BLK & UBK --> NFT
    RL --> NFT
    CUT & PFW --> NFT

    SH --> TC
    SHS --> TC

    MFA & MFR --> HOSTAPD

    SH -->|"save()"| SHAPES
    HOTPLUG -->|"on ifup lan: trafficctl restore"| SH
```

---

## Data Flow

### Dashboard (All Devices View)

```mermaid
sequenceDiagram
    participant B as Browser
    participant R as rpcd
    participant S as trafficctl summary
    participant BY as trafficctl totals

    B->>R: summary()
    R->>S: exec
    S->>S: read /proc/net/nf_conntrack
    S->>S: iw station dump (WiFi MACs)
    S->>S: brctl showmacs (bridge ports)
    S->>S: check nft block status
    S->>S: check tc class (shape status)
    S-->>B: JSON array of devices

    loop Every N seconds (poll)
        B->>R: bytes()
        R->>BY: exec
        BY->>BY: trafficctl bytes (conntrack; degraded under uncountered offload)
        BY->>BY: accumulate positive deltas into /tmp/trafficctl_totals.state
        BY-->>B: [{ip, bytes_in, bytes_out, bytes_*_total, …}]
        B->>B: calculate speed = delta_bytes / delta_time
        B->>B: paint the cumulative Bytes/TCP/UDP cells
    end
```

### Per-Device View

```mermaid
sequenceDiagram
    participant B as Browser
    participant R as rpcd
    participant D as trafficctl device
    participant DNS as trafficctl rdns

    B->>R: device(ip, proto)
    opt local names older than 60 s
        B->>R: names_list(), luci-rpc getDHCPLeases()
        Note over B: alias, then DHCPv4/v6 lease, names private destinations (#172)
    end
    R->>D: exec ip proto
    D->>D: conntrack grep src=ip
    D->>D: iw station dump (conn_type)
    D->>D: brctl showmacs (port name)
    D->>D: nft check (block status)
    D->>D: tc class check (shape status)
    D-->>B: {ip, name, mac, conn_type, connections[], ...}

    opt rDNS resolution (if enabled)
        B->>R: network.rrdns.lookup(addrs[], timeout, limit)
        Note over R: public destinations only, at most 16 new addresses per poll; a reply is kept even if a newer poll has started
        R-->>B: {ip1: "host1", ip2: "host2", ...}
    end
```

### Action Flow (Example: Apply Shaper)

```mermaid
sequenceDiagram
    participant B as Browser
    participant R as rpcd
    participant SH as trafficctl shape (shape.uc)
    participant TC as tc kernel
    participant FS as shapes.json

    B->>R: shape_add(ip, 10000, label)
    R->>SH: trafficctl shape add ip 10000 label
    SH->>TC: ensure root HTB qdisc (LAN device, IFB)
    SH->>TC: tc filter del ... handle <its own> (by handle, never by prio)
    SH->>TC: tc class add ... rate 10000kbit
    SH->>TC: tc qdisc add ... fq_codel
    SH->>TC: tc filter add ... match ip dst (LAN), match ip src (IFB)
    SH->>FS: write {ip, rate_kbit, classid, rate_kbit_up} to shapes.json
    SH-->>B: {"ok":true, "msg":"..."}

    Note over TC,FS: On reboot...
    FS->>SH: trafficctl restore (ifup lan) reads shapes.json
    SH->>TC: every record again, quietly
```

---

## Backend Modules

The backend is one ucode CLI, `/usr/sbin/trafficctl`, over the modules in
`/usr/share/ucode/trafficctl/` (`lib`, `net`, `ctl`, `report`, `limit`,
`shape`, `portfw`, `cut`, `history`, `notify`, `telegram`). Up to 1.30.x it
was shell: one script per command in `/usr/libexec/trafficctl/` and the
sourced `trafficctl-fw.sh`. Those are gone from 2.0.0.

### Key Functions

| Function | Implementation |
|----------|----------------|
| `limit.wan_device` | the WAN's `l3_device` from ubus, then `network.wan.device`/`.ifname` from uci, then the default route |
| `net.lan_device` | `network.lan.device` from uci (fallback to `.ifname`, then `br-lan`) |
| `lib.valid_ip` | dotted quad, octet range check, no leading zeros; refuses a NUL byte |
| `report.wifi_ifaces` | the `wifi-iface` sections of `/etc/config/wireless` with their MAC filter |

The limiter is `trafficctl/files/usr/share/ucode/trafficctl/limit.uc`
behind `trafficctl ratelimit`:

| Function | Implementation |
|----------|----------------|
| `limit.add` | `netdev tm_ratelimit`: `ip daddr ... limit rate over ... drop` on every LAN device's egress chain `dl_<dev>` (WAN ingress chain `dl` on kernels without egress), `ip saddr ...` on every bridge port's ingress chain `ul_<port>`; in `each` mode one meter per chain, `tctl_m_<slug>_<chain>`. One `nft` command per rule, so a device that refuses its rule is logged and reported (`partial`) and the rules on the other devices stay |
| `limit.remove` | rules by exact comment and handle across all chains, then the meter sets those rules named (nftables 1.1 keeps them), then the IPv6 address set |
| `limit.remove_legacy` | a limit from before v1.13.2, commented after the caller's label (`rl_ratelimit_tg` from the bot): only the rules naming exactly this target, `ip daddr` for download and `ip saddr` for upload, then their meters |
| `limit.restore` | the `ratelimit` records of `rules.json`, part of `trafficctl restore` on `ifup lan`; a limit still live is replaced, a record that fails is logged and the rest go on |

The shaper is `trafficctl/files/usr/share/ucode/trafficctl/shape.uc`
behind `trafficctl shape`:

| Function | Implementation |
|----------|----------------|
| `shape.apply` | the classid from `shapes.json` or `alloc_classid`; the root HTB (`ensure_root`, declined over a foreign root qdisc), then class, fq_codel leaf and `u32 match ip dst` filter on the LAN device; with an IFB, the same on `tctl-ifb0` with `match ip src`, fed by `mirred` from every bridge port's ingress (`limit.ingress_devices`); then the record |
| `shape.remove` | filters, leaf and class on both devices (the derived classid for a record from before allocation), then the record |
| `detach` | a shape's u32 filters **by handle**, found in `tc filter show`: a delete by prio with no handle removes every filter of that prio on the device, which up to v1.30.x left only the last shape applied in force |
| `shape.restore` | every record of `shapes.json`, part of `trafficctl restore` on `ifup lan`, whatever `persist_rules` says; nothing in the activity log |

The block itself is ucode since the CLI took over `block`/`unblock`:
`ctl.block_add` inserts `ip saddr <ip> counter drop comment "tctl_block_<slug>"`
and, with a MAC, `meta nfproto ipv6 ether saddr <mac> counter drop comment
"tctl_block_<slug>_mac"` into `inet fw4 forward`, the same text v1.30.0
wrote, so either version removes the other's blocks; `ctl.block_remove`
deletes by handle after reading the chain with `nft -j`.

### Reading the rules back (ucode)

Everything that reads the limiter's and the shaper's rules back for a
report (`trafficctl ratelimit-stats`, `shape-stats`, `rules`) is in
`trafficctl/files/usr/share/ucode/trafficctl/ctl.uc`:

- nft rules come from `nft -j list chain inet fw4 forward` and
  `nft -j list table netdev tm_ratelimit`. A rule is told by its comment
  (its handle is carried along for the caller), and an address is the whole
  `ip daddr`/`ip saddr` field; of the expressions only matches, limits,
  meters, counters and the verdict are read. A block is a drop rule whose
  comment starts with `tctl_block_` on its `ip saddr`, since blocks written
  before v1.13.2 carry the caller's label there, or whose comment is exactly
  `tctl_block_<slug>_mac` (the IPv6 half). Rates convert as
  the shell did: nft's unit steps of 1024, then SI kbit rounded to the
  nearest. A per-address meter is `meter` in nftables 1.0 and a dynamic set
  the rule adds to (`set` with a limit `stmt`) in 1.1; both read as `each`.
- There is no text fallback for nft. `nft -j` needs nftables built with JSON,
  and firewall4, which this package depends on, depends on `nftables-json`
  (checked in the 22.03.7 and 25.12.4 rootfs).
- tc stays text: iproute2 5.15 (22.03) prints `tc -j class` as text, and
  `tc -j qdisc` reports the fq_codel target in kernel microseconds (4999 for
  `5ms`), which would change the reported figure.

`tools/ci/live-readers.sh` (the `live-readers` job in `compat.yml`) builds real
blocks, limits and shapes with the current writers in the 22.03.7 and 25.12.4
rootfs and compares the v1.30.0 readers with the CLI on that state. The
bridge has two dummy ports, so the upload rules land on more than one
`ul_<port>` chain. The container runs on the CI host's kernel, which has the
netdev egress hook, so the job never takes the WAN-ingress `dl` fallback that
22.03's 5.10 kernel needs. The second port is also where the each-mode
writer bug of 1.30.4 and earlier showed on 22.03: every `ul_<port>` chain got
the same meter name, nftables 1.0.2 refused the second one ("Resource busy")
and `ul_lan2` had no IPv4 upload rule. Since 1.30.5 every chain has its own
meter, and the job checks that `ul_lan2` holds the upload rule of each
each-mode target before it compares the readers.

---

## tc/HTB Hierarchy

Traffic shaping uses a single HTB qdisc on the LAN bridge egress (br-lan). This controls download speed to LAN devices.

```mermaid
graph TD
    ROOT["root qdisc<br/>handle 1: htb<br/>default fffe<br/>r2q 10"]

    ROOT_CLASS["class 1:1<br/>htb rate 1000mbit<br/>ceil 1000mbit<br/>(root class)"]

    DEFAULT["class 1:fffe<br/>htb rate 1000mbit<br/>prio 0<br/>(unshaped traffic)"]

    FQ_DEFAULT["qdisc fq_codel<br/>(fair queuing)"]

    DEV_A["class 1:164<br/>htb rate 10000kbit<br/>ceil 10000kbit<br/>(192.168.1.100)"]

    FQ_A["qdisc fq_codel"]

    DEV_B["class 1:165<br/>htb rate 5000kbit<br/>ceil 5000kbit<br/>(192.168.1.101)"]

    FQ_B["qdisc fq_codel"]

    FILTER_A["filter u32<br/>match ip dst 192.168.1.100/32<br/>flowid 1:164"]

    FILTER_B["filter u32<br/>match ip dst 192.168.1.101/32<br/>flowid 1:165"]

    ROOT --> ROOT_CLASS
    ROOT_CLASS --> DEFAULT
    ROOT_CLASS --> DEV_A
    ROOT_CLASS --> DEV_B
    DEFAULT --> FQ_DEFAULT
    DEV_A --> FQ_A
    DEV_B --> FQ_B
    FILTER_A -.->|"classify"| DEV_A
    FILTER_B -.->|"classify"| DEV_B
```

### Class ID Allocation

A device's class ID is **allocated, not derived from its address**, and stored
in `shapes.json` next to the rate:

```json
{"ip":"192.168.1.100","rate_kbit":10000,"classid":"1:2","rate_kbit_up":2000}
```

- `alloc_classid` hands out the lowest free minor in `2..65533`, checking both
  `shapes.json` and the live `tc class show` on the LAN and IFB devices.
- `lookup_classid` reads the recorded minor, so a device keeps its class for as
  long as it is shaped, and `trafficctl shape-stats` maps class to IP from
  `shapes.json` alone.
- `1:1` (root) and `1:fffe` (default, unshaped) are reserved and never allocated.

The original derivation, `1:<hex(third_octet * 256 + fourth_octet)>`, put
`192.168.0.1` on the root class `1:1` (shaping it tore down every other
device's shape), put `x.x.255.254` on the default class, and collided across
subnets: `192.168.1.50` and `10.0.1.50` both mapped to `1:132`. It survives
only as `legacy_classid`, used to remove shapes persisted before the change.

### Filter Matching

A u32 filter routes packets to the correct class:

```
tc filter add dev br-lan parent 1:0 prio 10 protocol ip u32 \
    match ip dst <IP>/32 flowid 1:<hex_id>
```

All shapes share prio 10, so a filter is removed by its handle, found in
`tc filter show` by its flowid or its match key (`filter_handles` in `shape.uc`). A
u32 delete without a handle removes every filter of that prio on the device:
up to v1.30.6 that is what removing or re-applying one shape did, leaving only
the last shape applied in force.

---

## Interface Detection

The system detects how each device is connected (WiFi band or LAN port):

```mermaid
graph LR
    MAC["Device MAC"]

    subgraph "WiFi check"
        IW["iw dev <iface> station dump"]
        CH["iw dev <iface> info → channel"]
        BAND["ch ≤ 14 → 2.4G<br/>ch ≤ 177 → 5G<br/>else → 6G"]
    end

    subgraph "Bridge check (fallback)"
        BRCTL["brctl showmacs br-lan"]
        SYSFS["/sys/class/net/br-lan/brif/*/port_no"]
        PORT["port_no → interface name<br/>(lan2, lan3, lan4)"]
    end

    MAC --> IW
    IW -->|"found"| CH --> BAND
    IW -->|"not found"| BRCTL --> SYSFS --> PORT
```

---

## Polling Architecture

The frontend uses independent polling loops:

| Poll | Interval | Script | Purpose |
|------|----------|--------|---------|
| Bytes | Configurable (default 2s, 1s–5s, or off) | `trafficctl totals` | Bandwidth speed = delta bytes / delta time, **and** the cumulative Bytes/TCP/UDP columns. This poll is also what advances the lifetime totals — with the page closed and no Prometheus scraper, they stand still |
| Interfaces | Same tick as Bytes, only while the Overview panel is open | `trafficctl ifaces` | Per-interface throughput for the global overview. Deliberately has no timer of its own, so it inherits the Poll interval |
| Drops | 5s | `trafficctl ratelimit-stats` | nft policer drop counters |
| Shape stats | 5s | `trafficctl shape-stats` | tc class stats (backlog, drops, overlimits) |
| Summary | On-demand / auto-refresh (5s–60s) | `trafficctl summary` | Full device list refresh. The reverse-DNS refresh and the DPI collection it starts run detached and never hold up the poll |

### Speed Calculation

Speed is calculated as `(bytes_now - bytes_prev) / dt` for both download and upload. A spike filter caps values at 1 Gbit/s (125 MB/s) to discard counter resets. The frontend maintains two histories per device:

- `_speedHistory` -- sliding window (trimmed to avgWindow/pollInterval samples) for sparkline and averaging.
- `_fullHistory` -- never trimmed, used by the popup graph to show the entire session.

### Graph Features

Two rendering contexts use the same `renderFullGraph()` function:

**Hover popup** (any sparkline): interactive SVG overlay.
**Inline device graph** (device detail view): static SVG rendered below the action buttons when a specific device is selected. Updates on every bytes poll.

Both share:
- Dual lines: download (solid blue) + upload (dashed green)
- Gradient area fill with linear gradient
- Min/max band (rolling window ±5 points)
- Rate limit line (from shapeMap or summary data)
- Nice Y-axis ticks (multiples of 100/500 Kbit/s, min 5 grid lines)
- 98th percentile scaling (outliers don't crush the graph)

The popup additionally has an interactive crosshair with precise DL/UL values.

Polling stops when:
- The browser tab is hidden (`document.hidden === true`).
- The user switches to per-device view (only device-specific polls run).
- The user sets poll to "Off".
- The user navigates away (timers cleared in `handleTeardown()`).

---

## WiFi MAC Filtering

WiFi MAC filtering does not hardcode interface names. It dynamically discovers all wifi-iface sections:

```sh
uci show wireless | grep '=wifi-iface' | cut -d= -f1
```

This returns paths like `wireless.default_radio0`, `wireless.default_radio1`, etc. The scripts then:
1. Set `macfilter=deny` on each interface with no policy or `macfilter=disable` (UCI); an `allow` list is kept.
2. Add/remove the target MAC from each interface's `maclist` (UCI).
3. `uci commit wireless` persists the change.
4. At runtime, use `hostapd_cli` to apply immediately without wifi reload:
   - **Block:** `hostapd_cli -i wlanX deny_acl ADD_MAC <mac>` + `hostapd_cli -i wlanX deauthenticate <mac>`
   - **Unblock:** `hostapd_cli -i wlanX deny_acl DEL_MAC <mac>`

This approach disconnects only the target client. All other WiFi clients remain connected.

`hostapd_cli` comes from `hostapd-utils`, which `trafficctl-wifi` pulls in and the `trafficctl` backend does not depend on (it can only be selected with a hostapd/wpad variant, so the dependency would block wired-only builds). Without it step 4 falls back to `ubus call hostapd.<iface> del_client` with a one-hour `ban_time`, reported as `"enforcement":"ban"`. With no wifi-iface at all the scripts answer `"no wifi interfaces found"` and touch nothing. `trafficctl device` reports `none` / `temporary` / `full` as `wifi_filter`, and the view hides or annotates the Block WiFi button from it.

The WiFi deny is `trafficctl macfilter-add` / `macfilter-remove` (`ctl.macfilter`). Every `hostapd_cli` call runs under a 3 s timeout: a hostapd that stopped answering its control socket used to hang the rpcd call until rpcd killed it, with the maclist written and nothing reported. A call that times out counts as no `hostapd_cli` for that AP, so it falls back to the ubus ban. With several APs the reply carries the weakest outcome (`none` < `ban` < `acl`): a block applied on one radio and missed on the other leaves the device a radio to join.

A maclist entry on an interface whose `macfilter` is unset or `disable` does nothing: hostapd ignores the list. That happens when someone switches filtering off after a block, or edits `/etc/config/wireless` by hand. `rules-list` still lists such a MAC, with enforcement `filter-off` and `applied: false`, and the Rules tab shows it as "Saved, MAC filter off", unless it is in the running ACL or under a ubus ban. Blocking WiFi for the device again sets `macfilter=deny` (from unset or `disable`) and puts it in force.

---

## Persistence

| Feature | Persisted | Storage | Rationale |
|---------|-----------|---------|-----------|
| Shaping (tc/HTB) | Always | `/etc/trafficctl/shapes.json` | Long-term bandwidth allocation |
| Rate limiting (nft policer) | Optional (`persist_rules`) | `/etc/trafficctl/rules.json` | Configurable -- may be temporary or permanent |
| Internet blocking | Optional (`persist_rules`) | `/etc/trafficctl/rules.json` | Configurable -- may be temporary or permanent |
| WiFi MAC filtering | Always | `uci commit wireless` | Committed to `/etc/config/wireless` |
| Usage history | When `history.enabled` | `<history.dir>/<period>.tsv`, `<period>.if.tsv` | Durable per-period device and interface totals |

The hotplug script triggers on `ACTION=ifup` and `INTERFACE=lan`, with a readiness loop (waits up to 10s for tc to be available on the bridge device), and runs `trafficctl restore`: the blocks, the limits, the shapes, the port-forward controls and a kept cut, each in its own `try`, so one that fails does not keep the others from coming back. When `persist_rules` is enabled, blocks and ratelimits are saved/removed from `/etc/trafficctl/rules.json`; shapes always go to `shapes.json`.

The saved blocks come back through `trafficctl restore` (`ctl.restore`). At boot `ifup lan` can come before fw4 has loaded its ruleset, so it waits up to 10 s for `inet fw4`; a block already in the chain (lan going up again without a fw4 reload) is not inserted twice, and a record whose address does not validate is logged and skipped while the rest are restored. The limits (`limit.restore`), the shapes (`shape.restore`), the port-forward records (`portfw.restore`) and a cut kept across the reboot (`cut restore`, at its original deadline) come back through the same command. Up to 1.30.x the hook restored the port controls and the cut itself.

`rules.json` is written by `lib.persist_save`/`persist_remove` only. They take v1.30's mkdir lock `/tmp/trafficctl_rules.lock.d`, wait 5 s for it and then take it over from a holder that was killed, and write v1.30's bytes, so a 1.30.x writer still running during the upgrade and a downgrade both work with the file.

The DHCP hook (`dhcp/99-trafficctl-newdevice`) runs `trafficctl newdevice` with dnsmasq's `ACTION`, `MACADDR`, `IPADDR` and `HOSTNAME`: the Telegram new-device queue, then the default limit through the seen-MAC ledger `/etc/trafficctl/seen_macs` (seeded on the first run, which applies nothing; a MAC is marked before the limit is applied). A device that already has a limit, live or saved, is left alone.

<!-- PR8 history -->
### Usage history (ucode)

`trafficctl history` (`trafficctl/files/usr/share/ucode/trafficctl/history.uc`)
keeps per-period totals (a month, an ISO week or a day) for every device and
interface. The procd service `trafficctl-history` runs
`/usr/sbin/trafficctl history keeper`, one process that samples the
lifetime totals and the interfaces every `sample_interval` seconds (the
interface series into a tmpfs accumulator) and flushes every `interval`
seconds:

- The device series folds the growth of the lifetime totals (`net.totals`)
  since the tmpfs cursor; a value below the cursor rebaselines and adds
  nothing. The interface series adds a restarted `/proc/net/dev` counter as
  it stands (#111).
- The store is the v1.30.0 TSV layout with its `# trafficctl-history 1` and
  `# trafficctl-history-if 1` headers, period file names, cursors and stamp
  file, so either version reads what the other wrote. Each write goes to a
  temp file in the same directory and is renamed into place.
- `dir` may be a network share. The keeper runs each flush as a child,
  `timeout 15 trafficctl history flush-now`, under a 20 s kill of its own
  (22.03 has no `timeout(1)`), so a stalled NFS mount costs one interval and
  sets the error that `status` reports, and the keeper goes on. The bound
  holds unless the kernel cannot kill the writer: `system()` waits for the
  child after SIGKILL, and a writer in uninterruptible sleep (a hard NFS
  mount) dies only when its I/O returns.
- A period file that exists and cannot be read (EIO, mode 000) is never
  rewritten: the flush fails with `read failed` and the cursor stays put.
- Period ids are computed in the local zone with a hand-written ISO week
  (2026 has 53 weeks); `tests/test_history.sh` checks them against
  `date +%G-W%V`.
<!-- end PR8 history -->

---

## Telegram Bot

Optional long-polling daemon in ucode (`trafficctl.telegram`), its own package
`trafficctl-telegram`. procd runs `/usr/libexec/trafficctl/trafficctl-telegram.uc`,
a process that imports only `lib` and the bot, so the resident bot does not
load the CLI's other modules; `trafficctl telegram` runs the same file.

```
Telegram API  ←──curl long poll──  trafficctl-telegram.uc (procd)
                                        │
                                        ├── trafficctl summary (device list)
                                        ├── trafficctl block / unblock
                                        ├── trafficctl macfilter-add / macfilter-remove
                                        ├── trafficctl ratelimit
                                        ├── trafficctl shape
                                        ├── trafficctl rules (/blocked)
                                        ├── trafficctl names
                                        └── ubus call hostapd.* (kick)
```

- **Polling:** `getUpdates?timeout=N` acts as both fetch and sleep — no separate timer needed.
- **Security:** Only responds to messages from the configured `chat_id`. Unauthorized messages are silently dropped. Callback addresses and rates are validated before a command line is built, and the token reaches curl in a config on stdin, never in argv.
- **Device cache:** Summary output is cached for 5 seconds in `/tmp/trafficctl_tg_devices.json`.
- **No ubus calls in the bot's process:** on 25.12 one leaves uloop's SIGTERM handler behind and the bot no longer stops; the kick runs the `ubus` program.
- **Notifications:** since 1.31 the bot only takes commands. New device and known device messages come from `trafficctl.notify` (`notify.uc`): its device scan runs as `/etc/init.d/trafficctl-notify` and keeps the bot's ledger, `/etc/trafficctl/telegram_known.json`; the Telegram sender (`notify_telegram`) uses the bot's token and chat unless it has its own. Every event also goes out on ubus (`trafficctl.notify`) and to `/etc/hotplug.d/trafficctl/`. See `docs/API.md`, "Notifications".
- **Configuration:** UCI section `trafficctl.telegram` with token, chat_id and button toggles. Token is masked (never returned to the frontend).
- **Init:** procd `respawn 3600 5 5` + `service_triggers` for auto-reload on UCI commit.

---

## Security Model

- All script execution is gated by rpcd ACLs (`luci-app-trafficctl.json`).
- Only authenticated LuCI admin users can invoke scripts.
- IP validation: regex + octet range (0–255) before any operation.
- Label/comment sanitization: `tr -cd 'a-zA-Z0-9_.-'` strips injection characters.
- Protocol parameter: `case` whitelist (`tcp|udp|all`), not interpolated.
- No user-supplied strings are passed to shell eval.
- File locking for concurrent `shapes.json` writes (the mkdir lock `/tmp/trafficctl_shapes.lock.d`, shared with the shell shaper of older releases).
- Telegram bot token stored in UCI with file mode 0600; token is masked in rpcd responses (`***`).
