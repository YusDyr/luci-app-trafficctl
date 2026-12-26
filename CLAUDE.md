# CLAUDE.md

## Project

luci-app-trafficctl — OpenWrt LuCI plugin for real-time traffic monitoring and per-device control (block, rate-limit, shape, WiFi deny).

## Target Platform

- OpenWrt 23.x (kernel 5.15+)
- Router: 192.168.0.1, shell is **fish** (use `ssh root@192.168.0.1 sh -c '"command"'` or pipe via stdin)
- Firewall: fw4 / nftables
- Shell scripts: POSIX sh / dash (NOT bash) — no arrays, no `[[`, no `<<<`
- BusyBox utilities (limited awk, no gawk features like match() with arrays)

## Directory Structure

The repository is a feed with two package directories (feed-compatible
layout — `./scripts/feeds update` finds each Makefile with `-mindepth 1`).
All packages are released in lockstep with the same PKG_VERSION.

- `trafficctl/`: the backend, openwrt/packages style (`package.mk`). Owns the
  helpers, `/etc/config/trafficctl` (the conffile), init.d, hotplug.d, keep.d
  and the metrics CGI. Its Makefile copies `files/` whole, and the bot's tree
  `files-telegram/` into `trafficctl-telegram`, so a new file needs no Makefile
  change; `tests/test_package_split.sh` pins the two trees and the modes git
  keeps for them. The openwrt/packages copy of the Makefile does not copy
  trees: its CONTRIBUTING.md wants the init scripts, the UCI config,
  uci-defaults, hotplug and keep.d in the feed's own `files/`, so they are
  copied there under flat names (`trafficctl-cut.init`, ...) and the program
  files are installed one per line. The feed CI formats `*.init` with
  `shfmt -sr -s`, so the init scripts here follow that format
  (`> /dev/null`, with the space; the ShellCheck job checks it). The same Makefile builds `trafficctl-telegram`, the bot
  (`telegram.uc`, its entry point and its init script), with
  `DEPENDS:=+trafficctl +curl`, and since 2.2.0 two dependency-only packages with no files: `trafficctl-shaper`
  (`+tc +kmod-sched-core +kmod-ifb`) and `trafficctl-wifi`
  (`+iw +hostapd-utils`). trafficctl itself no longer depends on tc, iw or
  curl; a table above `Package/trafficctl` says what needs each dependency.
  The optional parts' code stays in trafficctl (ucode's `require()` cannot
  load a module a package may lack), and checks for its tools at run time:
  no tc → `shape add` names trafficctl-shaper, restore logs one line;
  no curl → a sender replies `curl is not installed`. `trafficctl device`
  reports `shaping` (none/nohtb/download/full) next to `wifi_filter`.
  Since 2.3.0 a third one, `trafficctl-full`, pulls in trafficctl and all
  three parts (`+trafficctl +trafficctl-shaper +trafficctl-wifi
  +trafficctl-telegram`). Every part pins the others with
  `EXTRA_DEPENDS:=... (=$(PKG_VERSION)-r$(PKG_RELEASE))`, as in-tree split
  packages do; build-ipk/apk.sh pin the same exact release.
- `luci-app-trafficctl/`: the web interface (`luci.mk`). Owns the views, the
  rpcd plugin, menu.d, acl.d and po/.
  `LUCI_DEPENDS:=+trafficctl +trafficctl-full ...`: the web interface always
  comes with every part; a smaller install (trafficctl plus chosen parts) is
  headless only. README "Which packages to install" lists the combinations.

Releases up to 1.28.x were one package, `luci-app-trafficctl`, holding all of
it. The upgrade moves the backend files and the conffile to `trafficctl`:
trafficctl's control carries `Replaces: luci-app-trafficctl` (ipk) /
`replaces:luci-app-trafficctl` (apk), never CONFLICTS (that breaks the
upgrade), and both postinsts remove `/etc/config/trafficctl-opkg.backup`, the
copy opkg leaves when a modified conffile changes owner. The backend's
dependencies are repeated on luci-app-trafficctl: otherwise opkg removes
conntrack, curl, iw and hostapd-utils as orphans of the old package in the same
run that installs trafficctl (`tests/test_upgrade.sh` checks this). curl, tc
and iw, trafficctl's dependencies up to 2.1.x, are repeated for the same reason
(apk prunes what nothing requires). hostapd-utils is on trafficctl-wifi, never
on trafficctl: it can only be selected with a hostapd/wpad variant, so there it
would block wired-only builds. Every hostapd_cli call checks `command -v` first, runs
under a 3 s timeout, and falls back to a timed ubus ban; `wifi_filter`
(none/temporary/full, emitted by `trafficctl device`) lets the view hide or
qualify the WiFi block button.

