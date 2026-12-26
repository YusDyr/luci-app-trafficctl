// SPDX-License-Identifier: Apache-2.0
'use strict';

// trafficctl.telegram: the Telegram bot, `trafficctl telegram` (package
// trafficctl-telegram). Long polling with getUpdates; answers only the chat
// configured in trafficctl.telegram.chat_id. It takes commands only: the new
// and known device messages come from trafficctl.notify.
//
//   import * as telegram from 'trafficctl.telegram';
//
//   run()                      the bot loop; returns 0 when telegram.enabled
//                              is not 1, 1 without a token or a chat
//   handle(update)             one element of getUpdates' result; what it sends
//                              is queued until the next api() or flush()
//   device_keyboard(devices)   the /devices keyboard (two per row)
//   action_keyboard(ip, devs)  one device's actions
//   ceiling(down, up)          '8000 kbit/s' or '8000↓ / 2000↑ kbit/s'
//   ceiling_short(down, up)    '8000k' or '8000/2000k'
//   toast(text)                a callback answer within Telegram's 200 bytes
//   speed(text)                '10 5' or '2.5' in Mbit/s: [ down, up ] in
//                              kbit/s, up null when not given; else null.
//                              speed(text, true) takes 0 too
//
// The rename and custom speed buttons and /reboot ask for a text reply; the
// question is kept in memory for ASK_TTL seconds and any command drops it.
//
// The actions and the device list go through /usr/sbin/trafficctl, with
// TCTL_VIA=telegram, TCTL_SRC=telegram:<chat> and TCTL_USER=telegram-bot for
// the activity log. The state files keep the shell bot's names and formats:
// /tmp/trafficctl_tg_offset and the device cache
// /tmp/trafficctl_tg_devices.json.
//
// A TLS handshake costs a small router a good part of a second, so there is
// one per update and not one per request: the messages an update causes go
// out in one curl, ahead of the next getUpdates, over its connection.

import { stat } from 'fs';
import * as lib from 'trafficctl.lib';

const CLI = '/usr/sbin/trafficctl';
const OFFSET_FILE = '/tmp/trafficctl_tg_offset';
const CACHE_FILE = '/tmp/trafficctl_tg_devices.json';
const CACHE_TTL = 5;
// For the menus: the bot drops the cache after everything it changes itself.
const MENU_TTL = 30;
const TAG = 'trafficctl-tg';
const RELOAD = 60;
const ASK_TTL = 120;
const LIST_MAX = 50;
const KINDS = [ 'message', 'callback_query' ];

// Limiter and shaper presets, kbit/s, in rows of three and four.
const PRESETS = [ [ [ '1M', 1000 ], [ '2M', 2000 ], [ '5M', 5000 ] ],
	[ [ '10M', 10000 ], [ '25M', 25000 ], [ '50M', 50000 ], [ '100M', 100000 ] ] ];

const IP_RE = /^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$/;

let cfg = {}, offset = 0, asked = null, queue = [];

function logger(msg) {
	lib.sh('logger -t ' + lib.q(TAG) + ' ' + lib.q(msg));
}

function opt(o, d) {
	return lib.uci_get('trafficctl', 'telegram', o) ?? d;
}

// Seconds a quiet getUpdates stays open. Telegram answers it the moment there is
// an update, so a shorter one is no faster and only repeats the handshake. Under
// curl's 30 s (api()): a longer one is cut off on every quiet poll.
const POLL = 25;
// One gc() per this many polls: the loop runs for months, and ucode only
// collects reference cycles when asked (as notify's watch() does).
const GC_EVERY = 20;

function load_config() {
	lib.reset();
	cfg = {
		enabled: opt('enabled', '0'),
		token: opt('bot_token', ''),
		chat: opt('chat_id', ''),
		control: opt('control_enabled', '1'),
		btn_inet: opt('btn_block_inet', '1'),
		btn_wifi: opt('btn_block_wifi', '1'),
		btn_limit: opt('btn_limiter', '1'),
		btn_shape: opt('btn_shaper', '1'),
	};
	// For what the bot logs itself; the CLI gets the same in its environment.
	lib.set_context({ via: 'telegram', src: 'telegram:' + cfg.chat, user: 'telegram-bot' });
}

// ── Telegram API ────────────────────────────────────────────────────────────

function request(method, body) {
	return lib.curl_config('https://api.telegram.org/bot' + cfg.token + '/' + method,
		[ 'Content-Type: application/json' ], lib.to_json(body));
}

// Sent with the next api() or flush(), in order; the reply is not read.
function post(method, body) {
	push(queue, request(method, body) + 'output = "/dev/null"\n');
}

// The queue, then this request, whose reply is returned. curl's options cover
// one request only, up to `next`: -m is repeated for the others.
function api(method, body) {
	let all = [ ...queue, request(method, body) ];
	queue = [];
	return lib.pipe('curl -s -m 30 -X POST --config -', join('next\nmax-time = 30\n', all));
}

function flush() {
	if (!length(queue))
		return;
	let all = queue;
	queue = [];
	lib.pipe('curl -s -m 30 -X POST --config -', join('next\nmax-time = 30\n', all));
}

function send(text, markup) {
	let b = { chat_id: cfg.chat, text, parse_mode: 'HTML' };
	if (markup)
		b.reply_markup = markup;
	post('sendMessage', b);
}

// Telegram refuses a whole answerCallbackQuery whose text is over 200
// bytes, so a long backend message would vanish rather than be cut. The cut
// backs off to a character boundary: half a UTF-8 sequence is refused too.
function toast(text) {
	if (length(text) <= 200)
		return text;
	let n = 196;
	while (n > 0 && (ord(text, n) & 0xc0) == 0x80)
		n--;
	return substr(text, 0, n) + '...';
}

function answer(id, text) {
	post('answerCallbackQuery', { callback_query_id: id, text: toast(text) });
}

