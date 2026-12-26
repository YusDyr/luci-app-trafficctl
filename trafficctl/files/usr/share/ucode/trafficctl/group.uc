// SPDX-License-Identifier: Apache-2.0
'use strict';

// trafficctl.group: device groups that share the uplink.
//
//   import * as group from 'trafficctl.group';
//
//   main(args)   `trafficctl group`: { reply, rc }
//   restore()    the marking rules again after a boot: { restored, failed }
//
//   silver    every device that is in no other group, so a new one too; all of
//             them together stay under silver_down / silver_up
//   gold      the same with its own limit
//   platinum  no limit, and first in line
//
// uci, section trafficctl.groups: lists gold and platinum of MACs, the limits
// in kbit/s (0: none). Table inet tctl_group marks the flows; the queueing is
// SQM's, with the script /usr/lib/sqm/trafficctl_groups.qos (see there).
// Without that script running nothing is limited, and every reply says so.

import * as lib from 'trafficctl.lib';
import * as net from 'trafficctl.net';
import * as router from 'trafficctl.router';

const SCRIPT = 'trafficctl_groups.qos';
const KEEP = '0xcfffffff';
const MARK = { silver: '0x10000000', gold: '0x20000000', platinum: '0x30000000' };
const TITLE = { silver: 'Silver', gold: 'Gold', platinum: 'Platinum' };
const PICKED = [ 'platinum', 'gold' ];
const MIN_KBIT = 64, MAX_KBIT = 10000000;
const USAGE = 'usage: trafficctl group status [ip|mac]|set <silver|gold|platinum> <ip|mac>|' +
	'limit <silver|gold> <down kbit> [up kbit]|link <down kbit> [up kbit]|load';

function macs(g) {
	return filter(map(lib.uci_words('trafficctl', 'groups', g), lib.norm_mac), (m) => m != null);
}

function group_of(mac) {
	for (let g in PICKED)
		if (index(macs(g), mac) >= 0)
			return g;
	return 'silver';
}

function limit_of(g, dir) {
	return lib.valid_int(lib.uci_get('trafficctl', 'groups', g + '_' + dir) ?? '0', 0) ?? 0;
}

// Both marks: conntrack's for the download, the packet's for the upload. Set
// on every packet from the LAN, so a change reaches open connections too. In
// the forward hook, after routing: no `ip rule` sees the packet mark.
function load() {
	let devs = net.lan_devices();
	if (!length(devs))
		return false;
	let lan = 'iifname { ' + join(', ', map(devs, (d) => '"' + d + '"')) + ' } ';
	let mark = (g) => sprintf('ct mark set ct mark and %s or %s meta mark set meta mark and %s or %s accept\n',
		KEEP, MARK[g], KEEP, MARK[g]);
	let t = 'table inet tctl_group {}\ndelete table inet tctl_group\ntable inet tctl_group {\nchain forward {\n' +
		'type filter hook forward priority -150; policy accept;\n';
	for (let g in PICKED) {
		let l = macs(g);
		if (length(l))
			t += lan + 'ether saddr { ' + join(', ', l) + ' } ' + mark(g);
	}
	return lib.pipe('nft -f - >/dev/null 2>&1 && echo ok', t + lan + mark('silver') + '}\n}\n') == 'ok\n';
}

function queues() {
	let l = [];
	lib.uci_foreach('sqm', 'queue', (s) => { push(l, s); });
	return l;
}

function our_queue() {
	return filter(queues(), (s) => s.enabled == '1' && s.script == SCRIPT)[0];
}

function has_tree(dev) {
	return index(lib.run('tc class show dev ' + lib.q(dev)), 'class htb 1:13 ') >= 0;
}

