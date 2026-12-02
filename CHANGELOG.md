# Changelog

All notable changes to luci-app-trafficctl since v1.0.0.

---

## Upgrading to 2.3.0

2.3.0 adds `trafficctl-full`, a package with no files that pulls in
`trafficctl`, `trafficctl-shaper`, `trafficctl-wifi` and `trafficctl-telegram`
of the same release. `luci-app-trafficctl` depends on it instead of listing the
three parts.

- With LuCI nothing changes: `opkg upgrade luci-app-trafficctl` / `apk upgrade`
  installs `trafficctl-full` and keeps every part.
- Without LuCI, `trafficctl-full` is the full install, and `trafficctl` plus
  the parts the router uses stays the smaller one. README, "Which packages to
  install", lists the combinations.
- With downloaded files, `trafficctl-full.ipk` / `.apk` is the sixth file of
  the install command.

---

## Upgrading to 2.2.0

2.2.0 splits the optional parts' dependencies off `trafficctl`. It no longer
depends on `tc`, `iw` or `curl`; two new packages with no files of their own
bring them:

- `trafficctl-shaper`: `tc`, `kmod-sched-core` and `kmod-ifb`, for the shaper.
- `trafficctl-wifi`: `iw` and `hostapd-utils`, for WiFi clients and WiFi blocks.
- `trafficctl-telegram` keeps `curl`, which the ntfy and webhook senders use too.

- With LuCI nothing changes: `luci-app-trafficctl` depends on all of them, so
  `opkg upgrade luci-app-trafficctl` / `apk upgrade` installs the two new
  packages and keeps every tool.
- Without LuCI, add the parts the router uses to the upgrade command, e.g.
  `apk add trafficctl trafficctl-shaper trafficctl-wifi`. apk removes packages
  nothing requires any more, so without `trafficctl-shaper` an upgrade drops
  `tc`: the saved shapes are then not restored (one line in the system log
  says so) and `trafficctl shape add` names the package to install.

---

## Upgrading to 2.0.0

2.0.0 replaces the shell backend with one ucode CLI, `/usr/sbin/trafficctl`.
The scripts in `/usr/libexec/trafficctl/` (`trafficctl-block.sh`,
`trafficctl-ratelimit.sh`, `trafficctl-summary.sh`, `trafficctl-fw.sh` and the
rest) are gone.

- A cron line or a script that called `/usr/libexec/trafficctl/trafficctl-<command>.sh`
  must call `/usr/sbin/trafficctl <command>` instead. The arguments and the
  JSON on stdout are the same: `trafficctl-ratelimit.sh 192.168.1.50 2000`
  becomes `trafficctl ratelimit 192.168.1.50 2000`. Nothing can source
  `trafficctl-fw.sh` any more.
- Upgrade `trafficctl`, `trafficctl-telegram` and `luci-app-trafficctl`
  together: the 2.0.0 web interface and bot need the 2.0.0 backend, and
  depend on it by version. A 1.30.x web interface does not work with the
  2.0.0 backend; upgrading `trafficctl` alone under it prints and logs
  "upgrade luci-app-trafficctl too".
- Error messages name the command: `usage: trafficctl shape add <ip> ...`
  instead of `usage: trafficctl-shape.sh add <ip> ...`.
- The `ifup lan` hook now runs `trafficctl restore` alone, which also puts back
  the saved port-forward controls and a cut kept across a reboot (v1.30.x's
  hook did those two itself).
- The saved state (`/etc/trafficctl/rules.json`, `shapes.json`, `names`,
  `cut.state`) keeps its format, so a downgrade to 1.30.x still reads it.
- Run `opkg update` before the install: 2.x depends on `kmod-nft-netdev`,
  and opkg finds a dependency only in fresh package lists. Without them it
  reports `cannot find dependency`, may still upgrade `trafficctl`, and leaves
  `luci-app-trafficctl` on 1.30.x; run the same install again after the update.
- Each shape added under 1.30.x removed the traffic filters of the others, so
  only the last one was in force. From 2.1.2 the postinst runs
  `trafficctl restore`, which puts every saved shape back; after 2.0.0 to
  2.1.1, run `/usr/sbin/trafficctl restore` once or reboot.
- No rpcd or bot restart is needed: the packages reload rpcd and restart the
  bot themselves.

---

## [2.4.1] - 2026-12-02

### Bug Fixes
- drop this repo's issue numbers from the config comments ([#205](https://github.com/YusDyr/luci-app-trafficctl/issues/205)) ([532ae50](https://github.com/YusDyr/luci-app-trafficctl/commit/532ae509f865c366615c02d6467dab019f325f9c))
  The openwrt/packages feed ships this file as files/trafficctl.config,
  where #105, #12, #55, #89, #90 and #102 read as that feed's issues. The
  comments keep their reasons; the persist default names its release
  (1.25.1) instead of its issue.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.4.0...v2.4.1

---

## [2.4.0] - 2026-12-01

