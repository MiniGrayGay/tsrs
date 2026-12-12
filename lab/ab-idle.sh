#!/bin/sh
# A/B idle test on the real tailnet node (tsr-real netns on the dev board).
B=/root/tsrs-lab; export LC_ALL=C
run() { # label extra-args
  ip netns pids tsr-real | xargs -r kill; sleep 2
  (ip netns exec tsr-real env RUST_LOG="info,ts_runtime::path_discoverer=debug" nohup $B/tsrsd-rel2 \
     --state $B/real-state.json --hostname tsrsd-test --tun tsrs0 --advertise-routes 10.32.1.0/24 \
     --accept-routes $2 > $B/ab-$1.log 2>&1 &)
  sleep 20
  ip netns exec tsr-lan ping -c10 -i0.5 -W3 192.168.31.1 >/dev/null
  ip netns exec tsr-lan ping -c10 -i0.5 -W3 192.168.222.68 >/dev/null
  echo "[$1] warm: 31.1=$(ip netns exec tsr-lan ping -c3 -W3 192.168.31.1 | tail -1 | cut -d/ -f5)ms .222=$(ip netns exec tsr-lan ping -c3 -W3 192.168.222.68 | tail -1 | cut -d/ -f5)ms; idle 240s..."
  sleep 240
  for dst in 192.168.31.1 192.168.222.68; do
    printf "[%s] after idle -> %-15s first pings: " $1 $dst
    ip netns exec tsr-lan ping -c6 -i0.2 -W5 $dst | grep -oE "time=[0-9.]+" | tr '\n' ' '; echo
  done
  printf "[%s] path events: " $1; grep -cE "best path changed|keepalive|went idle|went inactive" $B/ab-$1.log
}
run keepalive ""
run nokeepalive "--no-keepalive"
P=$(ip netns pids tsr-real | xargs -r kill); sleep 2
(ip netns exec tsr-real env RUST_LOG=info nohup $B/tsrsd-rel2 --state $B/real-state.json --hostname tsrsd-test --tun tsrs0 --advertise-routes 10.32.1.0/24 --accept-routes > $B/real.log 2>&1 &)