function edit(msg_id, text, markup) {
	let b = { chat_id: cfg.chat, message_id: msg_id, text, parse_mode: 'HTML' };
	if (markup)
		b.reply_markup = markup;
	post('editMessageText', b);
}

// ── devices ─────────────────────────────────────────────────────────────────

// The CLI with the caller variables the activity log records.
function cli(argv) {
	return lib.run('TCTL_VIA=telegram TCTL_SRC=' + lib.q('telegram:' + cfg.chat) + ' TCTL_USER=telegram-bot ' +
		lib.qv([ lib.path(CLI), ...argv ]));
}

function parse(s) {
	let v = null;
	try {
		v = json(s);
	}
	catch (e) {
		v = null;
	}
	return v;
}

// The summary, at most ttl (CACHE_TTL) seconds old. It is the slowest thing
// the bot runs.
function devices(ttl) {
	let st = stat(lib.path(CACHE_FILE)), out;
	if (st?.type == 'file' && time() - st.mtime < (ttl ?? CACHE_TTL))
		out = lib.readfile(CACHE_FILE) ?? '';
	else {
		out = cli([ 'summary' ]);
		lib.write_atomic(CACHE_FILE, out);
	}
	let d = parse(out);
	return (type(d) == 'array') ? d : [];
}

function invalidate() {
	lib.remove(CACHE_FILE);
}

// A JSON value as jsonfilter prints it.
function fv(v) {
	switch (type(v)) {
	case 'string':
		return v;
	case 'int':
	case 'double':
		return '' + v;
	case 'bool':
		return v ? 'true' : 'false';
	case null:
		return '';
	}
	return lib.to_json(v);
}

function device(devs, ip) {
	for (let d in devs)
		if (type(d) == 'object' && fv(d.ip) == ip)
			return d;
	return {};
}

function ips(devs) {
	return filter(map(devs, (d) => (type(d) == 'object') ? fv(d.ip) : ''), (ip) => ip != '');
}

function on(v) {
	v = fv(v);
	return v == 'true' || v == '1';
}

function positive(v) {
	v = fv(v);
	return !!match(v, /^[0-9]+$/) && int(v) > 0;
}

function ceiling(down, up) {
	return (positive(up) && fv(up) != fv(down)) ? sprintf('%s↓ / %s↑ kbit/s', fv(down), fv(up))
		: fv(down) + ' kbit/s';
}

function ceiling_short(down, up) {
	return (positive(up) && fv(up) != fv(down)) ? sprintf('%s/%sk', fv(down), fv(up)) : fv(down) + 'k';
}

const HTML_ESC = { '&': '&amp;', '<': '&lt;', '>': '&gt;' };

// A name for parse_mode HTML: a '<' in it made Telegram refuse the message.
function esc(s) {
	return lib.plain(s) ? replace(s, /[&<>]/g, (c) => HTML_ESC[c]) : '';
}

function name_of(d) {
	return esc(fv(d.name)) || '?';
}

// An action's own message: it says what a plain "done" would hide.
function reply_msg(out) {
	let r = parse(out);
	return ((type(r) == 'object') ? fv(r.msg) : '') || 'done';
}

// ── keyboards ───────────────────────────────────────────────────────────────

function button(text, data) {
	return { text, callback_data: data };
}

// ASCII only, so the 12-byte cut cannot split a character.
function label(name, addr) {
	name = lib.plain(name) ? replace(name, /[^a-zA-Z0-9 _.()-]/g, '') : '';
	return substr((name != '') ? name : addr, 0, 12) + ' ' + addr;
}

function device_keyboard(devs) {
	let rows = [];
	for (let ip in ips(devs)) {
		let b = button(label(fv(device(devs, ip).name), ip), 'act:menu:' + ip);
		if (length(rows) && length(rows[-1]) == 1)
			push(rows[-1], b);
		else
			push(rows, [ b ]);
	}
	return { inline_keyboard: rows };
}

function preset_rows(sym, verb, ip) {
	return map(PRESETS, (row) => map(row, (p) => button(sym + ' ' + p[0], 'act:' + verb + ':' + ip + ':' + p[1])));
}

const GROUP = { platinum: '💎 Platinum', gold: '🥇 Gold', silver: '🥈 Silver' };

function group_of(mac) {
	for (let g in [ 'platinum', 'gold' ])
		if (index(lc(join(' ', lib.uci_words('trafficctl', 'groups', g))), mac) >= 0)
			return g;
	return 'silver';
}

function action_keyboard(ip, devs) {
	let d = device(devs, ip), rows = [];
	if (cfg.btn_inet == '1')
		push(rows, on(d.blocked) ? [ button('▶️ Unblock Internet', 'act:unblock:' + ip) ]
			: [ button('⏸ Block Internet', 'act:block:' + ip) ]);
	if (cfg.btn_wifi == '1' && match(fv(d.conn_type), /wifi|2\.4G|5G|6G|WiFi/))
		push(rows, on(d.wifi_blocked) ? [ button('📶 Unblock WiFi', 'act:wunblock:' + ip) ]
			: [ button('📵 Block WiFi', 'act:wblock:' + ip), button('👋 Kick', 'act:kick:' + ip) ]);
	if (cfg.btn_limit == '1') {
		if (positive(d.rate_limit_kbit))
			push(rows, [ button('⚡ Limit: ' + ceiling(d.rate_limit_kbit, d.rate_limit_kbit_up) + ' — Remove',
				'act:unlimit:' + ip) ]);
		else
			push(rows, ...preset_rows('⚡', 'limit', ip));
		push(rows, [ button('⚡ Custom limit', 'act:asklimit:' + ip) ]);
	}
	if (cfg.btn_shape == '1') {
		if (positive(d.shape_kbit))
			push(rows, [ button('🔧 Shape: ' + ceiling(d.shape_kbit, d.shape_kbit_up) + ' — Remove',
				'act:unshape:' + ip) ]);
		else
			push(rows, ...preset_rows('🔧', 'shape', ip));
		push(rows, [ button('🔧 Custom shape', 'act:askshape:' + ip) ]);
	}
	let mac = lib.norm_mac(fv(d.mac));
	if (mac) {
		lib.reset();
		let cur = group_of(mac);
		push(rows, map([ 'silver', 'gold', 'platinum' ], (g) => button(((g == cur) ? '✅ ' : '') + GROUP[g], 'act:' + g + ':' + ip)));
	}
	push(rows, [ button('✏️ Rename', 'act:rename:' + ip) ]);
	push(rows, [ button('⬅️ Back', 'act:back') ]);
	return { inline_keyboard: rows };
}

