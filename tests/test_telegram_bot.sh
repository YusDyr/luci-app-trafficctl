#!/bin/bash
# The Telegram bot (trafficctl.telegram, package trafficctl-telegram): what it
# sends for each command and callback, what it runs, and what v1.30.0's shell
# bot got wrong. tests/equiv.sh compares it with that bot request by request;
# this file covers what the comparison cannot: the token off curl's argv, the
# device cache, HTML-escaped names, the toast cut on a character boundary, the
# callback validation, the offset file, `trafficctl telegram`, the packaging.
#
# The bot runs from trafficctl-telegram.uc against a scratch TCTL_ROOT. curl
# is a PATH mock that serves getUpdates from a queue and ends the bot's process
# group when the queue runs out; the CLI under the root is a stub that logs
# what the bot runs and prints the device list. Moved here from
# test_telegram.sh, test_telegram_mock.sh, test_telegram_e2e.sh and the bot
# part of test_security.sh.

# shellcheck source=tests/lib/ucode.sh
. "$(dirname "$0")/lib/ucode.sh"

# shellcheck source=tests/lib/assert.sh
. "$(dirname "$0")/lib/assert.sh"

assert_contains() {
    if printf '%s' "$3" | grep -qF -- "$2"; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf "FAIL: %s\n  expected to find: '%s'\n  in: '%s'\n" "$1" "$2" "$3"
    fi
}

assert_not_contains() {
    if printf '%s' "$3" | grep -qF -- "$2"; then
        FAIL=$((FAIL + 1))
        printf "FAIL: %s\n  did not expect: '%s'\n  in: '%s'\n" "$1" "$2" "$3"
    else
        PASS=$((PASS + 1))
    fi
}

command -v jq >/dev/null || { echo "FAIL: jq is required" >&2; exit 1; }

export TCTL_ROOT="$UC_TMP/root"
export NLOG="$UC_TMP/log"
export TCTL_UBUS_SOCKET="$UC_TMP/no-ubus.sock"
FILES="$UC_REPO/trafficctl/files-telegram"
ENTRY="$FILES/usr/libexec/trafficctl/trafficctl-telegram.uc"
TOKEN='7412345678:AAF_test-token_for_bot_tests'

# ── mocks ────────────────────────────────────────────────────────────────────
MOCKBIN="$UC_TMP/bin"
mkdir -p "$MOCKBIN"
# Each request goes to $NLOG/req as "<method> <valid utf-8 0/1> <body>", its
# argv to $NLOG/argv and its config to $NLOG/cfg. getUpdates answers with the
# next line of $NLOG/updates; past the last, the process group is ended.
cat > "$MOCKBIN/curl" <<'MOCK'
#!/usr/bin/env python3
import json, os, re, signal, sys
log = os.environ['NLOG']
cfg = sys.stdin.buffer.read()
with open(log + '/argv', 'a') as f:
    f.write(' '.join(sys.argv[1:]) + '\n')
with open(log + '/cfg', 'ab') as f:
    f.write(cfg)
# One run may hold several requests, separated by `next`.
for part in re.split(rb'(?m)^next$', cfg):
    url, body, quiet = '', b'', False
    for line in part.split(b'\n'):
        m = re.match(rb'^(\S+) = "(.*)"$', line)
        if not m:
            continue
        v = re.sub(rb'\\(.)', lambda c: {b'n': b'\n', b'r': b'\r', b't': b'\t'}.get(c.group(1), c.group(1)), m.group(2))
        if m.group(1) == b'url':
            url = v.decode()
        elif m.group(1) == b'data-raw':
            body = v
        elif m.group(1) == b'output':
            quiet = True
    try:
        text, valid = body.decode('utf-8'), 1
    except UnicodeDecodeError:
        text, valid = body.decode('utf-8', 'replace'), 0
    try:
        text = json.dumps(json.loads(text), sort_keys=True, ensure_ascii=False)
    except ValueError:
        pass
    method = url.rsplit('/', 1)[-1]
    with open(log + '/req', 'a') as f:
        f.write('%s %d %s\n' % (method, valid, text))
    if method == 'getUpdates':
        n = int(open(log + '/updates.n').read()) if os.path.exists(log + '/updates.n') else 0
        q = open(log + '/updates').read().splitlines() if os.path.exists(log + '/updates') else []
        if n >= len(q):
            os.killpg(os.getpgrp(), signal.SIGTERM)
        open(log + '/updates.n', 'w').write(str(n + 1))
        sys.stdout.write(q[n])
    elif not quiet:
        sys.stdout.write('{"ok":true,"result":{}}')
