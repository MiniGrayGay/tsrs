#!/bin/sh
# Join the REAL tailnet (official control plane) from an isolated netns on the dev board.
#   tsr-real: runs tsrsd; underlay via veth 10.250.0.2/30, NATed by the board out of end0
#   tsr-lan : test host 10.32.1.10/24 behind it (subnet 10.32.1.0/24, advertised)
#   ./real-tailnet.sh up | down
set -u
B=/root/tsrs-lab
case "${1:-}" in
up)
  ip netns add tsr-real; ip netns add tsr-lan
  ip link add tr0 type veth peer name tr1
  ip link set tr1 netns tsr-real
  ip addr add 10.250.0.1/30 dev tr0; ip link set tr0 up
  ip -n tsr-real link set lo up
  ip -n tsr-real addr add 10.250.0.2/30 dev tr1; ip -n tsr-real link set tr1 up
  ip -n tsr-real route add default via 10.250.0.1
  ip link add tl0 type veth peer name tl1
  ip link set tl0 netns tsr-real; ip link set tl1 netns tsr-lan
  ip -n tsr-real addr add 10.32.1.1/24 dev tl0; ip -n tsr-real link set tl0 up
  ip -n tsr-lan link set lo up
  ip -n tsr-lan addr add 10.32.1.10/24 dev tl1; ip -n tsr-lan link set tl1 up
  ip -n tsr-lan route add default via 10.32.1.1
  ip netns exec tsr-real sysctl -qw net.ipv4.ip_forward=1
  iptables -t nat -A POSTROUTING -s 10.250.0.0/30 -o end0 -j MASQUERADE
  iptables -I FORWARD 1 -i tr0 -j ACCEPT
  iptables -I FORWARD 1 -o tr0 -j ACCEPT
  (ip netns exec tsr-real env TS_AUTH_KEY="$(cat $B/real-authkey)" RUST_LOG=info \
     nohup $B/tsrsd-rel --state $B/real-state.json --hostname tsrsd-test --tun tsrs0 \
     --advertise-routes 10.32.1.0/24 --accept-routes > $B/real.log 2>&1 &)
  ;;
down)
  ip netns pids tsr-real 2>/dev/null | xargs -r kill
  sleep 2
  ip netns del tsr-lan 2>/dev/null; ip netns del tsr-real 2>/dev/null
  ip link del tr0 2>/dev/null
  iptables -t nat -D POSTROUTING -s 10.250.0.0/30 -o end0 -j MASQUERADE 2>/dev/null
  iptables -D FORWARD -i tr0 -j ACCEPT 2>/dev/null
  iptables -D FORWARD -o tr0 -j ACCEPT 2>/dev/null
  rm -f $B/real-authkey $B/real-state.json
  ;;
esac
