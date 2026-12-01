# Development Guide

---

## Prerequisites

- A Linux or macOS workstation
- An OpenWrt router (physical or QEMU) for testing
- SSH access to the router
- Basic familiarity with shell scripting and JavaScript

---

## Development Setup

### Option 1: Direct Deploy to Router (fastest iteration)

```sh
# Deploy the backend, the ucode modules and the CLI: the rpcd plugin imports
# lib.uc and runs /usr/sbin/trafficctl for every delegated method
ssh root@192.168.0.1 'mkdir -p /usr/share/ucode/trafficctl'
scp trafficctl/files/usr/share/ucode/trafficctl/*.uc root@192.168.0.1:/usr/share/ucode/trafficctl/
scp trafficctl/files/usr/sbin/trafficctl root@192.168.0.1:/usr/sbin/
ssh root@192.168.0.1 'chmod +x /usr/sbin/trafficctl'

# Deploy the rpcd plugin (rpcd-mod-ucode loads it, and the modules it imports,
# once when rpcd starts: restart rpcd after changing either)
scp luci-app-trafficctl/root/usr/share/rpcd/ucode/luci.trafficctl.uc root@192.168.0.1:/usr/share/rpcd/ucode/
ssh root@192.168.0.1 '/etc/init.d/rpcd restart'

# Deploy frontend
scp luci-app-trafficctl/htdocs/luci-static/resources/view/trafficctl/status.js \
    luci-app-trafficctl/htdocs/luci-static/resources/view/trafficctl/status.css \
    root@192.168.0.1:/www/luci-static/resources/view/trafficctl/
# The module every view requires (status.css loader, shared rpc declarations)
scp luci-app-trafficctl/htdocs/luci-static/resources/trafficctl/common.js \
    root@192.168.0.1:/www/luci-static/resources/trafficctl/
```

After deploying, hard-refresh the browser (Ctrl+Shift+R) to pick up JavaScript changes.

### Option 2: QEMU Virtual Router

```sh
# Download OpenWrt x86_64 image
wget https://downloads.openwrt.org/releases/23.05.4/targets/x86/64/openwrt-23.05.4-x86-64-generic-ext4-combined.img.gz
gunzip openwrt-23.05.4-x86-64-generic-ext4-combined.img.gz

qemu-system-x86_64 \
  -drive file=openwrt-23.05.4-x86-64-generic-ext4-combined.img,format=raw \
  -m 256M \
  -netdev user,id=wan,hostfwd=tcp::2222-:22,hostfwd=tcp::8080-:80 \
  -device virtio-net-pci,netdev=wan \
  -nographic

# Access: ssh -p 2222 root@localhost / http://localhost:8080
```

Install required packages:
```sh
opkg update && opkg install conntrack luci tc kmod-sched-core kmod-ifb iw
```

### Option 3: OpenWrt Build System (for .ipk packages)

```sh
git clone https://git.openwrt.org/openwrt/openwrt.git
cd openwrt && git checkout v23.05.4

echo "src-link trafficctl /path/to/luci-app-trafficctl" >> feeds.conf
./scripts/feeds update trafficctl
./scripts/feeds install luci-app-trafficctl   # links trafficctl too, as a dependency

make menuconfig  # Select: LuCI > Applications > luci-app-trafficctl
make package/trafficctl/compile package/luci-app-trafficctl/compile V=s
```

---

## Project Structure

