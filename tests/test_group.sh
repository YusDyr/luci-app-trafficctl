#!/bin/bash
# Device groups (trafficctl.group): the marking rules, what is saved, SQM's
# settings, and that groups without effect are never reported as working. The
# SQM script is run with tc recorded; the queueing itself needs a kernel.

# shellcheck source=tests/lib/ucode.sh
. "$(dirname "$0")/lib/ucode.sh"
# shellcheck source=tests/lib/assert.sh
. "$(dirname "$0")/lib/assert.sh"

export TCTL_ROOT="$UC_TMP/root" T="$UC_TMP/t"
B="$UC_TMP/bin"
mkdir -p "$B" "$UC_TMP/ubus"
uplink() {   # uplink <device>, '' for none
    echo "{\"interface\":[{\"interface\":\"lan\",\"up\":true,\"l3_device\":\"br-lan\",\"ipv4-address\":[{\"address\":\"192.168.1.1\",\"mask\":24}]}${1:+,{\"interface\":\"wwan\",\"up\":true,\"l3_device\":\"$1\",\"route\":[{\"target\":\"0.0.0.0\",\"mask\":0\}]\}}]}" \
        > "$UC_TMP/ubus/network.interface@dump.json"
}
uplink wlan0
ubus_start "$UC_TMP/ubus"
cat > "$B/nft" <<'M'
#!/bin/sh
if [ "$1" = -f ]; then cat > "$T/ruleset"; [ ! -f "$T/nft.fail" ]; exit; fi
[ "$1" = list ] && [ -f "$T/ruleset" ]
M
cat > "$B/tc" <<'M'
#!/bin/sh
case "$1 $2" in 'class show') cat "$T/class.$4" 2>/dev/null ;; 'filter show') cat "$T/filter" 2>/dev/null ;; esac
M
cat > "$B/ip" <<'M'
#!/bin/sh
case "$*" in
*route*) echo '192.168.1.0/24 dev br-lan proto kernel scope link src 192.168.1.1'; echo '10.5.0.0/24 via 192.168.1.9 dev br-lan' ;;
*neigh*) echo '192.168.1.10 dev br-lan lladdr 02:00:00:00:00:0A REACHABLE'; echo '192.168.1.9 dev br-lan lladdr 02:00:00:00:00:09 REACHABLE' ;;
*addr*) echo '3: br-lan inet 192.168.1.1/24 brd 192.168.1.255 scope global br-lan' ;;
esac
M
printf '#!/bin/sh\n' > "$B/logger"
chmod +x "$B"/*
export PATH="$B:$PATH"
A=02:00:00:00:00:0a

fresh() {   # fresh [enabled] [script] [interface]
    rm -rf "$T" "$TCTL_ROOT"
    mkdir -p "$T" "$TCTL_ROOT/etc/config" "$TCTL_ROOT/etc/init.d" "$TCTL_ROOT/tmp/.uci" "$TCTL_ROOT/usr/lib/sqm"
    printf "config trafficctl 'main'\n" > "$TCTL_ROOT/etc/config/trafficctl"
    printf "config interface 'lan'\n\toption device 'br-lan'\n" > "$TCTL_ROOT/etc/config/network"
    printf "config zone\n\toption name 'lan'\n\tlist network 'lan'\n" > "$TCTL_ROOT/etc/config/firewall"
    printf "config queue 'eth1'\n\toption enabled '%s'\n\toption script '%s'\n\toption interface '%s'\n\toption overhead '44'\n" \
        "${1:-0}" "${2:-piece_of_cake.qos}" "${3:-eth1}" > "$TCTL_ROOT/etc/config/sqm"
    : > "$TCTL_ROOT/usr/lib/sqm/run.sh"
    printf '#!/bin/sh\necho "$1" >> "$T/sqm"\n' > "$TCTL_ROOT/etc/init.d/sqm"
    chmod +x "$TCTL_ROOT/etc/init.d/sqm"
}
running() {   # the kernel state of a working setup
    echo 'class htb 1:13 parent 1:1 leaf 13: prio 0 rate 1Mbit' | tee "$T/class.wlan0" > "$T/class.ifb4wlan0"
    echo 'action order 1: ctinfo cpmark 0x30000000 continue' > "$T/filter"
}
get() { uci -q -c "$TCTL_ROOT/etc/config" get "$1"; }
msg() { jq -r .msg; }
marks() { grep -oE '^iif.*ether saddr \{[^}]*\}|or 0x[123]0000000 meta' "$T/ruleset" | sed 's/.*saddr //; s/ meta//' | tr '\n' ' '; }

fresh
assert_eq "no uplink speed: saved, said not to work" \
    "192.168.1.10 is in Gold, but the groups are NOT working yet: the uplink speed is not set yet" "$(tctl group set gold 192.168.1.10 | msg)"
assert_eq "set: the MAC is saved, not the address" "$A" "$(get trafficctl.groups.gold)"
assert_eq "set: the config is 0600" 600 "$(stat -c %a "$TCTL_ROOT/etc/config/trafficctl")"
assert_eq "rules: gold, then everybody else is silver" "{ $A } or 0x20000000 or 0x10000000 " "$(marks)"
tctl group set platinum "$A" > /dev/null
assert_eq "set: out of the old group" "/$A" "$(get trafficctl.groups.gold)/$(get trafficctl.groups.platinum)"
tctl group set gold 02:00:00:00:00:0b > /dev/null
assert_eq "rules: platinum, gold, silver" "{ $A } or 0x30000000 { 02:00:00:00:00:0b } or 0x20000000 or 0x10000000 " "$(marks)"
assert_eq "status of a device" "platinum $A" "$(tctl group status 192.168.1.10 | jq -r '"\(.group) \(.mac)"')"
assert_eq "status: a new device is in silver" silver "$(tctl group status 02:00:00:00:00:77 | jq -r .group)"
echo "1 $A 192.168.1.10 pc *" > "$TCTL_ROOT/tmp/dhcp.leases"
assert_eq "status: the groups" '[["platinum",[{"mac":"02:00:00:00:00:0a","ip":"192.168.1.10","name":"pc"}]],["gold",[{"mac":"02:00:00:00:00:0b","ip":"","name":""}]],["silver",[]]]' \
    "$(tctl group status | jq -c '[.groups[] | [.group, .devices]]')"
tctl group set silver 192.168.1.10 > /dev/null; tctl group set silver 02:00:00:00:00:0b > /dev/null
assert_eq "silver: in no list" "/ or 0x10000000 " "$(get trafficctl.groups.gold)$(get trafficctl.groups.platinum)/ $(marks)"

# Limits: kbit/s, SQM restarted only when it is ours.
fresh
assert_contains "limit: what it means" "Silver: 20 Mbit/s down, 2.5 Mbit/s up, for all its devices together" "$(tctl group limit silver 20000 2500 | msg)"
assert_eq "limit: saved, SQM left alone" "20000 2500 " "$(get trafficctl.groups.silver_down) $(get trafficctl.groups.silver_up) $(cat "$T/sqm" 2>/dev/null)"
fresh 1 trafficctl_groups.qos wlan0
assert_contains "limit: one number is both, 0 is none" "Gold: no limit down, no limit up" "$(tctl group limit gold 0 | msg)"
assert_eq "limit: SQM restarted" restart "$(cat "$T/sqm")"
for a in 'silver 63' 'silver -1' 'silver 1e3' 'silver' 'gold 10000001' 'gold 1000 x' 'platinum 1000' 'bronze 1000'; do
    fresh
    # shellcheck disable=SC2086 # the arguments
    assert_eq "limit refused: $a" "false " "$(tctl group limit $a | jq -r .ok) $(get trafficctl.groups)"
done

# The uplink: SQM set up on the interface in use.
fresh
OUT=$(tctl group link 36000 18000)
assert_eq "link: SQM's unused queue is taken" "wlan0 36000 18000 trafficctl_groups.qos cake 1 44" \
    "$(for o in interface download upload script qdisc enabled overhead; do get sqm.eth1.$o; done | tr '\n' ' ' | sed 's/ $//')"
assert_eq "link: enabled at boot and restarted" "enable restart" "$(tr '\n' ' ' < "$T/sqm" | sed 's/ $//')"
assert_contains "link: SQM did not come up: said" "NOT working yet: the marking rules" "$(printf '%s' "$OUT" | msg)"
fresh 1 piece_of_cake.qos eth9
tctl group link 36000 > /dev/null
assert_eq "link: a queue in use elsewhere is left alone" "eth9 piece_of_cake.qos wlan0 36000" \
    "$(get sqm.eth1.interface) $(get sqm.eth1.script) $(get sqm.trafficctl.interface) $(get sqm.trafficctl.upload)"
uplink ''
fresh
assert_eq "link: no uplink" "there is no uplink now" "$(tctl group link 1000 | msg)"
uplink wlan0
assert_eq "link: 0 refused" false "$(tctl group link 0 | jq -r .ok)"

# Working or not is read from the kernel.
fresh 1 trafficctl_groups.qos wlan0
tctl group load > /dev/null; running
act() { tctl group status | jq -r '"\(.active): \(.reason)"'; }
assert_eq "all there: both ways" "both: " "$(act)"
assert_eq "all there: a plain message" "$A is in Gold" "$(tctl group set gold $A | msg)"
: > "$T/filter"; assert_contains "no ctinfo: upload only" "upload: download needs kmod-sched-ctinfo" "$(act)"
running; rm "$T/class.wlan0"; assert_contains "no upload tree" "download: " "$(act)"
rm "$T"/class.*; assert_contains "SQM not running" "none: SQM is not running on wlan0" "$(act)"
running; rm "$T/ruleset"; assert_contains "rules gone" "none: the marking rules" "$(act)"
tctl group load > /dev/null; uplink wlan1
assert_contains "the repeater moved to another radio" "none: the uplink is now wlan1, not wlan0" "$(act)"
uplink wlan0
rm "$TCTL_ROOT/usr/lib/sqm/run.sh"; assert_contains "no sqm-scripts" "none: sqm-scripts is not installed" "$(act)"

for a in '1.2.3.4;id' 'zz:00:00:00:00:01' '192.168.1.99' '192.168.1.9' ''; do
    fresh
    assert_eq "refused, nothing saved: '$a'" "false " "$(tctl group set gold "$a" | jq -r .ok) $(get trafficctl.groups)"
done
fresh; : > "$T/nft.fail"
assert_eq "nft refuses: not ok" false "$(tctl group set gold $A | jq -r .ok)"

# The SQM script's tree: rates within the uplink, a twentieth kept for each.
fresh
printf "config groups 'groups'\n\toption silver_down '20000'\n\toption gold_down '99000'\n\toption silver_up 'x'\n" >> "$TCTL_ROOT/etc/config/trafficctl"
sed -n '/^TCTL_MASK/,/^egress/p' "$UC_REPO/trafficctl/files/usr/lib/sqm/trafficctl_groups.qos" | sed '$d' > "$UC_TMP/tree.sh"
tree() {   # tree <kbit> <down|up>
    TCTL_CFG="$TCTL_ROOT/etc/config" sh -c 'uci() { command uci -c "$TCTL_CFG" "$@"; }; get_htb_burst() { :; }; get_stab_string() { :; }
        rec() { echo "$*"; }; TC=rec; . "$1"; tctl_tree dev0 "$2" "$3" host' _ "$UC_TMP/tree.sh" "$1" "$2" |
        sed -n 's/.*classid 1:\([0-9]*\) htb rate \([0-9]*\)kbit ceil \([0-9]*\)kbit\( prio [0-9]\)*.*/\1 \2 \3\4/p'
}
assert_eq "tree: the limits as ceilings" "1 36000 36000
13 30600 36000 prio 0
10 1800 36000 prio 1
12 1800 36000 prio 2
11 1800 20000 prio 3" "$(tree 36000 down)"
assert_eq "tree: a bad limit is none" "11 900 18000 prio 3" "$(tree 18000 up | tail -1)"
printf "\toption gold_up '64'\n" >> "$TCTL_ROOT/etc/config/trafficctl"
assert_eq "tree: a limit under the kept share" "12 64 64 prio 2" "$(tree 18000 up | sed -n 4p)"

summary