MOCK
cat > "$MOCKBIN/logger" <<'MOCK'
#!/bin/sh
echo "$*" >> "$NLOG/logger"
MOCK
chmod +x "$MOCKBIN"/*
export PATH="$MOCKBIN:$PATH"

# The CLI the bot runs: the summary prints $NLOG/summary (and counts the
# calls), anything else is logged with the caller variables and answers
# $NLOG/reply.<command> or {"ok":true,"msg":"<command> done"}.
mkdir -p "$TCTL_ROOT/usr/sbin"
cat > "$TCTL_ROOT/usr/sbin/trafficctl" <<'MOCK'
#!/bin/sh
if [ "$1" = summary ]; then
    echo x >> "$NLOG/summary.calls"
    cat "$NLOG/summary"
    exit 0
fi
printf '%s via=%s src=%s user=%s\n' "$*" "$TCTL_VIA" "$TCTL_SRC" "$TCTL_USER" >> "$NLOG/cli"
if [ -f "$NLOG/reply.$1" ]; then cat "$NLOG/reply.$1"; else printf '{"ok":true,"msg":"%s done"}\n' "$1"; fi
MOCK
chmod +x "$TCTL_ROOT/usr/sbin/trafficctl"

DEVS='[{"ip":"192.168.1.10","name":"<b>Evil</b> & co","conn_type":"5G","blocked":true,"wifi_blocked":false,"rate_limit_kbit":0,"shape_kbit":0},{"ip":"192.168.1.11","name":"back\\nslash","conn_type":"lan1","blocked":false,"wifi_blocked":false,"rate_limit_kbit":2000,"shape_kbit":0},{"ip":"255.255.255.255","name":"Пётр","conn_type":"wifi","blocked":false,"wifi_blocked":true,"rate_limit_kbit":0,"shape_kbit":0}]'

reset() {   # reset [uci option=value...]: a fresh root, the bot on, chat 4242
    local o k
    local -A opt=([enabled]=1 [bot_token]="$TOKEN" [chat_id]=4242)
    for o in "$@"; do opt[${o%%=*}]=${o#*=}; done
    rm -rf "${NLOG:?}" "${TCTL_ROOT:?}/etc" "${TCTL_ROOT:?}/tmp"
    mkdir -p "$NLOG" "$TCTL_ROOT/etc/config" "$TCTL_ROOT/tmp/.uci"
    {
        echo "config telegram 'telegram'"
        for k in "${!opt[@]}"; do [ -z "${opt[$k]}" ] || echo "	option $k '${opt[$k]}'"; done
    } > "$TCTL_ROOT/etc/config/trafficctl"
    printf '%s\n' "$DEVS" > "$NLOG/summary"
}
upd() { local r; for r in "$@"; do printf '{"ok":true,"result":[%s]}\n' "$r"; done >> "$NLOG/updates"; }
msg() { printf '{"update_id":%s,"message":{"message_id":5,"chat":{"id":4242},"text":"%s"}}' "$1" "$2"; }
cbq() { jq -cn --arg id "$1" --arg d "$2" '{update_id: ($id | tonumber), callback_query: {id: ("cb" + $id), data: $d, message: {message_id: 77, chat: {id: 4242}}}}'; }
bot() {   # the bot until the queue runs out; its exit status
    # In a subshell with stderr closed: bash reports a job killed by a signal.
    ( timeout 60 setsid "$UCODE" -S -L "$UC_LIB" -L "$UC_LIB_TG" "$ENTRY" > "$NLOG/out" 2>&1; exit $? ) 2>/dev/null
    echo $?
}
req() { grep "^$1 " "$NLOG/req" | cut -d' ' -f3-; }   # req <method>: the bodies

# ── start ────────────────────────────────────────────────────────────────────
reset enabled=0
assert_eq "disabled: exits 0" 0 "$(bot)"
assert_eq "disabled: says so" "-t trafficctl-tg Telegram bot disabled" "$(cat "$NLOG/logger")"
assert_eq "disabled: no request" "" "$(cat "$NLOG/req" 2>/dev/null)"

reset chat_id=
assert_eq "no chat: exits 1" 1 "$(bot)"
assert_eq "no chat: says so" "-t trafficctl-tg Missing bot_token or chat_id" "$(cat "$NLOG/logger")"

reset
upd "$(msg 1 /help)"
assert_eq "runs until killed" 143 "$(bot)"
assert_eq "start: logged" "-t trafficctl-tg Bot started, chat_id=4242" "$(cat "$NLOG/logger")"
assert_eq "no output on stdout or stderr" "" "$(cat "$NLOG/out")"
# The token is in the URL: only in the config on stdin, never in argv.
assert_not_contains "token never in curl's argv" "$TOKEN" "$(cat "$NLOG/argv")"
assert_contains "token in the config on stdin" "url = \"https://api.telegram.org/bot$TOKEN/sendMessage\"" "$(cat "$NLOG/cfg")"
assert_eq "argv: a 30 s timeout, the config from stdin" "-s -m 30 -X POST --config -" "$(head -1 "$NLOG/argv")"
assert_contains "the body is JSON" 'header = "Content-Type: application/json"' "$(cat "$NLOG/cfg")"
assert_eq "getUpdates: offset, poll timeout, the two update kinds" \
    '{"allowed_updates": ["message", "callback_query"], "offset": 0, "timeout": 25}' "$(req getUpdates | head -1)"
assert_eq "offset file: the last update_id + 1" 2 "$(cat "$TCTL_ROOT/tmp/trafficctl_tg_offset")"

# A garbage or empty offset file is offset 0 (v1.30.0 put it in the JSON as
# it was, and Telegram refused every poll).
for o in abc '' '-5' '1e3'; do
    reset
    printf '%s\n' "$o" > "$TCTL_ROOT/tmp/trafficctl_tg_offset"
    upd ""
    bot > /dev/null
    assert_eq "offset file '$o': polls from 0" 0 "$(req getUpdates | head -1 | jq .offset)"
done
reset
echo 41 > "$TCTL_ROOT/tmp/trafficctl_tg_offset"
upd ""
bot > /dev/null
assert_eq "offset file 41: polls from 41" 41 "$(req getUpdates | head -1 | jq .offset)"

# A refused poll waits 5 s before the next.
reset
echo '{"ok":false,"error_code":409}' > "$NLOG/updates"
t0=$(date +%s)
bot > /dev/null
assert_eq "refused poll: retried once" 2 "$(req getUpdates | wc -l | tr -d ' ')"
assert_eq "refused poll: after 5 s" 1 "$(( $(date +%s) - t0 >= 5 ))"
assert_eq "refused poll: logged" "-t trafficctl-tg Bot started, chat_id=4242
-t trafficctl-tg getUpdates failed (409), retrying every 5 s" "$(cat "$NLOG/logger")"
# An outage is logged when it starts and when it ends, not at every retry.
reset
{ echo 'not json'; echo '{"ok":false,"error_code":502}'; echo '{"ok":true,"result":[]}'; } > "$NLOG/updates"
bot > /dev/null
assert_eq "outage: logged once, and its end" "-t trafficctl-tg Bot started, chat_id=4242
-t trafficctl-tg getUpdates failed: no answer from api.telegram.org, retrying every 5 s
-t trafficctl-tg getUpdates works again" "$(cat "$NLOG/logger")"
# One connection per update: what it sends goes out in the curl of the next
# poll, in order, and only the last request of a run is read.
reset poll_interval=3
upd "$(cbq 1 act:menu:192.168.1.10)" "$(cbq 2 act:block:192.168.1.10),$(msg 3 /help)"
bot > /dev/null
assert_eq "one curl per poll, one more between two updates of a poll" 4 "$(wc -l < "$NLOG/argv" | tr -d ' ')"
assert_eq "the requests, in order" "getUpdates setMyCommands editMessageText answerCallbackQuery getUpdates answerCallbackQuery editMessageText answerCallbackQuery sendMessage getUpdates" \
    "$(cut -d' ' -f1 "$NLOG/req" | tr '\n' ' ' | sed 's/ $//')"
assert_eq "poll_interval is not read: a short poll only costs connections" 25 "$(req getUpdates | head -1 | jq .timeout)"

# ── commands ─────────────────────────────────────────────────────────────────
reset
upd "$(msg 1 /status),$(msg 2 /devices)"
bot > /dev/null
ST=$(req sendMessage | sed -n 1p | jq -r .text)
assert_contains "status: a name is HTML-escaped" "&lt;b&gt;Evil&lt;/b&gt; &amp; co (192.168.1.10): 🚫inet" "$ST"
assert_contains "status: a backslash stays as it is" 'back\nslash (192.168.1.11): ⚡2000k' "$ST"
assert_contains "status: wifi block" "Пётр (255.255.255.255): 📵wifi" "$ST"
KB=$(req sendMessage | sed -n 2p | jq -c .reply_markup)
assert_eq "devices keyboard: labels ASCII-only, 12 bytes, two per row" \
    '[["bEvilb  co 192.168.1.10","backnslash 192.168.1.11"],["255.255.255. 255.255.255.255"]]' \
    "$(printf '%s' "$KB" | jq -c '.inline_keyboard | map(map(.text))')"
assert_eq "summary: one run for both commands (5 s cache)" 1 "$(wc -l < "$NLOG/summary.calls" | tr -d ' ')"
assert_eq "cache: the summary as it printed it" "$DEVS" "$(cat "$TCTL_ROOT/tmp/trafficctl_tg_devices.json")"

reset
printf '%s\n' "$DEVS" > "$TCTL_ROOT/tmp/trafficctl_tg_devices.json"
touch -d '1 minute ago' "$TCTL_ROOT/tmp/trafficctl_tg_devices.json"
upd "$(msg 1 /status)"
bot > /dev/null
assert_eq "cache: an old one is refreshed" 1 "$(wc -l < "$NLOG/summary.calls" | tr -d ' ')"

reset control_enabled=0
upd "$(msg 1 /devices)"
bot > /dev/null
assert_eq "devices, control off: a list, names escaped" \
    "$(printf '<b>Active devices: 3</b>\n• &lt;b&gt;Evil&lt;/b&gt; &amp; co (192.168.1.10)\n• back\\nslash (192.168.1.11)\n• Пётр (255.255.255.255)')" \
    "$(req sendMessage | jq -r .text)"

reset
printf 'not json\n' > "$NLOG/summary"
upd "$(msg 1 /devices),$(cbq 2 act:back)"
bot > /dev/null
assert_eq "summary not JSON: no devices" "No active devices" "$(req sendMessage | jq -r .text)"
# v1.30.0 built "[]]}" for an empty list, which Telegram refused.
assert_eq "back with no devices: an empty keyboard that is JSON" '{"inline_keyboard":[]}' \
    "$(req editMessageText | jq -c .reply_markup)"

# ── callbacks ────────────────────────────────────────────────────────────────
reset
upd "$(cbq 1 act:menu:192.168.1.10),$(cbq 2 act:block:192.168.1.11),$(cbq 3 act:limit:192.168.1.11:10000)"
bot > /dev/null
assert_eq "menu: the header escaped" "$(printf '<b>&lt;b&gt;Evil&lt;/b&gt; &amp; co</b> (192.168.1.10)\n🚫 Internet blocked')" \
    "$(req editMessageText | sed -n 1p | jq -r .text)"
assert_eq "actions: the CLI with the caller variables" \
    "$(printf 'block 192.168.1.11 tg via=telegram src=telegram:4242 user=telegram-bot\nratelimit 192.168.1.11 10000 tg via=telegram src=telegram:4242 user=telegram-bot')" \
    "$(cat "$NLOG/cli")"
assert_eq "summary: read again after every action" 3 "$(wc -l < "$NLOG/summary.calls" | tr -d ' ')"
assert_eq "toast: the action's msg" "block done" "$(req answerCallbackQuery | sed -n 2p | jq -r .text)"

# Browsing the menus reuses the list; an action or 30 s make it old.
reset
upd "$(cbq 1 act:menu:192.168.1.10),$(cbq 2 act:back),$(cbq 3 act:menu:192.168.1.11)"
bot > /dev/null
assert_eq "summary: one run for three menus" 1 "$(wc -l < "$NLOG/summary.calls" | tr -d ' ')"
reset
printf '%s\n' "$DEVS" > "$TCTL_ROOT/tmp/trafficctl_tg_devices.json"
touch -d '31 seconds ago' "$TCTL_ROOT/tmp/trafficctl_tg_devices.json"
upd "$(cbq 1 act:menu:192.168.1.10)"
bot > /dev/null
assert_eq "summary: a menu does not use one older than 30 s" 1 "$(wc -l < "$NLOG/summary.calls" | tr -d ' ')"

# Every callback_data a keyboard can carry fits Telegram's 64 bytes, the
# widest address included.
reset
upd "$(cbq 1 act:menu:255.255.255.255),$(cbq 2 act:menu:192.168.1.11),$(msg 3 /devices)"
bot > /dev/null
assert_eq "callback_data: within 64 bytes" "" \
    "$(grep -hE '^(sendMessage|editMessageText) ' "$NLOG/req" | cut -d' ' -f3- |
        jq -r '.reply_markup.inline_keyboard[]?[]?.callback_data' | awk 'length($0) > 64')"

# The toast: Telegram refuses one over 200 bytes. v1.30.0 cut at 196 bytes,
# through a character if it had to.
reset
LONG=$(printf 'Ж%.0s' $(seq 150))
printf '{"ok":false,"msg":"%s"}\n' "$LONG" > "$NLOG/reply.block"
printf '{"ok":false,"msg":"%s"}\n' "$(printf 'x%.0s' $(seq 200))" > "$NLOG/reply.unblock"
upd "$(cbq 1 act:block:192.168.1.11),$(cbq 2 act:unblock:192.168.1.10)"
bot > /dev/null
T1=$(req answerCallbackQuery | sed -n 1p | jq -r .text)
assert_eq "toast: valid UTF-8" 0 "$(grep -c '^answerCallbackQuery 0 ' "$NLOG/req")"
assert_eq "toast: cut on a character, then ..." "$(printf 'Ж%.0s' $(seq 98))..." "$T1"
assert_eq "toast: 200 bytes are sent whole" 200 "$(req answerCallbackQuery | sed -n 3p | jq -r .text | tr -d '\n' | wc -c | tr -d ' ')"

reset
printf '{"ok":true}\n' > "$NLOG/reply.block"
upd "$(cbq 1 act:block:192.168.1.11)"
bot > /dev/null
assert_eq "toast: no msg is done" 'done' "$(req answerCallbackQuery | sed -n 1p | jq -r .text)"

# Validation: the address and the rate land in a command line.
check_cb() {   # check_cb <name> <data> <toast>
    reset
    upd "$(cbq 1 "$2")"
    bot > /dev/null
    assert_eq "callback $1: '$3'" "$3" "$(req answerCallbackQuery | sed -n 1p | jq -r .text)"
    assert_eq "callback $1: nothing run" "" "$(cat "$NLOG/cli" 2>/dev/null)"
}
check_cb "semicolon" 'act:block:192.168.0.1;whoami' 'invalid IP'
check_cb "pipe" 'act:block:1.1.1.1|cat' 'invalid IP'
check_cb "letters" 'act:block:abc.def.ghi.jkl' 'invalid IP'
check_cb "newline" "$(printf 'act:block:192.168.0.1\nreboot')" 'invalid IP'
check_cb "control character" "$(printf 'act:block:192.168.0.1\x01')" 'invalid IP'
check_cb "rate injection" 'act:limit:192.168.0.1:10000;rm' 'invalid param'
check_cb "rate letters" 'act:limit:192.168.0.1:abc' 'invalid param'
check_cb "unknown verb" 'act:reboot:192.168.0.1' 'Unknown action'
check_cb "no colon" 'garbage' 'invalid IP'

reset control_enabled=0
upd "$(cbq 1 act:block:192.168.1.11)"
bot > /dev/null
assert_eq "control off: refused" "Control disabled" "$(req answerCallbackQuery | jq -r .text)"
assert_eq "control off: nothing run" "" "$(cat "$NLOG/cli" 2>/dev/null)"

reset
upd "$(cbq 1 act:shape:192.168.1.11:5000),$(cbq 2 act:unshape:192.168.1.11),$(cbq 3 act:wblock:192.168.1.11),$(cbq 4 act:wunblock:192.168.1.11),$(cbq 5 act:unlimit:192.168.1.11),$(cbq 6 act:unblock:192.168.1.11)"
bot > /dev/null
assert_eq "actions: each verb's command" \
    "$(printf '%s\n' 'shape add 192.168.1.11 5000 tg' 'shape remove 192.168.1.11' 'macfilter-add 192.168.1.11' \
        'macfilter-remove 192.168.1.11' 'ratelimit 192.168.1.11 0 tg' 'unblock 192.168.1.11 tg')" \
    "$(sed 's/ via=.*//' "$NLOG/cli")"