```
trafficctl/
  Makefile                                  — OpenWrt package Makefile (package.mk, $(CP) of files/ and files-telegram/)
  files/usr/sbin/trafficctl                 — ucode CLI: subnets, names, rdns, rdns-refresh, ifaces, bytes, totals, ratelimit-stats, shape-stats, rules, summary, device, metrics, netify, block, unblock, macfilter-add, macfilter-remove, newdevice, restore, cut, portfw, history, ratelimit, shape, notify, telegram, telegram-test
  files/usr/share/ucode/trafficctl/
    lib.uc                                  — Shared ucode helpers, also the command reply, awk field split and nft rule deletion every module uses; its header is the API doc
    net.uc                                  — Subnets, interface roles, reverse DNS, byte samples, lifetime totals
    ctl.uc                                  — nft -j/tc readers (limits, blocks, shapes, the Rules tab list); the block, the WiFi deny, the DHCP hook (newdevice) and the block restore
    report.uc                               — Read-only reports: summary, device detail, Prometheus exporter, netifyd DPI
    cut.uc                                  — Global internet cut: the nft -f ruleset, its state, the keeper loop
    portfw.uc                               — Port-forward list and inbound pause/limit (inet tctl_pfw)
    router.uc                               — The router itself: uplink and its WiFi network, Travelmate, temperatures, the login password check
    group.uc                                — Device groups (silver/gold/platinum): MACs and limits in uci, marks in inet tctl_group, SQM set up for the queueing
    history.uc                              — Durable usage history: flush, keeper, read, periods, prune, status
    limit.uc                                — The per-device limiter (netdev tm_ratelimit) and its restore
    shape.uc                                — The shaper (tc/HTB on the LAN device and an IFB), shapes.json and its restore
    notify.uc                               — Notification events (ubus trafficctl.notify, hotplug.d/trafficctl) and senders (telegram, ntfy, webhook, mail); the device scan
  files/etc/config/trafficctl                — UCI config (conffile, installed 0600)
  files/etc/init.d/
    trafficctl-history                      — procd keeper for the history store (`trafficctl history keeper`)
    trafficctl-cut                          — procd keeper for the global cut, `trafficctl cut keeper` (auto-revert + re-assert)
    trafficctl-notify                       — procd service for the new/known device scan (`trafficctl notify watch`), only when wanted
  files/etc/uci-defaults/80_trafficctl-notify — `trafficctl notify migrate` (the bot's notification options to notify_telegram)
  files/etc/hotplug.d/
    iface/99-trafficctl-shapes              — Restore on boot (ifup lan): `trafficctl restore` (blocks, rate limits, shapes, port-forward controls, a kept cut)
    dhcp/99-trafficctl-newdevice            — New device detection via DHCP events: runs `trafficctl newdevice`
  files/lib/upgrade/keep.d/trafficctl       — /etc/trafficctl/ kept across sysupgrade
  files/www/cgi-bin/trafficctl-metrics      — Prometheus scrape endpoint (CGI)
  files-telegram/                           — package trafficctl-telegram, copied whole
    usr/share/ucode/trafficctl/telegram.uc  — Telegram bot: commands, device menu, actions through the CLI
    usr/libexec/trafficctl/trafficctl-telegram.uc — The bot's process (imports lib + telegram only); run by its init script and `trafficctl telegram`
    etc/init.d/trafficctl-telegram          — procd init script for the bot

luci-app-trafficctl/
  Makefile                                  — OpenWrt package Makefile (LuCI)
  htdocs/luci-static/resources/view/trafficctl/
    status.js                               — Main frontend (single-file LuCI view, "Devices" tab)
    rules.js                                — "Rules" tab (all restrictions, offline devices included)
    portfw.js                               — "Port Forwards" tab (inbound traffic control)
    notify.js                               — "Notifications" tab (senders, their events, the device scan)
    history.js, settings.js                 — "History" and "Settings" tabs
    status.css                              — Frontend styles (shared by every view)
  htdocs/luci-static/resources/trafficctl/
    common.js                               — Module the views share (`'require trafficctl.common as common'`): the status.css loader, RPC_INT_MAX, the block/unblock/ratelimit/shape/macfilter_remove rpc declarations, fmtRate/fmtCeiling
  root/usr/share/rpcd/ucode/
    luci.trafficctl.uc                      — rpcd plugin (rpcd-mod-ucode, runs inside rpcd): settings, names, activity log in process; the rest via /usr/sbin/trafficctl through file.exec
  root/usr/share/luci/menu.d/, root/usr/share/rpcd/acl.d/ — menu entry and ACL
  po/templates/trafficctl.pot               — i18n template, named after the domain `trafficctl` (regenerate: `python3 tools/genpot.py`)
  po/<lang>/trafficctl.po                   — translations; built into usr/lib/lua/luci/i18n/trafficctl.<code>.lmo

docs/
  capture.js                                — Playwright screenshot/GIF automation (masks MACs & hostname)
```

## ucode Conventions

- Runs unchanged on ucode 2022-12-02 (OpenWrt 22.03) and later: CI tests both
  ends (`ucode-tests` job). `'use strict';`, tabs, single quotes,
  `import { a } from 'fs';`. Modules declare plain functions and end in one
  `export { ... };` (2022-12 wants a `;` after `export function`); call
  functions only after their declaration (no hoisting).
- External commands go through `lib.run`/`lines`/`sh`/`pipe` with every
  value in `lib.q()` (an argument list in `lib.qv()`); nothing else calls
  `popen`/`system` (`tests/lib/uc_cmd_lint.py`, run by
  `tests/test_security.sh`, which covers the rpcd plugin too).
- `match()`/`replace()`/`lc()` stop at a NUL byte: validate with the lib
  helpers, which refuse such strings, before matching untrusted input.
