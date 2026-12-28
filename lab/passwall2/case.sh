#!/bin/bash
# One combination, start to finish, in its own lab. Prints one "name: value" per line.
#   case.sh TSRSD old|direct|proxy xray|sing-box tproxy|redirect FAKEDNS(0|1)
# old = the command line of the r8 init script (no --fwmark), direct/proxy = this package's init
# script with control_via=direct/proxy.
L=$(cd "$(dirname "$0")" && pwd)
LAB_SOURCED=1 . $L/lab.sh
BINARY=$1 MODE=$2 CORE=$3 WAY=$4 FAKE=${5:-0}
say() { printf '%s: %s\n' "$1" "$2"; }
ask() { x $1 timeout 4 nc -d -w3 $2 ${3:-80} 2>/dev/null | sed 's/^$/-/' | grep . || echo none; }
who() { # client, DNS server -> which server really answered
	case $(x $1 timeout 4 dig +short +tries=1 +time=2 who.test @$2 2>/dev/null) in
	9.9.9.1) echo router ;; 9.9.9.2) echo siteB ;; 9.9.9.3) echo PassWall2 ;; 9.9.9.4) echo lanA ;; *) echo none ;;
	esac
}
udpask() { echo hi | x lanA timeout 3 nc -u -w1 $1 $2 2>/dev/null | head -1 | grep . || echo none; }
pinger() { x $1 ping -c$3 -i0.2 -W1 $2 2>/dev/null | sed -n 's/.* \([0-9.]*%\) packet loss.*/\1 loss/p'; }
from() { # counter prefix, ns: how many from where
	local d q; d=$(cnt $2 $1_direct) q=$(cnt $2 $1_proxy)
	echo "direct $d, proxy $q"
}
path() { ts status 2>/dev/null | sed -n 's/.*sitea.*active; \([^,]*\),.*/\1/p' | grep . || echo idle; }

mkdir -p $W; up || exit 1
peer >/dev/null

args="--port 41641"
if [ $MODE != old ]; then
	args=$(busybox ash $L/init-args.sh $D/run/init enabled=1 control_via=$MODE | sed 's/.*--port/--port/; s/--status-file [^ ]*//; s/--auth-key-file [^ ]*//; s/--accept-routes//')
	{ echo 'table inet fw4 {'; cat $D/run/init/90-tsrsd-dns.nft; echo '}'; } | x rA nft -f - || say error "DNS rules"
fi
core $CORE $WAY $FAKE
pw2 start $WAY 2>$D/log/pw2.err
x rA nft list table inet passwall2 > $D/run/pw2.nft
sleep 1.5

# A LAN device that runs Tailscale itself: proxied UDP to some peer:41641, before tsrsd starts.
say "LAN UDP to :41641, before tsrsd" "$(udpask 44.1.0.40 41641)"
tsrsd $BINARY $args
for i in $(seq 100); do grep -q '"state": *"running"' $D/run/status.json 2>/dev/null && break; sleep 0.2; done
say "logged in after" "$(awk "BEGIN{print $i/5}") s ($(sed -n 's/.*"state": *"\([^"]*\)".*/\1/p' $D/run/status.json 2>/dev/null))"
sleep 3
say "direct UDP port" "$(tslog | sed -n 's/.*direct udp4 socket bound.*local_addr=\([^ ]*\).*/\1/p; s/.*local_addr=\([^ ]*\) .*direct udp4 socket bound.*/\1/p' | tail -1)"
ping1=$(pinger lanA 10.216.0.10 15)
count; ping2=$(pinger lanA 10.216.0.10 10)
say "LAN -> peer LAN" "$ping1, then $ping2"
say "tunnel packets reach the peer" "$(from p2p rB)"
say "peer's path to us" "$(path)"
say "STUN mapping" "$(tslog | sed -n 's/.*stun_addr=\([0-9.:]*\).*/\1/p' | sort | uniq -c | awk '{printf "%s x%s ", $2, $1}')"
say "LAN UDP to :41641, tsrsd running" "$(udpask 44.1.0.40 41641)"
say "LAN -> peer's private subnet, seen as" "$(ask lanA 10.216.0.10)"
say "LAN -> peer's public subnet, seen as" "$(ask lanA 44.9.0.10)"
say "router -> peer's public subnet, seen as" "$(ask rA 44.9.0.10)"
say "peer LAN -> our LAN, seen as" "$(ask lanB 192.168.31.10)"
say "DNS: LAN asks peer's server" "$(who lanA 10.216.0.10)"
say "DNS: peer asks our LAN's server" "$(who lanB 192.168.31.10)"
say "DNS: peer asks this router" "$(who lanB 192.168.31.1)"
say "still proxied: LAN web, router web" "$(ask lanA 44.1.0.40), $(ask rA 44.1.0.40)"

# PassWall2 restarts under a running tunnel.
(pinger lanA 10.216.0.10 50 > $D/run/ping.txt) & p=$!
sleep 1; pw2 restart $WAY 2>>$D/log/pw2.err; core $CORE $WAY $FAKE; wait $p
count; sleep 1; pinger lanA 10.216.0.10 5 >/dev/null
say "PassWall2 restart, tunnel meanwhile" "$(cat $D/run/ping.txt)"
say "after it, tunnel packets" "$(from p2p rB), path $(path)"

# tsrsd restarts with everything in place: where do control, DERP and STUN connect from?
count; tsrsd $BINARY $args; sleep 6
say "control + DERP connections" "$(from tcp ctl)"
say "STUN requests" "$(from stun ctl)"
say "state" "$(sed -n 's/.*"state": *"\([^"]*\)".*/\1/p' $D/run/status.json 2>/dev/null)"
[ "${KEEP:-0}" = 1 ] || down