# ── router, blocked, alerts, reboot, kick, rename, custom speeds ─────────────
printf '#!/bin/sh\necho reboot >> "$NLOG/order"\n' > "$MOCKBIN/reboot"
cat > "$MOCKBIN/df" <<'MOCK'
#!/bin/sh
printf 'Filesystem           1K-blocks      Used Available Use%% Mounted on\n/dev/a-very-long-device-name\n                         10240      6144      4096  60%% /overlay\n'
MOCK
chmod +x "$MOCKBIN/reboot" "$MOCKBIN/df"
sent() { req sendMessage | jq -r .text; }
buttons() { jq -r '.reply_markup.inline_keyboard[]?[]?.callback_data'; }

# The command list goes out once, to the configured chat only.
reset
upd "" ""
bot > /dev/null
assert_eq "command list: registered once" 1 "$(req setMyCommands | wc -l | tr -d ' ')"
assert_eq "command list: this chat, reboot included" '{"type":"chat","chat_id":"4242"} devices status blocked router usage groups alerts reboot help' \
    "$(req setMyCommands | jq -r '"\(.scope | {type, chat_id} | tojson) \(.commands | map(.command) | join(" "))"')"
reset control_enabled=0
upd ""
bot > /dev/null
assert_eq "command list, control off: no reboot" false "$(req setMyCommands | jq '.commands | any(.command == "reboot")')"

