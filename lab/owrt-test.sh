#!/bin/sh
# Package test on the dev board (Orange Pi, arm64 Debian + docker):
# ImmortalWrt 25.12.1 armsr-armv8 rootfs with procd/fw4/netifd in a privileged container,
#   wan = eth0 on docker network tsl-owrt (10.77.0.2, NATed by the board)
#   lan = eth1 (veth) 10.33.0.1/24 <-> netns tsl-lanD (10.33.0.10)
# Installs dist/tsrsd-*-aarch64_generic.apk, configures it via UCI and checks it.
#
#   ./owrt-test.sh up <apk> <ca.pem> <authkey-file> <control-url>
#   ./owrt-test.sh test
#   ./owrt-test.sh down
set -u
export LC_ALL=C
C=tsl-owrt
IMG=immortalwrt/rootfs:armsr-armv8-openwrt-25.12.1
X() { docker exec $C sh -c "$*"; }
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS  $*"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL  $*"; }

down() {
  docker rm -f $C >/dev/null 2>&1
  ip netns del tsl-lanD 2>/dev/null
  ip link del tsl-d0 2>/dev/null
  docker network rm tsl-owrt >/dev/null 2>&1
  true
}

up() {
  apk=$1; ca=$2; keyf=$3; ctrl=$4
  down
  docker network create --subnet 10.77.0.0/24 tsl-owrt >/dev/null
  docker create --name $C --hostname owrt --privileged --platform linux/amd64 \
    --network tsl-owrt --ip 10.77.0.2 $IMG /sbin/init >/dev/null
  cat > /tmp/tsl-owrt-network <<'EOF'
config interface 'loopback'
	option device 'lo'
	option proto 'static'
	option ipaddr '127.0.0.1'
	option netmask '255.0.0.0'

config interface 'wan'
	option device 'eth0'
	option proto 'static'
	option ipaddr '10.77.0.2'
	option netmask '255.255.255.0'
	option gateway '10.77.0.1'
	list dns '223.5.5.5'

config interface 'lan'
	option device 'eth1'
	option proto 'static'
	option ipaddr '10.33.0.1'
	option netmask '255.255.255.0'
EOF
  docker cp /tmp/tsl-owrt-network $C:/etc/config/network
  docker start $C >/dev/null
  pid=$(docker inspect -f '{{.State.Pid}}' $C)
  ip netns add tsl-lanD
  ip link add tsl-d0 type veth peer name tsl-d1
  ip link set tsl-d1 netns $pid
  nsenter -t $pid -n ip link set tsl-d1 name eth1
  nsenter -t $pid -n ip link set eth1 up
  ip link set tsl-d0 netns tsl-lanD
  ip -n tsl-lanD link set lo up; ip -n tsl-lanD link set tsl-d0 up
  ip -n tsl-lanD addr add 10.33.0.10/24 dev tsl-d0
  ip -n tsl-lanD route add default via 10.33.0.1
  sleep 8
  X "/etc/init.d/network restart" ; sleep 5

  docker cp "$apk" $C:/root/tsrsd.apk   # /tmp is a tmpfs mounted by init
  docker cp "$ca" $C:/root/ca.pem
  echo "--- install"
  X "apk update >/dev/null 2>&1; apk add --allow-untrusted /root/tsrsd.apk 2>&1 | tail -3"
  X "mkdir -p /etc/tsrsd && mv /root/ca.pem /etc/tsrsd/ca.pem"
  X "uci set tsrsd.main.enabled=1
     uci set tsrsd.main.control_url='$ctrl'
     uci set tsrsd.main.auth_key='$(cat "$keyf")'
     uci set tsrsd.main.hostname=owrt
     uci add_list tsrsd.main.advertise_routes=10.33.0.0/24
     uci set tsrsd.main.extra_ca_file=/etc/tsrsd/ca.pem
     uci commit tsrsd"
  X "/etc/init.d/firewall restart >/dev/null 2>&1; /etc/init.d/tsrsd enable; /etc/init.d/tsrsd start"
  sleep 15
}

wait_ping() { # ns dst secs
  i=0; while [ $i -lt $3 ]; do ip netns exec $1 ping -c1 -W1 $2 >/dev/null 2>&1 && return 0; i=$((i+1)); sleep 1; done; return 1
}

