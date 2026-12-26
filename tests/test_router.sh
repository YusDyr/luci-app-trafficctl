#!/bin/bash
# `trafficctl router` (trafficctl.router): the uplink of a repeater, what
# Travelmate reports, the temperature sensors, the login password check.

# shellcheck source=tests/lib/ucode.sh
. "$(dirname "$0")/lib/ucode.sh"
# shellcheck source=tests/lib/assert.sh
. "$(dirname "$0")/lib/assert.sh"

export TCTL_ROOT="$UC_TMP/root"
U="$UC_TMP/ubus"
mkdir -p "$U" "$TCTL_ROOT/etc/config" "$TCTL_ROOT/tmp/.uci"
WWAN='{"interface":"trm_wwan","up":true,"l3_device":"wlan0","uptime":7,"metric":100,"route":[{"target":"0.0.0.0","mask":0}],"ipv4-address":[{"address":"10.1.2.3","mask":24}]}'
VPN='{"interface":"vpn","up":true,"l3_device":"wg0","metric":0,"route":[{"target":"0.0.0.0","mask":0}]}'
LAN='{"interface":"lan","up":true,"l3_device":"br-lan","route":[]}'
ifs() { local IFS=,; echo "{\"interface\":[$*]}" > "$U/network.interface@dump.json"; }
ifs "$LAN" "$VPN" "$WWAN"
echo '{"radio0":{"interfaces":[{"ifname":"wlan0-1","config":{"mode":"ap","ssid":"Mine"}},{"ifname":"wlan0","config":{"mode":"sta","ssid":"Cafe"}}]},"radio1":{"interfaces":[]}}' > "$U/network.wireless@status.json"
echo '{"ssid":"Cafe/2nd","bssid":"02:00:00:00:00:01","signal":-61,"channel":6}' > "$U/iwinfo@info.json"
echo '{"ubus_rpc_session":"abc"}' > "$U/session@login.json"
echo '{}' > "$U/session@destroy.json"
ubus_start "$U" "$UC_TMP/ubus.log"
r() { tctl router "$@" | jq -c "${Q:-.}"; }

assert_eq "no Travelmate: null" null "$(Q=.travelmate r)"
assert_eq "no Travelmate: the default route with the lowest metric" '["vpn","wg0",null]' "$(Q='.uplink|[.interface,.device,.wifi]' r)"
printf "config travelmate 'global'\n\toption trm_enabled '1'\n\toption trm_iface 'trm_wwan'\n" > "$TCTL_ROOT/etc/config/travelmate"
assert_eq "Travelmate without a status yet" '{"status":"","last_run":""}' "$(Q=.travelmate r)"
echo '{"data":{"travelmate_status":"connected (net ok/85)","station_id":"radio0/Cafe/2nd/-","last_run":"2026.12.26-10:00:00"}}' > "$TCTL_ROOT/tmp/trm_runtime.json"
assert_eq "Travelmate: its status" '{"status":"connected (net ok/85)","last_run":"2026.12.26-10:00:00"}' "$(Q=.travelmate r)"
assert_eq "repeater: its WiFi network, not the VPN on top" \
    '{"interface":"trm_wwan","device":"wlan0","ip":"10.1.2.3","uptime":7,"wifi":{"ssid":"Cafe/2nd","bssid":"02:00:00:00:00:01","signal":-61,"channel":6}}' "$(Q=.uplink r)"
echo 'garbage{' > "$TCTL_ROOT/tmp/trm_runtime.json"
assert_eq "Travelmate: a half written file" '""' "$(Q=.travelmate.status r)"
ifs "$LAN" "${WWAN/true/false}"
assert_eq "nothing up: no uplink" null "$(Q=.uplink r)"

assert_eq "no sensor: an empty list" '[]' "$(Q=.temps r)"
s() { mkdir -p "$TCTL_ROOT/sys/class/$(dirname "$1")"; echo "$2" > "$TCTL_ROOT/sys/class/$1"; }
s thermal/thermal_zone0/type cpu-thermal; s thermal/thermal_zone0/temp 48600
s thermal/cooling_device0/type fan
s hwmon/hwmon0/name cpu_thermal; s hwmon/hwmon0/temp1_input 48600
s hwmon/hwmon1/name ath10k_hwmon; s hwmon/hwmon1/temp1_input 52000
s hwmon/hwmon2/name board; s hwmon/hwmon2/temp1_input 0; s hwmon/hwmon2/temp2_input 255000; s hwmon/hwmon2/temp3_input x
assert_eq "sensors: each once, nonsense left out" '[{"name":"cpu-thermal","celsius":49},{"name":"WiFi","celsius":52}]' "$(Q=.temps r)"

pw() { printf '%s' "$1" | tctl router check-password | jq -r '"\(.ok) \(.reason)"'; }
shadow() { echo "root:$1:19000:0:99999:7:::" > "$TCTL_ROOT/etc/shadow"; }
logins() { grep -c '^session login' "$UC_TMP/ubus.log"; }
assert_eq "password: no shadow file" "false unset" "$(pw x)"
for h in '' '*' '!' x; do shadow "$h"; assert_eq "password: none set ('$h')" "false unset" "$(pw x)"; done
shadow '$1$abc$def'
assert_eq "password: an empty answer" "false wrong" "$(pw '')"
assert_eq "password: none of these reached rpcd" 0 "$(logins)"
assert_eq "password: accepted" "true null" "$(pw " a'b\"c ")"
assert_eq "password: rpcd gets it unchanged, for root" "{\"username\":\"root\",\"password\":\" a'b\\\"c \",\"timeout\":5}" \
    "$(grep '^session login' "$UC_TMP/ubus.log" | cut -d' ' -f3- | jq -c '{username,password,timeout}')"
assert_eq "password: the session is closed" 1 "$(grep -c '^session destroy.*abc' "$UC_TMP/ubus.log")"
echo '{}' > "$U/session@login.json"
assert_eq "password: refused" "false wrong" "$(pw y)"
assert_eq "usage" false "$(Q=.ok r bogus)"

summary