reset
mkdir -p "$TCTL_ROOT/proc"
echo '93784.55 100.00' > "$TCTL_ROOT/proc/uptime"
echo '0.10 0.20 0.30 1/99 1234' > "$TCTL_ROOT/proc/loadavg"
printf 'MemTotal:         245760 kB\nMemFree:           10240 kB\nMemAvailable:     102400 kB\n' > "$TCTL_ROOT/proc/meminfo"
upd "$(msg 1 /router)"
bot > /dev/null
assert_eq "router: uptime, load, memory, flash" "<b>Router status</b>
Uptime: 1d 02:03
Load: 0.10 0.20 0.30
Memory: 100.0 MB free of 240.0 MB
Flash: 4.0 MB free of 10.0 MB
Internet: no uplink
Temperature: this router has no sensor" "$(sent)"
reset
echo '{"ok":true,"uplink":{"interface":"trm_wwan","device":"wlan0","ip":"10.1.2.3","wifi":{"ssid":"<Cafe> & co","signal":-61,"channel":6}},"travelmate":{"status":"connected (net ok/85)"},"temps":[{"name":"WiFi","celsius":52}]}' > "$NLOG/reply.router"
upd "$(msg 1 /router)"
bot > /dev/null
assert_eq "router: the WiFi uplink, Travelmate, temperature" "📶 Connected to: <b>&lt;Cafe&gt; &amp; co</b> (-61 dBm, channel 6)
Uplink address: 10.1.2.3
Travelmate: connected (net ok/85)
Temperature: WiFi 52 °C" "$(sent | tail -4)"