// ── commands ────────────────────────────────────────────────────────────────

function cmd_help() {
	if (cfg.control == '1')
		send('<b>TrafficCtl Bot</b>\n\n/devices — active devices with action buttons\n' +
			'/status — blocked/limited summary\n/blocked — lift blocks, offline devices too\n' +
			'/router — WiFi uplink, temperature, uptime, memory\n' +
			'/usage — download and upload per device\n/groups — Silver, Gold and Platinum speeds\n/alerts — device alerts\n' +
			'/reboot — reboot the router (asks for its password)\n/help — this message');
	else
		send('<b>TrafficCtl Bot</b> (notifications only)\n\n/devices — active devices list\n' +
			'/status — blocked/limited summary\n/blocked — every block, offline devices too\n' +
			'/router — WiFi uplink, temperature, uptime, memory\n' +
			'/usage — download and upload per device\n/groups — Silver, Gold and Platinum speeds\n/alerts — device alerts\n/help — this message\n\n' +
			'<i>Control disabled — enable in LuCI settings</i>');
}

function cmd_devices() {
	let devs = devices();
	if (!length(devs)) {
		send('No active devices');
		return;
	}
	let list = ips(devs);
	if (cfg.control == '1') {
		send(sprintf('<b>Active devices: %d</b>\nSelect a device:', length(list)), device_keyboard(devs));
		return;
	}
	let t = sprintf('<b>Active devices: %d</b>\n', length(list));
	for (let ip in list)
		t += '• ' + name_of(device(devs, ip)) + ' (' + ip + ')\n';
	send(rtrim(t, '\n'));
}

function devices_edit(msg_id) {
	let devs = devices(MENU_TTL);
	edit(msg_id, sprintf('<b>Active devices: %d</b>\nSelect a device:', length(ips(devs))), device_keyboard(devs));
}

function cmd_status() {
	let devs = devices();
	if (!length(devs)) {
		send('No active devices');
		return;
	}
	let r = '';
	for (let ip in ips(devs)) {
		let d = device(devs, ip), f = '';
		if (on(d.blocked))
			f += ' 🚫inet';
		if (on(d.wifi_blocked))
			f += ' 📵wifi';
		if (positive(d.rate_limit_kbit))
			f += ' ⚡' + ceiling_short(d.rate_limit_kbit, d.rate_limit_kbit_up);
		if (positive(d.shape_kbit))
			f += ' 🔧' + ceiling_short(d.shape_kbit, d.shape_kbit_up);
		if (f != '')
			r += name_of(d) + ' (' + ip + '):' + f + '\n';
	}
	if (r == '')
		send('All devices are clean — no blocks or limits');
	else
		send(rtrim('<b>Active restrictions:</b>\n' + r, '\n'));
}

// Every block, from the rules and not the summary: that one lists only
// devices with live connections, which a blocked device soon has none of.
function blocked_view() {
	let d = parse(cli([ 'rules' ]));
	if (type(d?.rules) != 'array')
		return { text: 'Could not read the rules' };
	let t = '', rows = [], n = 0;
	for (let r in d.rules) {
		let to = fv(r.target), wifi = (r.type == 'wifi');
		if (wifi ? !lib.norm_mac(to) : (r.type != 'block' || !lib.valid_ip(to)))
			continue;
		if (++n > LIST_MAX)
			continue;
		t += (wifi ? '📵 ' : '🚫 ') + name_of(r) + ' (' + to + ')' +
			((r.online === true) ? ' online' : (r.online === false) ? ' offline' : '') + '\n';
		// A MAC without its colons: they separate the callback's fields.
		if (cfg.control == '1' && (wifi ? cfg.btn_wifi : cfg.btn_inet) == '1')
			push(rows, [ button((wifi ? '📶 ' : '▶️ ') + 'Unblock ' + label(fv(r.name), to),
				wifi ? 'act:liftwifi:' + replace(to, /:/g, '') : 'act:lift:' + to) ]);
	}
	if (!n)
		return { text: 'Nothing is blocked' };
	if (n > LIST_MAX)
		t += sprintf('… and %d more, see the Rules tab in LuCI\n', n - LIST_MAX);
	return { text: rtrim(sprintf('<b>Blocked: %d</b>\n', n) + t, '\n'), markup: { inline_keyboard: rows } };
}

function cmd_blocked() {
	let v = blocked_view();
	send(v.text, v.markup);
}

function mib(kib) {
	return sprintf('%.1f MB', kib / 1024.0);
}