// What the kernel does now: 'both', 'upload', 'download' or 'none', and why
// not more.
function live() {
	let s = our_queue();
	if (!lib.is_file('/usr/lib/sqm/run.sh'))
		return { active: 'none', why: 'sqm-scripts is not installed' };
	if (!s)
		return { active: 'none', why: 'the uplink speed is not set yet' };
	let dev = s.interface ?? '', up = router.uplink_device();
	if (up && up != dev)
		return { active: 'none', why: 'the uplink is now ' + up + ', not ' + dev + ': set the uplink speed again' };
	if (lib.sh('nft list table inet tctl_group') != 0)
		return { active: 'none', why: 'the marking rules are not loaded' };
	let ul = has_tree(dev), dl = has_tree(substr('ifb4' + dev, 0, 15)), ct = false;
	if (dl)
		ct = index(lib.run('tc filter show dev ' + lib.q(dev) + ' parent ffff:'), 'ctinfo') >= 0;
	if (ul && dl && ct)
		return { active: 'both', why: '' };
	if (dl && ct)
		return { active: 'download', why: 'SQM does not shape upload' };
	if (ul)
		return { active: 'upload', why: dl ? 'download needs kmod-sched-ctinfo and an SQM restart'
			: 'SQM does not shape download' };
	return { active: 'none', why: 'SQM is not running on ' + dev + ', see logread -e SQM' };
}

function fail(msg) {
	return lib.reply({ ok: false, msg });
}

// A reply for something saved: with what is missing for it to work.
function saved(msg, extra) {
	let l = live();
	return lib.reply({ ok: true, active: l.active, msg: (l.active == 'both') ? msg
		: msg + ((l.active == 'none') ? ', but the groups are NOT working yet: ' : ', but only ' + l.active + ' works: ') + l.why,
		...(extra ?? {}) });
}

function store(conf, sect, stype, vals) {
	let c = lib.cursor();
	if (c.get(conf, sect) == null)
		c.set(conf, sect, stype);
	for (let k in vals) {
		if (type(vals[k]) == 'array' && !length(vals[k]))
			c.delete(conf, sect, k);
		else
			c.set(conf, sect, k, vals[k]);
	}
	return lib.commit(conf);
}

function sqm(action) {
	return lib.sh(lib.qv([ lib.path('/etc/init.d/sqm'), action ]), 60000);
}

function set(g, who) {
	if (!exists(MARK, g) || who == '')
		return fail(USAGE);
	let mac = lib.norm_mac(who);
	if (!mac && !lib.valid_ip(who))
		return fail('invalid IP or MAC address');
	// A downstream router's MAC is on every packet it forwards.
	if (!mac && g != 'silver' && net.ip_is_nexthop(who))
		return fail(who + ' is a router: the group would apply to every device behind it');
	mac ??= net.lookup_mac(who);
	if (!mac)
		return fail('cannot find MAC for ' + who);
	if (group_of(mac) != g) {
		let vals = {};
		for (let p in PICKED)
			vals[p] = [ ...filter(macs(p), (m) => m != mac), ...((p == g) ? [ mac ] : []) ];
		if (!store('trafficctl', 'groups', 'groups', vals))
			return fail('could not save the trafficctl settings');
	}
	if (!load())
		return fail(who + ' is saved in ' + TITLE[g] + ', but the marking rules could not be loaded');
	lib.log('group_set', who, 'MAC=' + mac + ' group=' + g, getenv('TCTL_VIA'), getenv('TCTL_SRC'));
	return saved(who + ' is in ' + TITLE[g], { group: g });
}

// [ down, up ] of the arguments, one number for both; null when not a speed.
function speeds(down, up, zero) {
	let v = map([ down, (up == null || up == '') ? down : up ], (s) => lib.valid_int(s ?? '', 0));
	for (let n in v)
		if (n == null || n > MAX_KBIT || (n < MIN_KBIT && !(zero && n == 0)))
			return null;
	return v;
}

function mbit(k) {
	return replace(sprintf('%.3f', k / 1000.0), /\.?0+$/, '');
}