test_() {
  echo "--- package & service"
  X "apk info -e tsrsd" >/dev/null && ok "apk installed" || bad "apk not installed"
  X "uci -q get firewall.tsrsd.name" | grep -q tailscale && ok "uci-defaults created fw4 zone 'tailscale'" || bad "no fw4 zone"
  X "nft list chain inet fw4 forward" 2>/dev/null | grep -q tsrs0 && ok "fw4 rules reference tsrs0" || bad "fw4 has no tsrs0 rules"
  X "ls /etc/rc.d/ | grep -q tsrsd" && ok "service enabled at boot" || bad "service not enabled"
  pid1=$(X "pidof tsrsd"); [ -n "$pid1" ] && ok "tsrsd running under procd (pid $pid1)" || bad "tsrsd not running"
  X "ip -br addr show tsrs0" | grep -q 100.64 && ok "tsrs0 has tailnet address" || bad "tsrs0 missing"
  X "logread -e tsrsd | grep -q authorized" && ok "logread shows 'authorized'" || bad "no 'authorized' in logread"
  X "logread -e tsrsd | grep -q $(printf '\033')" && bad "ANSI escapes in logread" || ok "no ANSI escapes in logread"

  echo "--- L3 through the package (relay/direct as available)"
  wait_ping tsl-lanD 10.216.0.10 30 && ok "lanD -> lab lanB 10.216.0.10" || bad "lanD -> lab lanB"
  wait_ping tsl-lanD 10.31.0.10 60 && ok "lanD -> lab lanA 10.31.0.10 (via tsrsd site A)" || bad "lanD -> lab lanA"

  echo "--- procd respawn"
  X "kill -9 $pid1"; sleep 8
  pid2=$(X "pidof tsrsd"); [ -n "$pid2" ] && [ "$pid2" != "$pid1" ] && ok "respawned after kill -9 (pid $pid2)" || bad "not respawned"
  wait_ping tsl-lanD 10.216.0.10 40 && ok "traffic back after respawn" || bad "no traffic after respawn"

  echo "--- stop / start"
  ip4=$(X "ip -4 -br addr show tsrs0" | awk '{print $3}')
  [ -n "$ip4" ] || bad "no tailnet IP before stop (service never came up)"
  X "/etc/init.d/tsrsd stop"; sleep 3
  if [ -n "$ip4" ]; then X "pidof tsrsd" >/dev/null && bad "still running after stop" || ok "stopped"; fi
  if [ -n "$ip4" ]; then
    X "ip link show tsrs0" >/dev/null 2>&1 && bad "tsrs0 left behind" || ok "tsrs0 removed on stop"
    X "ip rule | grep -qE '^52(30|70):'" && bad "policy rules left behind" || ok "policy rules removed on stop"
  fi
  X "uci set tsrsd.main.auth_key=''; uci commit tsrsd; /etc/init.d/tsrsd start"; sleep 15
  ip4b=$(X "ip -4 -br addr show tsrs0" | awk '{print $3}')
  [ -n "$ip4b" ] && [ "$ip4b" = "$ip4" ] && ok "restart w/o auth key keeps tailnet IP $ip4b" || bad "IP changed or missing ($ip4 -> $ip4b)"
  wait_ping tsl-lanD 10.216.0.10 40 && ok "traffic after restart" || bad "no traffic after restart"

  echo "--- uci reload (advertise another route)"
  X "uci add_list tsrsd.main.advertise_routes=10.34.0.0/24; uci commit tsrsd; /etc/init.d/tsrsd reload"; sleep 15
  X 'tr "\\0" " " < /proc/$(pidof tsrsd)/cmdline' | grep -q '10.33.0.0/24,10.34.0.0/24' && ok "reload restarted with new routes" || bad "reload did not apply"
  X "uci del_list tsrsd.main.advertise_routes=10.34.0.0/24; uci commit tsrsd; /etc/init.d/tsrsd reload"; sleep 10

  echo "--- memory (container, aarch64)"
  X 'p=$(pidof tsrsd); grep -E "VmRSS|VmHWM|RssAnon" /proc/$p/status | tr -s " " | tr "\n" " "'; echo
  echo "=== PASS=$PASS FAIL=$FAIL"
}

case "${1:-}" in
  up) shift; up "$@" ;;
  test) test_ ;;
  down) down ;;
  *) echo "usage: $0 up <apk> <ca.pem> <authkey-file> <control-url> | test | down"; exit 2 ;;
esac