// The WiFi network a repeater is connected to, and the temperature. An SSID is
// whatever its owner typed: escaped like a device name.
function router_state() {
	let r = parse(cli([ 'router' ]));
	if (type(r) != 'object' || r.ok !== true)
		return '';
	let u = r.uplink, w = u?.wifi, t = '';
	if (w)
		t += '📶 Connected to: <b>' + (esc(fv(w.ssid)) || '?') + '</b>' + ((w.signal != null)
			? ' (' + fv(w.signal) + ' dBm' + ((w.channel != null) ? ', channel ' + fv(w.channel) : '') + ')' : '') + '\n';
	else if (u)
		t += 'Internet through: ' + esc(fv(u.interface)) + ' (' + esc(fv(u.device)) + ')\n';
	else
		t += 'Internet: no uplink\n';
	if (u?.ip)
		t += 'Uplink address: ' + esc(fv(u.ip)) + '\n';
	if (r.travelmate)
		t += 'Travelmate: ' + (esc(fv(r.travelmate.status)) || 'no status yet') + '\n';
	return t + 'Temperature: ' + (join(', ', map(r.temps ?? [], (c) => esc(fv(c.name)) + ' ' + fv(c.celsius) + ' °C'))
		|| 'this router has no sensor') + '\n';
}

function cmd_router() {
	let up = int(split(lib.readfile('/proc/uptime') ?? '0', '.')[0]);
	let load = slice(lib.fields(lib.readfile('/proc/loadavg') ?? ''), 0, 3);
	let mem = {};
	for (let l in lib.file_lines('/proc/meminfo')) {
		let f = lib.fields(l);
		mem[f[0] ?? ''] = int(f[1] ?? '0');
	}
	// /overlay is the writable flash; an image without one has it all on /.
	// Counted from the end: BusyBox wraps a line with a long device name.
	let df = lib.fields(lib.lines('df -k /overlay || df -k /')[-1] ?? '');
	let t = '<b>Router status</b>\n' +
		sprintf('Uptime: %dd %02d:%02d\n', up / 86400, up % 86400 / 3600, up % 3600 / 60) +
		'Load: ' + esc(join(' ', load)) + '\n';
	if (mem['MemTotal:'] && mem['MemAvailable:'] != null)
		t += 'Memory: ' + mib(mem['MemAvailable:']) + ' free of ' + mib(mem['MemTotal:']) + '\n';
	if (length(df) >= 5 && lib.valid_int(df[-3], 0) != null)
		t += 'Flash: ' + mib(int(df[-3])) + ' free of ' + mib(int(df[-5])) + '\n';
	send(rtrim(t + router_state(), '\n'));
}

// ── groups ──────────────────────────────────────────────────────────────────

function mbit(k) {
	return replace(sprintf('%.3f', k / 1000.0), /\.?0+$/, '');
}

// '↓ 20 ↑ 5 Mbit/s', from kbit/s.
function rates(down, up) {
	return '↓ ' + (down ? mbit(down) : 'no limit') + ' ↑ ' + (up ? mbit(up) : 'no limit') + ((down || up) ? ' Mbit/s' : '');
}

// The groups with their devices; a button per active device opens its menu,
// and one that is offline can go back to Silver from here.
function groups_view() {
	let r = parse(cli([ 'group', 'status' ]));
	if (type(r?.groups) != 'array')
		return { text: 'Could not read the groups' };
	let t = '<b>Device groups</b>\n', of = {}, seen = {}, rows = [], away = [], devs = {};
	for (let d in devices(MENU_TTL)) {
		let mac = (type(d) == 'object') ? lib.norm_mac(fv(d.mac)) : null;
		if (mac && lib.valid_ip(fv(d.ip)))
			devs[mac] ??= d;
	}
	for (let g in r.groups) {
		let name = fv(g.group);
		t += '\n<b>' + (GROUP[name] ?? '?') + '</b>: ' + ((name == 'platinum') ? 'no limit, goes first'
			: rates(g.down, g.up) + (((g.down || g.up) ? ', shared by ' : ' for ') +
				((name == 'silver') ? 'every other device' : 'its devices'))) + '\n';
		for (let m in g.devices) {
			let d = devs[m.mac], ip = d ? fv(d.ip) : fv(m.ip), who = (d ? fv(d.name) : '') || fv(m.name);
			of[m.mac] = name;
			t += '• ' + (esc(who) || '?') + ' (' + esc(ip || m.mac) + ')' + (d ? '' : ', not active now') + '\n';
			if (!d)
				push(away, [ button('🥈 To Silver: ' + label(who, ip || m.mac), 'act:tosilver:' + replace(m.mac, /:/g, '')) ]);
		}
	}
	t += '\n🌐 Uplink: ' + (r.link ? esc(fv(r.link.device)) + ' ' + rates(r.link.down, r.link.up) : 'speed not set') + '\n' +
		((r.active == 'both') ? '✅ Working for download and upload'
			: '⚠️ ' + ((r.active == 'none') ? 'Not working: ' : 'Only ' + esc(fv(r.active)) + ' works: ') + esc(fv(r.reason)));
	if (cfg.control != '1')
		return { text: t };
	push(rows, [ button('🌐 Set uplink speed', 'act:askgroup:link') ],
		[ button('🥇 Gold limit', 'act:askgroup:gold'), button('🥈 Silver limit', 'act:askgroup:silver') ]);
	let n = 0, open = null;
	for (let mac in devs) {
		if (++n > LIST_MAX)
			break;
		let b = button(substr(GROUP[of[mac] ?? 'silver'], 0, 4) + ' ' + label(fv(devs[mac].name), fv(devs[mac].ip)),
			'act:menu:' + fv(devs[mac].ip));
		if (open) {
			push(open, b);
			open = null;
		}
		else
			push(rows, open = [ b ]);
	}
	return { text: t, markup: { inline_keyboard: [ ...rows, ...away ] } };
}

function cmd_groups() {
	let v = groups_view();
	send(v.text, v.markup);
}

// ── usage ───────────────────────────────────────────────────────────────────

const USAGE_ROWS = 30;
const USAGE_PERIODS = 6;
const FRESH = 60;

function size(b) {
	return (b >= 1000000000) ? sprintf('%.2f GB', b / 1000000000.0)
		: (b >= 1000000) ? sprintf('%.1f MB', b / 1000000.0) : sprintf('%d KB', b / 1000);
}

