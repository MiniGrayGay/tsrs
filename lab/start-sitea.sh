#!/bin/sh
# (Re)start tsrsd at site A, keeping its state.
L=$(cd "$(dirname "$0")" && pwd)
TSRSD=${TSRSD:-/var/tmp/tsrs-build/debug/tsrsd}
pkill -x tsrsd; sleep 1
(ip netns exec tsl-rA env TS_EXTRA_CA_FILE=$L/pki/ca.pem RUST_BACKTRACE=full \
  RUST_LOG=${RUST_LOG:-debug,kameo=info,hyper=info,h2=info,rustls=info} \
  nohup $TSRSD --state $L/rA/state.json --control-url https://192.168.222.68:8443 --hostname sitea \
  --advertise-routes 10.31.0.0/24 --accept-routes > $L/rA/tsrsd.log 2>&1 &)
sleep 12
sed 's/\x1b\[[0-9;]*m//g' $L/rA/tsrsd.log | grep -E "tsrsd:|panicked" | cut -c1-140