```
luci-app-trafficctl/                     # repository
├── trafficctl/                          # package trafficctl: the backend
│   ├── Makefile                         # OpenWrt package build (package.mk, copies files/ and files-telegram/)
│   └── files/
│       ├── etc/
│       │   ├── config/trafficctl        # UCI config (the conffile)
│       │   ├── init.d/                  # trafficctl-history, trafficctl-cut, trafficctl-notify
│       │   └── hotplug.d/
│       │       ├── iface/99-trafficctl-shapes      # Restore on boot (blocks, limits, shapes via `trafficctl restore`)
│       │       └── dhcp/99-trafficctl-newdevice    # New-device detection: `trafficctl newdevice`
│       ├── lib/upgrade/keep.d/trafficctl          # /etc/trafficctl/ kept across sysupgrade
│       ├── usr/sbin/trafficctl          # The CLI (ucode): subnets, names, rdns, rdns-refresh, ifaces, bytes, totals,
│       │                                #   ratelimit-stats, shape-stats, rules, summary, device, metrics, netify,
│       │                                #   block, unblock, macfilter-add, macfilter-remove, newdevice, restore,
│       │                                #   cut, portfw, history, ratelimit, shape, notify, telegram, telegram-test
│       ├── usr/share/ucode/trafficctl/
│       │   ├── lib.uc                   # Shared helpers: uci/ubus, commands, nft rule deletion, JSON, validation, files, log, command replies
│       │   ├── net.uc                   # Subnets, interface roles, reverse DNS, byte samples, totals
│       │   ├── ctl.uc                   # nft/tc readers, the block, the WiFi deny, newdevice, restore
│       │   ├── report.uc                # Summary, device detail, Prometheus exporter, netifyd DPI
│       │   ├── cut.uc                   # Global internet cut: nft -f ruleset, state, keeper loop
│       │   ├── portfw.uc                # Port-forward list, pause, limit (inet tctl_pfw)
│       │   ├── history.uc               # Usage history store: flush, keeper, read, periods, prune
│       │   ├── limit.uc                 # Per-device limiter (netdev tm_ratelimit), its restore
│       │   └── shape.uc                 # Shaper (tc/HTB, IFB), shapes.json, its restore
│       ├── etc/hotplug.d/, etc/init.d/  # Hooks and procd services: each runs a `trafficctl` command
│       └── www/cgi-bin/trafficctl-metrics          # Prometheus scrape endpoint
│   └── files-telegram/                  # package trafficctl-telegram: the bot
│       ├── etc/init.d/trafficctl-telegram          # procd init script for the bot
│       ├── usr/libexec/trafficctl/trafficctl-telegram.uc  # The bot's process
│       └── usr/share/ucode/trafficctl/telegram.uc  # Commands, device menu, actions through the CLI
├── luci-app-trafficctl/                 # package luci-app-trafficctl: the web interface
│   ├── Makefile                         # OpenWrt package build (luci.mk), depends on trafficctl
│   ├── htdocs/luci-static/resources/view/trafficctl/
│   │   ├── status.js                    # "Devices" tab (ES5)
│   │   ├── rules.js                     # "Rules" tab
│   │   ├── portfw.js                    # "Port Forwards" tab
│   │   ├── history.js, notify.js, settings.js  # "History", "Notifications", "Settings" tabs
│   │   └── status.css                   # Frontend styles
│   ├── htdocs/luci-static/resources/trafficctl/
│   │   └── common.js                    # Shared by the views: status.css loader, rpc declarations, fmtRate/fmtCeiling
│   ├── root/usr/share/
│   │   ├── luci/menu.d/luci-app-trafficctl.json
│   │   └── rpcd/
│   │       ├── acl.d/luci-app-trafficctl.json
│   │       └── ucode/luci.trafficctl.uc # rpcd plugin (rpcd-mod-ucode): settings in process, the rest via the CLI
│   └── po/                              # i18n: templates/trafficctl.pot, <lang>/trafficctl.po
├── build-ipk.sh, build-apk.sh           # Standalone builders, emit every package
├── docs/                                # Documentation
├── .github/workflows/                   # CI
└── .eslintrc.json                       # ES5 linting config
```

---

## Code Style

### Shell Scripts

The shell left is the hotplug hooks, the init scripts, uci-defaults, the
metrics CGI and the package scripts. The backend itself is ucode (see
`CLAUDE.md`, "ucode Conventions").

- `#!/bin/sh` — POSIX sh (BusyBox ash/dash). No bashisms.
- A hook hands over to `/usr/sbin/trafficctl` rather than doing the work itself.
- Use `2>/dev/null` on commands that may fail.
- Quote all variable expansions.

**Allowed:**
```sh
local var="value"        # local variables (in functions)
$((expr))                # arithmetic
case/esac                # pattern matching
[ condition ]            # POSIX test
$(command)               # command substitution
```