- On 2022-12 `unshift()` on an empty array leaves it empty: prepend with
  `[ x, ...arr ]`.
- `/etc/trafficctl/rules.json` is written by `lib.persist_save`/
  `persist_remove` only. They take v1.30's mkdir lock
  `/tmp/trafficctl_rules.lock.d` and write its bytes (compact, keys in the
  order type, ip, param, mode, param_up): a 1.30.x writer still running
  during the upgrade shares the lock, and a downgrade reads the file.
  Records are split by a scan that knows JSON strings (`array_objects`), so
  a label holding `},{` stays one record. Both return false when the file
  could not be read or rewritten, and every caller turns that into a
  `WARNING: rules.json could not be written` in its reply (`persist_warn`).
- Every writer of a state file (`rules.json`, `shapes.json`,
  `telegram_known.json`, `seen_macs`, `names`) holds that file's mkdir lock
  through `lib.with_lock`, from the read to the rename, released on every
  path. A restore reads its store through `lib.read_records`: a file that is
  no JSON array restores nothing, is reported once to syslog and the activity
  log, and is left untouched.
- The modules cache the uci cursor, the ubus connection and the interface
  dump for one run. A long-running caller calls `net.reset()` per request.
- The CLI compiles only the modules a command lists in its `NEEDS` table
  (compiling all of them takes a small router about a second): a command that
  uses another module must name it there (`tests/test_cli_modules.sh`).
- The bot queues what it sends (`post`) and sends it in the curl of the next
  `getUpdates` (`api`), over one TLS connection. Call `flush()` before anything
  that ends the process or the network.
- JSON output goes through `lib.to_json`, which keeps the shell backend's
  bytes. File paths go through `lib.path()`/the file helpers, so `TCTL_ROOT`
  can point a test at a scratch root.
- The rpcd plugin must reply with a JSON **object** (rpcd refuses a bare
  array): wrap with `{"result": ...}`. Each method's reply equals the v1.30.0
  shell plugin's (`tests/equiv.sh`).
- The plugin runs inside rpcd (rpcd-mod-ucode), one VM for every call: state
  is per request (`lib.reset()`, the caller in `x.who`), and anything slow
  (conntrack, nft, tc, hostapd, curl, a sleep) goes to the CLI through a
  deferred `file.exec` (`run_cli`), never in process: a blocked call blocks
  all of rpcd. Never call an object rpcd serves itself (session, file, uci,
  luci) synchronously: rpcd would wait on itself. Never `system()` with a
  timeout in process (`lib.run` with a timeout): it blocks SIGCHLD and eats
  rpcd's own child signals. rpcd validates every call against the declared
  types; `tests/lib/rpcd.uc` runs the plugin as rpcd does, for the tests.

## JavaScript Conventions

- **ES5 only** — no `let`, `const`, arrow functions, template literals, destructuring
- `var` everywhere, `function` keyword only
- LuCI globals available: `E()`, `_()`, `L`, `view`, `rpc`, `dom`, `ui`, `form`, `fs`
- `rpc.declare()` for ubus calls
- What more than one view needs lives in `resources/trafficctl/common.js`
  (`return baseclass.extend({...})`, loaded with
  `'require trafficctl.common as common';`, resolved by LuCI to
  `/luci-static/resources/trafficctl/common.js`). Every view requires it,
  which also loads status.css. A view takes what it uses into local names
  (`var fmtRate = common.fmtRate;`) so its functions and the tests that slice
  them keep calling plain names; common.js declares plain top-level functions
  for the same reason. portfw.js keeps its own `fmtRate` (0 shows as
  "0 kbit/s", not a dash). `tools/genpot.py` and the i18n and rpcd contract
  tests read common.js along with the views
- ESLint config: `.eslintrc.json` (no-var: off, prefer-const: off)
- Run `node --check status.js` for syntax validation

## Shell Script Conventions

The shell left is the hotplug hooks, the init scripts, uci-defaults, the
metrics CGI and the package scripts; everything else is ucode.

- Shebang: `#!/bin/sh`
- A hook hands over to the CLI (`exec /usr/sbin/trafficctl <command>`) rather
  than doing the work itself
- Use `2>/dev/null` on commands that may fail (nft, tc)

## Releases & Changelog

Releases are **fully automatic**: any `feat:` or `fix:` commit merged to `main` triggers version bump, tag, GitHub Release, and IPK build via `auto-release.yml`.

The bump sets PKG_VERSION in both Makefiles and `VERSION` in `lib.uc` (what `trafficctl --version` prints; `tests/test_release_bump.sh` checks they agree). The release also carries `trafficctl-<version>.tar.xz`, `git archive` of the tag with the top directory `luci-app-trafficctl-<version>/`, the source the openwrt/packages Makefile downloads.

**Commit message format (Conventional Commits):**

```
feat: add per-device DNS override
fix: handle empty chat_id in telegram bot
ci: add aarch64 compat test
refactor: extract rate-limit validation to helper
docs: update install instructions
chore: bump ESLint config
```

