#!/bin/bash
# Run cases side by side, each in its own lab (M= another name prefix):
#   matrix.sh OUTDIR TSRSD "MODE CORE WAY FAKEDNS" ...
L=$(cd "$(dirname "$0")" && pwd); OUT=$1 BINARY=$2; shift 2; mkdir -p "$OUT"
n=0
for c in "$@"; do
	n=$((n+1))
	P=p2${M:-m}$n W=${W:-/home/claude/lab}-${M:-m}$n timeout 100 $L/case.sh $BINARY $c > "$OUT/${c// /-}.txt" 2>&1 &
done
wait