**Forbidden:**
```sh
[[ condition ]]          # bash-only extended test
declare -A               # bash associative arrays
${var,,}                 # bash case modification
<(command)               # process substitution
function name {}         # use name() {} instead
```

### JavaScript

- ES5 syntax only — no `let`, `const`, arrow functions, template literals, `class`, destructuring.
- `'use strict';` at the top.
- No external dependencies, no npm runtime, no bundlers.
- Use LuCI's `E()` for DOM creation.
- CSS variables (via the `C` object) for all colors — supports light/dark mode.
- All user-visible strings wrapped in `_()` for future i18n.

### JSON Output

- Always valid JSON.
- Field naming: `snake_case`.
- Numbers for numeric values (not strings).
- Booleans for boolean values (not `"true"`/`"false"` strings).
- Empty arrays `[]` for absent collections.

---

## Testing

### Script Testing via SSH

```sh
# Summary
ssh root@192.168.0.1 '/usr/sbin/trafficctl summary' | python3 -m json.tool

# Per-device
ssh root@192.168.0.1 '/usr/sbin/trafficctl device 192.168.0.111 all' | python3 -m json.tool

# Shaping
ssh root@192.168.0.1 '/usr/sbin/trafficctl shape add 192.168.0.100 5000 test'
ssh root@192.168.0.1 '/usr/sbin/trafficctl shape status 192.168.0.100'
ssh root@192.168.0.1 '/usr/sbin/trafficctl shape-stats' | python3 -m json.tool
ssh root@192.168.0.1 '/usr/sbin/trafficctl shape remove 192.168.0.100'

# Verify kernel state
ssh root@192.168.0.1 'tc -s class show dev br-lan'
ssh root@192.168.0.1 'nft list chain inet fw4 forward'
```

### Linting

```sh
# Shell (requires shellcheck): the hooks and the CGI
shellcheck -s sh trafficctl/files/etc/hotplug.d/*/* trafficctl/files/www/cgi-bin/*

# JavaScript (requires node + eslint)
npm install   # installs eslint from package.json devDependencies
npx eslint --max-warnings 0 luci-app-trafficctl/htdocs/   # every view and trafficctl/common.js, as CI does
```

### Automated Tests

Run all tests locally. These run on the host with fake `nft`/`tc`/`ip`/`uci`/
`curl` binaries on `PATH`, so they need no router:

```sh
bash tests/test_security.sh           # No unquoted value in a ucode command line (uc_cmd_lint)
bash tests/test_openwrt_compat.sh     # The shell left (hooks, init, CGI): BusyBox ash, no bashisms
bash tests/test_regressions.sh        # Regressions for previously fixed bugs
bash tests/test_build_ipk.sh          # IPK package build verification
```

The ucode backend's tests need ucode, uci and ubus built for the host, at the
oldest (2022-12-02, OpenWrt 22.03) and the newest version supported;
`tools/ci/build-ucode.sh` builds them into `~/.cache/trafficctl-ucode/<version>`:

```sh
tools/ci/build-ucode.sh 2022-12-02
export UCODE_PREFIX=~/.cache/trafficctl-ucode/2022-12-02
bash tests/test_ucode_lib.sh          # lib.uc helpers, subnets
bash tests/test_names.sh              # Device aliases + reverse-DNS cache
bash tests/test_ifaces.sh             # Per-interface counters and roles
bash tests/test_totals.sh             # Byte samples and the lifetime accumulator
bash tests/test_metrics.sh            # Prometheus exporter (runs the accumulator)
bash tests/test_byte_overflow.sh      # Counters past 2^31 and 2^53
bash tests/test_metrics_cgi.sh        # Metrics CGI gate and token check
bash tests/test_netify.sh             # Netify (DPI) integration (needs nc)
bash tests/test_direction.sh          # Bidirectional limit/shape, classid allocation
bash tests/test_meter_per_chain.sh    # Each-mode meters per chain, per-port success, nft 1.0/1.1
bash tests/test_limit_inputs.sh       # Limiter: device names, v6 set timeout, rules.json fields, 1.30.x padded masks
bash tests/test_nss.sh                # Qualcomm NSS reporting
bash tests/test_rpcd.sh               # rpcd plugin as rpcd runs it (tests/lib/rpcd.uc): every method, policy, file.exec, uci commits, 0600
bash tests/test_readers.sh            # nft -j readers of both nft versions: block comments, 1.1 meters
bash tests/test_rules.sh              # Rules tab backend: restrictions of offline devices
bash tests/test_block.sh              # Internet block/unblock, legacy labels, NSS
bash tests/test_ipv6_block.sh         # The block's IPv6 half: MAC lookup, next hops
bash tests/test_macfilter.sh          # WiFi MAC deny/allow, hostapd_cli timeouts, several APs
bash tests/test_newdevice.sh          # DHCP hook: seen-MAC ledger, default limit, bot queue
bash tests/test_persistence.sh        # rules.json bytes, the shared lock, restore after boot
bash tests/test_rl_lookup.sh          # Rate limit read-back: units, prefixes, ratelimit-stats
bash tests/test_shape_lookup.sh       # Shape classid lookup, shape-stats
bash tests/test_shape.sh              # Shaper: filters of other shapes kept, classids, SQM, no IFB, shapes.json, restore
bash tests/test_shape_filters.sh      # Several shapes keep their filters (stateful tc, tests/lib/tc-htb.sh)
bash tests/test_subnet_limits.sh      # Subnet limits: stats, persisted mode, the restore hook
bash tests/test_rpcd_contract.sh      # every rpc.declare in the views against the plugin's list: methods, params, types, no null
bash tests/test_telegram_bot.sh       # Telegram bot: commands, callbacks, cache, validation
bash tests/test_portfw.sh             # Port-forward control, port ranges, exact comments
bash tests/test_cut.sh                # Global cut: refusals, rule order, keeper, persistence
bash tests/test_history.sh            # History store: flush, cursors, interface series, keeper, guard, ISO weeks
bash tests/equiv.sh                   # ucode output == the v1.30.0 shell output (limiter, shaper: v1.30.6), rpcd methods included
```

The writers' tests meet stateful stand-ins instead of recorded output:
`tests/lib/nft-fw4.uc` (`inet fw4 forward`), `tests/lib/nft-netdev.sh`
(`netdev tm_ratelimit`) and `tests/lib/tc-htb.sh` (tc and `ip link` for the
shaper: HTB classes, leaves, u32 filters, ingress and mirred, an IFB). Each
keeps the kernel behaviour the code depends on; for tc that is a u32 delete
by prio with no handle removing every filter of that prio, a class a filter
still uses refusing deletion, and a root qdisc the shaper did not make.
`tests/lib/shape_env.sh` builds a scratch router around tc-htb.sh for the
shaper tests (`st_net`, `st_run`, `st_dump`).

Four further tests only run inside the OpenWrt rootfs containers that
`compat.yml` builds, because they install a real package — they fail on a
developer machine by design:

```
tests/test_dependencies.sh  tests/test_install.sh
tests/test_upgrade.sh       tests/test_feed_install.sh
```

`tests/test_telegram_integration.sh` talks to the real Telegram API and skips
unless `TEST_TELEGRAM_TOKEN` and `TEST_TELEGRAM_CHAT_ID` are set. In CI it also
skips for pull requests from forks, which cannot see repository secrets.

A test must exercise the real script rather than a local copy of the function it
names — see the "Writing tests" section of `CONTRIBUTING.md` for why, and use
`tests/test_direction.sh` as the template.

Every test sources the shared assertions near the top, before any `cd`
(`$0` is relative when CI runs `bash tests/test_x.sh` from the repository root):

```bash
# shellcheck source=tests/lib/assert.sh
. "$(dirname "$0")/lib/assert.sh"
```

`tests/lib/assert.sh` sets `PASS=0`/`FAIL=0` and defines `assert_eq <desc>
<expected> <actual>`, `assert_contains` and `assert_not_contains <desc>
<needle> <haystack>` (fixed strings), and `summary`, the last line of a test:
it prints `N passed, M failed` and exits 1 on any failure. A test that sets
`CTX` gets `[$CTX] ` in front of each failure, to tell the rounds of a loop
apart. The file is POSIX sh, since `manual-release.yml` runs
`tests/test_build_ipk.sh` under `sh`. Helpers only one test needs (`assert_rc`,
`assert_json`, an `assert_contains` with another failure text) stay in that
test, defined after the source line so they replace the shared one. The
`# shellcheck source=` line lets the ShellCheck job (`-x`) follow the file.