- `feat:` → minor version bump (1.2.0 → 1.3.0)
- `fix:` / `perf:` / `refactor:` → patch version bump (1.3.0 → 1.3.1)
- `feat!:` or `fix!:` (with `!`) → major version bump
- `ci:`, `docs:`, `test:`, `chore:`, `style:` → no release (they ride along in the next release's notes)

**Flow:** merge to main → CI passes → auto-release creates tag + release + IPK. No manual steps.

**Manual trigger:** `auto-release.yml` also supports `workflow_dispatch` to re-run.

**Package feed:** after each release, job `pages` in `auto-release.yml` runs `tools/build-feed.sh` (SDK image: `ipkg-make-index.sh` + `usign` for opkg, `apk mkndx --sign` for apk) and deploys a signed feed of that release to GitHub Pages (`https://yusdyr.github.io/luci-app-trafficctl/{opkg,apk,keys}/`). Only with the signing secrets; it needs Pages set to the "GitHub Actions" source.

**Upstream feed test:** `upstream-feed-test.yml` (workflow_dispatch) builds and runtime-tests `net/trafficctl` from a packages-fork branch (default `YusDyr/packages` `trafficctl-ci-test`) the way openwrt/packages' own CI does; run it on a sync before pushing it to the upstream PR. Details: `docs/DEVELOPMENT.md`, "CI".

**SDK cache:** every OpenWrt SDK build in CI (`tools/sdk-build.sh` in `auto-release.yml`/`compat.yml`, `tests/test_feed_install.sh` in `feed-install.yml`) carries the SDK's downloads, feed checkouts and compiled dependencies between runs with `actions/cache` + `tools/sdk-cache.sh`. Paths containing `trafficctl` are never cached, so our packages always build from scratch. Key and rules: `docs/DEVELOPMENT.md`, "OpenWrt SDK cache".

## Deployment

scp does NOT work to the router. Deploy files like this:

```sh
ssh root@192.168.0.1 sh -c '"cat > /path/to/file"' < local/file
# A module, and the CLI (also chmod):
ssh root@192.168.0.1 sh -c '"cat > /usr/share/ucode/trafficctl/limit.uc"' < trafficctl/files/usr/share/ucode/trafficctl/limit.uc
ssh root@192.168.0.1 sh -c '"cat > /usr/sbin/trafficctl && chmod +x /usr/sbin/trafficctl"' < trafficctl/files/usr/sbin/trafficctl
# Frontend:
ssh root@192.168.0.1 sh -c '"cat > /www/luci-static/resources/view/trafficctl/status.js"' < luci-app-trafficctl/htdocs/luci-static/resources/view/trafficctl/status.js
ssh root@192.168.0.1 sh -c '"cat > /www/luci-static/resources/view/trafficctl/status.css"' < luci-app-trafficctl/htdocs/luci-static/resources/view/trafficctl/status.css
ssh root@192.168.0.1 sh -c '"mkdir -p /www/luci-static/resources/trafficctl && cat > /www/luci-static/resources/trafficctl/common.js"' < luci-app-trafficctl/htdocs/luci-static/resources/trafficctl/common.js
```

## Key Technical Details

- Traffic data comes from `/proc/net/nf_conntrack` (conntrack parsing)
- Monitored sources = connected LAN subnets + subnets routed via a LAN next-hop (downstream routers) + `trafficctl.main.extra_subnets` (optional CIDRs); independently, any flow SNAT/masqueraded by this router (reply dst ≠ original src) is picked up as a forwarded client with zero config. Such devices get `conn_type: "routed"`.
- WiFi detection: `iw dev <iface> station dump` → list of connected MACs
- WiFi MAC filter: `hostapd_cli deny_acl ADD_MAC` + `deauthenticate` (no wifi reload)
- Limit targets may be a host, a CIDR (`10.0.20.0/24`), or `all`. Mode `each` (default for any block wider than /32) gives every address its own bucket via an nft `meter` keyed by address; `shared` caps the block in aggregate — a shared cap lets one device starve the rest, hence the default. **One meter per chain**, `tctl_m_<slug>_<chain>` (`limit.uc`): nftables 1.0 (22.03) binds a meter to the rule that declares it, so the old per-target name failed with "Resource busy" on every port after the first while the limit was reported applied; nftables 1.1 keeps a meter as a named set after its rules go, so `limit.remove` deletes the sets the removed rules named. A device that refuses its rule does not undo the others: the rules that went in stay, and the device and nft's reason are logged and reported (`ul_err`/`dl_err` of `limit.add`, `"partial":true`, `PARTIAL:` in `msg`); `ok` is false only when nothing went in. Re-applying, or the next `ifup lan`, fills the missing device in
- Limits and shapes are **bidirectional**: the limiter polices download at LAN **egress** on the bridge (`ip daddr`, chain `dl_<landev>`) — at WAN ingress a reply is still addressed to the router's masqueraded WAN address, since conntrack only restores the client address in prerouting, which runs after the netdev ingress hook (WAN ingress remains a fallback for kernels < 5.16 without the egress hook) and upload at LAN ingress (`ip saddr`, one `ul_<dev>` chain per device). The two hooks are asymmetric and both halves matter: **a netdev ingress hook bound to a bridge never sees bridged traffic** — packets are received on the bridge's ports — so `limit.ingress_devices` (the shaper uses it too) expands bridges to their `brif/*` ports; hooking `br-lan` matches nothing. **Egress is the mirror image**: the IP stack transmits to `br-lan`, so an egress hook on a PORT never fires for routed traffic and must bind the bridge itself (verified on kernel 6.12: br-lan egress counted every packet, ports counted none). `TCTL_SYSFS_NET` overrides the sysfs root for tests; the shaper builds a matching HTB class on the LAN device (`match ip dst`, download) and on an **IFB device** fed by `mirred` from LAN-side ingress (`match ip src`, upload). Upload must NOT be shaped at WAN egress: POSTROUTING has already masqueraded the source to the router's WAN address there, so a per-client src filter matches nothing. Needs `kmod-ifb`; without it the shaper applies download only and says so. Policing upload on the way *in* is what makes it work for routed/downstream clients. Both halves must be removed together
- tc/HTB shaping: the classid minor is **allocated**, not derived from the address, and persisted in `shapes.json` next to the rate. Deriving it from the last two octets (the original `1:<hex(o3*256+o4)>`) put `192.168.0.1` on the reserved root class `1:1` — so shaping it ran `tc class del ... 1:1` and tore down every other device's shape — put `x.x.255.254` on the default class `1:fffe`, and collided across subnets (`192.168.1.50` and `10.0.1.50` both mapped to `1:132`), which matters because routed/downstream clients live in other subnets. `lookup_classid` reads the recorded minor, `alloc_classid` hands out the lowest free one in 2..65533 (checking both the persisted file and live `tc` state), and `legacy_classid` reproduces the old derivation for the single purpose of cleaning up shapes persisted before the upgrade. Every reader maps address→classid purely from `shapes.json` (all record forms, `rate_kbit_up` included; a pre-allocation record maps to its derived class): `shape_classmap` (`ctl.uc`, JSON-parsed). `trafficctl shape-stats` skips classes it does not know rather than reconstructing an address, and the summary's `shape_kbit` looks the class up instead of deriving it. The shaper itself is `shape.uc` (`trafficctl shape`); `shapes.json` keeps the bytes and the mkdir lock `/tmp/trafficctl_shapes.lock.d` of the shell writer, so a downgrade still reads it
- A shape's u32 filters are deleted **by handle** (`shape.uc` `detach`, the handles read from `tc filter show`). A `tc filter del ... prio 10` with a match but no handle deletes every filter of that prio on the device: up to v1.30.x every shape added (the add detaches first) or removed took the filters of all the other shapes with it, and only the last one applied was in force, while their classes stayed and the UI showed them shaped. `tests/lib/tc-htb.sh` keeps that kernel behaviour, `tools/ci/live-shape.sh` checks it on a real kernel
- Reserved HTB classids: `1:1` (root), `1:fffe` (default) — never allocated
- `ensure_root` (`shape.uc`) only replaces a root qdisc it recognises as default (`pfifo_fast`, `fq_codel`, `noqueue`, `mq`, …) or HTB, which it takes for its own tree: an HTB root with a class `1:1` is reused, one without is replaced, so a foreign HTB hierarchy is not protected. Anything else — cake from SQM, HFSC — is somebody's QoS setup, so shaping declines instead of silently deleting it
- `shape.uc` holds the shapes.json lock from the classid lookup/allocation through the tc calls to the save (concurrent adds would otherwise pick the same minor), and `remove` derives the legacy classid only for a record that has none: an address with no record has no class to remove
- Firewall rule comments are derived from the **target**, not from the caller's label: `ctl.block_comment` (`ctl.uc`) / `limit.comment` (`limit.uc`). Labels used to build the comment, so LuCI (label `block_<ip>`) and the Telegram bot (label `tg`) produced different comments for the same device and neither could remove the other's rule — while still reporting success, because the removal loop always exits 0. Removal also matches the **full quoted comment**: a substring match meant unblocking `192.168.1.1` deleted the rule for `192.168.1.10`. A block written before v1.13.2 still carries a label (`tctl_block_tg`), and the Rules tab unblocks with an empty label; `trafficctl unblock` finds those by exact `ip saddr` and a comment starting with `tctl_block_`, and never by the label alone; `ctl.is_blocked` ("already blocked") tells a block the same way, so a drop of the operator's own on the address is not one. The v6 half goes in only after the v4 one, so a failed block leaves no half rule: v1.30.x deleted every `tctl_block_<label>` rule, so unblocking one device from Telegram lifted the Telegram blocks of all the others. Limits work the same way: `trafficctl ratelimit <t> 0 <label>` removes `rl_ratelimit_<label>` (download, `ip daddr <t>`) and `rl_ratelimit_<label>_ul` (upload, `ip saddr <t>`) only on rules naming exactly that target, then their meters (`limit.remove_legacy`, as main's #161)
- Burst calculation for tc: `rate_kbit * 125 / 100` (10ms of data, min 1600 bytes)
- nft limiter rates are written in **bytes/second**, `limit.rate_bytes` = kbit × 125 (SI, like tc and the UI). nft's `kbytes` is 1024 bytes — the old `rate_kbit / 8 kbytes` policed 2.4% high — and nft lists a rate in its largest whole unit, stepping by 1024 (1024000 bytes/second lists as `1000 kbytes/second`). The readers convert through `ctl.rate_kbit` on the `rate`/`rate_unit` of `nft -j`; never grep for `kbytes`. The ucode readers (`ctl.uc`) read nft only as JSON, telling rules by their comment and addresses by the whole field (a block is a drop on `ip saddr` whose comment starts with `tctl_block_`: before v1.13.2 the caller's label followed, and `trafficctl unblock` removes those too); there is no text fallback because firewall4 depends on `nftables-json`. A per-address bucket lists as `meter` on nftables 1.0 and as `add @set { ... }` on 1.1 (25.12); the v1.30.0 text readers missed the 1.1 form and reported such limits as `shared`. tc is read as text: `tc -j class` is text on 22.03's iproute2
- Persistent shapes stored in `/etc/trafficctl/shapes.json`
- Persistent blocks/ratelimits stored in `/etc/trafficctl/rules.json` (when `persist_rules` enabled)
- Note: Only `/etc/config/trafficctl` is tracked as a conffile for package upgrades. The runtime state under `/etc/trafficctl/` (names, shapes.json, rules.json, telegram_known.json) is not a conffile but IS listed in `trafficctl/files/lib/upgrade/keep.d/trafficctl`, because default sysupgrade preserves `/etc/config/*` only — without that file every device alias and shaping rule was lost on a firmware upgrade
- The config file holds the Telegram bot token and the metrics token, so it is kept at mode 0600. `uci` rewrites the file at the default mode on every commit, hence the single `lib.commit()` (`trafficctl/files/usr/share/ucode/trafficctl/lib.uc`) that re-applies the mode after each one. On ucode 2022-12 a named `cursor.commit()` fails with EINVAL, so it saves the deltas and commits that one config with the uci CLI. A commit that fails drops what it staged and returns false; every rpcd setter then replies `ok:false` instead of claiming the change
- Activity logging: `trafficctl.logging.log_file` is constrained to `/tmp/trafficctl/*` or `/var/log/*` and `max_lines` to 20..100000 (`lib.valid_log_file` / `log_max_lines`). The path is both an append target and a `tail`+`mv` rotation target, so an unconstrained value gave the write ACL an arbitrary root file read (via `activity_log`) and truncate — `max_lines=1` rounded the rotation keep-count to zero and emptied whatever the path pointed at. `activity_log` is a **write** method for that reason
- Global internet cut (all devices at once): own nft table `inet tctl_cut` with TWO chains, loaded as one atomic `nft -f` transaction. Own table because fw4 rebuilds `inet fw4` on every reload and the `ifup lan` restore hook does not fire for that — a rule placed there lapses silently while the UI still reads ON, which for this control is the worst failure. **The primary chain is at `prerouting` priority -300, not `forward`**: a forward rule only sees traffic the router FORWARDS, and on a router running a transparent proxy (podkop/sing-box, passwall, homeproxy) TPROXY intercepts at prerouting and delivers the packet LOCALLY — client→router is `input`, router→internet is `output`, neither leg is forwarded, so a forward-only cut misses the bulk of the traffic while reporting success. -300 (`raw`) is ahead of conntrack (-200), `mangle` (-150) and `dstnat` (-100) where those proxies hook. The forward chain at -190 is kept as a second layer. Locally-originated traffic never traverses prerouting, so the proxy's own outbound path, the router's tunnels and its DNS are untouched. **Rule order is a safety property**: `fib daddr type { local, broadcast, multicast } accept` comes FIRST, before anything that trusts the LAN device list, so LuCI/SSH/DNS/DHCP survive even if that list is wrong — a prerouting drop without that escape hatch is a total LAN lockout, which is also why the install must be atomic (rule-by-rule would apply the accepts that parse plus the drop). Interface matching rather than addresses so IPv4 **and** IPv6 are cut by the same rules (the per-device block is `ip saddr` and v4-only); at prerouting there is no `oifname` yet, so `fib daddr . iif oifname` asks the FIB the same question. Inbound port forwards are deliberately left alone. **Refuses to engage when no LAN device can be resolved** — the drop-all it would otherwise build black-holes the LAN too. `cut_coverage` reports `full`/`forward` from live kernel state; on a kernel without `nft_fib` the forward-only fallback is taken, and if a `tproxy` rule is detected in the ruleset that fallback **refuses** rather than installing a cut that misses proxied traffic. Engaged state lives in tmpfs (`/var/run/trafficctl/cut.state`): it is the one control that can lock out its own operator, so a reboot must clear it. "Keep after reboot" is its **own** opt-in writing `/etc/trafficctl/cut.state`, never the global `persist_rules` flag, restored on `ifup lan` at the original absolute deadline; deliberately not in `keep.d`. Auto-revert is enforced both by the procd keeper (`/etc/init.d/trafficctl-cut` runs `trafficctl cut keeper`, 5s tick, also re-asserts the rule; whether it runs is asked of procd, not pgrep) and independently by `cut_status`, which is why that is a **write** method. After loading, the prerouting chain is listed back and kept only if its FIRST rule is the router-local accept. The prerm runs `trafficctl cut release` and then removes the state files and the table without ucode, so a broken install cannot leave a cut behind
- Device groups (`trafficctl group`, `group.uc`): a device in neither `trafficctl.groups.gold` nor `.platinum` is Silver, so new ones need no action. Table `inet tctl_group` (forward, -150) marks each LAN flow by source MAC in ct mark and packet mark, bits 28-29 (1/2/3 = silver/gold/platinum); SQM's script `usr/lib/sqm/trafficctl_groups.qos` builds one HTB tree per direction (ceil = the group's limit, a twentieth of the line guaranteed to each) with cake per class. It is an SQM script because SQM rebuilds its qdiscs on every ifup. Download needs act_ctinfo (`kmod-sched-ctinfo`): at ingress conntrack has not seen the packet yet. `group link` points SQM at `router.uplink_device()`, which changes on a repeater; `live()` reads the kernel, so a group without effect is never reported as working
- Port-forward control: own nft table `inet tctl_pfw`, chains at forward/input priority -190 (post-DNAT, before the flowtable offload rule); pause = drop rule + conntrack flush, limit = `limit rate over` drop. Rule comments `tctl_pfw_<pause|limit>_<proto>_<ip|local>_<port>` are the source of truth for state, matched whole with their quotes (port 80 is not 8080). Open ports are commented `local`; v1.30 wrote `-` there, and such rules are still read and removed
- Device names: manual alias (`/etc/trafficctl/names`) > DHCP lease > cached reverse DNS. Routed devices have no lease here, so PTR (or an alias) is their only name source; `trafficctl.main.rdns_server` is a space-separated resolver list tried before the system resolver — point it at the downstream router. Lookups never block a poll: the summary reads the cache and spawns `trafficctl rdns-refresh` detached (max 8 IPs/poll, TTL `rdns_ttl`, `-` = negative cache). The device view's destination names go through `network.rrdns` from the browser (`rdnsPick`/`rdnsResolve` in status.js): at most `RDNS_BATCH` (16) new addresses per poll, because AdGuard Home on :53 drops a client's queries beyond 20/s without an answer and rrdns then waits its whole timeout; a reply is kept whichever poll asked for it (#165). rrdns' `port` argument is unusable over JSON (INT16 policy), so it always asks port 53. Private destinations never go to rrdns: `hostLabel` names them from the alias, then the DHCPv4/v6 lease (`names_list` + `luci-rpc getDHCPLeases`, cached by `localNamesCache` for `LOCAL_NAMES_TTL`, 60 s), else shows the bare address (#172)
- Netifyd (DPI) integration is optional and inert unless the agent is installed and its socket exists: **Agent v5's `netifyd.sock` is a request/response API that never streams flows** — telemetry comes from the socket SINK (`netify-sink-socket.json`, typically `tcp://127.0.0.1:1780`), auto-detected by `netify_endpoint`. The payload is the aggregator's `{"stats":[…]}` form (`application_id` = `"<id>.netify.<app>"`, separate `download`/`upload`); raw per-flow records are still handled for v4. `trafficctl netify collect` samples it into `/tmp/trafficctl_netify.json`, which the summary reads for the per-device `app` field and refreshes detached when older than `netify_interval`. Agent framing is undocumented, so flow records are parsed by field extraction (tolerant of newline-delimited and length-prefixed output) and totals are tracked per flow `digest` — the agent re-emits growing counters, so summing every sighting would multiply-count. Set `TCTL_NETIFY_FEED` to a recorded file to test without a socket
- Prometheus exporter (`trafficctl metrics`, off by default via `trafficctl.metrics.enabled`) writes OpenMetrics to stdout, so one implementation serves both a uhttpd CGI scrape endpoint (`/www/cgi-bin/trafficctl-metrics`, `?token=` required: an empty `metrics.token` answers 403) and a node_exporter textfile collector. **Raw conntrack sums are not monotonic** — a device's total drops when its flows expire — so positive deltas are accumulated into monotonic counters in `/tmp/trafficctl_metrics.state` (tmpfs: no flash wear, ~50 bytes/device); a decrease resyncs the baseline and adds nothing, because those bytes were already counted while the flows lived. Device names/MACs go on a `_info` metric, never as counter labels, so label churn doesn't fork a new time series. `metrics.apps` is off by default (device × application is a cardinality trap)
- IPv6 (#67): devices are keyed on their IPv4 address and nearly every rule matched `ip saddr`/`ip daddr`, so v6 walked past all of it — 9.96 Mbit/s over v4 against a 10 Mbit/s cap, 151 Mbit/s over v6. `ip6 saddr` is NOT the fix: SLAAC privacy extensions rotate a client's addresses, so such a rule stops matching silently. The v6 rules are keyed on the **MAC** instead, and only where the client's own frame is available: the per-device block and the **upload** half of the limiter each gain a second rule keyed on `ether saddr <mac>`. **The IPv6 scope expression differs by family**: the block is in `inet fw4 forward` and uses `meta nfproto ipv6`; the limiter's chains are NETDEV, where nft rejects that ("meta nfproto is only useful in the inet family" — verified with `nft --check` on nftables 1.1.1 / kernel 6.6), so they use `meta protocol ip6`. Scoping at all is required — an unscoped ether rule matches the same client's IPv4 too and polices it twice, halving the ceiling. That scoping is deliberate — IPv4 keeps being matched by exactly the rule it always was, so no v4 outcome depends on a MAC lookup that can fail. Download over v6 cannot be keyed on the MAC — at LAN egress the outgoing L2 header does not exist yet, so `ether daddr` is the previous hop's — and is matched on `ip6 daddr @tctl_v6_<slug>` instead. That set is **fed by the data path, never from an `ip -6 neigh` snapshot** (a stale set is a silent bypass): at LAN ingress the `_v6` rule `meta protocol ip6 ether saddr <mac> ip6 saddr != fe80::/10 update @set { ip6 saddr }` adds each source address with a 1 h timeout every packet renews, so a rotated privacy address is in from its first packet. Feed rule before the `_ul6` policer; set created before both rules and deleted after them (nft refuses to delete a set in use). Verified on kernel 6.12 with a netns client behind a bridge. Byte accounting, the shaper and port-forward control stay v4-only. `net.lookup_mac` **fails** rather than guessing for a client with no lease and no neighbour entry (downstream/`extra_subnets`), and `net.ip_is_nexthop` excludes downstream ROUTERS on purpose — their MAC is the source of every packet they forward, so a MAC rule would black-hole the whole subnet behind them. Both cases report `"ipv6":false` and say "IPv4 only" in `msg` (surfaced in LuCI and the bot) rather than an unqualified success. The v6 rules carry no address, so their comment (`tctl_block_<slug>_mac`, `rl_ratelimit_<slug>_ul6`/`_dl6`/`_v6`) is the only handle for removal — matched in FULL, closing quote included, because `_ul` is a prefix of `_ul6` and the slugs nest. `net.flush_v6` is required, not optional: `conntrack -D -s <v4>` only touches the v4 table, and under flow offload an established v6 flow is never re-evaluated against the new rule
- Speed measurement: conntrack bytes (BEFORE tc shaper), so reported speed may exceed shaped limit
- Byte counts under flow offload come from conntrack only, and stay accurate only with a counter-flagged flowtable (fw4 from 23.05 on: offload modes `*-counter`). The flowtable hooks netdev ingress, so offloaded packets never reach an inet forward chain at any priority and no nft rule can count them. fw4 on 22.03 declares the flowtable without `counter`: every sample is `degraded: true`, the UI hides speeds and totals, and syslog gets one hint per mode (disable offload or upgrade). Releases up to 1.30.x tried counter maps in `inet trafficctl_mon`; no OpenWrt kernel accepted them, and the postinst now deletes that table
- Spike filter: cap speed at 125 MB/s (1 Gbit/s), discard anomalous samples
- Y-axis scaling: 98th percentile, nice ticks (multiples of 100/500 Kbit/s, min 5 gridlines)
- Speed and byte units: ×1000 (SI network convention), not ×1024, on every tab (`fmtBytes` in status.js, history.js, portfw.js; `tests/test_bytes_ui.sh`)

## CSS / JS Display Gotcha

Elements hidden via a **CSS class** (`display:none` in `.tm-search-dropdown`, `.tm-search-clear`, `.tm-graph-popup`, `.tm-settings-body`, etc.) must be shown with an **explicit value** like `style.display = 'block'` (or `'inline'`, `'flex'`).  
Setting `style.display = ''` removes the inline override and lets the CSS class re-hide the element — it does **not** show it.

Elements hidden with an **inline style** (`style="display:none"` in the `E()` call) work the opposite way: `style.display = ''` correctly removes the inline style and the element becomes visible.

## UI Design Principles

- Colorblind-safe: blue-orange contrast (no red-green reliance)
- Inline pickers (mkInlinePick) instead of `<select>` for settings
- Settings panel collapsed by default (user expands on demand)
- Pointer cursor on interactive elements
- iOS-style toggles for boolean options
- Chip/pill style for column visibility toggles
- Recent devices quick-access bar (localStorage, MRU order, max 6, stores `{ip,name}`)
- Device picker (`searchSelect`) is seeded from DHCP leases at render time but must be kept current via `searchSelect.updateDevices(rows)` after each `callTrafficctl()` poll — otherwise only DHCP-known devices appear
- Command palette style search (filter by name/IP/MAC)
- Interactive graph popup on sparkline hover (crosshair, DL+UL, gradient fill, limit line)
- `fmtSpeed()`: no ".0" for whole numbers, SI units (×1000)

## i18n / lmo Rules

- `_()` msgids must not contain leading or trailing whitespace. The build-time tool `po2lmo` hashes the raw msgid with `sfh_hash()`, while the runtime `lmo` loader canonicalises the lookup key with `lmo_canon_hash()` (trimming trailing whitespace and collapsing whitespace runs). This asymmetry means a msgid with leading or trailing whitespace can never match its own `.lmo` entry.
  - Bad: ` _('Active: ')` or ` _(' flag should...')`
  - Good: ` _('Active:') + ' '` and `' ' + _('flag should...')`
- `.lmo` files must be generated with OpenWrt's `po2lmo`, not GNU `msgfmt`. `msgfmt` produces standard `.mo` files; LuCI expects the custom `lmo` format.
- PO files should include a standard gettext header (`Content-Type`, `Language`, `Project-Id-Version`, etc.).
- After deploying i18n changes, browser cache must be cleared and LuCI re-logged in because `rpcd` restarts and invalidates the session.

## Capture Script (docs/capture.js)

- Playwright (Chromium CDP on port 9222)
- Auto-masks MACs (`XX:XX:XX:XX`) and router hostname (`router.local`)
- Prefers Eugene-Asus / vivo-X200 as test targets
- Uses `clickApply()` (DOM evaluate) to bypass Playwright visibility limitations
- `ffmpeg` for GIF generation from frame sequences