// Totals of one accounting period of the History tab, the current by default.
function usage_view(period) {
	let st = parse(cli([ 'history', 'status' ]));
	if (type(st) != 'object')
		return { text: 'Could not read the usage history' };
	if (st.enabled !== true)
		return { text: 'Usage is not being recorded. Switch it on in LuCI: Status > Traffic Control > History.' };
	let now = fv(st.period);
	if (period == '')
		period = now;
	else if (!match(period, /^[0-9]{4}-(W?[0-9]{2}|[0-9]{2}-[0-9]{2})$/))
		return { text: 'Usage: /usage, or a period such as <code>/usage ' + esc(now) + '</code>' };
	// The store is up to an hour behind, and somebody wants to see it now.
	if (period == now && time() - (st.last_flush ?? 0) > FRESH)
		cli([ 'history', 'flush' ]);
	let list = parse(cli([ 'history', 'read', period ]));
	list = filter((type(list) == 'array') ? list : [], (d) => type(d) == 'object' && d.bytes_in + d.bytes_out > 0);
	list = sort(list, (a, b) => (b.bytes_in + b.bytes_out) - (a.bytes_in + a.bytes_out));
	let t = '<b>Usage ' + esc(period) + '</b>\n', down = 0, up = 0, low = false;
	for (let i, d in list) {
		down += d.bytes_in;
		up += d.bytes_out;
		low = low || d.degraded === true;
		if (i < USAGE_ROWS)
			t += (esc(fv(d.name)) || esc(fv(d.ip))) + ': ↓ ' + size(d.bytes_in) + '  ↑ ' + size(d.bytes_out) + '\n';
	}
	if (length(list) > USAGE_ROWS)
		t += sprintf('… and %d more, see the History tab in LuCI\n', length(list) - USAGE_ROWS);
	t += length(list) ? '<b>Total: ↓ ' + size(down) + '  ↑ ' + size(up) + '</b>\n' : 'Nothing recorded yet\n';
	if (low)
		t += '⚠️ Flow offloading hides some traffic: the real figures are higher\n';
	if (st.error)
		t += '⚠️ Recording is paused: the last write failed\n';
	let ps = parse(cli([ 'history', 'periods' ])), rows = [];
	ps = sort(filter(map((type(ps) == 'array') ? ps : [], (p) => fv(p?.period)), (p) => p != '' && p != period));
	for (let p in reverse(slice(ps, -USAGE_PERIODS)))
		if (length(rows) && length(rows[-1]) < 3)
			push(rows[-1], button(p, 'act:usage:' + p));
		else
			push(rows, [ button(p, 'act:usage:' + p) ]);
	return { text: rtrim(t, '\n'), markup: (cfg.control == '1' && length(rows)) ? { inline_keyboard: rows } : null };
}

function cmd_usage(period) {
	let v = usage_view(period);
	send(v.text, v.markup);
}

// ── device alerts ───────────────────────────────────────────────────────────
// The new_device and known_device events of the Telegram sender, the ones the
// Notifications tab edits. Its other events are left as they are.

const ALERTS = { off: [], new: [ 'new_device' ], known: [ 'known_device' ], all: [ 'new_device', 'known_device' ] };
const ALERT_TEXT = { off: 'off', new: 'new devices', known: 'known devices coming online', all: 'new and known devices' };

function alert_sender() {
	let s = null;
	lib.uci_foreach('trafficctl', 'notify_telegram', (x) => {
		s = x;
		return false;
	});
	return s;
}

// The sender's events, all of them when it names none; [] while it is off.
function alert_events(s) {
	if (!s || (s.enabled ?? '1') != '1')
		return [];
	return (type(s.events) == 'string') ? lib.fields(s.events)
		: s.events ?? [ 'new_device', 'known_device', 'limit_applied', 'block_applied', 'cut_engaged' ];
}

function alerts_view() {
	lib.reset();
	let ev = alert_events(alert_sender());
	let n = index(ev, 'new_device') >= 0, k = index(ev, 'known_device') >= 0;
	let mode = (n && k) ? 'all' : n ? 'new' : k ? 'known' : 'off';
	let t = 'Device alerts: <b>' + ALERT_TEXT[mode] + '</b>';
	if (lib.uci_get('trafficctl', 'notify', 'enabled') == '0')
		t += '\n⚠️ All notifications are switched off in LuCI, so nothing is sent';
	else if (mode != 'off' && lib.uci_get('trafficctl', 'notify', 'scan') == '0')
		t += '\n⚠️ The device scan is switched off in LuCI, so alerts can be missed';
	if (cfg.control != '1')
		return { text: t };
	let b = (m, l) => button(((m == mode) ? '✅ ' : '') + l, 'act:alerts:' + m);
	return { text: t, markup: { inline_keyboard: [ [ b('off', 'Off'), b('new', 'New') ],
		[ b('known', 'Known'), b('all', 'All') ] ] } };
}

function alerts_set(mode) {
	lib.reset();
	let c = lib.cursor(), s = alert_sender(), name = s?.['.name'] ?? 'notify_telegram';
	let ev = [ ...filter(alert_events(s), (e) => index(ALERTS.all, e) < 0), ...ALERTS[mode] ];
	if (!s)
		c.set('trafficctl', name, 'notify_telegram');
	// An empty list would mean every event, so the sender goes off instead.
	c.set('trafficctl', name, 'enabled', length(ev) ? '1' : '0');
	c.set('trafficctl', name, 'events', length(ev) ? ev : ALERTS.new);
	if (!lib.commit('trafficctl'))
		return 'could not save the trafficctl settings';
	lib.log('notify_config_change', name, 'device_alerts=' + mode);
	// The scan runs only while somebody takes its events.
	let init = lib.path('/etc/init.d/trafficctl-notify');
	lib.sh('for a in enable restart; do ' + lib.q(init) + ' "$a"; done &');
	return 'Device alerts: ' + ALERT_TEXT[mode];
}