The UI tests run the view's own functions under node rather than a copy:
`tests/lib/js_slice.sh` provides `js_slice <file> <name> [indent]`, which
prints `function <name>(` through the closing brace at the same indent (none
for a top-level function, `"$(printf '\t\t')"` for one nested in `render()`).
It compares strings with `index()`/`substr()`, never a regex, so mawk in CI
and BSD awk on macOS slice the same lines. Check that the slice is not empty
before asserting on it.

**Bot tests** (`test_telegram_bot.sh`, in the ucode job) run the bot (`trafficctl-telegram.uc`) against a curl mock that serves `getUpdates` from a queue and a CLI stub, and check:
- Start, the disabled and unconfigured exits, the offset file, the retry after a refused poll
- Command processing (`/devices`, `/status`, `/help`), HTML-escaped names, the keyboard labels, the 5 s device cache
- Callback handling (every verb, with the caller variables), the toast cut on a character boundary
- Input validation (addresses, rates, control characters, unknown verbs) and the token never in curl's argv
- `trafficctl telegram`, the wrapper and the init script

`tests/equiv.sh` runs the v1.30.0 shell bot and the port side by side on the same updates (the `bot-*` cases) and compares every request, what each one ran, the offset file and the log.

**Notification tests** (`test_notify.sh`, in the ucode job) cover `trafficctl.notify`: the events on ubus and through hotplug-call, every sender against a curl/msmtp mock (the token never in argv), the event filter and the master switch, the device scan and its ledger (sanitised names, seeding), the new device template (17 tags: `{{name}}`, `{{ip}}`, `{{mac}}`, `{{link}}`, `{{date}}`, `{{time}}`, `{{datetime}}`, `{{router}}`, `{{ssid}}`, `{{signal}}`, `{{freq}}`, `{{iface}}`, `{{clients}}`, `{{uptime}}`, `{{wan_ip}}`, `{{load}}`, `{{conns}}`), the migration of the bot's options, the rpcd `notify_*` methods and `telegram-test`.

### CI

GitHub Actions (`.github/workflows/`). Apart from `upstream-feed-test.yml`
(below the table), only three workflows have triggers of
their own — everything else is reached through `workflow_call`:

| Workflow | Trigger | What it checks |
|----------|---------|----------------|
| `ci.yml` | push to main, PR | Calls the three below plus the OpenWrt rootfs test |
| `tests.yml` | called by `ci.yml` | Unit, mock, E2E, security, and build tests |
| `shellcheck.yml` | called by `ci.yml` | ShellCheck (`-S warning`) on every script with a shell shebang |
| `eslint.yml` | called by `ci.yml` | ESLint on the frontend — `ecmaVersion: 5` plus `no-restricted-syntax`, so ES6 syntax fails the build |
| `compat.yml` | PR, called by `auto-release.yml` | OpenWrt rootfs compatibility (52 version/arch combos); installs the built package and tests upgrades; job `live-ratelimit` runs `tools/ci/live-ratelimit.sh` (the ucode limiter on real nft, a bridge with two dummy ports, a private ubusd) on 22.03.7 and 25.12.4, job `live-shape` runs `tools/ci/live-shape.sh` (the ucode shaper on real tc/HTB/u32/mirred and an IFB, the same bridge) on both, job `live-rpcd` runs `tools/ci/live-rpcd.sh` (the rpcd plugin inside the release's own rpcd and rpcd-mod-ucode: every method, a session, the type policy, a hung CLI, uhttpd's /ubus) on 22.03.7, 24.10.6 and 25.12.4. Every job that pulls a 22.03 or 23.05 rootfs runs `tools/ci/eol-feeds.sh` on it first, which points the image's `distfeeds.conf` at archive.openwrt.org: downloads.openwrt.org stops serving the package lists of releases out of support (all of them answered 503 on 2026-11-30) |
| `auto-release.yml` | push to main | Waits for `ci.yml` **and** `compat.yml`, then bumps the version (both Makefiles and `VERSION` in `lib.uc`), tags, builds and publishes the packages and the source archive `trafficctl-<version>.tar.xz` that the openwrt/packages Makefile downloads; job `pages` then rebuilds the signed opkg/apk feed on GitHub Pages with `tools/build-feed.sh` |

