#!/bin/bash
# PassWall2 is switched off under a running tsrsd, then on again: how long until control is back,
# and does the tunnel notice?   recover.sh TSRSD direct|proxy xray|sing-box tproxy|redirect FAKEDNS
L=$(cd "$(dirname "$0")" && pwd)
LAB_SOURCED=1 . $L/lab.sh
BINARY=$1 MODE=$2 CORE=$3 WAY=$4 FAKE=${5:-0}
mkdir -p $W; up || exit 1; peer >/dev/null
args=$(busybox ash $L/init-args.sh $D/run/init enabled=1 control_via=$MODE | sed 's/.*--port/--port/; s/--status-file [^ ]*//; s/--auth-key-file [^ ]*//; s/--accept-routes//')
core $CORE $WAY $FAKE; pw2 start $WAY 2>$D/log/pw2.err; sleep 1
tsrsd $BINARY $args; sleep 6
conns() { x rA ss -tnpH state established 2>/dev/null | grep tsrsd | awk '{print $4}' | sort | tr '\n' ' '; }
back() { # new SYNs from tsrsd seen at the control server
	local i; for i in $(seq 100); do [ $(( $(cnt ctl tcp_direct) + $(cnt ctl tcp_proxy) )) -gt 0 ] && break; sleep 0.2; done
	[ $i = 100 ] && echo "no reconnect in 20 s" || echo "reconnect after $(awk "BEGIN{print $i/5}") s"
}
echo "PassWall2 on:  $(conns)"
(x lanA ping -c60 -i0.2 -W1 10.216.0.10 | sed -n 's/.* \([0-9.]*%\) packet loss.*/\1 loss/p' > $D/run/ping.txt) & p=$!
count; core_stop; pw2 stop 2>>$D/log/pw2.err
echo "switched off:  $(back), $(sleep 3; conns)"
count; core $CORE $WAY $FAKE; pw2 start $WAY 2>>$D/log/pw2.err; sleep 3
echo "on again:      new connections to control: direct $(cnt ctl tcp_direct), proxy $(cnt ctl tcp_proxy); $(conns)"
wait $p
echo "tunnel meanwhile: $(cat $D/run/ping.txt); state $(sed -n 's/.*"state": *"\([^"]*\)".*/\1/p' $D/run/status.json)"
[ "${KEEP:-0}" = 1 ] || down