function cmd_alerts(mode) {
	if (mode == 'unknown')
		mode = 'new';
	if (mode != '' && cfg.control != '1') {
		send('Control disabled');
		return;
	}
	if (mode != '' && !exists(ALERTS, mode)) {
		send('Usage: /alerts off|new|known|all');
		return;
	}
	let err = (mode != '') ? alerts_set(mode) : '';
	let v = alerts_view();
	send((index(err, 'could not') == 0) ? err : v.text, v.markup);
}

// ── reboot ──────────────────────────────────────────────────────────────────

// The answer is the router's login password: everybody in the chat can send
// /reboot. A wrong one is asked for again, until /cancel or ASK_TTL seconds
// without an answer.

function ask_password(text) {
	asked = { verb: 'reboot', until: time() + ASK_TTL };
	send(text + '\nReply with the router\'s login password. I delete your message right away.\n/cancel to stop.',
		{ force_reply: true });
}

function cmd_reboot() {
	if (cfg.control != '1')
		send('Control disabled');
	else
		ask_password('⚠️ Reboot the router? The network is down for a minute or two.');
}

function reboot() {
	// The offset file is in tmpfs. Telegram has to know this message is
	// handled before the router goes down, or it is delivered again after the
	// boot.
	let r = parse(api('getUpdates', { offset, timeout: 0, limit: 1, allowed_updates: KINDS }));
	if (type(r) != 'object' || r.ok !== true) {
		send('❌ Not rebooted: Telegram did not confirm the request. Send /reboot again.');
		return;
	}
	send('🔄 Password correct, rebooting. Send /router in a minute or two.');
	lib.log('reboot', 'router');
	flush();
	if (lib.sh('reboot') != 0)
		send('❌ The reboot command failed');
}

function reboot_answer(pw, msg_id) {
	let late = time() > asked.until;
	asked = null;
	// First of all, whatever comes of it.
	if (parse(api('deleteMessage', { chat_id: cfg.chat, message_id: msg_id }))?.ok !== true)
		send('⚠️ I could not delete your message with the password. Please delete it yourself. ' +
			'In a group, make me an admin who may delete messages.');
	if (cfg.control != '1') {
		send('Control disabled');
		return;
	}
	if (late) {
		send('That question has expired. Send /reboot again.');
		return;
	}
	// On stdin: an argument list is readable by every local user.
	let r = parse(lib.pipe(lib.qv([ lib.path(CLI), 'router', 'check-password' ]), pw));
	if (r?.ok === true) {
		reboot();
		return;
	}
	if (r?.reason == 'wrong') {
		lib.log('reboot_refused', 'router', 'wrong password');
		ask_password('❌ Wrong password, not rebooted.');
		return;
	}
	send((r?.reason == 'unset') ? '❌ Not rebooted: the router has no login password. Set one in LuCI first.'
		: '❌ Not rebooted: the password could not be checked.');
}

// ── kick ────────────────────────────────────────────────────────────────────

// Through hostapd's ubus object, with no ban: the device may come back. The
// ubus program and not lib.ubus_call: on 25.12 a call in this process leaves
// uloop's SIGTERM handler behind, and the bot no longer stops when told to.
function hostapd(obj, method, args) {
	return parse(lib.run('ubus -t 3 call ' + lib.qv([ obj, method, lib.to_json(args ?? {}) ])));
}

function kick(ip) {
	let mac = lib.norm_mac(fv(device(devices(MENU_TTL), ip).mac)), seen = 0, left = 0;
	if (!mac)
		return 'cannot find MAC for ' + ip;
	for (let o in lib.lines("ubus list 'hostapd.*'")) {
		if (!hostapd(o, 'get_clients')?.clients?.[mac])
			continue;
		seen++;
		hostapd(o, 'del_client', { addr: mac, reason: 5, deauth: true, ban_time: 0 });
		if (hostapd(o, 'get_clients')?.clients?.[mac]?.assoc)
			left++;
	}
	if (!seen)
		return ip + ' is not connected to this router\'s WiFi';
	if (left)
		return 'could not disconnect ' + ip + ' from WiFi';
	lib.log('wifi_kick', ip, 'MAC=' + mac);
	return ip + ' disconnected from WiFi; it may reconnect';
}

// ── questions answered by a text message ────────────────────────────────────

const ASK = {
	rename: 'New name for %s? Letters, digits, spaces and _ . ( ) - only; send - to clear it.',
	asklimit: 'Speed limit for %s in Mbit/s? Down and up, e.g. <code>10 5</code>, or one number for both.',
	askshape: 'Shaped speed for %s in Mbit/s? Down and up, e.g. <code>10 5</code>, or one number for both.',
};

// ip is the group here, or 'link'.
const ASK_GROUP = {
	silver: 'Limit for all 🥈 Silver devices together, in Mbit/s? Down and up, e.g. <code>20 5</code>, or one number for both; 0 is no limit.',
	gold: 'Limit for all 🥇 Gold devices together, in Mbit/s? Down and up, e.g. <code>30 10</code>, or one number for both; 0 is no limit.',
	link: 'Speed of the internet connection the router uses now, in Mbit/s? Down and up, a little below what a speed test shows, e.g. <code>36 18</code>.',
};

function ask(verb, ip) {
	asked = { verb, ip, until: time() + ASK_TTL };
	// A forced reply also reaches a bot that sees only replies in a group.
	send(((verb == 'askgroup') ? ASK_GROUP[ip] : sprintf(ASK[verb], ip)) + '\n/cancel to stop.', { force_reply: true });
}

