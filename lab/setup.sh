#!/bin/sh
# L3 lab (all in network namespaces; headscale runs in the host ns on 192.168.222.68:8443).
#
#   "internet": bridge br0 in tsl-wan, 10.99.0.0/24, host link 10.99.0.254
#   site B (like .222, public IP): rB 10.99.0.12, Go tailscaled, LAN 10.216.0.0/21 (lanB .10)
#   site A (like 31.1, behind CGNAT): natA 10.99.0.21 --MASQ-- rA 10.98.1.2, tsrsd,
#                                    LAN 10.31.0.0/24 (lanA .10)
#   phone (behind its own NAT):      natP 10.99.0.31 --MASQ-- phone 10.98.2.2, Go tailscaled
set -eu
L=$(cd "$(dirname "$0")" && pwd)
P=tsl
ALL="wan rA rB lanA lanB natA natP phone"

teardown() {
  for ns in $ALL hs; do ip netns del $P-$ns 2>/dev/null || true; done
  ip link del tsl-host 2>/dev/null || true
}
[ "${1:-}" = down ] && { teardown; exit 0; }
teardown

for ns in $ALL; do ip netns add $P-$ns; ip -n $P-$ns link set lo up; done
ip -n $P-wan link add br0 type bridge
ip -n $P-wan link set br0 up

# veth helper: link NS_A:IF_A <-> NS_B:IF_B
# Unique temp names per pair: systemd's MACAddressPolicy=persistent derives the MAC from the
# interface name, so reusing one temp name would give every veth the same MAC.
VN=0
vlink() { # nsa ifa nsb ifb
  VN=$((VN+1)); a=tslv${VN}a; b=tslv${VN}b
  ip link add $a type veth peer name $b
  ip link set $a netns $P-$1; ip -n $P-$1 link set $a name $2; ip -n $P-$1 link set $2 up
  ip link set $b netns $P-$3; ip -n $P-$3 link set $b name $4; ip -n $P-$3 link set $4 up
}
wan_attach() { # ns ifname-on-wan-side
  vlink $1 eth0 wan $2
  ip -n $P-wan link set $2 master br0
}

wan_attach rB  w-rB
wan_attach natA w-natA
wan_attach natP w-natP
ip -n $P-rB   addr add 10.99.0.12/24 dev eth0
ip -n $P-natA addr add 10.99.0.21/24 dev eth0
ip -n $P-natP addr add 10.99.0.31/24 dev eth0

# NATed sides
vlink natA in0 rA eth0
ip -n $P-natA addr add 10.98.1.1/24 dev in0
ip -n $P-rA addr add 10.98.1.2/24 dev eth0
ip -n $P-rA route add default via 10.98.1.1
vlink natP in0 phone eth0
ip -n $P-natP addr add 10.98.2.1/24 dev in0
ip -n $P-phone addr add 10.98.2.2/24 dev eth0
ip -n $P-phone route add default via 10.98.2.1
for n in natA natP; do
  ip netns exec $P-$n sysctl -qw net.ipv4.ip_forward=1
  ip netns exec $P-$n nft -f - <<'EOF'
table ip nat {
  chain post { type nat hook postrouting priority srcnat; oifname "eth0" masquerade; }
}
EOF
done

# LANs
vlink rA lan0 lanA eth0
ip -n $P-rA addr add 10.31.0.1/24 dev lan0
ip -n $P-lanA addr add 10.31.0.10/24 dev eth0
ip -n $P-lanA route add default via 10.31.0.1
vlink rB lan0 lanB eth0
ip -n $P-rB addr add 10.216.0.1/21 dev lan0
ip -n $P-lanB addr add 10.216.0.10/21 dev eth0
ip -n $P-lanB route add default via 10.216.0.1

for ns in rA rB; do
  ip netns exec $P-$ns sysctl -qw net.ipv4.ip_forward=1
  ip netns exec $P-$ns sysctl -qw net.ipv6.conf.all.forwarding=1
done

# host link: reach headscale (host ns) at 192.168.222.68
ip link add tsl-host type veth peer name tslv-wanh
ip link set tslv-wanh netns $P-wan; ip -n $P-wan link set tslv-wanh name wanh
ip -n $P-wan link set wanh master br0 up
ip addr add 10.99.0.254/24 dev tsl-host; ip link set tsl-host up
for ns in rB natA natP; do ip -n $P-$ns route add 192.168.222.68/32 via 10.99.0.254; done
# host must route replies back to the NATs' public side only (10.99.0.0/24 is on tsl-host already)

echo "lab up"
