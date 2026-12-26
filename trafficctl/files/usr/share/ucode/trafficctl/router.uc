// SPDX-License-Identifier: Apache-2.0
'use strict';

// trafficctl.router: the router's own state.
//
//   import * as router from 'trafficctl.router';
//
//   main(args)        `trafficctl router [status|check-password]`: { reply, rc }
//   uplink_device()   'wlan0', null without an uplink
//
// status: the uplink (with the WiFi network this router is a client of, for a
// repeater), what Travelmate last reported, and the temperature sensors.
// check-password: is the text on stdin the root password? On stdin because an
// argument list is readable by every local user. rpcd checks it, as for a
// LuCI login. The Telegram bot asks for it before a reboot.

import { lsdir, stdin } from 'fs';
import * as lib from 'trafficctl.lib';

const TRM_RUNTIME = '/tmp/trm_runtime.json';
const USAGE = 'usage: trafficctl router [status|check-password]';

function text(v) {
	return (type(v) == 'string' && v != '-') ? v : '';
}

// { status, last_run, ssid }, null without Travelmate or while it is off.
function travelmate() {
	if (lib.uci_get('travelmate', 'global', 'trm_enabled') != '1')
		return null;
	let d = null;
	try {
		d = json(lib.readfile(lib.uci_get('travelmate', 'global', 'trm_rtfile') ?? TRM_RUNTIME) ?? '')?.data;
	}
	catch (e) {
		// Emptied or half written while it scans.
		d = null;
	}
	// station_id is radio/ssid/bssid, and an SSID may hold a slash.
	let id = split(text(d?.station_id), '/');
	return { status: text(d?.travelmate_status), last_run: text(d?.last_run),
		ssid: text(join('/', slice(id, 1, -1))) };
}

// The IPv4 default route's metric, null without one.
function default_metric(i) {
	for (let r in i.route)
		if (r.target == '0.0.0.0' && r.mask == 0)
			return r.metric ?? i.metric ?? 0;
	return null;
}

function uplink(trm) {
	let best = null, metric = null;
	let name = trm ? lib.uci_get('travelmate', 'global', 'trm_iface') ?? 'trm_wwan' : null;
	for (let i in lib.ubus_call('network.interface', 'dump')?.interface) {
		if (!i.up || !i.l3_device)
			continue;
		// Travelmate's own first: a VPN on top of it takes the default route.
		if (i.interface == name) {
			best = i;
			break;
		}
		let m = default_metric(i);
		if (m != null && (best == null || m < metric)) {
			best = i;
			metric = m;
		}
	}
	if (!best)
		return null;
	let up = { interface: best.interface, device: best.l3_device,
		ip: best['ipv4-address']?.[0]?.address ?? '', uptime: best.uptime ?? 0, wifi: null };
	let radios = lib.ubus_call('network.wireless', 'status') ?? {};
	for (let r in radios)
		for (let w in radios[r]?.interfaces) {
			if (w.config?.mode != 'sta' || w.ifname != up.device)
				continue;
			let n = lib.ubus_call('iwinfo', 'info', { device: up.device }) ?? {};
			up.wifi = { ssid: text(n.ssid) || text(w.config.ssid) || (trm?.ssid ?? ''), bssid: text(n.bssid),
				signal: n.signal ?? null, channel: n.channel ?? null };
		}
	return up;
}

// Millidegrees. A sensor of a radio that is down cannot be read, and an
// unconnected one reads 0 or nonsense.
function celsius(p) {
	let m = match(trim(lib.readfile(p) ?? ''), /^[0-9]{4,6}$/), v = m ? int(m[0]) : 0;
	return (v > 0 && v < 150000) ? (v + 500) / 1000 : null;
}

function entries(dir) {
	return sort(lsdir(lib.path(dir)) ?? []);
}

function temps() {
	let out = [], zones = {};
	for (let z in entries('/sys/class/thermal')) {
		if (index(z, 'thermal_zone') != 0)
			continue;
		let name = trim(lib.readfile('/sys/class/thermal/' + z + '/type') ?? '') || z;
		// The kernel shows a zone as a hwmon device too, '-' turned to '_'.
		zones[replace(name, /-/g, '_')] = true;
		let c = celsius('/sys/class/thermal/' + z + '/temp');
		if (c != null)
			push(out, { name, celsius: c });
	}
	for (let h in entries('/sys/class/hwmon')) {
		let dir = '/sys/class/hwmon/' + h + '/', name = trim(lib.readfile(dir + 'name') ?? '') || h;
		if (zones[name])
			continue;
		for (let f in entries(dir)) {
			let c = match(f, /^temp[0-9]+_input$/) ? celsius(dir + f) : null;
			if (c != null)
				push(out, { name: match(name, /^(ath1[0-2]k|mt7)/) ? 'WiFi' : name, celsius: c });
		}
	}
	return out;
}

function check_password() {
	let pw = stdin.read('all') ?? '';
	// rpcd accepts anything for an account without a password.
	let hash = null;
	for (let l in lib.file_lines('/etc/shadow'))
		if (index(l, 'root:') == 0)
			hash = split(l, ':')[1];
	if (!match(hash ?? '', /^\$/))
		return { ok: false, reason: 'unset', msg: 'the router has no login password' };
	let s = (pw != '' && lib.plain(pw))
		? lib.ubus_call('session', 'login', { username: 'root', password: pw, timeout: 5 }) : null;
	if (type(s?.ubus_rpc_session) != 'string')
		return { ok: false, reason: 'wrong', msg: 'wrong password' };
	lib.ubus_call('session', 'destroy', { ubus_rpc_session: s.ubus_rpc_session });
	return { ok: true };
}

function main(args) {
	switch (args[0] ?? 'status') {
	case 'status': {
		let trm = travelmate();
		return lib.reply({ ok: true, uplink: uplink(trm),
			travelmate: trm ? { status: trm.status, last_run: trm.last_run } : null, temps: temps() });
	}
	case 'check-password':
		return lib.reply(check_password());
	}
	return lib.reply({ ok: false, msg: USAGE });
}

// The device the internet comes through now, null without one.
function uplink_device() {
	return uplink(travelmate())?.device;
}

export { main, uplink_device };
