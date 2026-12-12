#!/bin/sh
# (Re)start: site B (Go tailscaled, public), phone (Go tailscaled behind NAT),
# site A (tsrsd behind NAT). Headscale on the host at 192.168.222.68:8443.
# NOTE: Go tailscaled shares the host filesystem: always --accept-dns=false.
set -u
L=$(cd "$(dirname "$0")" && pwd)
TSRSD=${TSRSD:-/var/tmp/tsrs-build/debug/tsrsd}
CTRL=https://192.168.222.68:8443
KEY=$(cat $L/hs/authkey)

pkill -x tsrsd; pkill -x tailscaled; sleep 1
[ "${FRESH:-1}" = 1 ] && { rm -f $L/rA/state.json; rm -rf $L/rB/state $L/phone/state; }
mkdir -p $L/rA $L/rB $L/phone

go_node() { # ns dir hostname extra-up-args...
  ns=$1; dir=$2; host=$3; shift 3
  (ip netns exec tsl-$ns env SSL_CERT_FILE=$L/pki/ca.pem TS_NO_LOGS_NO_SUPPORT=true \
    nohup $L/bin/tailscaled --state=$L/$dir/state --socket=$L/$dir/sock --port=41641 \
    --tun=tailscale0 > $L/$dir/tailscaled.log 2>&1 &)
  sleep 3
  ip netns exec tsl-$ns env SSL_CERT_FILE=$L/pki/ca.pem $L/bin/tailscale --socket=$L/$dir/sock up \
    --login-server=$CTRL --auth-key="$KEY" --hostname=$host --netfilter-mode=off \
    --accept-dns=false --timeout=30s "$@" 2>&1 | grep -v -i warning
}

go_node rB rB siteb --advertise-routes=10.216.0.0/21 --accept-routes --snat-subnet-routes=false
go_node phone phone phone --accept-routes

(ip netns exec tsl-rA env TS_EXTRA_CA_FILE=$L/pki/ca.pem TS_AUTH_KEY="$KEY" RUST_BACKTRACE=full \
  RUST_LOG=${RUST_LOG:-debug,kameo=info,hyper=info,h2=info,rustls=info} \
  nohup $TSRSD --state $L/rA/state.json --control-url $CTRL --hostname sitea \
  --advertise-routes 10.31.0.0/24 --accept-routes > $L/rA/tsrsd.log 2>&1 &)
sleep 10
sed 's/\x1b\[[0-9;]*m//g' $L/rA/tsrsd.log | grep -E "tsrsd:|ERROR|panicked" | cut -c1-160