### Features
- trafficctl --version, and a .tar.xz source archive per release ([#202](https://github.com/YusDyr/luci-app-trafficctl/issues/202)) ([2671c90](https://github.com/YusDyr/luci-app-trafficctl/commit/2671c9086338a51e769f3c3864f003c1c9195181))
  The openwrt/packages CI runs every executable with --version and looks for
  PKG_VERSION; trafficctl had no such flag, so the feed needed a
  test-version.sh that checked nothing. `trafficctl --version` (or `version`)
  now prints `trafficctl <release>` from lib.uc's VERSION, which the release
  bump sets with PKG_VERSION.

### Bug Fixes
- say what a WiFi block is without trafficctl-wifi ([#198](https://github.com/YusDyr/luci-app-trafficctl/issues/198)) ([eaafa07](https://github.com/YusDyr/luci-app-trafficctl/commit/eaafa071ab7a2ef0530e5a01504d7447c3e9ffc2))
  The trafficctl-wifi description said "Without hostapd-utils a WiFi block
  is a temporary hostapd ban", but the package depends on hostapd-utils,
  so with it installed that case cannot happen. The fallback is what a
  router without trafficctl-wifi gets, so the sentence now says "Without
  this package". The test reads it from the wifi description itself.
- turn off the SDK action's shfmt check in the release build ([#203](https://github.com/YusDyr/luci-app-trafficctl/issues/203)) ([8bf885a](https://github.com/YusDyr/luci-app-trafficctl/commit/8bf885af563da8ffbe9b1370277904e7f2e8d5fb))
  Since #202 "Set the package version" also writes lib.uc, under files/. The
  action's init format check runs shfmt on files/**/*.init and then fails on
  any uncommitted change under files/, so the 2.4.0 release build failed on
  lib.uc. We have no *.init; the ShellCheck job now runs shfmt -sr -s on the
  init scripts instead.

### Other
- keep 24.10's base feed in the SDK cache ([#197](https://github.com/YusDyr/luci-app-trafficctl/issues/197)) ([1a5426f](https://github.com/YusDyr/luci-app-trafficctl/commit/1a5426f9e8a7826f7f52578611bfd23e1f8853e6))
  The 24.10.6 feed install job took 16-24 minutes with an exact cache hit.
  19 of them went to `make package/trafficctl/compile`, which rebuilt the
  base packages: the SDK pins base to a tag (`;v24.10.6`), `feeds update`
  cannot pull a detached tag, so sdk-cache.sh leaves that checkout out of
  the archive and every run cloned it fresh with new mtimes.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.3.2...v2.4.0

---

## [2.3.2] - 2026-11-30

### Other
- copy the backend trees whole instead of listing files ([#195](https://github.com/YusDyr/luci-app-trafficctl/issues/195)) ([7458986](https://github.com/YusDyr/luci-app-trafficctl/commit/74589869f2ce03a3117662f6d95e37d2b7def683))
  The bot's three files move to trafficctl/files-telegram/, so each package
  installs one tree with $(CP): trafficctl copies files/ (plus the config
  again at 0600), trafficctl-telegram copies files-telegram/. A new file no
  longer needs a Makefile change, and the openwrt/packages Makefile loses its
  per-file list.
- read the 22.03 and 23.05 feeds from archive.openwrt.org ([#196](https://github.com/YusDyr/luci-app-trafficctl/issues/196)) ([a89093b](https://github.com/YusDyr/luci-app-trafficctl/commit/a89093b9a1ad96c4ef4249ce934fb51344d26fd0))
  downloads.openwrt.org answers 503 "Backend unavailable" for every
  Packages.gz of 21.02, 22.03 and 23.05, while archive.openwrt.org serves
  the same files with valid signatures. The rootfs images still name
  downloads.openwrt.org, so opkg update failed and the live, upgrade and
  dependency jobs on those releases went red, blocking the release.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.3.1...v2.3.2

---

## [2.3.1] - 2026-11-25

### Bug Fixes
- whole-sentence rate-scope strings and exact pins on the optional parts ([#193](https://github.com/YusDyr/luci-app-trafficctl/issues/193)) ([cab6571](https://github.com/YusDyr/luci-app-trafficctl/commit/cab657144742c2df90f321a04c30da51bac3ddae))
  The sentence under the rate presets was glued from fragments ("All of",
  the target, "share", the rate, a tail), so a translation could not move
  the target or the rate. Each sentence is now one msgid with %s for the
  target and the rate. The zh_Hans fragments give way to the six whole
  sentences, and the template is regenerated.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.3.0...v2.3.1

---

## [2.3.0] - 2026-11-24

### Features
- trafficctl-full, every optional part in one package ([#192](https://github.com/YusDyr/luci-app-trafficctl/issues/192)) ([631b958](https://github.com/YusDyr/luci-app-trafficctl/commit/631b958fc5b2fe443a606a77b82bc1c869df7b60))
  trafficctl-full holds no files and pulls in trafficctl-shaper,
  trafficctl-wifi and trafficctl-telegram of the same release.
  luci-app-trafficctl now depends on trafficctl-full instead of listing
  the three parts, so the web interface keeps every control. Without LuCI,
  trafficctl-full is the full install and trafficctl plus chosen parts is
  the smaller one.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.2.0...v2.3.0

---

## [2.2.0] - 2026-11-24

### Features
- split trafficctl into core, shaper, wifi and telegram packages ([#191](https://github.com/YusDyr/luci-app-trafficctl/issues/191)) ([75f51f6](https://github.com/YusDyr/luci-app-trafficctl/commit/75f51f603f68fbfa24df6091226101fa95017e9d))
  tc, kmod-sched-core, kmod-ifb and curl become optional for trafficctl
  (the packaging follows in the next commit):

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.1.8...v2.2.0

---

## [2.1.8] - 2026-11-23

### Bug Fixes
- keep the Telegram template on save, grant rrdns lookup, resource and page URLs from LuCI ([#190](https://github.com/YusDyr/luci-app-trafficctl/issues/190)) ([6dd9cbb](https://github.com/YusDyr/luci-app-trafficctl/commit/6dd9cbb9098b997f94b4be7b10aba8169b8bbb2e))
  Review findings on the LuCI submission (openwrt/luci#9221).

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.1.7...v2.1.8

---

## [2.1.7] - 2026-11-19

### Other
- shared LuCI module for the views' CSS loader, rpc declarations and rate formatting ([#187](https://github.com/YusDyr/luci-app-trafficctl/issues/187)) ([dd25d8e](https://github.com/YusDyr/luci-app-trafficctl/commit/dd25d8e0b9583386af667aa99bd3c57baaa6c3e5))
  Six views each carried the same status.css loader, status.js and rules.js
  declared the same six rpc calls, three views kept their own RPC_INT_MAX,
  and fmtRate/fmtCeiling were copied between status.js and rules.js. They
  now live once in resources/trafficctl/common.js, which every view loads
  with 'require trafficctl.common as common'.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.1.6...v2.1.7

---

## [2.1.6] - 2026-11-19

### Other
- shared reply, fields and nft handle deletion in lib.uc ([#186](https://github.com/YusDyr/luci-app-trafficctl/issues/186)) ([3537ab0](https://github.com/YusDyr/luci-app-trafficctl/commit/3537ab0d2c9082993f74acc0cec33bf7a547ebb4))
  ctl, limit and shape each declared the same reply() wrapper, cut and
  portfw built the same object inline, four modules carried their own
  awk-style fields() split, and ctl, limit and portfw each looped over
  "nft delete rule ... handle N". They now call lib.reply, lib.fields and
  lib.nft_delete, documented in the lib.uc header.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.1.5...v2.1.6

---

## [2.1.5] - 2026-11-19

### Bug Fixes
- byte totals in SI units on the Devices tab, as on the other tabs ([#185](https://github.com/YusDyr/luci-app-trafficctl/issues/185)) ([c8e1440](https://github.com/YusDyr/luci-app-trafficctl/commit/c8e1440288ea8d7b54bdef598f3aab53862213e6))
  The Devices tab divided by 1024 while History and Port Forwards divide by
  1000, so one device's 5 GB read 4.66 GB on one tab and 5.00 GB on the next.
  Speeds are SI everywhere, and so are bytes now: status.js uses the History
  tab's formatting, with "—" for an unknown value as before.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.1.4...v2.1.5

---

## [2.1.4] - 2026-11-18

### Bug Fixes
- WiFi filter-off states, macfilter=disable on block, stale device poll ([#184](https://github.com/YusDyr/luci-app-trafficctl/issues/184)) ([ea24dde](https://github.com/YusDyr/luci-app-trafficctl/commit/ea24ddea1d4da9e423c60ee59ac9aa182d1531f0))
  - Block WiFi now switches macfilter=disable to deny, as it already did for an
  unset policy. Before, the MAC went into the running ACL and the Rules tab
  showed Active, but hostapd ignored the list after the next wifi restart.
  - filter-off is reported with no AP running and next to an allow-list radio,
  where it read "applies when WiFi starts" or unknown, and gives way to a
  live ubus ban as well as to the running ACL.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.1.3...v2.1.4

---

## [2.1.3] - 2026-11-18

### Bug Fixes
- History sort direction, network-wide limit confirm, WiFi denies with MAC filter off ([#183](https://github.com/YusDyr/luci-app-trafficctl/issues/183)) ([5b8d289](https://github.com/YusDyr/luci-app-trafficctl/commit/5b8d289858bb51a29ca6ee582b9021b1bc1d16fb))
  - History: a second click on a column header reverses the sort, and the
  sorted column shows ▲ or ▼. The header was never redrawn: the click handler
  read the old thead after buildHead() had replaced it and threw.
  - Devices: the Speed Limit panel resets its rate chips when its target
  changes, so a device's rate no longer shows as picked on the network-wide
  panel. A limit on every device is asked for first; no puts the chips back

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.1.2...v2.1.3

---

## [2.1.2] - 2026-11-17

### Bug Fixes
- put saved shapes back in force on upgrade, fix the upgrade guide ([#181](https://github.com/YusDyr/luci-app-trafficctl/issues/181)) ([cc4b660](https://github.com/YusDyr/luci-app-trafficctl/commit/cc4b6604adec16a03e9bcf49238c934337d985df))
  - opkg update / apk update before the install: with the lists empty after
  a reboot, opkg could not find kmod-nft-netdev, upgraded trafficctl anyway
  and left luci-app-trafficctl on 1.30.0
  - recovery when the install reports "cannot find dependency"
  - drop the rpcd and bot restarts: the postinsts reload rpcd and restart
  the bot

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.1.1...v2.1.2

---

## [2.1.1] - 2026-11-17

### Bug Fixes
- block, persistence and state-file lock minors from the ucode port review ([#178](https://github.com/YusDyr/luci-app-trafficctl/issues/178)) ([db4c096](https://github.com/YusDyr/luci-app-trafficctl/commit/db4c0968008857190bbbd54e7f3b33642ab53192))
  - block: the IPv6 (MAC) rule goes in only after the IPv4 one, so a refused
  block leaves no half rule that reads as "already blocked"
  - is_blocked: only a drop with a tctl_block_ comment on the exact address,
  or the v6 rule by its whole comment, as unblock tells them; a foreign drop
  on the address no longer makes block a no-op
  - restore: a rules.json or shapes.json that is no JSON array restores

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.1.0...v2.1.1

---

## [2.1.0] - 2026-11-17

### Features
- name private destinations from aliases and DHCP leases ([#177](https://github.com/YusDyr/luci-app-trafficctl/issues/177)) ([01bda8e](https://github.com/YusDyr/luci-app-trafficctl/commit/01bda8e73369e6b227dd21154ffa847e7a729382))
  The device view never sends a private destination to reverse DNS, so the
  connection table showed "—" for LAN hosts the router already knows. The
  host cell now takes the name from the manual alias, then the DHCPv4/v6
  lease (names_list + luci-rpc getDHCPLeases, re-read at most once a
  minute), and shows the bare address when neither names it. While rDNS is
  off, the table footer says public hostnames are not looked up and links

### Other
- run the upgrade test from the newest 1.x release ([#180](https://github.com/YusDyr/luci-app-trafficctl/issues/180)) ([b44abd8](https://github.com/YusDyr/luci-app-trafficctl/commit/b44abd8fa970bc1becf947dfaa96340df9b0d8ff))
  test_upgrade.sh checks the move off the 1.30.x shell backend, so with
  v2.0.0 as the latest release its old install failed the first check
  (trafficctl-fw.sh missing) in every row, and the 2.1.0 release stopped.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v2.0.0...v2.1.0

---

## [2.0.0] - 2026-11-17

### Features
- notification events with ubus, hotplug and four senders (ucode stage 9a) ([#156](https://github.com/YusDyr/luci-app-trafficctl/issues/156)) ([6d3f395](https://github.com/YusDyr/luci-app-trafficctl/commit/6d3f3951cf241548bddf5b8f87b12873b57dfba9))
  trafficctl.notify (notify.uc) turns new_device, known_device,
  limit_applied, block_applied and cut_engaged into events. Each one goes
  out on ubus as trafficctl.notify, runs /etc/hotplug.d/trafficctl/*
  through hotplug-call (ACTION=<event>, fields upper-cased), and reaches
  every enabled sender subscribed to it: telegram (send only), ntfy, a
  webhook, or mail through msmtp. One uci section per sender

### Bug Fixes
- harden the ucode library from review of the first port ([406900e](https://github.com/YusDyr/luci-app-trafficctl/commit/406900e21298ffaf698840af1a0036a6ed9386f9))
  - NUL bytes: match(), replace() and lc() stop at one, so validators
  refuse such strings and to_json escapes around them (a quote after a
  NUL went out unescaped).
  - No leading zeros in addresses or prefix lengths, in lib.uc and in
  tctl_validate_ip/target/cidr_spec: iptoarr() refuses 010, so
  010.0.0.0/1 became 0.0.0.0/1, and the shell read it as octal.
- wait out the steal age before giving up on the totals lock ([#151](https://github.com/YusDyr/luci-app-trafficctl/issues/151)) ([a05aebc](https://github.com/YusDyr/luci-app-trafficctl/commit/a05aebcd2397de4fa111e7836f6fc9d1c1a88235))
  totals() waited 30 tries of 100 ms for the shell's bare lock, but takes a
  bare lock over only once it is 3 s old. The tries end 2.9 s after the
  first, so a lock made just before it (a 1.30.x shell writer killed while
  holding it) read 2 s old at the last try: the write went ahead without
  the lock and left the directory for the next caller to wait out again.
  The shell steals at the end of its wait, so equiv.sh case
- show destination names in the device view behind AdGuard Home ([#171](https://github.com/YusDyr/luci-app-trafficctl/issues/171)) ([6bc9310](https://github.com/YusDyr/luci-app-trafficctl/commit/6bc93101cd9cabf908ed175955aa1868cc039caa))
  Port of the main fix (#170) to feature/ucode-refactoring. The change is
  in the LuCI view only; the ucode backend's rdns paths (net.uc rdns and
  rdns_refresh, report.uc dst_hosts for `device --rdns`) are not on the
  device view's path and stay as they are, matching main.

### Other
- run pull request checks for feature branches ([bc923a0](https://github.com/YusDyr/luci-app-trafficctl/commit/bc923a0385fc5443145f30b7aaa35d94f7cb3cbc))
  The ucode rewrite lands on feature/ucode-refactoring through stage pull
  requests, which need the same checks as pull requests to main.
- add ucode test infrastructure and router fixtures ([#136](https://github.com/YusDyr/luci-app-trafficctl/issues/136)) ([36240c5](https://github.com/YusDyr/luci-app-trafficctl/commit/36240c5165c4d5f9190b8c6305a4bb5a709d387f))
- add the ucode library and CLI, port subnets, names, rdns and ifaces ([023230e](https://github.com/YusDyr/luci-app-trafficctl/commit/023230eb936b7404430369135e3c9154faa2e885))
  /usr/sbin/trafficctl is a ucode CLI over two modules in
  /usr/share/ucode/trafficctl: lib.uc (uci/ubus, quoted command runner,
  JSON in the shell backend's format, validation, locks, atomic writes,
  activity log, names and seen-MAC stores) and net.uc (subnets, interface
  roles and counters, reverse DNS). trafficctl-subnets, -names, -rdns,
  -rdns-refresh and -ifaces.sh now exec it.
- run pull request checks for stacked ucode/* bases ([537af65](https://github.com/YusDyr/luci-app-trafficctl/commit/537af65fd20088f15b118f6c9cfb08ad3639299f))
  The ucode rewrite lands as PRs stacked on each other (base ucode/pr0-ci
  and so on); without this they ran no checks at all.
- add the ucode library and CLI, port subnets, names, rdns and ifaces ([#138](https://github.com/YusDyr/luci-app-trafficctl/issues/138)) ([c39a22c](https://github.com/YusDyr/luci-app-trafficctl/commit/c39a22cbde11d6b995352f987d164a707cd02ade))
- port bytes, bytes-nft and totals to ucode ([#142](https://github.com/YusDyr/luci-app-trafficctl/issues/142)) ([dd01170](https://github.com/YusDyr/luci-app-trafficctl/commit/dd01170818e0b8d72cb7b85b0457526708749c6a))
  trafficctl bytes, bytes-nft and totals [--all] replace the three shell
  scripts, which become wrappers. One conntrack parser (net.ct_each) serves
  them and the later summary and device ports. The nft counter maps are read
  with nft -j first, in both element shapes ([key, {counter}] pairs from
  nftables 1.0.2, {elem: {val, counter}} from 1.1.6), the text listing second,
  which now also reads several elements on one line and is used as well when
- rewrite the rpcd plugin in ucode ([#143](https://github.com/YusDyr/luci-app-trafficctl/issues/143)) ([5f25931](https://github.com/YusDyr/luci-app-trafficctl/commit/5f259313ed180d1ca2c39cf1fe066468b0737518))
  luci.trafficctl stays an exec plugin at the same path with the same
  signature table. The settings getters and setters, their validation,
  activity_log and the device names run in the plugin; every other method
  runs /usr/sbin/trafficctl <command>, which hands the commands not yet
  ported to their legacy scripts.
- port ratelimit-stats, shape-stats and rules list to ucode ([#150](https://github.com/YusDyr/luci-app-trafficctl/issues/150)) ([20e3fec](https://github.com/YusDyr/luci-app-trafficctl/commit/20e3fecdb4ee72fe5038d407a96006a72926761c))
  The limiter, block and shaper readers move to a new module,
  trafficctl.ctl (ctl.uc), behind three CLI commands: trafficctl
  ratelimit-stats, shape-stats and rules. The scripts of the same names
  become two-line wrappers; the writers stay shell.
- port summary, device, metrics and netify to ucode ([#152](https://github.com/YusDyr/luci-app-trafficctl/issues/152)) ([7481525](https://github.com/YusDyr/luci-app-trafficctl/commit/7481525cf67a7607fa4dc166602f0d0914ee0ee2))
  trafficctl.report (report.uc) holds the four read-only reports, and
  /usr/sbin/trafficctl gains the commands summary, device, metrics and
  netify. trafficctl-summary.sh, -device.sh, -metrics.sh and -netify.sh
  become wrappers that exec the CLI. The metrics CGI keeps its token gate
  (403 with an empty metrics.token) and then execs trafficctl metrics.
- port block, unblock, the WiFi deny and the hotplug hooks to ucode ([#158](https://github.com/YusDyr/luci-app-trafficctl/issues/158)) ([f2a9429](https://github.com/YusDyr/luci-app-trafficctl/commit/f2a942932f0a32a6382d10851ed207f5a4d62520))
  block, unblock, macfilter-add and macfilter-remove are /usr/sbin/trafficctl
  commands; their scripts exec the CLI. The DHCP hook runs `trafficctl
  newdevice` and the iface hook restores saved blocks with `trafficctl
  restore`. Rule texts, rules.json, telegram_known.json and seen_macs keep the
  v1.30.0 bytes, so v1.30.0 and the port remove each other's blocks.
- port the global cut and port-forward control to ucode ([#157](https://github.com/YusDyr/luci-app-trafficctl/issues/157)) ([6ba9562](https://github.com/YusDyr/luci-app-trafficctl/commit/6ba9562fafa26f10c13629dfe564eb0c2c197d31))
  trafficctl-cut.sh and trafficctl-portfw.sh move to two new modules,
  cut.uc and portfw.uc, behind `trafficctl cut` and `trafficctl portfw`;
  the scripts become shims. The cut ruleset is the same text, loaded as one
  nft -f transaction with the router-local accept first, and it is kept only
  if nft lists that accept back as the first prerouting rule. Engage still
  refuses with no LAN device. State files stay where v1.30 put them, so a cut
- port the history store to ucode ([#159](https://github.com/YusDyr/luci-app-trafficctl/issues/159)) ([96b74c7](https://github.com/YusDyr/luci-app-trafficctl/commit/96b74c70fdec9f1de7ed60665e72461b9fbb4931))
  trafficctl-history.sh moves to history.uc behind `trafficctl history`; the
  old script is a shim and the init script runs `trafficctl history keeper`.
  The TSV layout, its headers, the period, interface, cursor and stamp files
  are unchanged, so either version reads what the other wrote. Writes go
  through a temp file in the same directory and a rename. The keeper runs each
  flush as a guarded child (timeout 15 when timeout(1) exists, a 20 s kill
- port the per-device limiter to ucode ([#162](https://github.com/YusDyr/luci-app-trafficctl/issues/162)) ([5ec9966](https://github.com/YusDyr/luci-app-trafficctl/commit/5ec9966e7c2bbc00c23efba934a65a540cb0e91d))
  block, unblock, macfilter-add and macfilter-remove are /usr/sbin/trafficctl
  commands; their scripts exec the CLI. The DHCP hook runs `trafficctl
  newdevice` and the iface hook restores saved blocks with `trafficctl
  restore`. Rule texts, rules.json, telegram_known.json and seen_macs keep the
  v1.30.0 bytes, so v1.30.0 and the port remove each other's blocks.
- the Telegram bot in ucode, in its own package trafficctl-telegram ([#160](https://github.com/YusDyr/luci-app-trafficctl/issues/160)) ([1e79cad](https://github.com/YusDyr/luci-app-trafficctl/commit/1e79cadd2e662cc0c836adfd7808c7f96c25185c))
  trafficctl.notify (notify.uc) turns new_device, known_device,
  limit_applied, block_applied and cut_engaged into events. Each one goes
  out on ubus as trafficctl.notify, runs /etc/hotplug.d/trafficctl/*
  through hotplug-call (ACTION=<event>, fields upper-cased), and reaches
  every enabled sender subscribed to it: telegram (send only), ntfy, a
  webhook, or mail through msmtp. One uci section per sender
- port the tc/HTB/IFB shaper to ucode ([#164](https://github.com/YusDyr/luci-app-trafficctl/issues/164)) ([707296f](https://github.com/YusDyr/luci-app-trafficctl/commit/707296f66908b08a56f56603cee91a18b98b1cf0))
  block, unblock, macfilter-add and macfilter-remove are /usr/sbin/trafficctl
  commands; their scripts exec the CLI. The DHCP hook runs `trafficctl
  newdevice` and the iface hook restores saved blocks with `trafficctl
  restore`. Rule texts, rules.json, telegram_known.json and seen_macs keep the
  v1.30.0 bytes, so v1.30.0 and the port remove each other's blocks.
- the rpcd plugin in ucode under /usr/share/rpcd/ucode ([#169](https://github.com/YusDyr/luci-app-trafficctl/issues/169)) ([22599bd](https://github.com/YusDyr/luci-app-trafficctl/commit/22599bd06cf2d1bb368bdb3a9784fe6ded2d8a33))
  * wip: rpcd plugin as rpcd-mod-ucode, test harness, device cap
- remove the shell backend and its shims (ucode stage 11) ([#168](https://github.com/YusDyr/luci-app-trafficctl/issues/168)) ([986863e](https://github.com/YusDyr/luci-app-trafficctl/commit/986863ed3f39fe038627f2b64e996cfa21099595))
  * wip: restore moves into trafficctl restore, shell deleted
- give feature-build APKs a version apk accepts ([#175](https://github.com/YusDyr/luci-app-trafficctl/issues/175)) ([de12b2f](https://github.com/YusDyr/luci-app-trafficctl/commit/de12b2f77ea273bb7660d485a979dfeb38da2e7a))
  apk refused 0.0.0-<sha> ("package version is invalid"), so Build APK
  failed on every push to the feature branch and the pre-release was
  never published. 0.0.0~<sha> uses apk's commit-hash suffix.
- build feature APKs through tools/sdk-build.sh with the SDK cache ([#176](https://github.com/YusDyr/luci-app-trafficctl/issues/176)) ([134200b](https://github.com/YusDyr/luci-app-trafficctl/commit/134200b685f6819fdf46ba22998e4c0e5c75d759))
  Feature Build called openwrt/gh-action-sdk directly, whose setup.sh
  downloads the SDK again from the mirror: on 2026-11-17 that took 32 of
  Build APK's 55 minutes, with no timeout. Use the release and compat
  path instead: the SDK cache, tools/sdk-build.sh and a 60 min limit.
- base the release version on v* tags only ([#179](https://github.com/YusDyr/luci-app-trafficctl/issues/179)) ([9c7254f](https://github.com/YusDyr/luci-app-trafficctl/commit/9c7254f6e5439cecca295895039acf82e19b1387))
  git describe picked Feature Build's floating build-feature-ucode-refactoring
  tag, which became reachable from main with the 2.0.0 merge, parsed it as
  0.0.0 and computed v1.0.0; the release then failed on the existing v1.0.0
  tag before pushing anything.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.30.8...v2.0.0

---

## [1.30.8] - 2026-11-13

### Bug Fixes
- show destination names in the device view behind AdGuard Home ([#170](https://github.com/YusDyr/luci-app-trafficctl/issues/170)) ([6faf4f2](https://github.com/YusDyr/luci-app-trafficctl/commit/6faf4f24d22b7224b778d43ca18b7b369e07d42d))
  The device view resolves a device's public destinations with
  network.rrdns, which replies only once every query is answered or its
  timeout (5 s) has run out. AdGuard Home on :53 (dnsmasq moved to :54)
  allows each client 20 queries a second by default and drops the rest
  without an answer, and the router is one client. The view sent every
  unresolved destination in one batch, and the device poll restarts every

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.30.7...v1.30.8

---

## [1.30.7] - 2026-11-13

### Bug Fixes
- remove only this shape's tc filters, not every shape's ([#166](https://github.com/YusDyr/luci-app-trafficctl/issues/166)) ([59c5d82](https://github.com/YusDyr/luci-app-trafficctl/commit/59c5d82b0f7d55b858da4bb74ccfd0780589ca4b))
  Every shape is an HTB class plus a prio-10 u32 filter on the LAN device
  (match ip dst) and on the IFB (match ip src). The shaper removed a filter
  with "tc filter del ... prio 10 protocol ip u32 match ip dst <ip>/32" and
  no handle, and the kernel's u32 then deletes every filter of that prio on
  the device, whatever match follows. Adding a shape (attach detaches first)
  or removing one took all other shapes' filters with it: only the last

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.30.6...v1.30.7

---

## [1.30.6] - 2026-11-13

### Bug Fixes
- removing one device's block or limit no longer lifts other devices' legacy rules ([#161](https://github.com/YusDyr/luci-app-trafficctl/issues/161)) ([f15f363](https://github.com/YusDyr/luci-app-trafficctl/commit/f15f363e2ef8e07e0668f91a91c83a95e9a59002))
  Blocks written before v1.13.2 carry the caller's label in their comment,
  and every device blocked from Telegram shares tctl_block_tg.
  trafficctl-unblock.sh removed tctl_block_<label> through tctl_block_remove,
  which matches on the comment alone, so unblocking one device from Telegram
  (label tg) also unblocked every other device with a tg-labelled rule. The
  same held for any label typed in the UI more than once.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.30.5...v1.30.6

---

## [1.30.5] - 2026-11-13

### Bug Fixes
- give each limiter chain its own meter and check every port ([#154](https://github.com/YusDyr/luci-app-trafficctl/issues/154)) ([e93ef32](https://github.com/YusDyr/luci-app-trafficctl/commit/e93ef32689136537cbe55c7e8af04ca28d1707ee))
  In each mode the upload rule goes on every bridge port's ingress chain
  and the download rule on every LAN device's egress chain, and every copy
  carried the same meter name, tctl_u_<slug> / tctl_d_<slug>. nftables 1.0
  (OpenWrt 22.03 ships 1.0.2) binds a meter to the one rule declaring it,
  so the second port's rule failed with "Could not process rule: Resource
  busy". The error went to /dev/null and ul_ok was set by the first port,

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.30.4...v1.30.5

---

## [1.30.4] - 2026-11-12

### Bug Fixes
- unblock removes blocks written before v1.13.2 ([#153](https://github.com/YusDyr/luci-app-trafficctl/issues/153)) ([c2d7091](https://github.com/YusDyr/luci-app-trafficctl/commit/c2d7091f534db96bbb0f05d33daed99104caed38))
  Their nft comment carries the caller's label, not the address:
  tctl_block_tg from Telegram, tctl_block_block_<ip> from LuCI, or a label
  typed in the UI. The Rules tab lists them (any drop on an ip saddr whose
  comment starts with tctl_block_) and unblocks with an empty label, so
  trafficctl-unblock.sh only tried tctl_block_block_<ip> and the derived
  comment, left a Telegram-placed or typed-label rule in place, and still

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.30.3...v1.30.4

---

## [1.30.3] - 2026-11-12

### Bug Fixes
- stop BusyBox awk from wiping rules.json on every persist rewrite ([#147](https://github.com/YusDyr/luci-app-trafficctl/issues/147)) ([04e6ef4](https://github.com/YusDyr/luci-app-trafficctl/commit/04e6ef49f80609f834afd4d86d4069f18be6d814))
  tctl_persist_save and tctl_persist_remove split the saved file on "},{".
  POSIX awk, and BusyBox awk in particular, treat that third argument as
  an ERE, and BusyBox rejects it:

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.30.2...v1.30.3

---

## [1.30.2] - 2026-11-11

### Bug Fixes
- validate rates, require a metrics token and declare kmod-nft-netdev ([#141](https://github.com/YusDyr/luci-app-trafficctl/issues/141)) ([65b2d27](https://github.com/YusDyr/luci-app-trafficctl/commit/65b2d27e33f4b937cd4bdbea15deaf3697a90b8d))
  Addresses the automated review on openwrt/packages#31204:

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.30.1...v1.30.2

---

## [1.30.1] - 2026-11-10

### Other
- cache the OpenWrt SDK downloads and host tools ([#135](https://github.com/YusDyr/luci-app-trafficctl/issues/135)) ([f601e15](https://github.com/YusDyr/luci-app-trafficctl/commit/f601e151e2e52051313977f6c794eceaa208526f))
  SDK and feed-install jobs restore the OpenWrt SDK and host tools from actions/cache. Build packages went from 37 to 9 minutes, feed install on 23.05 and 25.12 from 20-32 to 5-10 minutes. Packages built with a warm cache are byte-identical to cold ones (ipk).

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.30.0...v1.30.1

---

## [1.30.0] - 2026-11-09

### Features
- make hostapd-utils optional ([#132](https://github.com/YusDyr/luci-app-trafficctl/issues/132)) ([8f4c43a](https://github.com/YusDyr/luci-app-trafficctl/commit/8f4c43a8652bdd07d975a84a575189478f33fae2))
  hostapd-utils can only be selected together with a hostapd/wpad variant,
  so DEPENDS:=+hostapd-utils made trafficctl unselectable on wired-only
  builds, which blocks submitting it to openwrt/packages.
- add a Rules tab listing restrictions for offline devices ([#133](https://github.com/YusDyr/luci-app-trafficctl/issues/133)) ([def5775](https://github.com/YusDyr/luci-app-trafficctl/commit/def57756a7dcd1f8a63b0be813dd58780f2bc984))
  The device table is built from conntrack, so a device that went offline
  dropped out of it while its block, limit, shape or WiFi deny kept
  applying, and nothing in the UI showed it or could lift it. The new Rules
  tab lists every restriction from where it is enforced (nft/iptables, tc,
  the radio) and where it is saved (rules.json, shapes.json, the uci
  maclist), via a new read method rules_list backed by trafficctl-rules.sh.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.29.2...v1.30.0

---

## [1.29.2] - 2026-11-09

### Bug Fixes
- start the Telegram bot on upgrade only as it would start after a reboot ([#134](https://github.com/YusDyr/luci-app-trafficctl/issues/134)) ([fb609cf](https://github.com/YusDyr/luci-app-trafficctl/commit/fb609cfa07f0e4ac33e432a09050dd496d7d07cb))
  Boot starts only what rc.d enables, and nothing ever enabled
  /etc/init.d/trafficctl-telegram for packages built by build-ipk.sh
  or build-apk.sh: the postinst ran "start" unconditionally and the
  Settings toggle (rpcd telegram_config_set) only ran "reload". A bot
  switched on in the UI ran until the next reboot and was then gone,
  with trafficctl.telegram.enabled still 1. An upgrade started it again

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.29.1...v1.29.2

---

## [1.29.1] - 2026-11-09

### Other
- name the POT after the trafficctl i18n domain ([#131](https://github.com/YusDyr/luci-app-trafficctl/issues/131)) ([4b86476](https://github.com/YusDyr/luci-app-trafficctl/commit/4b86476b0e84b43ae4b6679e27d4cfbb0cc3a701))
  The openwrt/luci feed names the template and every translation after
  the i18n domain: po/templates/<domain>.pot and po/<lang>/<domain>.po.
  luci.mk compiles each .po into <basename>.<code>.lmo, so the domain is
  the name the router sees. Ours was luci-app-trafficctl; rename both to
  trafficctl, which is also the LUCI_BASENAME luci.mk derives from
  luci-app-trafficctl and the name in luci-i18n-trafficctl-<code>.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.29.0...v1.29.1

---

## [1.29.0] - 2026-11-09

### Features
- split the backend into a separate trafficctl package ([#130](https://github.com/YusDyr/luci-app-trafficctl/issues/130)) ([64b98e2](https://github.com/YusDyr/luci-app-trafficctl/commit/64b98e2418223f5623ff4d67c556b01386c99a95))
  The backend (helper scripts, /etc/config/trafficctl, init scripts, hotplug
  hooks, the Telegram bot and the metrics CGI) is now its own package,
  trafficctl. luci-app-trafficctl keeps only the web interface and depends
  on trafficctl, so the backend also runs on routers without LuCI.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.28.2...v1.29.0

---

## [1.28.2] - 2026-11-09

### Bug Fixes
- make the menu and ACL strings translatable ([#129](https://github.com/YusDyr/luci-app-trafficctl/issues/129)) ([9c3e9bd](https://github.com/YusDyr/luci-app-trafficctl/commit/9c3e9bd10738b54a6a9e3e1975e23aba228424b1))
  The menu titles (Devices, History, Port Forwards) and the ACL
  description are looked up through the translation catalogue at runtime,
  but tools/genpot.py only scanned the JS views, so the .pot never had
  them. luci's build/i18n-scan.pl collects both, and finds 493 msgids
  against our 489.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.28.1...v1.28.2

---

## [1.28.1] - 2026-11-09

### Other
- install helper scripts under /usr/libexec/trafficctl ([#127](https://github.com/YusDyr/luci-app-trafficctl/issues/127)) ([9f46afb](https://github.com/YusDyr/luci-app-trafficctl/commit/9f46afbf8f455a710111c2ba510460a58e16d610))
  OpenWrt packages must not install into /usr/local, which is one of the
  things that keeps this package out of the official feeds. The 26 helper
  scripts are internal (called by rpcd, init scripts, hotplug and the
  metrics CGI, never by users), so they move to /usr/libexec/trafficctl
  with their names unchanged.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.28.0...v1.28.1

---

## [1.28.0] - 2026-11-07

### Features
- publish a signed opkg/apk package feed on GitHub Pages ([#126](https://github.com/YusDyr/luci-app-trafficctl/issues/126)) ([6b2a7c7](https://github.com/YusDyr/luci-app-trafficctl/commit/6b2a7c70c3895bcbdccdaf530266972f1deb2a3a))
  Installing or upgrading meant finding the release, wget-ing the asset and,
  on apk, passing --allow-untrusted. With a feed a router adds our key and the
  feed URL once, and opkg upgrade / apk upgrade pick up every release with the
  index signature checked on each update.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.27.0...v1.28.0

---

## [1.27.0] - 2026-11-07

### Features
- show split upload ceilings in Prometheus and the Telegram bot ([#124](https://github.com/YusDyr/luci-app-trafficctl/issues/124)) ([1542813](https://github.com/YusDyr/luci-app-trafficctl/commit/1542813db50a63539c4f527b394e9a74623d9c05))
  The summary reports the upload ceiling since #122; the exporter and the
  bot still named only the download one.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.26.6...v1.27.0

---

## [1.26.6] - 2026-11-07

### Bug Fixes
- write fw3 rate limits in bytes so iptables accepts them ([#123](https://github.com/YusDyr/luci-app-trafficctl/issues/123)) ([4c0eb4a](https://github.com/YusDyr/luci-app-trafficctl/commit/4c0eb4adbf59466a94b84c8cded9884a4045d03d))
  On fw3 the limiter wrote "--hashlimit-above Xkbit/sec --hashlimit-burst
  Xkbit". iptables rejects that burst ("bad value for option
  --hashlimit-burst", 1.8.7 and 1.8.10) and the error went to /dev/null, so
  no limit was ever installed while the UI reported success. Port forward
  limits had a plain-number burst and were accepted, but "Xkbit/sec" is a
  packet rate to hashlimit, so they policed X packets per second.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.26.5...v1.26.6

---

## [1.26.5] - 2026-11-07

### Bug Fixes
- put the Split up/down row into the panel and show split ceilings ([#122](https://github.com/YusDyr/luci-app-trafficctl/issues/122)) ([a7e1056](https://github.com/YusDyr/luci-app-trafficctl/commit/a7e1056315afa2ee3c88af7682a46f471d055aad))
  The upload row added in #83 was built and toggled but never attached to
  the Speed Limit panel, so "Split up/down" lit up and nothing appeared: a
  separate upload ceiling could not be set from the UI at all (#66). The
  backend took rate_kbit_up correctly, which is why no test noticed.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.26.4...v1.26.5

---

## [1.26.4] - 2026-11-07

### Other
- build the APK with the SDK the image already has ([#125](https://github.com/YusDyr/luci-app-trafficctl/issues/125)) ([7a98504](https://github.com/YusDyr/luci-app-trafficctl/commit/7a985042d902cb9f6c95679b3ab64204d9789463))
  The release SDK images hold the extracted SDK in /builder but still ship
  setup.sh, and openwrt/gh-action-sdk's entrypoint runs it whenever it
  exists. It then downloads the 285 MB SDK again from mirror-03, which the
  image pins as FILE_HOST. At 55-410 KB/s that ran past the 60 min step
  limit three times on 2026-11-07.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.26.3...v1.26.4

---

## [1.26.3] - 2026-11-03

### Bug Fixes
- police the limiter's ceiling in SI bytes, not 2.4% above it ([#121](https://github.com/YusDyr/luci-app-trafficctl/issues/121)) ([4d13b98](https://github.com/YusDyr/luci-app-trafficctl/commit/4d13b98634830d285a47f646113419de5dfbdc08))
  A ceiling in kbit/s is SI everywhere in the package: the UI, the speed
  graphs, and tc, where "kbit" is 1000 bits too. The limiter wrote it to
  nft as rate_kbit / 8 "kbytes", and nft's kbytes is 1024 bytes, so every
  limit policed 2.4% above what was asked: 5000 kbit/s became 5120.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.26.2...v1.26.3

---

## [1.26.2] - 2026-11-03

### Bug Fixes
- read a device's rate limit by exact address, in every nft unit ([#119](https://github.com/YusDyr/luci-app-trafficctl/issues/119)) ([db06085](https://github.com/YusDyr/luci-app-trafficctl/commit/db060858110d69c0297a1b370aa95fab817dca6c))
  Three readers of the limiter's ruleset got the number wrong.

### Other
- cap the SDK apk build at 60 minutes ([#120](https://github.com/YusDyr/luci-app-trafficctl/issues/120)) ([91f43f2](https://github.com/YusDyr/luci-app-trafficctl/commit/91f43f2db05af3363ff838f509913473b86cd88e))
  The step has no timeout, so a stalled SDK download holds the job for
  GitHub's 6 h default. Across the last 22 successful runs of each
  workflow it took 17-36 minutes; 60 fails a stall instead of waiting it
  out. A failed release is re-run through workflow_dispatch.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.26.1...v1.26.2

---

## [1.26.1] - 2026-11-03

### Bug Fixes
- name a connection's egress interface the way the router does ([#10](https://github.com/YusDyr/luci-app-trafficctl/issues/10)) ([#115](https://github.com/YusDyr/luci-app-trafficctl/issues/115)) ([4d52c82](https://github.com/YusDyr/luci-app-trafficctl/commit/4d52c82aa7ddff21aa8b8602c1d895c43a1e2661))
  The Iface column showed the kernel device a policy-routed flow resolved
  to: mwan3 sends it out of "awg3", and the user had named that network
  "Finland". The column answers "which uplink carried this", and the device
  name is the one answer the user did not write down anywhere.
- find a device's shape class by lookup in the summary and shape stats ([#118](https://github.com/YusDyr/luci-app-trafficctl/issues/118)) ([2b4516b](https://github.com/YusDyr/luci-app-trafficctl/commit/2b4516be1859bbec6bed7745f4547dd42134f4e4))
  Two readers of shapes.json had not caught up with allocated minors.
- police IPv6 download too, over an address set the client's own frames fill ([#67](https://github.com/YusDyr/luci-app-trafficctl/issues/67)) ([#117](https://github.com/YusDyr/luci-app-trafficctl/issues/117)) ([9cbc593](https://github.com/YusDyr/luci-app-trafficctl/commit/9cbc5930ec5271d7a1b2689c215ea1e2dcabe254))
  The limiter covered IPv6 upload (keyed on the client's MAC at LAN ingress)
  but not download, and #67 is still waiting on that half: a dual-stack
  device under a 10 Mbit/s cap still downloaded at line rate over v6.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.26.0...v1.26.1

---

## [1.26.0] - 2026-11-03

### Features
- show per-interface totals on the History tab ([#114](https://github.com/YusDyr/luci-app-trafficctl/issues/114)) ([ff2a910](https://github.com/YusDyr/luci-app-trafficctl/commit/ff2a910cdd2230282887d278e4de00e5db63c533))
  The backend, the rpc method (history_read_ifaces) and its ACL entry have
  been in place since #104; what was missing was the view. This adds the
  second table below the device one.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.25.4...v1.26.0

---

## [1.25.4] - 2026-11-01

### Bug Fixes
- keep interface traffic across a counter reset, and advance its cursor per tick ([#112](https://github.com/YusDyr/luci-app-trafficctl/issues/112)) ([581534a](https://github.com/YusDyr/luci-app-trafficctl/commit/581534a17b555522f4e568af631b20189b992412))
  Two defects in the interface series, one of which made a claim I published
  in #90 and in the description of #102 untrue.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.25.3...v1.25.4

---

## [1.25.3] - 2026-11-01

### Bug Fixes
- restore every persisted rule, not just the first hundred ([#110](https://github.com/YusDyr/luci-app-trafficctl/issues/110)) ([347c0e0](https://github.com/YusDyr/luci-app-trafficctl/commit/347c0e07c0da67dcf6f61fcc1e6caf282d270a72))
  The restore hook read persisted blocks, rate limits and port-forward rules
  with `for idx in $(seq 0 99)`, and the only exit before index 99 was an
  absent record. A store with more than a hundred entries was therefore
  truncated at boot: the rules stayed in rules.json, the UI kept showing them
  as persisted, and they were simply not in the kernel after a reboot. A
  silent, selective failure — the first hundred come back and the rest do

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.25.2...v1.25.3

---

## [1.25.2] - 2026-11-01

### Bug Fixes
- stop the device poll from flashing a banner every tick ([#109](https://github.com/YusDyr/luci-app-trafficctl/issues/109)) ([7ba2de0](https://github.com/YusDyr/luci-app-trafficctl/commit/7ba2de0a5b7adb4f5ba1ee2f4227e774b19268fd))
  A refresh that runs on a timer announced itself on the status line:
  runSingle() and runAll() each called setStatus(..., 'loading') and then
  setStatus(..., 'ok', '✓ Done'). setStatus rewrites className wholesale, so
  it also dropped the tc-hidden that statusDiv starts with — a block-level
  alert box joined the layout and from then on changed colour and text every
  couple of seconds, directly above the rate chips. Hence both halves of

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.25.1...v1.25.2

---

## [1.25.1] - 2026-10-31

### Bug Fixes
- make per-device blocks and limits persist by default ([#107](https://github.com/YusDyr/luci-app-trafficctl/issues/107)) ([ff34aa5](https://github.com/YusDyr/luci-app-trafficctl/commit/ff34aa5565aaacc4692bd325c328e2095552b86b))
  Closes #105. @sjurgis blocks IoT devices with this app, rebooted the
  router, and found every block gone.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.25.0...v1.25.1

---

## [1.25.0] - 2026-10-23

### Features
- per-interface totals per period (backend) ([#104](https://github.com/YusDyr/luci-app-trafficctl/issues/104)) ([5f73c9b](https://github.com/YusDyr/luci-app-trafficctl/commit/5f73c9b40e5944802397132c23ff61af80af69c3))
  Refs #102, asked for by @the-e3n in #90 for multi-WAN setups.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.24.0...v1.25.0

---

## [1.24.0] - 2026-10-21

### Features
- move settings to their own tab ([#103](https://github.com/YusDyr/luci-app-trafficctl/issues/103)) ([80435a8](https://github.com/YusDyr/luci-app-trafficctl/commit/80435a8b1a3f1b3cacf769afa85731e4ee75aa4a))
  Safety net for #90, committed before the move it protects. The failure it
  guards against is losing a section in the shuffle, which nothing else would
  catch: the page still renders, the suite still passes, and the only symptom
  is that one group of settings is no longer reachable from anywhere.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.23.1...v1.24.0

---

## [1.23.1] - 2026-10-20

### Bug Fixes
- publish translation apks under the release version ([#101](https://github.com/YusDyr/luci-app-trafficctl/issues/101)) ([f1d1a5a](https://github.com/YusDyr/luci-app-trafficctl/commit/f1d1a5aee7ddcbf408f8ab94fbbea26974d25957))
  v1.23.0 shipped these two assets side by side:

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.23.0...v1.23.1

---

## [1.23.0] - 2026-10-19

### Features
- add Simplified Chinese i18n ([#99](https://github.com/YusDyr/luci-app-trafficctl/issues/99)) ([b3d3317](https://github.com/YusDyr/luci-app-trafficctl/commit/b3d33173f309c47a58d1ab0bb98725b1af2fb860))
  Simplified Chinese translation (389 translated entries), a refreshed
  message template, and the i18n rules that make both correct, from
  @ntbowen in #73.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.22.0...v1.23.0

---

## [1.22.0] - 2026-10-16

### Features
- durable per-period traffic history with a History tab ([#92](https://github.com/YusDyr/luci-app-trafficctl/issues/92)) ([31a8d90](https://github.com/YusDyr/luci-app-trafficctl/commit/31a8d901ea4b68b1714570c5d14ae667cfebfe91))
  Refs #89, #90. Keeps per-device totals across reboots and across devices
  going offline, in one file per accounting period.

### Bug Fixes
- a superseded release run should stand down, not fail ([#97](https://github.com/YusDyr/luci-app-trafficctl/issues/97)) ([65a610f](https://github.com/YusDyr/luci-app-trafficctl/commit/65a610f6676fc77c60e89b8299560dec7ed98bdd))
  Observed on release run 38275308881: #94's release refused to publish with
  "main moved from 668e873 to c2c352a while this release was building",
  because #93 and #95 were merged behind it. The guard was right to refuse --
  the notes and version it computed no longer described the tip -- but red
  was the wrong colour for it.
- give software-counter offload its own banner text ([#96](https://github.com/YusDyr/luci-app-trafficctl/issues/96)) ([564862a](https://github.com/YusDyr/luci-app-trafficctl/commit/564862a5be875d0ba2452d898de7bb34f7878d01))
  Closes #77.
- stop the called workflows from sharing one concurrency group ([#98](https://github.com/YusDyr/luci-app-trafficctl/issues/98)) ([7cb7c07](https://github.com/YusDyr/luci-app-trafficctl/commit/7cb7c0781a60cb5378cfe6c1fceecad4de2ac172))
  #92 was merged on 2026-10-12 and never released. Release run 38299207220
  concluded "cancelled" with every check green except CI, which was cancelled
  without running; publish needs ci, so it was skipped and no tag was cut.
  The newest release is still v1.21.6 while main carries the history feature.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.21.6...v1.22.0

---

## [1.21.6] - 2026-10-12

### Bug Fixes
- keep the feed-install check off the release critical path ([#94](https://github.com/YusDyr/luci-app-trafficctl/issues/94)) ([668e873](https://github.com/YusDyr/luci-app-trafficctl/commit/668e873831c6212779b5a503ff5b1c3a9ace8831))
  Regression from #91, measured on the release run that merge produced
  (38086343117): 45m21s, against the ~32 minutes it was meant to improve on.
- stop reporting success for limits NSS acceleration cannot enforce ([#93](https://github.com/YusDyr/luci-app-trafficctl/issues/93)) ([a87d40a](https://github.com/YusDyr/luci-app-trafficctl/commit/a87d40a9443f1899fa6ba18cdaad20e50ebf3f7d))
  Refs #81. On Qualcomm NSS builds (ipq807x/ipq60xx with qca-nss-ecm) the
  Enhanced Connection Manager installs flow rules into the NSS firmware
  cores, and an accelerated flow never traverses the Linux network stack.
  Both enforcement paths in this package are therefore inert there: the
  nftables netdev policer never sees the packets and Linux HTB never queues
  them. The reporter limited WiFi clients, nothing was limited, and the UI

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.21.5...v1.21.6

---

## [1.21.5] - 2026-10-10

### Other
- test the release build in the compatibility matrix instead of rebuilding it ([#91](https://github.com/YusDyr/luci-app-trafficctl/issues/91)) ([4cdf5bf](https://github.com/YusDyr/luci-app-trafficctl/commit/4cdf5bf86d46267563dc7517dd9ece07138ebe10))
  The same package, for the same architecture, was built TWICE per release,
  concurrently: 'Build the artifacts' (20m45s, real version) and
  'Compatibility checks / Build packages' (30m52s, 0.0.0-test). The matrix
  that consumes the result then finishes in 20 seconds, so the second build
  WAS the critical path. Measured on run 36936909066.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.21.4...v1.21.5

---

## [1.21.4] - 2026-10-01

### Other
- build the release artifacts parallel to the checks, not after them ([#88](https://github.com/YusDyr/luci-app-trafficctl/issues/88)) ([4b4edc0](https://github.com/YusDyr/luci-app-trafficctl/commit/4b4edc00c8afba9cbade0d6ad5f7ffb9777455d3))
  A release took 57 minutes for about 26 minutes of distinct work, because
  the OpenWrt SDK build ran TWICE in sequence: once inside compat.yml as
  `Build packages`, and again in the release job, which could only start
  after `needs: [ci, compat]` was satisfied. Measured on run 36856850010 —
  `Build packages` 30m47s, then the release job's SDK step 25m42s, while
  every other step in that job together took 23 seconds.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.21.3...v1.21.4

---

## [1.21.3] - 2026-10-01

### Other
- cancel superseded runs on a pull request ([#87](https://github.com/YusDyr/luci-app-trafficctl/issues/87)) ([fb9d417](https://github.com/YusDyr/luci-app-trafficctl/commit/fb9d41730d1c0af15b3f8c35eb93fb673adb812f))
  Neither ci.yml nor compat.yml declared a concurrency group, so every push
  to a branch started another full OpenWrt compatibility matrix and the old
  one kept running. On 2026-09-29 that put nine compat runs across three
  branches in flight at once — four of them superseded commits on a single
  branch — 153 jobs against the hosted concurrency limit, and runs stretched
  to 34-55 minutes against a 24-27 minute uncontended baseline.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.21.2...v1.21.3

---

## [1.21.2] - 2026-10-01

### Other
- match persisted records by fixed string, not by regex ([#84](https://github.com/YusDyr/luci-app-trafficctl/issues/84)) ([ee51ffa](https://github.com/YusDyr/luci-app-trafficctl/commit/ee51ffae7c587445df32ff95fa6b1f9b1353bb31))
  tctl_persist_save and tctl_persist_remove pick the record to replace by
  building an awk pattern from the target and matching it with ~, which
  makes the value a regular expression.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.21.1...v1.21.2

---

## [1.21.1] - 2026-10-01

### Bug Fixes
- stop two release runs from killing each other's changelog ([#86](https://github.com/YusDyr/luci-app-trafficctl/issues/86)) ([c601798](https://github.com/YusDyr/luci-app-trafficctl/commit/c601798551d1d99c30756ca49f46f04a4d9ef281))
  The release job computes a version from "what is on main that the last
  tag does not cover", then edits PKG_VERSION and CHANGELOG.md to say so.
  Both were computed from the commit the run was triggered for, and the
  edits were committed and only then rebased onto main.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.21.0...v1.21.1

---

## [1.21.0] - 2026-09-30

### Features
- set upload and download ceilings separately (UI) ([#83](https://github.com/YusDyr/luci-app-trafficctl/issues/83)) ([a8124e1](https://github.com/YusDyr/luci-app-trafficctl/commit/a8124e18317e61753320bf5aadf213577033e5ca))
  The UI half of #66. The backend already takes two rates; this gives an
  operator a way to enter the second one.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.20.1...v1.21.0

---

## [1.20.1] - 2026-09-30

> This release also contains the asymmetric rate-limit backend below, which the
> release job failed to record at the time: a second release run was in flight
> and its bump commit conflicted on this file, so its notes were lost (#85). The
> entry is restored by hand, and the version number stays 1.20.1 rather than
> being rewritten — the tag is published and must not change meaning.

### Features
- independent download and upload rate limits ([#80](https://github.com/YusDyr/luci-app-trafficctl/issues/80)) ([920cfb2](https://github.com/YusDyr/luci-app-trafficctl/commit/920cfb2f))
  The enforcement was already two-sided — the limiter polices download at
  LAN egress and upload at LAN ingress as separate nftables rules on
  separate hooks, and the shaper builds separate HTB classes on separate
  devices. They were symmetric only because both halves took the same
  number. This threads a second number through the scripts, the rpcd
  surface, the persisted records and the reboot restore. An absent upload
  rate keeps meaning "same as download" everywhere, so every record written
  before this reads back unchanged.

### Other
- stop running every check two and three times ([#78](https://github.com/YusDyr/luci-app-trafficctl/issues/78)) ([9e43bdc](https://github.com/YusDyr/luci-app-trafficctl/commit/9e43bdc9dde250d6fdbb3c1143b8d945b19c243f))
  The workflows nest: auto-release.yml calls ci.yml and compat.yml, and
  ci.yml in turn calls shellcheck.yml, eslint.yml and tests.yml. All five
  of those also carried their own push and pull_request triggers, so each
  one ran standalone AND as a nested job.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.20.0...v1.20.1

---

## [1.20.0] - 2026-09-30

### Features
- ship translations in the release artifacts ([#76](https://github.com/YusDyr/luci-app-trafficctl/issues/76)) ([bac5cf7](https://github.com/YusDyr/luci-app-trafficctl/commit/bac5cf78da14216a328db34be614610e23cd5644))
  Adding a .po to this repository had no effect on anything a user could
  install from the Releases page. The OpenWrt feed build compiles po/ with
  luci-base's po2lmo and emits one package per language; build-ipk.sh and
  build-apk.sh, which produce every released artifact, copied root/ and
  htdocs/ and nothing else. A release advertising a complete translation
  would have been English end to end for anyone not building from a feed.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.19.1...v1.20.0

---

## [1.19.1] - 2026-09-30

### Bug Fixes
- label the software-counter offload mode in the status badge ([a22e3ad](https://github.com/YusDyr/luci-app-trafficctl/commit/a22e3ad777a3f8c3ce148ab6119bfd395efb65d7))
  tctl_get_offload_mode splits software offload on the flowtable counter
  flag and returns "software-counter" when it is set, but modeLabels in
  status.js only knew the four older values. Anyone on that configuration
  saw the badge fall through to its fallback and print a question mark
  next to the raw mode string, which reads like a fault rather than the
  healthy state it actually is.
- render the Telegram limit preset buttons instead of NaN ([9f40296](https://github.com/YusDyr/luci-app-trafficctl/commit/9f40296fc1480e69b9083faf80edb46512c38603))
  The keyboard preview built its limit buttons as

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.19.0...v1.19.1

---

## [1.19.0] - 2026-09-30

### Features
- aggregate rate limits per subnet / VLAN ([#71](https://github.com/YusDyr/luci-app-trafficctl/issues/71)) ([bea0475](https://github.com/YusDyr/luci-app-trafficctl/commit/bea0475473cab2288aec73c7814b5cee7c2f7d85))
  Requested in #64 for Home/IoT/Guest VLANs. The engine already supported an
  aggregate cap — trafficctl-ratelimit.sh takes a CIDR and a 'shared' mode that
  puts the whole target in one bucket — but nothing in the dashboard exposed it
  and neither README nor docs/API.md mentioned CIDR targets or the mode at all.
  That omission is why the issue existed.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.18.2...v1.19.0

---

## [1.18.2] - 2026-09-29

### Bug Fixes
- enforce blocks and upload limits over IPv6 via MAC-keyed rules ([#70](https://github.com/YusDyr/luci-app-trafficctl/issues/70)) ([7f6f7e9](https://github.com/YusDyr/luci-app-trafficctl/commit/7f6f7e996ea67b90e8f597619939daf5acdf1f78))
  Reported in #67 with a clean reproduction: 9.96 Mbit/s over IPv4 against a
  10 Mbit/s limit, 151 Mbit/s over IPv6 to the same endpoint. The gap was
  systemic — no enforcement path in the package matched IPv6 at all — and the
  block case mattered most: a device reported as blocked had full, unmetered
  IPv6 access, which unlike a limit that under-delivers is invisible until it
  matters.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.18.1...v1.18.2

---

## [1.18.1] - 2026-09-29

### Bug Fixes
- Block WiFi reported success while the device stayed online ([#69](https://github.com/YusDyr/luci-app-trafficctl/issues/69)) ([30137d0](https://github.com/YusDyr/luci-app-trafficctl/commit/30137d0031d60cb2820b8a1976c8ec2222dcda2e))
  Blocking a device's WiFi from the dashboard wrote the uci maclist, reported
  success, and left the device online. Three defects behind one symptom, all
  found on a live router:

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.18.0...v1.18.1

---

## [1.18.0] - 2026-09-27

### Features
- cut all internet access while keeping the LAN working ([#55](https://github.com/YusDyr/luci-app-trafficctl/issues/55)) ([#59](https://github.com/YusDyr/luci-app-trafficctl/issues/59)) ([9a95c61](https://github.com/YusDyr/luci-app-trafficctl/commit/9a95c61b5f8cc29c4b6de3faabae1ac4f256e7f4))
  A single control that cuts internet access for every device while LAN keeps
  working. Off by default, indefinite until switched off, and the engaged state
  lives in tmpfs so a reboot always restores the internet; 'keep after reboot' is
  its own opt-in rather than the global persist_rules flag, so nobody inherits a
  persistent lockout from an unrelated decision.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.17.0...v1.18.0

---

## [1.17.0] - 2026-09-25

### Features
- wider Poll/Window choices and router-wide defaults for them ([#63](https://github.com/YusDyr/luci-app-trafficctl/issues/63)) ([b32b8d3](https://github.com/YusDyr/luci-app-trafficctl/commit/b32b8d3045abf42e233a4c1b330469664e98fb2d))
  The Poll chips offered Off/1/2/5s and Window 5/15/30/60s, both hard-coded, so
  there was no way to ask for the slower polling the request was about: on a
  smaller router a 1s poll is a full conntrack read every second for numbers
  nobody is watching that closely. Poll gains 10s and 30s, Window gains 2m and 5m.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.16.1...v1.17.0

---

## [1.16.1] - 2026-09-24

### Bug Fixes
- released packages left rpcd unaware of the plugin ([#62](https://github.com/YusDyr/luci-app-trafficctl/issues/62)) ([f55906a](https://github.com/YusDyr/luci-app-trafficctl/commit/f55906a12c4434348d15900bfe8642f199ac3bf6))
  Installing a published package and opening the dashboard gave "RPC call to
  luci.trafficctl/summary failed with error -32000: Object not found" until the
  router was rebooted. rpcd only scans for plugins when it starts, and the
  postinst never restarted it.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.16.0...v1.16.1

---

## [1.16.0] - 2026-09-19

### Features
- cumulative Bytes/TCP/UDP columns ([#26](https://github.com/YusDyr/luci-app-trafficctl/issues/26)) ([#60](https://github.com/YusDyr/luci-app-trafficctl/issues/60)) ([d26cc2c](https://github.com/YusDyr/luci-app-trafficctl/commit/d26cc2c637fad9e3d22f958a77efec4795c8a060))
  The Bytes / TCP / UDP columns came straight from live conntrack, so they showed what CURRENTLY TRACKED flows had carried and collapsed the moment those flows aged out — the "2 bytes" in the report. They are now accumulated from deltas and persisted.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.15.0...v1.16.0

---

## [1.15.0] - 2026-09-19

### Features
- global bmon-style traffic overview ([#26](https://github.com/YusDyr/luci-app-trafficctl/issues/26) item 7) ([#58](https://github.com/YusDyr/luci-app-trafficctl/issues/58)) ([77bb925](https://github.com/YusDyr/luci-app-trafficctl/commit/77bb925d988d72a494d88331ff82bf58f8fdd11c))
  Adds a global overview panel above the device table: an uplink throughput graph, role-badged per-interface rows with sparklines on a shared scale, and top talkers read from the speed map pollBytes() already maintains. No new collection — kernel counters plus data already on the page — and no timer of its own, so it inherits the Poll chip, document.hidden and the existing teardown.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.14.0...v1.15.0

---

## [1.14.0] - 2026-09-18

### Features
- optional default limit for devices seen for the first time ([#57](https://github.com/YusDyr/luci-app-trafficctl/issues/57)) ([12517f7](https://github.com/YusDyr/luci-app-trafficctl/commit/12517f70770ebba15d462896095847e5515d191c))
  Closes the second half of #28. A new Settings section ("New Device
  Defaults") applies a rate limit or a shape the first time a device
  appears on the network. Off by default, and a rate of 0 makes it inert.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.13.6...v1.14.0

---

## [1.13.6] - 2026-09-18

### Bug Fixes
- byte counters truncated at 2 GiB by awk's 32-bit %d ([#56](https://github.com/YusDyr/luci-app-trafficctl/issues/56)) ([2a21938](https://github.com/YusDyr/luci-app-trafficctl/commit/2a219386ede2f733b1c4a8a5e156e268c6424c5c))
  busybox awk formats %d through a 32-bit int, and what it does with a larger
  value is undefined: OpenWrt's build saturates at 2147483647, Alpine's wraps to
  -2147483648. Either way a device past 2 GiB stops reporting real numbers, and
  on the saturating builds it does so silently -- the counter just stops moving.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.13.5...v1.13.6

---

## [1.13.5] - 2026-09-18

### Bug Fixes
- nft byte counters reported download and upload swapped ([#54](https://github.com/YusDyr/luci-app-trafficctl/issues/54)) ([2a2aa86](https://github.com/YusDyr/luci-app-trafficctl/commit/2a2aa8618b7bb28a4fab5e4381b3b59abdb33d98))
  The nft counter backend keyed bytes_in by `ip saddr` and bytes_out by
  `ip daddr`. In the forward hook, packets whose source is a LAN device are
  that device's UPLOAD — so bytes_in accumulated upload and bytes_out
  accumulated download, the exact opposite of every consumer:

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.13.4...v1.13.5

---

## [1.13.4] - 2026-09-09

### Bug Fixes
- stop release notes hanging on a commit that cites an issue ([613f5c3](https://github.com/YusDyr/luci-app-trafficctl/commit/613f5c34d63ff1221a7b4fc6a8b5a7952f69672c))
  The auto-linking loop in the release-notes generator rewrites `subj` in
  place and re-matches from the start:

### Other
- tell "snapshot feeds are down" apart from "our package is broken" ([895a09f](https://github.com/YusDyr/luci-app-trafficctl/commit/895a09f236d72d3f4869ad49b00fb37bb778a917))
  The snapshot/x86-64 job has failed on every open PR for two days, blocking
  #48, #49 and #50 — none of which could affect it (two touched only README,
  one only an awk expression in a workflow). Inside the container apk fails
  with "wget: exited with error 8" then "unable to select packages": OpenWrt's
  rolling snapshot feeds are not serving. The same job passed on main on
  2026-09-04, the image tag resolves fine, and reruns a day apart did not help.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.13.3...v1.13.4

---

## [1.13.3] - 2026-08-25

### Bug Fixes
- pass the section regex to awk through the environment ([53c7d8e](https://github.com/YusDyr/luci-app-trafficctl/commit/53c7d8e5044f00428df45ef9a25ef4a0279a1d79))
  The release-notes generator matched commits with a pattern built as
  "^${type_regex}(\\([^)]*\\))?:" and handed it to awk via -v. awk expands
  escape sequences in a -v value, and \( is not one it recognises, so it stored
  a plain ( and warned about both parens. The optional scope group
  (\(...\))? thereby became a mandatory literal one, inverting the match in
  both directions: every fix(scope): subject stopped matching, and fixup: and

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.13.2...v1.13.3

---

## [Unreleased]

### Bug Fixes

- **Release notes silently dropped every scoped commit.** `format_section()` passed its match pattern to awk with `-v`, where awk expands escape sequences in the value: `\(` became a plain `(`, turning the optional scope group into a mandatory literal one. Scoped types like `fix(shaper):` then matched nothing while `fixup:`/`fixes:` matched, so v1.13.2 shipped with no Bug Fixes section at all despite seven `fix(scope):` commits. The pattern now reaches awk through the environment, which is passed through verbatim. Only gawk is affected — the GitHub runners symlink `awk` to it — so the fault is invisible on a machine using mawk or BSD awk.

---

## [1.13.2] - 2026-08-25

The release notes published for this version were incomplete: their Bug Fixes,
Security, Documentation and Tests sections were lost to the generator bug
recorded under Unreleased above. The full contents of the release follow.

### Security

- **The activity-log path could be pointed at any file.** `log_file` was written to UCI unvalidated and then used both as an append target and as a `tail`+`mv` rotation target, so a caller with the write ACL could read any root-owned file back through `activity_log` (which was in the **read** ACL) or empty one — `max_lines=1` rounded the rotation keep-count to zero. The path is now confined to `/tmp/trafficctl/` or `/var/log/`, `max_lines` to 20–100000, and `activity_log` is a write method.
- **Private signing keys were exposed to a mutable third-party action.** All three workflows passed `APK_PRIVATE_KEY`/`USIGN_PRIVATE_KEY` into `openwrt/gh-action-sdk@main`; the action is now pinned to a commit SHA.
- The Telegram bot token no longer appears in a command line (visible via `ps` to any local account) — the API URL is fed to curl on stdin, and `telegram_test` receives the token through the environment.
- `/etc/config/trafficctl` holds the bot token and the metrics token and is now kept at mode 0600 after every commit, not only after saving Telegram settings.
- `workflow_dispatch` inputs are no longer interpolated into `run:` blocks.

### Bug Fixes

- **Shaping a device could tear down every other device's shape.** The HTB classid was derived from the last two octets of the address, so `192.168.0.1` mapped onto the reserved root class `1:1` and shaping it deleted the root; `x.x.255.254` mapped onto the default class; and addresses from different subnets sharing their last two octets collided. Minors are now allocated and persisted, with pre-upgrade shapes still removable.
- **The shaper destroyed a pre-existing QoS setup.** The first shape unconditionally replaced the root qdisc, wiping an SQM/cake configuration. A root qdisc that is not a recognised default is now left alone and shaping declines instead.
- **Unblocking one device could unblock another.** Rule removal matched the comment as a substring, so `192.168.1.1` also matched `192.168.1.10`; the iptables state check had the same flaw and made `block` report "already blocked" without installing a rule. Comments are now matched in full and addresses as whole fields.
- **Controls created in LuCI could not be removed from the Telegram bot** (and vice versa) while still reporting success: the rule comment was built from the caller's label. Comments are now derived from the target.
- **Paused port ranges were only partly paused.** On the iptables path a range was truncated to its low port — `8000-8100` blocked only 8000 — while the UI showed the whole range as paused. Ranges are now passed as `lo:hi`.
- Concurrent shape writes no longer lose an entry: the lock is an atomic `mkdir` rather than a test-then-create file, and a waiter no longer deletes a lock still held by another writer.
- **Device aliases and shaping rules are no longer lost on a firmware upgrade** — `/etc/trafficctl` is now listed in `/lib/upgrade/keep.d/`, which default sysupgrade otherwise skips.
- Undeclared runtime dependencies (`tc`, `iw`, `hostapd_cli`) are now declared, so shaping and WiFi deauthentication no longer fail silently on a clean install.
- Hotplug scripts now ship executable.
- Frontend: the graph popup and its 2-second timer are removed on view teardown instead of accumulating one per visit; per-device speed history is capped; activity-log lines are rendered as text; SVG gradient IDs are unique per graph; a failed WiFi block no longer leaves the button permanently disabled.
- Releases: a scoped breaking change (`feat(scope)!:`) and a `BREAKING CHANGE:` footer are now detected, `refactor:`/`ci:` bump the patch version as documented, the tag is created after the rebase so it cannot be orphaned, the release is gated on the compatibility matrix, and a known-broken unsigned `.apk` is no longer published.
- **A commit body merely mentioning `BREAKING CHANGE` no longer forces a major release.** The footer search was unanchored, so prose describing the footer counted as one; this branch's own history would have published v2.0.0 from `fix:`/`ci:`/`docs:`/`test:` commits. The footer is now recognised only at the start of a line followed by `:` or ` #`.

### Documentation

- `docs/API.md` documents all 31 rpcd methods (13 were missing) with their ACL level; added `CONTRIBUTING.md`, issue and PR templates.

### Tests

- Tests that redefined local copies of the functions they claimed to check now exercise the real scripts, and the previously untested rpcd backend, block/unblock, macfilter and metrics CGI are covered. Each bug above has a regression test verified to fail against the old behaviour.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.13.1...v1.13.2

---

## [1.13.1] - 2026-08-24

### Bug Fixes
- split speed into separate sortable DL and UL columns ([ecea06b](https://github.com/YusDyr/luci-app-trafficctl/commit/ecea06bc89420a457a56ad75960ab227c6032887))
  After #27 merged, upload speed was shown twice: the DL Speed cell rendered a
  combined "↓ x / ↑ y" pair, and the separate UL Speed column added in #34
  rendered it again. Beyond the duplication, packing both into one cell means
  neither direction can be sorted on its own — the column sorts by _speed only.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.13.0...v1.13.1

---

## [1.13.0] — 2026-08-24

### Features

- **Bidirectional rate limiting and shaping** — limits and shapers previously only affected download. Upload is now shaped via an IFB device fed from LAN-side ingress (a `match ip src` filter on the WAN side can't work post-NAT), and partial application is reported honestly instead of silently half-working. ([#27](https://github.com/YusDyr/luci-app-trafficctl/pull/27))
- **Port Forwards tab** — view and manage DNAT rules from the app. ([#27](https://github.com/YusDyr/luci-app-trafficctl/pull/27))
- **Routed-subnet monitoring** and improved device naming. ([#27](https://github.com/YusDyr/luci-app-trafficctl/pull/27))
- **Optional netifyd DPI labels** — per-device application names when the Netify agent is installed. Entirely optional: not a package dependency, and inert when the agent or its socket is absent. ([#27](https://github.com/YusDyr/luci-app-trafficctl/pull/27))
- **Subnet and whole-network limits** — rate-limit an entire subnet or the whole LAN from the UI, either per-device or as an aggregate. ([#27](https://github.com/YusDyr/luci-app-trafficctl/pull/27))
- **Download and upload speed shown separately per device**, each in its own sortable column.
- **Prometheus metrics endpoint** — `/cgi-bin/trafficctl-metrics`, disabled by default, with an optional shared token. ([#27](https://github.com/YusDyr/luci-app-trafficctl/pull/27))

### Bug Fixes

- Per-device speed monitoring no longer stops on kernels where dynamic nftables counter maps are unsupported.
- The custom rate field no longer closes itself a few seconds after being opened.
- Netify telemetry is read from the socket sink rather than the agent API socket, and the sample window now covers the aggregator's report interval.
- Client-controlled device names are escaped in the summary JSON.

Thanks to [@adeelahmad](https://github.com/adeelahmad) for this contribution.

---

## [1.12.1] — 2026-08-24

### Bug Fixes

- **UI controls readable on non-Bootstrap themes** — around 14 declarations bypassed the theme palette with literal colours. Tooltips were painted dark-on-white unconditionally (unreadable once the page went dark), text on accent-filled chips and buttons was hardcoded white (invisible on themes with a pale accent), the toggle knob was always white, and every shadow used a fixed black tuned for light backgrounds. All colour literals now live in the `:root`/dark blocks. ([#30](https://github.com/YusDyr/luci-app-trafficctl/issues/30))

### Internal

- Config is read via `config_load` / `config_get` with defaults instead of repeated `uci -q get` calls — the Telegram bot's `load_config()` alone dropped from 12 forks to 1, and it runs every 60s. Suggested by [@stangri](https://github.com/stangri). ([#29](https://github.com/YusDyr/luci-app-trafficctl/issues/29))

---

## [1.12.0] — 2026-08-24

### Features

- **Back/forward navigates between devices** — selecting a device now pushes a history entry, so mobile back gestures and mouse back buttons work. Option tweaks (columns, filters, intervals) still replace the entry, so the history stack doesn't fill with chip clicks. ([#26](https://github.com/YusDyr/luci-app-trafficctl/issues/26))

---

## [1.11.0] — 2026-08-24

### Features

- **WiFi allow-mode (whitelist) ACLs are supported** — the package now adapts to whichever `macfilter` policy each radio uses, instead of assuming a blacklist. ([#31](https://github.com/YusDyr/luci-app-trafficctl/issues/31))

### Security

- **Blocking a device no longer inverts a whitelist.** Blocking used to force `macfilter=deny` on every wifi-iface. On a router configured with `macfilter=allow`, that silently reinterpreted the administrator's curated allow-list as a block-list — letting in every device the whitelist existed to exclude, and banning every device it listed. The configured policy is now respected and never overwritten: on a deny radio blocking adds the MAC, on an allow radio it removes it.

---

## [1.10.1] — 2026-08-24

### Bug Fixes

- **The device view no longer freezes when a device is selected** — selecting a device stopped all polling, so speed, drop and backlog figures and the connection table stayed frozen until a manual refresh. This also made the per-device speed graph dead code, since the only thing driving it was skipped in that mode. ([#26](https://github.com/YusDyr/luci-app-trafficctl/issues/26))

---

## [1.10.0] — 2026-08-24

### Features

- **Per-device upload speed column** — upload was already being computed from `bytes_out` but never surfaced. ([#32](https://github.com/YusDyr/luci-app-trafficctl/issues/32))

### Bug Fixes

- **Live table updates work again** — six selectors still queried `td[data-…]` even though the tables became `<div class="td">` in the 1.6 LuCI-native conversion, so they matched nothing. Between full table rebuilds the speed, sparkline, drop-counter and backlog cells never refreshed, and clicking a sparkline never opened the speed-graph popup. ([#26](https://github.com/YusDyr/luci-app-trafficctl/issues/26))

---

## [1.9.0] — 2026-08-15

### Features

- **Egress interface per connection** — the connections table can show which WAN a connection actually uses, resolved from the conntrack fwmark via `ip route get <dst> mark <mark>`, so it honours mwan3's policy routing. Only populated where the router restores the connmark; left blank otherwise rather than showing a misleading main-table answer. Optional column, hidden by default. Thanks to [@the-e3n](https://github.com/the-e3n) for the diagnostics. ([#10](https://github.com/YusDyr/luci-app-trafficctl/issues/10))

---

## [1.8.1] — 2026-08-15

### Bug Fixes

- **Telegram bot responds to commands again on OpenWrt 25.12 / APK and snapshot** — newer `jsonfilter` returns an empty string for `jsonfilter -l '@.result'`, which left the update counter empty and made BusyBox ash spam `sh: out of range` while never processing `/start`, `/help`, `/devices` or any inline button. Reported and root-caused by [@lavatti](https://github.com/lavatti). ([#22](https://github.com/YusDyr/luci-app-trafficctl/issues/22))

### CI

- The install and upgrade tests now exercise a real `opkg install` instead of masking its failure with a manual tar extract — they had been validating tar extraction, not opkg.
- The compat matrix is trimmed to x86-64. The other architectures were never actually running: OpenWrt publishes its rootfs container images for `linux/amd64` only, so those jobs failed `docker pull` and green-skipped. Since the package is `Architecture: all`, version coverage is what matters.
- ESLint and ShellCheck now fail on warnings, and ShellCheck actually scans every script (its file list had been silently matching nothing for the init.d, rpcd and hotplug scripts).
- `feature-build.yml` had a YAML error that made it fail on every run; fixed.
- `docker pull` is retried, so a transient ghcr.io blip no longer reds the build.

---

## [1.8.0] — 2026-06-21

### Features

- **Devices on secondary bridges and VLANs are discovered** — device discovery enumerates every interface in the non-WAN firewall zones instead of assuming a single LAN. VPN/tunnel zones are excluded, so WireGuard/AmneziaWG peers aren't mistaken for LAN clients. ([#13](https://github.com/YusDyr/luci-app-trafficctl/issues/13))

---

## [1.7.1] — 2026-06-21

### Performance

- **The dashboard no longer re-scans firewall and conntrack state per device** — the summary rebuilt everything inside the per-device loop, re-reading all of `/proc/net/nf_conntrack` and re-dumping nft chains and tc classes for every client. With many devices that was dozens of heavy forks every few seconds, reported as the UI heavily loading the router. All shared state is now fetched once.
- The Telegram bot scans for new devices periodically rather than on every poll iteration.

### Bug Fixes

- Temp files are removed via EXIT traps, so a script killed mid-run (which is exactly what rpcd does on a loaded router) no longer leaves scratch files filling tmpfs.

---

## [1.7.0] — 2026-06-04

### Features

- **Flow-offload awareness** — the settings panel shows the current offload mode with SW/HW toggles and explains the trade-offs. With hardware offload active the kernel stops syncing byte counts back to conntrack, so speed monitoring reads near zero; the UI now warns about this instead of showing frozen values.
- **Batch reverse DNS** — all uncached addresses are resolved in one `network.rrdns.lookup` round-trip, removing the stuck "resolving…" state.
- **Per-device speed graph** below the extended stats panel.

### Bug Fixes

- Dropped the `bind-dig` dependency: reverse DNS uses the built-in `rpcd-mod-rrdns` with a BusyBox `nslookup` fallback.
- `build-ipk.sh` uses `--format ustar`, preventing macOS PaxHeader entries from corrupting installs on BusyBox tar.

---

## [1.6.6] — 2026-05-29

### Bug Fixes

- **Fix feed-based install** — `./scripts/feeds install -p trafficctl luci-app-trafficctl` was failing with `target pattern contains no '%'` because OpenWrt's `find -L … -mindepth 1` skipped the repository-root Makefile. The repository is now laid out with the package source in a `luci-app-trafficctl/` subdirectory, which is what OpenWrt's feed scanner expects. ([#7](https://github.com/YusDyr/luci-app-trafficctl/issues/7))
- **Fix `/etc/config/trafficctl` clobbering on `opkg --force-reinstall`** — runtime state files (`shapes.json`, `telegram_known.json`) were listed as conffiles, which made opkg refuse to install on a fresh device. Conffiles now contain only `/etc/config/trafficctl`.
- **Stop renaming `/etc/trafficmon/` to `/etc/trafficctl/`** — the previous migration code could collide with other `trafficmon`-named packages on the same router. Postinst no longer touches the old directory; existing installations should migrate manually if needed.

### CI

- New OpenWrt SDK feed-install regression test (3 SDK versions) reproduces the user-facing path that issue #7 was about.
- New upgrade test (×2 SDK versions) installs the previously-released package, marks the config, installs the new build, and asserts the marker survives.
- New dependency test (×3 versions) verifies that missing deps fail cleanly and that `opkg update` / `apk update` resolves them.
- APK signing migrated from RSA to NIST P-256 (EC) keys — matches what `apk-tools v3` actually requires.
- snapshot/x86-64 compat job now tolerates upstream `rpcd-mod-luci` / `rpcd-mod-ucode` post-install hook noise that doesn't affect our package.

### Installation

- Same install commands as v1.5.0+ — see the v1.5.0 entry below.

---

## [1.6.5] - 2026-05-28

### Bug Fixes
- move IPK preservation into build step itself ([ee93b8b](https://github.com/YusDyr/luci-app-trafficctl/commit/ee93b8b0d113ef9c7772f3fd261b78e7667511e7))
  Separate step failed despite build-ipk succeeding (possible workspace
  isolation between steps). Move cp to /tmp/ into the same run block.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.6.4...v1.6.5

---

## [1.6.4] - 2026-05-28

> **Broken artifacts.** This release had install issues (missing `status.css`, invalid APK format, or a signing-key mismatch) and its assets have been deleted from GitHub. Use v1.6.5 or later. The entry is kept for history.

### Bug Fixes
- preserve IPK files across SDK Docker step ([fdfbc55](https://github.com/YusDyr/luci-app-trafficctl/commit/fdfbc55bb4d5fcdfde17c103675222da93fbe504))
  SDK action may wipe the workspace dist/ directory. Save IPK files
  to /tmp/ before SDK runs, restore them when collecting APK.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.6.3...v1.6.4

---

## [1.6.3] - 2026-05-28

> **Broken artifacts.** This release had install issues (missing `status.css`, invalid APK format, or a signing-key mismatch) and its assets have been deleted from GitHub. Use v1.6.5 or later. The entry is kept for history.

### Bug Fixes
- mkdir dist before collecting APK in manual-release ([4853bac](https://github.com/YusDyr/luci-app-trafficctl/commit/4853bac041969a51c662501e462bb189a4b4fc98))
  SDK action runs in Docker and may remove the dist/ directory
  created by the earlier ipk build step. Ensure it exists.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.6.2...v1.6.3

---

## [1.6.2] - 2026-05-28

> **Broken artifacts.** This release had install issues (missing `status.css`, invalid APK format, or a signing-key mismatch) and its assets have been deleted from GitHub. Use v1.6.5 or later. The entry is kept for history.

### Bug Fixes
- remove duplicate luci EXTRA_FEEDS from manual-release ([0b2653b](https://github.com/YusDyr/luci-app-trafficctl/commit/0b2653bdbe6b2f250355272e8ebf3b44b1198d30))
  SDK 25.12.4 already includes luci in its default feeds.conf.
  Adding it again via EXTRA_FEEDS causes "Duplicate feed name 'luci'"
  error and exits with code 25 during feeds update.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.6.1...v1.6.2

---

## [1.6.1] - 2026-05-28

> **Broken artifacts.** This release had install issues (missing `status.css`, invalid APK format, or a signing-key mismatch) and its assets have been deleted from GitHub. Use v1.6.5 or later. The entry is kept for history.

### Bug Fixes
- remove NO_DEFAULT_FEEDS from manual-release on main ([4212fdb](https://github.com/YusDyr/luci-app-trafficctl/commit/4212fdbf5077f4a00dfd39aa6a655699224ff69c))
  workflow_dispatch always uses the YAML from the default branch,
  regardless of the ref input. NO_DEFAULT_FEEDS: 1 excluded the
  packages feed (lua.h headers), breaking SDK builds of luci deps.

### Other
- V=sc verbose for SDK in manual-release + asset hardlinks ([d96aa51](https://github.com/YusDyr/luci-app-trafficctl/commit/d96aa519c517d0591f48c85ebaa5c56316600e8c))
  Brings the verbose-SDK and generic-named asset hardlink logic from
  fix/install-and-feed-testing-v2 to main so workflow_dispatch can run
  with the improvements while pull_request workflows are stuck.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.6.0...v1.6.1

---

## [1.6.0] - 2026-05-28

> **Tagged but never released.** The v1.6.0 tag exists in git, but no GitHub Release was ever published for it and no artifacts were built.

### Features
- add manual-release workflow for rebuilding existing releases ([172fbc1](https://github.com/YusDyr/luci-app-trafficctl/commit/172fbc1cbb6d6167bc251b01ece9b6a759bfc938))
  Cherry-picked early from #8 so we can rebuild v1.5.0's broken
  artifacts without waiting for the full PR to merge — workflow_dispatch
  requires the workflow file to exist on the default branch.

### Other
- remove generic-named asset symlinks from releases ([69924c4](https://github.com/YusDyr/luci-app-trafficctl/commit/69924c4dc610cbe54ad89488edad7998e189d076))
  Only publish versioned filenames (e.g. _1.5.0-1_all.ipk).
  GitHub's /releases/latest/download/ already resolves the latest
  release, making _latest_ and unversioned copies redundant.

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.5.0...v1.6.0

---

## [1.5.0] — 2026-05-27

### Features

- **Auto-detect software flow offload** ([#5](https://github.com/YusDyr/luci-app-trafficctl/issues/5)) — the realtime monitor now detects whether the router is running OpenWrt's software flow offload and switches its measurement strategy accordingly:
  - **No offload** — conntrack byte counters are accurate; we read them.
  - **Offload active** — conntrack stops accounting for fast-path packets after the flow is offloaded. We instead read an nftables counter map attached at `forward priority -200` (before the offload hook), which captures every packet.
  - The choice is re-evaluated on each refresh, so toggling flow offload in OpenWrt doesn't break the speed graph.

### Installation

- `opkg install` (OpenWrt 21.02 – 24.10):
  ```sh
  opkg install https://github.com/YusDyr/luci-app-trafficctl/releases/latest/download/luci-app-trafficctl.ipk
  ```
- `apk add` (OpenWrt 25.12+):
  ```sh
  apk add --allow-untrusted https://github.com/YusDyr/luci-app-trafficctl/releases/latest/download/luci-app-trafficctl.apk
  ```
- LuCI web UI: **System → Software → Upload Package**.

---

## [1.4.0] — 2026-05-27

### Features

- **APK package format for OpenWrt 25.12+** — releases now ship both `.ipk` (21.02 – 24.10) and `.apk` (25.12+, apk-tools v3) variants. APKs are built via the OpenWrt SDK so the resulting file uses the real APKv3 format (`ADBd` magic), not a fallback APKv2 archive that `apk-tools v3` refuses.
- **Signed packages** — IPKs are signed with usign, APKs with a NIST P-256 EC key. Public keys live in `keys/`. Signatures are verified by `apk add` automatically and by `opkg` when `option check_signature` is set.
- **Telegram bot test infrastructure** — added mock + integration + end-to-end test suites for the Telegram bot under `tests/`. All run on every PR.

### Bug Fixes

- **Don't shadow `awk`'s reserved word `load`** — variable rename in `trafficctl-summary.sh` keeps gawk happy on devices that use it instead of busybox awk.
- Several CI debug-output and portability fixes for the Telegram E2E test runner.

### CI

- **Full compatibility matrix** — 52 combinations spanning OpenWrt 21.02 / 22.03 / 23.05 / 24.10.1 / 24.10.6 / 25.12.0 / 25.12.4 / snapshot × x86-64 / x86-generic / armsr / arm_a9 / arm_a15 / armvirt32 / mips_24kc / aarch64_cortex-a53.
- Releases are now produced only by `feat:` / `fix:` / `perf:` commits — `ci:`, `refactor:`, `docs:` no longer trigger a version bump.
- APK builds via `openwrt/gh-action-sdk` instead of a hand-rolled apk-tools wrapper.

---

## [1.3.1] - 2026-05-26

> **Broken artifacts.** This release had install issues (missing `status.css`, invalid APK format, or a signing-key mismatch) and its assets have been deleted from GitHub. Use v1.6.5 or later. The entry is kept for history.

### Other
- replace release-please with auto-release on every merge ([52ffcf4](https://github.com/YusDyr/luci-app-trafficctl/commit/52ffcf4e0d190f550e31423b5cef21751c767183))
  - Remove release-please workflow, config, and manifest
  - Add auto-release.yml: on push to main, detect version bump from
  conventional commits, create tag + GitHub Release + build IPK
  - No manual steps needed — merge feat:/fix: to main = instant release
  - Keep workflow_dispatch as manual fallback
  - Update CLAUDE.md release documentation

**Full Changelog**: https://github.com/YusDyr/luci-app-trafficctl/compare/v1.3.0...v1.3.1

---

## [1.3.0](https://github.com/YusDyr/luci-app-trafficctl/compare/v1.2.1...v1.3.0) (2026-05-26)


### Features

* redesign Telegram Bot settings with mode toggle, live preview, and template variables ([#2](https://github.com/YusDyr/luci-app-trafficctl/issues/2)) ([8d49873](https://github.com/YusDyr/luci-app-trafficctl/commit/8d498737de53db551648f254d005a1ecf0b5d4bc))


### CI

* add release-please for automated changelog and releases ([f1c9834](https://github.com/YusDyr/luci-app-trafficctl/commit/f1c9834b37a19ae091b5c6b993e1309a06c74709))

## [1.2.1] — 2026-05-26

### Bug Fixes

- **Fix broken IPK format** — package was built with Debian `ar` format instead of OpenWrt's gzip-tar format; `opkg` rejected it with `Malformed package file` on all devices ([#1](https://github.com/YusDyr/luci-app-trafficctl/issues/1))
- **Fix rpcd binary path** — binary was installed as `trafficctl` but rpcd expects `luci.trafficctl`
- **Fix ShellCheck SC2086** — unquoted variable in `uci` call in `trafficctl-fw.sh`
- **Fix ESLint no-redeclare** — duplicate `chipActiveStyle` declaration in `status.js`

### CI

- Per-test badges: ShellCheck, ESLint, Tests each have their own status badge
- Release is blocked from publishing if any test fails
- OpenWrt compatibility matrix: tested across 3 versions (21.02, 22.03, snapshot) × 4 architectures (x86-64, aarch64, arm\_a15, armvirt-32)
- All CI jobs moved to GitHub-hosted runners

### Installation

- Install directly on the router without `scp`:
  ```sh
  opkg install https://github.com/YusDyr/luci-app-trafficctl/releases/latest/download/luci-app-trafficctl.ipk
  ```
- Install via LuCI web UI — **System → Software → Upload Package**
- Stable download URLs: [`luci-app-trafficctl.ipk`](https://github.com/YusDyr/luci-app-trafficctl/releases/latest/download/luci-app-trafficctl.ipk), [`luci-app-trafficctl_all.ipk`](https://github.com/YusDyr/luci-app-trafficctl/releases/latest/download/luci-app-trafficctl_all.ipk), [`luci-app-trafficctl_latest_all.ipk`](https://github.com/YusDyr/luci-app-trafficctl/releases/latest/download/luci-app-trafficctl_latest_all.ipk)

---

## [1.2.0] — 2026-05-26

### New Features

- **Interactive speed graph popup** — hover any device's sparkline to see a full-size graph with download + upload dual lines, gradient fill, min/max band, rate limit overlay line, and an interactive crosshair showing precise values at any point in time. History starts from page load and is never lost.
- **Recent devices quick-access bar** — selecting a device (via table click or search) adds it to a chip bar below the search field. Up to 6 recent devices persist across page reloads (localStorage). One-click switching between frequently monitored devices.
- **Activity logging** — all mutable actions (blocks, rate limits, shapes, WiFi denials, config changes) are logged with timestamp, source IP, username, and trigger (LuCI / Telegram / CLI). Logs are viewable in the UI and optionally forwarded to syslog.
- **Reboot persistence for blocks & rate limits** — new `persist_rules` option in Settings. When enabled, internet blocks and rate limits are saved to `/etc/trafficmon/rules.json` and automatically restored on boot alongside traffic shaping rules.
- **New device detection** — instant notification when a new device joins the network. Detects via ARP, DHCP leases, and WiFi station list. DHCP hotplug trigger provides near-realtime alerts. Integrates with Telegram notifications.
- **Per-device column toggles** — show/hide individual table columns (MAC, Speed, Conns, etc.) from the Connections table settings section.
- **Settings panel collapsed by default** — cleaner look on page load; expand on demand.

### Improvements

- **WiFi blocking no longer restarts WiFi** — uses `hostapd_cli deny_acl` + `deauthenticate` to disconnect only the target client. Other WiFi clients stay connected with zero interruption.
- **Speed display in bits (not bytes)** — sparkline and graph values now show Kbit/s and Mbit/s as expected for network speeds. Clean labels: no trailing ".0" for whole numbers (e.g., "10 Mbit/s" not "10.0 Mbit/s").
- **Stable graph scale** — spike filter caps speed at 1 Gbit/s (link ceiling) to discard conntrack counter resets. Y-axis uses 98th percentile scaling so occasional spikes don't crush the useful range.
- **Nice Y-axis values** — graph ticks are multiples of 100 or 500 Kbit/s (or 1/5/10 Mbit/s for faster links) with at least 5 gridlines for readability.
- **Upload speed tracking** — graphs now show both download (solid blue) and upload (dashed green) simultaneously.
- **Compact table headers** — limiter, drop, and queue columns use icon-only headers to save horizontal space.
- **Sort by name** — device table can be sorted alphabetically by hostname.
- **Sparkline rate limit line** — a subtle horizontal line on each sparkline shows the active speed limit for that device.
- **Redesigned speed limit UI** — pill-style chip picker for rate presets + segmented toggle for shaper/limiter mode selection.

### Bug Fixes

- Fixed speed showing in bytes instead of bits.
- Fixed graph popup not showing rate limit line for shaped devices (fallback to summary data).
- Fixed initial page load sometimes showing blank table.
- Fixed WiFi capture disconnecting all clients during screenshot automation.
- Fixed rate limit removal failing to match by IP on some configurations.

---

## [1.1.0] — 2025-05-18

### New Features

- **Telegram bot** — remote control from your phone. Send `/devices` to see active devices with inline keyboard buttons for block, unblock, rate limit, shape, WiFi deny. Long polling — runs entirely on the router, no external server needed.
- **New device notifications** — Telegram alerts when an unknown device joins your network.
- **Bot configuration UI** — token, chat ID, notification toggles, and a "Test" button directly in LuCI Settings.

### Improvements

- CI pipeline with ShellCheck, ESLint, and automated tests.
- CodeQL security scanning enabled.
- System requirements documented (RAM, flash, CPU).

---

## [1.0.0] — 2025-05-10

Initial release.

- Real-time per-device traffic monitoring via conntrack.
- Internet blocking (nftables / iptables auto-detection).
- Rate limiting (nft policer with drop counters).
- Traffic shaping (tc/HTB with fq_codel, persistent across reboots).
- WiFi MAC filtering.
- Interface detection (2.4G / 5G / 6G / LAN port).
- Live speed sparklines with configurable poll interval.
- Reverse DNS lookup for destination IPs.
- Searchable device picker (command palette style).
- Dark / light theme support.
- OpenWrt 21.02–23.05 compatibility.