The nesting is why the leaf workflows carry no `push`/`pull_request` triggers.

`upstream-feed-test.yml` (workflow_dispatch, and PRs that change it) tests the
openwrt/packages copy of the backend, `net/trafficctl` in a branch of the
packages fork (default `YusDyr/packages`, branch `trafficctl-ci-test`), the way
openwrt/packages' "Test and Build" does: the same ten arches, the master SDK
through `openwrt/gh-action-sdk`, then `test_entrypoint.sh` from
openwrt/actions-shared-workflows in the arch's rootfs, which installs each
package and runs the feed's `test.sh` and `test-version.sh`. Upstream runs
that workflow only after a maintainer approves it on a first-time
contributor's PR, and in a fork it never starts (it waits for the org's
FormalityCheck first), so a sync is tested here before it is pushed to the
upstream PR.
When they did, each check ran twice on a pull request — once standalone and
once inside `ci.yml`, which is why the checks list showed both `ShellCheck` and
`shellcheck / ShellCheck` — and three times on a push to main, where
`auto-release.yml` calls `ci.yml` a second time. `compat.yml` lost its push
trigger for the same reason: on main it already runs inside `auto-release.yml`,
and it is by far the most expensive job here.

#### OpenWrt SDK cache

Every OpenWrt SDK build (`tools/sdk-build.sh` in `auto-release.yml` and
`compat.yml`, `tests/test_feed_install.sh` in `feed-install.yml`) restores and
saves a cache through `actions/cache` and `tools/sdk-cache.sh`. Almost all of
a cold SDK build is spent compiling dependencies (hostapd in ~30 variants,
iproute2, curl, openssl, luci-base, …), not our two packages, so the cache
carries them: `dl/`, the official feed checkouts, and the build stamps,
staging and `bin/` output of every dependency.

- **Key:** `sdk-<salt>-<driver>-<image tag>-<image digest>-<hash>`, where the
  hash covers `tools/sdk-cache.sh`, the driver script and the `DEPENDS` lines
  of both Makefiles. The restore key drops the hash, so a new dependency
  starts from the previous entry. Bump `SALT` in `sdk-cache.sh` to drop every
  entry. A pull request restores `main`'s entry (written by the release) but
  saves its own, which only that pull request can read.
- **Our packages are never cached:** every path containing `trafficctl` is
  left out on save and skipped on restore, so they are compiled from scratch
  each time.
