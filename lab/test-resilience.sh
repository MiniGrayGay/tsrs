#!/bin/sh
# Resilience: control/DERP restart and underlay outage for site A (tsrsd).
export LC_ALL=C
L=$(cd "$(dirname "$0")" && pwd)
recover() { # desc
  t0=$(date +%s)
  for i in $(seq 1 90); do
    ip netns exec tsl-lanB ping -c1 -W1 10.31.0.10 >/dev/null 2>&1 &&
    ip netns exec tsl-phone ping -c1 -W1 10.31.0.10 >/dev/null 2>&1 && { echo "PASS  $1: recovered in $(( $(date +%s)-t0 ))s"; return; }
    sleep 1
  done
  echo "FAIL  $1: not recovered after 90s"
}
# Blackhole site A's uplink at its NAT (link-down would also delete static routes).
outage() {
  if [ "$1" = on ]; then
    ip netns exec tsl-natA nft -f - <<'EOT'
table inet outage {
  chain c { type filter hook forward priority -10; policy drop; }
}
EOT
  else
    ip netns exec tsl-natA nft delete table inet outage
  fi
}
alive() { pgrep -x tsrsd >/dev/null && echo "      tsrsd alive" || echo "FAIL  tsrsd DEAD"; }

echo "=== headscale (control+DERP) down 20s"
pkill -x headscale
n=$(ip netns exec tsl-lanB ping -c10 -i1 -W1 10.31.0.10 | grep -oE "[0-9]+ received")
echo "      during control outage, established path lanB->lanA: $n/10"
sleep 10
(nohup $L/bin/headscale -c $L/hs/config.yaml serve >> $L/hs/headscale.log 2>&1 &)
recover "after headscale restart"; alive

echo "=== site A underlay down 60s"
outage on; sleep 60; outage off
recover "after 60s outage"; alive

echo "=== site A underlay down 5 min (DERP/control/disco all time out)"
outage on; sleep 300; outage off
recover "after 5min outage"; alive

sed 's/\x1b\[[0-9;]*m//g' $L/rA/tsrsd.log | grep -E "panicked|Panicked|not restarted" | cut -c1-220 | sort | uniq -c | head