RULES='{"rules":[{"type":"block","target":"192.168.1.77","name":"<Old> TV","online":false},{"type":"wifi","target":"02:00:00:00:00:0a","name":"","online":null},{"type":"shape","target":"192.168.1.78","name":"no"}]}'
reset
echo "$RULES" > "$NLOG/reply.rules"
upd "$(msg 1 /blocked)" "$(cbq 2 act:lift:192.168.1.77),$(cbq 3 act:liftwifi:02000000000a)"
bot > /dev/null
assert_eq "blocked: offline devices, blocks only, escaped" "<b>Blocked: 2</b>
🚫 &lt;Old&gt; TV (192.168.1.77) offline
📵 ? (02:00:00:00:00:0a)" "$(sent)"
assert_eq "blocked: a button each" "act:lift:192.168.1.77
act:liftwifi:02000000000a" "$(req sendMessage | buttons)"
assert_eq "blocked: the presses lift them" "unblock 192.168.1.77 tg
macfilter-remove 02:00:00:00:00:0a" "$(sed 's/ via=.*//' "$NLOG/cli" | grep -v '^rules')"
reset control_enabled=0
echo "$RULES" > "$NLOG/reply.rules"
upd "$(msg 1 /blocked)"
bot > /dev/null
assert_eq "blocked, control off: no buttons" "" "$(req sendMessage | buttons)"
check_cb "lift injection" 'act:lift:1.1.1.1;id' 'invalid address'
check_cb "lift wifi, not a MAC" 'act:liftwifi:02000000000g' 'invalid address'

# Alerts: only the two device events change; the sender goes off, never empty.
sender() { printf "config notify_telegram 'notify_telegram'\n\toption enabled '%s'\n" "$1"; shift; for e in "$@"; do printf "\tlist events '%s'\n" "$e"; done; }
state() { uci -c "$TCTL_ROOT/etc/config" show trafficctl.notify_telegram | sed 's/.*notify_telegram[.=]//' | tail -n +2 | tr '\n' ' '; }
alerts() {   # alerts <text> <enabled> <event>...
    local t="$1"; shift
    reset
    sender "$@" >> "$TCTL_ROOT/etc/config/trafficctl"
    upd "$(msg 1 "$t")"
    bot > /dev/null
}
alerts '/alerts' 1 new_device
assert_contains "alerts: shows the mode" "Device alerts: <b>new devices</b>" "$(sent)"
assert_eq "alerts: a button per mode" 4 "$(req sendMessage | buttons | grep -c '^act:alerts:')"
alerts '/alerts all' 1 new_device block_applied
assert_eq "alerts all: other events stay" "enabled='1' events='block_applied' 'new_device' 'known_device' " "$(state)"
assert_eq "alerts: the config is 0600" 600 "$(stat -c %a "$TCTL_ROOT/etc/config/trafficctl")"
alerts '/alerts@my_bot off' 1 new_device block_applied
assert_eq "alerts off: other events stay" "enabled='1' events='block_applied' " "$(state)"
alerts '/alerts off' 1 new_device
assert_eq "alerts off, nothing left: the sender is off" "enabled='0' events='new_device' " "$(state)"
assert_contains "alerts off: says so" "<b>off</b>" "$(sent)"
alerts '/alerts known' 0 new_device block_applied
assert_eq "alerts known from off: nothing else starts" "enabled='1' events='known_device' " "$(state)"
alerts '/alerts bogus' 1 new_device
assert_contains "alerts: a bad mode is refused" "Usage: /alerts" "$(sent)"
assert_eq "alerts: a bad mode changes nothing" "enabled='1' events='new_device' " "$(state)"
reset control_enabled=0
sender 1 new_device >> "$TCTL_ROOT/etc/config/trafficctl"
upd "$(msg 1 '/alerts off'),$(cbq 2 act:alerts:off),$(msg 3 /reboot),$(cbq 4 "act:sysreboot:$(date +%s)")"
bot > /dev/null
assert_eq "control off: alerts unchanged" "enabled='1' events='new_device' " "$(state)"
assert_eq "control off: no reboot" "" "$(cat "$NLOG/order" 2>/dev/null)"