function speed(text, zero) {
	let w = lib.fields(trim(text ?? '')), out = [];
	if (!w || length(w) < 1 || length(w) > 2)
		return null;
	for (let v in w) {
		// Taken apart as digits: no leading zeros, no rounding.
		let m = match(v, /^(0|[1-9][0-9]{0,5})([.,]([0-9]{1,3}))?$/);
		if (!m)
			return null;
		let k = int(m[1]) * 1000 + int(ltrim(substr((m[3] ?? '') + '000', 0, 3), '0') || '0');
		if ((k < 1 && !zero) || k > 100000000)
			return null;
		push(out, k);
	}
	return [ out[0], out[1] ];
}

function answered(text) {
	let a = asked, argv;
	if (!a)
		return;
	if (time() > a.until) {
		asked = null;
		send('That question has expired, press the button again.');
		return;
	}
	text = lib.plain(text) ? trim(text) : '';
	if (a.verb == 'rename') {
		if (text == '')
			return;
		argv = (text == '-') ? [ 'names', 'remove', a.ip ] : [ 'names', 'set', a.ip, text ];
	}
	else {
		let k = speed(text, a.verb == 'askgroup' && a.ip != 'link');
		if (!k) {
			send('Not a speed. Send e.g. <code>10 5</code> or <code>2.5</code>, or /cancel.');
			return;
		}
		argv = (a.verb == 'askgroup') ? [ 'group', ...((a.ip == 'link') ? [ 'link' ] : [ 'limit', a.ip ]), k[0], k[1] ?? k[0] ]
			: (a.verb == 'asklimit') ? [ 'ratelimit', a.ip, k[0], 'tg', '', k[1] ?? k[0] ]
			: [ 'shape', 'add', a.ip, k[0], 'tg', k[1] ?? k[0] ];
	}
	asked = null;
	let msg = reply_msg(cli(argv));
	invalidate();
	if (a.verb == 'askgroup') {
		send(esc(msg));
		cmd_groups();
		return;
	}
	send(esc(msg), action_keyboard(a.ip, devices()));
}

// ── callbacks ───────────────────────────────────────────────────────────────

// `cut -d: -f<n>`: a value without a colon is every field.
function cutf(parts, n) {
	return (length(parts) == 1) ? parts[0] : (parts[n - 1] ?? '');
}

// What each action runs (after `trafficctl`): the shell bot's arguments.
const ACTIONS = {
	block: (ip, p) => [ 'block', ip, 'tg' ],
	unblock: (ip, p) => [ 'unblock', ip, 'tg' ],
	wblock: (ip, p) => [ 'macfilter-add', ip ],
	wunblock: (ip, p) => [ 'macfilter-remove', ip ],
	limit: (ip, p) => [ 'ratelimit', ip, p, 'tg' ],
	unlimit: (ip, p) => [ 'ratelimit', ip, '0', 'tg' ],
	shape: (ip, p) => [ 'shape', 'add', ip, p, 'tg' ],
	unshape: (ip, p) => [ 'shape', 'remove', ip ],
	silver: (ip, p) => [ 'group', 'set', 'silver', ip ],
	gold: (ip, p) => [ 'group', 'set', 'gold', ip ],
	platinum: (ip, p) => [ 'group', 'set', 'platinum', ip ],
};

// The buttons of a list, which is shown again after a press. Those with mac
// carry one without its colons.
const LISTED = {
	lift: { run: (to) => [ 'unblock', to, 'tg' ], view: blocked_view },
	liftwifi: { mac: true, run: (to) => [ 'macfilter-remove', to ], view: blocked_view },
	tosilver: { mac: true, run: (to) => [ 'group', 'set', 'silver', to ], view: groups_view },
};

function menu(cb_id, ip, msg_id) {
	let devs = devices(MENU_TTL), d = device(devs, ip), st = '';
	if (on(d.blocked))
		st += '🚫 Internet blocked\n';
	if (on(d.wifi_blocked))
		st += '📵 WiFi blocked\n';
	if (positive(d.rate_limit_kbit))
		st += '⚡ Limiter: ' + ceiling(d.rate_limit_kbit, d.rate_limit_kbit_up) + '\n';
	if (positive(d.shape_kbit))
		st += '🔧 Shaper: ' + ceiling(d.shape_kbit, d.shape_kbit_up) + '\n';
	if (st == '')
		st = '✅ No restrictions\n';
	edit(msg_id, rtrim('<b>' + name_of(d) + '</b> (' + ip + ')\n' + st, '\n'), action_keyboard(ip, devs));
	answer(cb_id, '');
}

function callback(cb_id, data, msg_id) {
	if (cfg.control != '1') {
		answer(cb_id, 'Control disabled');
		return;
	}
	// Telegram hands back what our buttons carry; anything else is refused
	// before it is taken apart.
	if (!lib.plain(data) || match(data, /[\x01-\x1f\x7f]/)) {
		answer(cb_id, 'invalid IP');
		return;
	}
	let parts = split(data, ':');
	let verb = cutf(parts, 2), ip = cutf(parts, 3), param = cutf(parts, 4);
	// A press answers something else than the open question.
	asked = null;
	// The verbs whose third field is not an address.
	if (verb == 'alerts' && exists(ALERTS, ip)) {
		answer(cb_id, alerts_set(ip));
		let v = alerts_view();
		edit(msg_id, v.text, v.markup);
		return;
	}
	if (verb == 'askgroup' && exists(ASK_GROUP, ip)) {
		answer(cb_id, '');
		ask(verb, ip);
		return;
	}
	if (verb == 'usage') {
		answer(cb_id, '');
		let v = usage_view(ip);
		edit(msg_id, v.text, v.markup);
		return;
	}
	if (exists(LISTED, verb)) {
		let to = ip;
		if (LISTED[verb].mac)
			to = match(ip, /^[0-9a-f]{12}$/) ? join(':', map([ 0, 2, 4, 6, 8, 10 ], (i) => substr(ip, i, 2))) : '';
		else if (!lib.valid_ip(ip))
			to = '';
		if (to == '') {
			answer(cb_id, 'invalid address');
			return;
		}
		answer(cb_id, reply_msg(cli(LISTED[verb].run(to))));
		invalidate();
		let v = LISTED[verb].view();
		edit(msg_id, v.text, v.markup);
		return;
	}
	if (ip != '' && verb != 'back' && !match(ip, IP_RE)) {
		answer(cb_id, 'invalid IP');
		return;
	}
	if (param != '' && match(param, /[^0-9]/)) {
		answer(cb_id, 'invalid param');
		return;
	}
	if (verb == 'menu') {
		menu(cb_id, ip, msg_id);
		return;
	}
	if (verb == 'back') {
		devices_edit(msg_id);
		answer(cb_id, '');
		return;
	}
	if (exists(ASK, verb) && ip != '') {
		answer(cb_id, '');
		ask(verb, ip);
		return;
	}
	if (verb == 'kick' && ip != '') {
		answer(cb_id, kick(ip));
		return;
	}
	if (!exists(ACTIONS, verb)) {
		answer(cb_id, 'Unknown action');
		return;
	}
	answer(cb_id, reply_msg(cli(ACTIONS[verb](ip, param))));
	invalidate();
	callback(cb_id, 'act:menu:' + ip, msg_id);
}