function set_limit(g, down, up) {
	if (g != 'silver' && g != 'gold')
		return fail((g == 'platinum') ? 'Platinum has no limit' : USAGE);
	let v = speeds(down, up, true);
	if (!v)
		return fail(sprintf('a speed is %d to %d kbit/s, or 0 for no limit', MIN_KBIT, MAX_KBIT));
	if (!store('trafficctl', 'groups', 'groups', { [g + '_down']: '' + v[0], [g + '_up']: '' + v[1] }))
		return fail('could not save the trafficctl settings');
	if (our_queue())
		sqm('restart');
	lib.log('group_limit', g, sprintf('down=%d up=%d', v[0], v[1]), getenv('TCTL_VIA'), getenv('TCTL_SRC'));
	let txt = (n) => n ? mbit(n) + ' Mbit/s' : 'no limit';
	return saved(sprintf('%s: %s down, %s up, for all its devices together', TITLE[g], txt(v[0]), txt(v[1])));
}

// SQM on the interface the internet comes through now. A repeater's changes
// with the network it joins, and so does the speed.
function set_link(down, up) {
	let v = speeds(down, up, false), dev = router.uplink_device();
	if (!v)
		return fail(sprintf('a speed is %d to %d kbit/s', MIN_KBIT, MAX_KBIT));
	if (!lib.is_file('/usr/lib/sqm/run.sh'))
		return fail('sqm-scripts is not installed');
	if (!dev)
		return fail('there is no uplink now');
	// The queue of this interface, ours, or the unused one sqm-scripts ships;
	// never one that shapes another interface.
	let all = queues();
	let s = filter(all, (x) => x.interface == dev)[0] ?? filter(all, (x) => x.script == SCRIPT)[0] ??
		filter(all, (x) => x.enabled != '1')[0];
	if (!store('sqm', s?.['.name'] ?? 'trafficctl', 'queue', { interface: dev, download: '' + v[0], upload: '' + v[1],
	    script: SCRIPT, qdisc: 'cake', enabled: '1' }))
		return fail('could not save the SQM settings');
	sqm('enable');
	sqm('restart');
	lib.log('group_link', dev, sprintf('down=%d up=%d', v[0], v[1]), getenv('TCTL_VIA'), getenv('TCTL_SRC'));
	return saved(sprintf('uplink %s: %s down, %s Mbit/s up', dev, mbit(v[0]), mbit(v[1])));
}

function status(who) {
	let l = live(), s = our_queue(), lease = {}, names = lib.names_map();
	for (let x in lib.file_lines('/tmp/dhcp.leases')) {
		let f = lib.fields(x), m = lib.norm_mac(f[1] ?? '');
		if (m)
			lease[m] = { ip: f[2] ?? '', name: names[f[2] ?? ''] ?? ((f[3] != '*') ? f[3] : null) ?? '' };
	}
	let groups = map([ 'platinum', 'gold', 'silver' ], (g) => ({ group: g, down: limit_of(g, 'down'), up: limit_of(g, 'up'),
		devices: map(macs(g), (m) => ({ mac: m, ip: lease[m]?.ip ?? '', name: lease[m]?.name ?? '' })) }));
	let o = { ok: true, active: l.active, reason: l.why, groups, link: s ? { device: s.interface ?? '',
		down: lib.valid_int(s.download ?? '', 0) ?? 0, up: lib.valid_int(s.upload ?? '', 0) ?? 0 } : null };
	if (who != '') {
		o.mac = lib.norm_mac(who) ?? net.lookup_mac(who) ?? '';
		o.group = (o.mac != '') ? group_of(o.mac) : '';
	}
	return lib.reply(o);
}

function main(args) {
	switch (args[0] ?? 'status') {
	case 'status':
		return status(args[1] ?? '');
	case 'set':
		return set(args[1] ?? '', args[2] ?? '');
	case 'limit':
		return set_limit(args[1] ?? '', args[2], args[3]);
	case 'link':
		return set_link(args[1], args[2]);
	case 'load':
		return load() ? lib.reply({ ok: true }) : fail('the marking rules could not be loaded');
	}
	return fail(USAGE);
}

function restore() {
	return { restored: 0, failed: (!our_queue() || load()) ? 0 : 1 };
}

export { main, restore };