- **A feed pinned to a tag** (24.10's `src-git-full base ...;v24.10.6`):
  `feeds update` runs `git pull` on an existing checkout, which fails on a
  detached tag, so such a feed is not archived. `tests/test_feed_install.sh`
  therefore runs `tools/sdk-cache.sh pin-tags` first, which rewrites the line
  to `src-git base ...^<the tag's commit>` (a shallow clone of the same
  sources). A commit pin is left alone by `feeds update`, so the checkout and
  the base packages built from it (hostapd, iproute2, ...) carry over; before
  that, 19 of the 23 minutes of the 24.10.6 feed install job went to
  rebuilding them. `tools/sdk-entrypoint.sh` (the release and compat builds)
  is vendored unchanged and still clones that feed fresh. A feed on a branch
  (23.05's `base`) is cached and pulled.
- **Logs:** the feed install job prints only the tail of each
  `make package/<pkg>/compile`, the time it took and the package directories
  make entered; the full logs are the job's `feed-install-logs-<version>`
  artifact.
- **Still slow when warm:** the 25.12 SDK repackages all ~480 kmods on every
  `package/<pkg>/compile`, cached or not (~3 min per package).
- A run whose cache is broken can be made cold by deleting its entry:
  `gh cache list` / `gh cache delete <id>`.

The release depends on the compatibility matrix as well as the fast checks —
otherwise a tag and the `releases/latest/download` URL could publish an
uninstallable package minutes before `compat` went red. Note that `main` has no
branch protection at the time of writing, so none of these are *required* checks:
a red PR can still be merged, and the release will then publish it.

---

## Debugging

**"Permission denied" from LuCI:**
- Check ACL file exists at `/usr/share/rpcd/acl.d/luci-app-trafficctl.json`
- Check rpcd-mod-ucode is installed (`/usr/lib/rpcd/ucode.so`) and the plugin is at `/usr/share/rpcd/ucode/luci.trafficctl.uc`
- Restart rpcd: `/etc/init.d/rpcd restart`; a plugin that does not load is reported in `logread -e rpcd`

**Script works via SSH but not from LuCI:**
- rpcd refuses a call whose argument types differ from the plugin's declaration (`Invalid argument`): compare with `ubus -v list luci.trafficctl`. `tests/test_rpcd_contract.sh` checks the views' calls.

**tc commands fail:**
- Install the shaper's dependencies: `opkg install trafficctl-shaper` (tc, kmod-sched-core, kmod-ifb); any `tc` variant works
- Check the kernel module: `lsmod | grep sch_htb` (it is in `kmod-sched-core`; there is no `kmod-sched-htb`)
- `trafficctl device` reports `shaping`: `none` (no tc), `nohtb`, `download` (no kmod-ifb) or `full`

**Shaping not restored after reboot:**
- Check `/etc/trafficctl/shapes.json` exists with valid JSON
- Test hotplug manually: `ACTION=ifup INTERFACE=lan sh /etc/hotplug.d/iface/99-trafficctl-shapes`

**Debug logging:**
```sh
# Temporarily add to any script:
exec 2>/tmp/trafficctl-debug.log
set -x
```

---

## Screenshots & GIF Capture

`docs/capture/` records the README screenshots and GIFs against a real router with headless Chromium (Playwright). It needs no password and opens no login window: `mksid.sh` creates a two-hour LuCI session for root over ssh and the script sends it as the session cookie.

### Prerequisites

```sh
cd docs/capture
npm install playwright && npx playwright install chromium
brew install ffmpeg            # GIFs
cp local.example.json local.json
```

`local.json` is not committed. It holds:

| Key | Meaning |
|-----|---------|
| `router` | LAN address of the router (also `ROUTER=` in the environment) |
| `devices.limit` | IP of the device the limiter GIF limits |
| `devices.shape` | IP of the device the shaper and block GIFs use, and the graphs |
| `devices.graph` | optional: another device for the graphs |
| `replace` | `[regex, replacement]` pairs for the router's hostname and personal device names |

### Running

```sh
./mksid.sh && node capture.js                  # everything, dark and light
node capture.js shots light                    # PNGs, light theme only
node capture.js gifs dark only=limit,block     # chosen scenes
```

Output goes to `docs/img/` (`OUT=` overrides it): `dark/*.png` and `light/*.png` for the tabs, `<scene>-<theme>.gif` for the GIFs. Scenes are in `scenes.js`.

### What the GIFs change on the router

The limit, shape and block GIFs apply real restrictions to the test devices from `local.json`, and only to them. The script refuses to press a rate chip unless the device is shown as selected: with no device selected, the Speed Limit panel limits the whole network. After every GIF scene, and once more at the end, it lifts every block, limit and shape on the test devices and any network-wide limit. Without test devices those scenes are skipped. The History tab shows data only if history is switched on.

### Privacy masking

Before every frame the script:
- cuts MAC addresses to their first two octets (`76:11:XX:XX:XX:XX`);
- applies the `replace` pairs from `local.json`;
- blurs public IPv4 addresses, destination hostnames, the external ports on Port Forwards, and the Telegram chat ID and token.

Check the result before committing it: masking works on what the page shows, and a new field can need a new rule.

---

## Contributing

1. Fork the repo, create a feature branch.
2. Test on real hardware (or QEMU).
3. Run `shellcheck` and `eslint`.
4. Submit PR with description of what and why.