# Reboot: only for the login password, which goes to the CLI on stdin, is
# deleted from the chat and is asked for again when it is wrong.
printf '#!/bin/sh\nif [ "$1" = router ] && [ "$2" = check-password ]; then\n    p=$(cat); echo "$*" >> "$NLOG/checks"\n    [ -f "$NLOG/reply.pw" ] && { cat "$NLOG/reply.pw"; exit; }\n    [ "$p" = "/s3 cret\047x " ] && echo \047{"ok":true}\047 || echo \047{"ok":false,"reason":"wrong"}\047\n    exit\nfi\nexec "$0.stub" "$@"\n' > "$UC_TMP/cli-pw"
mv "$TCTL_ROOT/usr/sbin/trafficctl" "$TCTL_ROOT/usr/sbin/trafficctl.stub"
cp "$UC_TMP/cli-pw" "$TCTL_ROOT/usr/sbin/trafficctl"; chmod +x "$TCTL_ROOT/usr/sbin/trafficctl"
PW="/s3 cret'x "
rmsg() { msg "$1" "$2" | jq -c '.message.reply_to_message = {message_id: 4}'; }
order() { cat "$NLOG/order" 2>/dev/null; }
reset
upd "$(msg 1 /reboot)"
bot > /dev/null
assert_eq "reboot: only asks, with a forced reply" " true" "$(order) $(req sendMessage | jq .reply_markup.force_reply)"
reset
upd "$(msg 1 /reboot),$(msg 2 a),$(msg 3 b),$(msg 4 c),$(msg 5 d),$(rmsg 6 "$PW")" ""
bot > /dev/null
assert_eq "reboot: wrong ones asked again, then the right one, once" "reboot 5" "$(order) $(wc -l < "$NLOG/checks" | tr -d ' ')"
assert_eq "reboot: every password message is deleted" 5 "$(req deleteMessage | wc -l | tr -d ' ')"
assert_eq "reboot: each wrong one asks again" 4 "$(sent | grep -c 'Wrong password')"
assert_eq "reboot: the message is confirmed first" '7 0' "$(req getUpdates | sed -n 2p | jq -r '"\(.offset) \(.timeout)"')"
assert_eq "reboot: the password is in no argument, log or message" "" "$(grep -rlF 's3 cret' "$NLOG" "$TCTL_ROOT/tmp" | grep -v '/updates$')"
reset
upd "$(msg 1 /reboot),$(rmsg 2 "$PW")"
echo '{"ok":false}' >> "$NLOG/updates"
bot > /dev/null
assert_eq "reboot: not without the confirmation" "" "$(order)"
reset
upd "$(msg 1 /reboot),$(msg 2 x),$(rmsg 3 /cancel),$(rmsg 4 "$PW"),$(msg 5 /reboot),$(msg 6 /help),$(rmsg 7 "$PW")"
bot > /dev/null
assert_eq "reboot: /cancel and other commands drop the question" "" "$(order)"
reset
upd "$(rmsg 1 "$PW"),$(cbq 2 "act:sysreboot:$(date +%s)")"
bot > /dev/null
assert_eq "reboot: no question, or a button of an older bot: nothing" "" "$(order)"
for r in '{"ok":false,"reason":"unset"}|no login password' '|could not be checked'; do
    reset
    printf '%s' "${r%%|*}" > "$NLOG/reply.pw"
    upd "$(msg 1 /reboot),$(msg 2 "")$(msg 3 pw)"
    sed -i 's/}}{/}},{/g' "$NLOG/updates"
    bot > /dev/null
    assert_eq "reboot: ${r#*|}" " 1" "$(order) $(sent | grep -c "${r#*|}")"
done
mv "$TCTL_ROOT/usr/sbin/trafficctl.stub" "$TCTL_ROOT/usr/sbin/trafficctl"

# Custom speeds and names: a question, then the next plain message.
reset
upd "$(cbq 1 act:asklimit:192.168.1.10),$(msg 2 'fast'),$(msg 3 '10 2.5'),$(msg 4 '7')"
bot > /dev/null
assert_eq "custom limit: Mbit/s down and up, once" "ratelimit 192.168.1.10 10000 tg  2500" "$(sed 's/ via=.*//' "$NLOG/cli")"
assert_eq "custom limit: asks with a forced reply" true "$(req sendMessage | sed -n 1p | jq .reply_markup.force_reply)"
assert_contains "custom limit: a bad speed asks again" "Not a speed" "$(sent)"
reset
upd "$(cbq 1 act:askshape:192.168.1.10),$(msg 2 '8'),$(cbq 3 act:rename:192.168.1.10),$(msg 4 "Bob's TV; reboot"),$(cbq 5 act:rename:192.168.1.10),$(msg 6 '-')"
bot > /dev/null
assert_eq "custom shape, rename, clear the name" "shape add 192.168.1.10 8000 tg 8000
names set 192.168.1.10 Bob's TV; reboot
names remove 192.168.1.10" "$(sed 's/ via=.*//' "$NLOG/cli")"
reset
upd "$(cbq 1 act:rename:192.168.1.10),$(msg 2 /cancel),$(msg 3 Bob)"
bot > /dev/null
assert_eq "rename: a command drops the question" "" "$(cat "$NLOG/cli" 2>/dev/null)"
cat > "$UC_TMP/speed.uc" <<'UC'
import { speed } from 'trafficctl.telegram';
for (let s in [ '10 5', '2,5', '0.001', '100000', '010', '0', '-1', '1e3', '100001', '1 2 3', '', '1.2345', '1;id' ])
	print(sprintf('%J ', speed(s)));
UC
assert_eq "speed: what is taken and what is not" \
    "[10000,5000][2500,null][1,null][100000000,null]nullnullnullnullnullnullnullnullnull" \
    "$("$UCODE" -S -L "$UC_LIB" -L "$UC_LIB_TG" "$UC_TMP/speed.uc" | tr -d ' ')"

# Kick: the AP that has the client, no ban.
unset TCTL_UBUS_SOCKET
mkdir -p "$UC_TMP/ubus"
echo '{"clients":{"02:00:00:00:00:0b":{"assoc":true}}}' > "$UC_TMP/ubus/hostapd.phy0-ap0@get_clients.json"
echo '{"clients":{}}' > "$UC_TMP/ubus/hostapd.phy1-ap0@get_clients.json"
for a in phy0-ap0 phy1-ap0; do echo '{}' > "$UC_TMP/ubus/hostapd.$a@del_client.json"; done
ubus_start "$UC_TMP/ubus" "$UC_TMP/ubus.log"
printf '#!/bin/sh\nexec "%s" -s "%s" "$@"\n' "$(command -v ubus)" "$TCTL_UBUS_SOCKET" > "$UC_TMP/ubus-cli"
chmod +x "$UC_TMP/ubus-cli"; mv "$UC_TMP/ubus-cli" "$MOCKBIN/ubus"
reset
printf '[{"ip":"192.168.1.10","mac":"02:00:00:00:00:0b","conn_type":"5G"},{"ip":"192.168.1.11","mac":"02:00:00:00:00:0c","conn_type":"lan1"}]\n' > "$NLOG/summary"
upd "$(cbq 1 act:kick:192.168.1.10),$(cbq 2 act:kick:192.168.1.11)"
# In-process ubus calls left the bot deaf to SIGTERM on 25.12.
assert_eq "kick: the bot still stops on SIGTERM" 143 "$(bot)"
assert_eq "kick: says what happened" "192.168.1.10 disconnected from WiFi; it may reconnect
192.168.1.11 is not connected to this router's WiFi" "$(req answerCallbackQuery | jq -r .text)"
assert_eq "kick: one call, no ban" 'hostapd.phy0-ap0 0' \
    "$(grep ' del_client ' "$UC_TMP/ubus.log" | sed 's/^\([^ ]*\) del_client \(.*\)/\2 \1/' | sed 's/.*"ban_time": *\([0-9]*\).* \(hostapd.*\)$/\2 \1/')"
ubus_stop
export TCTL_UBUS_SOCKET="$UC_TMP/no-ubus.sock"

# Groups: the current one is ticked, a press runs the CLI.
reset
printf "config groups 'groups'\n\tlist gold '02:00:00:00:00:0b'\n\tlist platinum '02:00:00:00:00:0D'\n" >> "$TCTL_ROOT/etc/config/trafficctl"
printf '[{"ip":"192.168.1.10","mac":"02:00:00:00:00:0B"},{"ip":"192.168.1.11","mac":"02:00:00:00:00:0c"},{"ip":"192.168.1.12"},{"ip":"192.168.1.13","mac":"02:00:00:00:00:0d"}]\n' > "$NLOG/summary"
upd "$(for i in 10 11 12 13; do printf '%s,' "$(cbq $i act:menu:192.168.1.$i)"; done)$(cbq 20 act:platinum:192.168.1.11),$(cbq 21 act:silver:192.168.1.10)"
bot > /dev/null
assert_eq "group buttons: the current one ticked, none without a MAC" "✅ 🥇 Gold
✅ 🥈 Silver
✅ 💎 Platinum" "$(req editMessageText | head -4 | jq -r '.reply_markup.inline_keyboard[][] | select(.text | startswith("✅")) | .text')"
assert_eq "group buttons: the commands" "group set platinum 192.168.1.11
group set silver 192.168.1.10" "$(sed 's/ via=.*//' "$NLOG/cli")"

# /groups: limits, members, whether it works, and the questions.
GST='{"ok":true,"active":"upload","reason":"needs <x>","link":{"device":"wlan0","down":36000,"up":18000},"groups":[{"group":"platinum","down":0,"up":0,"devices":[{"mac":"02:00:00:00:00:0b","ip":"","name":""}]},{"group":"gold","down":30500,"up":0,"devices":[{"mac":"02:00:00:00:00:99","ip":"192.168.1.99","name":"old"}]},{"group":"silver","down":20000,"up":5000,"devices":[]}]}'
reset
echo "$GST" > "$NLOG/reply.group"
printf '[{"ip":"192.168.1.10","name":"<PC>","mac":"02:00:00:00:00:0B"},{"ip":"192.168.1.11","name":"tv","mac":"02:00:00:00:00:0c"},{"ip":"192.168.1.12"}]\n' > "$NLOG/summary"
upd "$(msg 1 /groups),$(cbq 3 act:tosilver:020000000099),$(cbq 5 act:tosilver:zz)"
bot > /dev/null
assert_eq "groups: limits, devices, state" "<b>Device groups</b>

<b>💎 Platinum</b>: no limit, goes first
• &lt;PC&gt; (192.168.1.10)

<b>🥇 Gold</b>: ↓ 30.5 ↑ no limit Mbit/s, shared by its devices
• old (192.168.1.99), not active now

<b>🥈 Silver</b>: ↓ 20 ↑ 5 Mbit/s, shared by every other device

🌐 Uplink: wlan0 ↓ 36 ↑ 18 Mbit/s
⚠️ Only upload works: needs &lt;x&gt;" "$(sent)"
assert_eq "groups: the buttons" "🌐 Set uplink speed|act:askgroup:link
🥇 Gold limit|act:askgroup:gold
🥈 Silver limit|act:askgroup:silver
💎 PC 192.168.1.10|act:menu:192.168.1.10
🥈 tv 192.168.1.11|act:menu:192.168.1.11
🥈 To Silver: old 192.168.1.99|act:tosilver:020000000099" "$(req sendMessage | jq -r '.reply_markup.inline_keyboard[][] | "\(.text)|\(.callback_data)"')"
assert_eq "groups: an offline device back to Silver" "group set silver 02:00:00:00:00:99" "$(sed 's/ via=.*//' "$NLOG/cli" | grep -v status)"
reset
echo "$GST" > "$NLOG/reply.group"
upd "$(cbq 1 act:askgroup:silver),$(msg 2 '20 5'),$(cbq 3 act:askgroup:gold),$(msg 4 0),$(cbq 5 act:askgroup:link),$(msg 6 0),$(msg 7 '36,5'),$(cbq 8 act:askgroup:bogus),$(msg 9 5)"
bot > /dev/null
assert_eq "groups: the limits and the uplink; no uplink of 0" "group limit silver 20000 5000
group limit gold 0 0
group link 36500 36500" "$(sed 's/ via=.*//' "$NLOG/cli" | grep -v status)"
reset control_enabled=0
echo "$GST" > "$NLOG/reply.group"
upd "$(msg 1 /groups),$(cbq 2 act:gold:192.168.1.10),$(cbq 3 act:askgroup:link),$(msg 4 5)"
bot > /dev/null
assert_eq "groups, control off: shown only" "0 0" "$(req sendMessage | buttons | wc -l | tr -d ' ') $(grep -vc status "$NLOG/cli")"

# /usage: the real history commands on a store with two periods.
hist() {   # hist <enabled>
    reset
    mv "$TCTL_ROOT/usr/sbin/trafficctl" "$UC_TMP/stub"
    # $1 to $3 only: the store is written here, not flushed.
    printf '#!/bin/sh\necho "$*" >> "$NLOG/cli"\n[ "$2" = flush ] && exit\nexec "%s" -S -L "%s" "%s" "$@"\n' "$UCODE" "$UC_LIB" "$UC_REPO/trafficctl/files/usr/sbin/trafficctl" > "$TCTL_ROOT/usr/sbin/trafficctl"
    chmod +x "$TCTL_ROOT/usr/sbin/trafficctl"
    printf "config history 'history'\n\toption enabled '%s'\n\toption period 'month'\n" "$1" >> "$TCTL_ROOT/etc/config/trafficctl"
    mkdir -p "$TCTL_ROOT/etc/trafficctl/history"
    M=$(date +%Y-%m)
    printf '# trafficctl-history 1\nmac:02:00:00:00:00:0b\t02:00:00:00:00:0b\t192.168.1.10\t<PC>\t1500000\t250000\t0\t0\t1\t2\tfalse\nip:192.168.1.11\t-\t192.168.1.11\t-\t2340000000\t5000\t0\t0\t1\t2\tfalse\n' > "$TCTL_ROOT/etc/trafficctl/history/$M.tsv"
    printf '# trafficctl-history 1\nip:192.168.1.11\t-\t192.168.1.11\ttv\t7000\t5000\t0\t0\t1\t2\ttrue\n' > "$TCTL_ROOT/etc/trafficctl/history/2020-01.tsv"
}
hist 1
upd "$(msg 1 /usage),$(cbq 2 act:usage:2020-01),$(msg 3 '/usage ../../x')"
bot > /dev/null
assert_eq "usage: the current period, the biggest first" "<b>Usage $M</b>
192.168.1.11: ↓ 2.34 GB  ↑ 5 KB
&lt;PC&gt;: ↓ 1.5 MB  ↑ 250 KB" "$(sent | head -3)"
assert_contains "usage: the sum" "<b>Total: ↓ 2.34 GB  ↑ 255 KB</b>" "$(sent)"
assert_eq "usage: a button for the other period" act:usage:2020-01 "$(req sendMessage | buttons)"
assert_contains "usage: the other period" "tv: ↓ 7 KB  ↑ 5 KB" "$(req editMessageText | jq -r .text)"
assert_contains "usage: says when it is a lower bound" "real figures are higher" "$(req editMessageText | jq -r .text)"
assert_eq "usage: flushed for the current period only" 1 "$(grep -c '^history flush' "$NLOG/cli")"
assert_contains "usage: a bad period is refused" "or a period such as" "$(sent)"
assert_eq "usage: a bad period reaches no command" "" "$(grep -F '..' "$NLOG/cli")"
mv "$UC_TMP/stub" "$TCTL_ROOT/usr/sbin/trafficctl"
hist 0
upd "$(msg 1 /usage)"
bot > /dev/null
assert_contains "usage: not recorded" "Switch it on in LuCI" "$(sent)"
mv "$UC_TMP/stub" "$TCTL_ROOT/usr/sbin/trafficctl"

# ── the CLI and the init script ───────────────────────────────────────────
reset
OUT=$(tctl telegram); RC=$?
assert_eq "trafficctl telegram without the package" '{"ok":false,"msg":"trafficctl-telegram is not installed"}' "$OUT"
assert_eq "trafficctl telegram without the package: exit 1" 1 "$RC"
mkdir -p "$TCTL_ROOT/usr/libexec/trafficctl"
printf '#!/bin/sh\necho "bot $*"\nexit 3\n' > "$TCTL_ROOT/usr/libexec/trafficctl/trafficctl-telegram.uc"
chmod +x "$TCTL_ROOT/usr/libexec/trafficctl/trafficctl-telegram.uc"
OUT=$(tctl telegram x y); RC=$?
assert_eq "trafficctl telegram runs the bot" "bot x y" "$OUT"
assert_eq "trafficctl telegram: the bot's exit status" 3 "$RC"
assert_contains "init script runs the bot itself" "procd_set_param command /usr/libexec/trafficctl/trafficctl-telegram.uc" \
    "$(cat "$FILES/etc/init.d/trafficctl-telegram")"
assert_eq "entry: executable" yes "$([ -x "$ENTRY" ] && echo yes)"

summary
