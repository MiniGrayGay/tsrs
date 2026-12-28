#!/bin/bash
# tsrsd is there first, with its UDP port; then PassWall2 starts. Can a LAN device still talk to
# peer:41641 through the proxy?   port.sh TSRSD [xray|sing-box]
L=$(cd "$(dirname "$0")" && pwd)
LAB_SOURCED=1 . $L/lab.sh
mkdir -p $W; up || exit 1; peer >/dev/null
tsrsd $1 --port 41641 --fwmark 0x800ff; sleep 5
echo "tsrsd's port: $(tslog | grep -o 'local_addr=0.0.0.0:[0-9]*' | tail -1)"
core ${2:-xray} tproxy 0; pw2 start tproxy 2>$D/log/pw2.err; sleep 3.5
echo "LAN UDP to peer:41641 answered from: $(echo hi | x lanA timeout 3 nc -u -w1 44.1.0.40 41641 | grep . || echo nobody)"
echo "core log: $(grep -iE 'address already in use' $D/log/core.log | tail -1 | cut -c1-160)"
down
