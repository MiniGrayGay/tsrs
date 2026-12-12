#!/bin/sh
# L3 feature checks for tsrsd (site A) against Go tailscaled peers (site B public, phone NATed).
export LC_ALL=C
L=$(cd "$(dirname "$0")" && pwd)
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "PASS  $*"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL  $*"; }
ping_t() { # ns dst desc [extra ping args]
  ns=$1; dst=$2; desc=$3; shift 3
  if ip netns exec tsl-$ns ping -c3 -i0.3 -W3 "$@" $dst >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}
tcp_t() { # srv-ns cli-ns addr desc
  ip netns exec tsl-$1 sh -c "timeout 15 nc -l -p 7777 > /tmp/tsl-nc.out" & sleep 0.5
  head -c 200000 /dev/urandom > /tmp/tsl-nc.in
  ip netns exec tsl-$2 sh -c "timeout 10 nc -q1 $3 7777 < /tmp/tsl-nc.in" 2>/dev/null
  sleep 1
  if cmp -s /tmp/tsl-nc.in /tmp/tsl-nc.out; then ok "$4"; else bad "$4"; fi
  wait 2>/dev/null
}
gst() { ip netns exec tsl-$1 $L/bin/tailscale --socket=$L/$2/sock status 2>/dev/null; }

A4=$(ip -n tsl-rA -4 addr show tailscale0 | awk '/inet /{print $2}' | cut -d/ -f1)
A6=$(ip -n tsl-rA -6 addr show tailscale0 scope global | awk '/inet6 /{print $2}' | cut -d/ -f1)
B4=$(gst rB rB | awk '/siteb/{print $1; exit}')
echo "sitea=$A4 $A6 siteb=$B4"

echo "--- 1-3: subnet routing, no SNAT, both directions"
ping_t lanA 10.216.0.10 "lanA -> lanB (A LAN to B LAN)"
ping_t lanB 10.31.0.10  "lanB -> lanA (B LAN to A LAN)"
src=$(ip netns exec tsl-lanB sh -c "timeout 5 tcpdump -lnni eth0 -c1 icmp and dst 10.216.0.10 2>/dev/null" & sleep 1; ip netns exec tsl-lanA ping -c1 -W2 10.216.0.10 >/dev/null; wait)
echo "$src" | grep -q "10.31.0.10 >" && ok "no SNAT: lanB sees source 10.31.0.10" || bad "no SNAT (saw: $src)"
tcp_t lanB lanA 10.216.0.10 "TCP 200KB lanA -> lanB"
tcp_t lanA lanB 10.31.0.10 "TCP 200KB lanB -> lanA"

echo "--- 4: router itself over tailnet"
ping_t rB $A4 "siteb -> sitea tailnet IPv4"
tcp_t rA rB $A4 "TCP to sitea tailnet IP"
ping_t lanB $A4 "lanB -> sitea tailnet IP (via B subnet router)"

echo "--- 5: IPv6 tailnet"
ping_t rB $A6 "siteb -> sitea tailnet IPv6" -6
ping_t rA fd7a:115c:a1e0::1 "sitea -> siteb tailnet IPv6" -6

echo "--- 9: phone (NATed Go client, accept-routes)"
ping_t phone 10.31.0.10 "phone -> lanA (via tsrsd subnet route)"
ping_t phone 10.216.0.10 "phone -> lanB"
ping_t phone $A4 "phone -> sitea tailnet IP"
ping_t lanA 100.64.0.2 "lanA -> phone tailnet IP" 2>/dev/null

echo "--- 8: paths (direct vs relay)"
gst rB rB | grep -E "sitea|phone"
gst phone phone | grep -E "sitea|siteb"

echo "--- 11: MTU"
ping_t lanA 10.216.0.10 "1252B DF packet (fits 1280 MTU)" -M do -s 1252
ip netns exec tsl-lanA ping -c1 -W2 -M do -s 1400 10.216.0.10 2>&1 | grep -qiE "frag needed|mtu|too long" && ok "1428B DF gets ICMP frag-needed (PMTUD works)" || bad "1428B DF: no frag-needed"

echo "--- routing-loop guard (fwmark): idle tunnel traffic over 10s"
c0=$(ip netns exec tsl-rA cat /sys/class/net/tailscale0/statistics/rx_packets); sleep 10
c1=$(ip netns exec tsl-rA cat /sys/class/net/tailscale0/statistics/rx_packets)
[ $((c1-c0)) -lt 200 ] && ok "idle tailscale0 rx $((c1-c0)) pkts/10s (no loop)" || bad "tailscale0 rx $((c1-c0)) pkts/10s while idle: loop?"
ip -n tsl-rA rule | grep -q "fwmark 0x80000/0xff0000 lookup main" && ok "fwmark bypass rule present" || bad "fwmark rule missing"

echo "=== PASS=$PASS FAIL=$FAIL"