// ── updates ─────────────────────────────────────────────────────────────────

function handle(u) {
	if (type(u) != 'object')
		return;
	let m = u.message;
	if (type(m) == 'object' && m.chat?.id != null) {
		if (fv(m.chat.id) != cfg.chat)
			return;
		let t = fv(m.text);
		// A password may start with a slash: a reply to the question is one.
		if (asked?.verb == 'reboot' && t != '' && split(t, '@')[0] != '/cancel' &&
		    (substr(t, 0, 1) != '/' || type(m.reply_to_message) == 'object')) {
			reboot_answer(t, m.message_id);
			return;
		}
		if (substr(t, 0, 1) != '/') {
			answered(t);
			return;
		}
		asked = null;
		if (substr(t, 0, 6) == '/start' || substr(t, 0, 5) == '/help')
			cmd_help();
		else if (substr(t, 0, 8) == '/devices')
			cmd_devices();
		else if (substr(t, 0, 7) == '/status')
			cmd_status();
		else {
			// '/alerts@some_bot new': the command, then its argument.
			let w = lib.fields(t) ?? [];
			switch (split(w[0] ?? '', '@')[0]) {
			case '/blocked': cmd_blocked(); break;
			case '/router': cmd_router(); break;
			case '/usage': cmd_usage(w[1] ?? ''); break;
			case '/groups': cmd_groups(); break;
			case '/alerts': cmd_alerts(lc(w[1] ?? '')); break;
			case '/reboot': cmd_reboot(); break;
			case '/cancel': send('Cancelled'); break;
			}
		}
		return;
	}
	let c = u.callback_query;
	if (type(c) != 'object' || c.id == null)
		return;
	if (fv(c.message?.chat?.id) == cfg.chat)
		callback(fv(c.id), fv(c.data), c.message?.message_id);
}

// The list Telegram shows for '/', for this chat only.
function register_commands() {
	let l = [ [ 'devices', 'Active devices' ], [ 'status', 'Blocked and limited devices' ],
		[ 'blocked', 'Every block, offline devices too' ], [ 'router', 'WiFi uplink, temperature, uptime, memory' ],
		[ 'usage', 'Download and upload per device' ], [ 'groups', 'Silver, Gold and Platinum devices' ],
		[ 'alerts', 'Device alerts' ] ];
	if (cfg.control == '1')
		push(l, [ 'reboot', 'Reboot the router' ]);
	push(l, [ 'help', 'All commands' ]);
	post('setMyCommands', { commands: map(l, (c) => ({ command: c[0], description: c[1] })),
		scope: { type: 'chat', chat_id: cfg.chat } });
}

function read_offset() {
	return lib.valid_int(trim(lib.readfile(OFFSET_FILE) ?? ''), 0) ?? 0;
}

function run() {
	load_config();
	if (cfg.enabled != '1') {
		logger('Telegram bot disabled');
		return 0;
	}
	if (cfg.token == '' || cfg.chat == '') {
		logger('Missing bot_token or chat_id');
		return 1;
	}
	logger('Bot started, chat_id=' + cfg.chat);
	offset = read_offset();
	let reload_at = time() + RELOAD, polls = 0, up = true, menu_for = null;
	while (true) {
		if (++polls % GC_EVERY == 0)
			gc();
		let r = parse(api('getUpdates', { offset, timeout: POLL,
			allowed_updates: KINDS }));
		if (type(r) != 'object' || r.ok !== true || type(r.result) != 'array') {
			// Once per outage, not once per retry every 5 s.
			if (up)
				logger('getUpdates failed' + ((type(r) == 'object' && r.error_code != null)
					? ' (' + r.error_code + ')' : ': no answer from api.telegram.org') + ', retrying every 5 s');
			up = false;
			sleep(5000);
			continue;
		}
		if (!up)
			logger('getUpdates works again');
		up = true;
		// Here and not at the start: at boot the WAN can still be down.
		if (menu_for != cfg.control) {
			menu_for = cfg.control;
			register_commands();
		}
		// The shell bot stopped at the first empty element; so does this.
		// The last one's messages go out with the next poll.
		for (let i, u in r.result) {
			if (u == null)
				break;
			if (type(u) == 'object' && lib.valid_int(u.update_id, 0) != null)
				offset = u.update_id + 1;
			lib.write_atomic(OFFSET_FILE, offset + '\n');
			handle(u);
			if (i < length(r.result) - 1)
				flush();
		}
		if (time() >= reload_at) {
			load_config();
			reload_at = time() + RELOAD;
		}
	}
}

export { run, handle, flush, device_keyboard, action_keyboard, ceiling, ceiling_short, toast, speed };
