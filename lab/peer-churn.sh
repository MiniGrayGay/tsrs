#!/bin/bash
# Peers that come and go while tsrsd runs (TODO.md items 1 and 3), in network namespaces.
# Reuses passwall2/lab.sh for the namespaces, DNS and headscale (control + DERP + STUN).
#
#   "internet" 44.1.0.0/24: ctl .10 (headscale, ctl.ts.test), rA .2 rB .12 rC .13 rD .14
#   rA  tsrsd under test, LAN 10.31.0.0/24 (lanA .10); host address 10.216.0.254/32 and a
#       subnet 10.60.0.0/24 on dummy interfaces (item 3)
#   rB  Go tailscaled, LAN 10.216.0.0/21 (lanB .10)
#   rC  Go tailscaled, LAN 10.50.0.0/24 (lanC .10), also advertises 10.60.0.0/24
#   rD  a second tsrsd on the same LAN 10.50.0.0/24 (a subnet router next to rC)
#
#   peer-churn.sh TSRSD [TSRSD_D]   run all cases against the binary TSRSD (rD: TSRSD_D or the same)
# Environment as for lab.sh: BIN (headscale, tailscale, tailscaled), W, P.
set -u
export LC_ALL=C
unset -f grep 2>/dev/null
P=${P:-pc} W=${W:-/home/claude/lab-churn}
LAB_SOURCED=1 . "$(cd "$(dirname "$0")" && pwd)/passwall2/lab.sh"
ALL="wan ctl rA lanA rB lanB rC rD lanC"
TSRSD=$1 TSRSD_D=${2:-$1}
HS() { x ctl $BIN/headscale -c $D/hs/config.yaml "$@"; }
fails=0
ok() { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; fails=$((fails+1)); }

churn_up() {
	local ns new
	down; new=up-$(date +%Y%m%d-%H%M%S.%N); mkdir -p $W/$new/log $W/$new/run $W/$new/state $W/$new/hs; ln -sfn $new $D
	for ns in $ALL; do ip netns add $P-$ns; ip -n $P-$ns link set lo up; done
	ip -n $P-wan link add br0 type bridge; ip -n $P-wan link set br0 up
	ip -n $P-wan addr add 44.1.0.254/24 dev br0
	inet ctl 44.1.0.10 44.1.0.53; inet rA 44.1.0.2; inet rB 44.1.0.12; inet rC 44.1.0.13; inet rD 44.1.0.14
	vlink rA br-lan lanA eth0
	ip -n $P-rA addr add 10.31.0.1/24 dev br-lan
	ip -n $P-lanA addr add 10.31.0.10/24 dev eth0; ip -n $P-lanA route add default via 10.31.0.1
	# veth pairs inside rA stand in for interfaces (no dummy module in every kernel)
	ip -n $P-rA link add mgmt type veth peer name mgmt-p; ip -n $P-rA link set mgmt-p up; ip -n $P-rA link set mgmt up
	ip -n $P-rA addr add 10.216.0.254/32 dev mgmt          # like the x86 router's 192.168.1.254/32
	ip -n $P-rA link add lab60 type veth peer name lab60-p; ip -n $P-rA link set lab60-p up; ip -n $P-rA link set lab60 up
	ip -n $P-rA addr add 10.60.0.1/24 dev lab60            # a real local subnet: must still block
	vlink rB lan0 lanB eth0
	ip -n $P-rB addr add 10.216.0.1/21 dev lan0
	ip -n $P-lanB addr add 10.216.0.10/21 dev eth0; ip -n $P-lanB route add default via 10.216.0.1
	# lanC: one LAN, two subnet routers (rC Go, rD tsrsd), both masquerade, so no return route.
	ip -n $P-lanC link add br0 type bridge; ip -n $P-lanC link set br0 up
	ip -n $P-lanC addr add 10.50.0.10/24 dev br0
	vlink rC lan0 lanC c0; ip -n $P-lanC link set c0 master br0
	vlink rD lan0 lanC d0; ip -n $P-lanC link set d0 master br0
	ip -n $P-rC addr add 10.50.0.1/24 dev lan0
	ip -n $P-rD addr add 10.50.0.2/24 dev lan0
	# tailscaled doesn't SNAT with --netfilter-mode=off: masquerade on both routers' LAN side.
	for ns in rC rD; do x $ns nft -f - <<-'EOT'
	table ip nat {
	  chain post { type nat hook postrouting priority srcnat; oifname "lan0" masquerade; }
	}
	EOT
	done
	for ns in rA rB rC rD; do x $ns sysctl -qw net.ipv4.ip_forward=1; done
	for ns in rA rB rC rD; do resolv $ns 44.1.0.53; done
	resolv ctl 127.0.0.1
	# --host-record: AAAA gets an empty answer, not REFUSED, which musl's resolver (the static tsrsd)
	# treats as a failed lookup.
	dns ctl ctl --listen-address=44.1.0.53,127.0.0.1 --host-record=ctl.ts.test,44.1.0.10 --local=/ts.test/
	headscale
}

go_node() { # ns hostname up-args...
	local ns=$1 h=$2; shift 2
	mkdir -p $D/state/$ns
	bg $ns tailscaled-$ns.log env SSL_CERT_FILE=$D/hs/ca.pem TS_NO_LOGS_NO_SUPPORT=true \
		$BIN/tailscaled --state=$D/state/$ns/state --socket=$D/state/$ns/sock --port=41641 --tun=tailscale0
	sleep 1
	x $ns env SSL_CERT_FILE=$D/hs/ca.pem $BIN/tailscale --socket=$D/state/$ns/sock up --login-server=$CTRL \
		--auth-key="$(cat $D/hs/key)" --hostname=$h --netfilter-mode=off --accept-dns=false --accept-routes \
		--timeout=30s "$@" 2>&1 | grep -vi warning
}
hs_restart() {
	nskill ctl 'headscale.*serve'; sleep 1
	bg ctl headscale2.log $BIN/headscale -c $D/hs/config.yaml serve
	local i; for i in $(seq 40); do HS nodes list >/dev/null 2>&1 && break; sleep 0.25; done
}
gots() { local ns=$1; shift; x $ns $BIN/tailscale --socket=$D/state/$ns/sock "$@"; }
go_stop() { nskill $1 "state/$1/" ; sleep 1; }

tsrsd_node() { # ns hostname binary log args...
	local ns=$1 h=$2 b=$3 log=$4; shift 4
	bg $ns $log env TS_EXTRA_CA_FILE=$D/hs/ca.pem TS_AUTH_KEY="$(cat $D/hs/key)" \
		RUST_LOG=info,ts_runtime=debug,ts_tunnel=info,tsrsd=debug $b --state $D/state/$ns.json \
		--control-url $CTRL --hostname $h --tun tsrs0 --accept-routes --status-file $D/run/status-$ns.json "$@"
}
tsrsd_stop() { # ns
	local i; nskill $1 ' --state '
	for i in $(seq 60); do ip -n $P-$1 link show tsrs0 >/dev/null 2>&1 || break; sleep 0.1; done
}
alog() { sed 's/\x1b\[[0-9;]*m//g' $D/log/tsrsd-rA*.log; }

# pings NS DEST [SECONDS]: a reply within SECONDS (default 20)
pings() { local i; for i in $(seq ${3:-20}); do x $1 ping -c1 -W1 $2 >/dev/null 2>&1 && return 0; done; return 1; }
reach() { # desc ns dest [seconds]
	if pings $2 $3 ${4:-20}; then ok "$1"; else bad "$1"; fi
}
# Log lines (count) of rA since mark N
since() { alog | tail -n +$(( $1 + 1 )); }
mark() { alog | wc -l; }
check_log() { # desc mark
	local s; s=$(since $2)
	local lost=$(grep -c "no peer id stored" <<<"$s") panic=$(grep -ciE "panicked" <<<"$s") fixed=$(grep -c "out of step" <<<"$s")
	[ "$lost$panic" = 00 ] && ok "$1: rA log clean (repairs: $fixed)" || bad "$1: rA log: $lost x 'no peer id stored', $panic x panic, $fixed repairs"
}
node_id() { HS nodes list -o json 2>/dev/null | jq -r ".[] | select(.given_name==\"$1\" or .name==\"$1\") | .id" | head -1; }
tip() { gots $1 ip -4 2>/dev/null | head -1; }

run_cases() {
	churn_up || exit 1
	go_node rB siteb --advertise-routes=10.216.0.0/21 --snat-subnet-routes=false
	tsrsd_node rA sitea "$TSRSD" tsrsd-rA.log --advertise-routes 10.31.0.0/24
	sleep 8
	reach "rA up: lanA -> lanB" lanA 10.216.0.10 30
	reach "rA up: lanB -> lanA" lanB 10.31.0.10
	# Item 3: rB's 10.216.0.0/21 is there although rA has 10.216.0.254/32 locally.
	if ip -n $P-rA route show table 52 | grep -q '^10.216.0.0/21'; then ok "/32 doesn't block 10.216.0.0/21 (table 52)"; else bad "/32 blocks 10.216.0.0/21: $(alog | grep -m1 -E 'overlap' | cut -c1-200)"; fi

	echo "=== 1. new Go node rC joins while rA runs"
	m=$(mark)
	go_node rC sitec --advertise-routes=10.50.0.0/24,10.60.0.0/24
	reach "new node: lanA -> lanC via rC" lanA 10.50.0.10 30
	reach "new node: rC -> rA's tailnet address" rC "$(jq -r .ipv4 $D/run/status-rA.json)"
	sleep 6
	if ip -n $P-rA route show table 52 | grep -q '^10.60.0.0/24'; then bad "10.60.0.0/24 installed over a local /24"; else ok "10.60.0.0/24 (local /24 on lab60) still skipped"; fi
	jq -c '.skipped_routes' $D/run/status-rA.json 2>/dev/null | sed 's/^/      status skipped_routes: /'
	check_log "new node" $m

	echo "=== 2. second subnet router rD (tsrsd) for the same LAN joins"
	m=$(mark)
	tsrsd_node rD sited "$TSRSD_D" tsrsd-rD.log --advertise-routes 10.50.0.0/24
	sleep 10
	reach "rD joined: lanA -> lanB still" lanA 10.216.0.10
	reach "rD joined: rD -> rA's tailnet address" rD "$(jq -r .ipv4 $D/run/status-rA.json)"
	check_log "second router for the same subnet" $m

	echo "=== 3. old node rC deleted in headscale, rD carries 10.50.0.0/24"
	m=$(mark)
	go_stop rC; HS nodes delete -i "$(node_id sitec)" --force >/dev/null 2>&1
	sleep 8
	reach "rC deleted: lanA -> lanC via rD" lanA 10.50.0.10 40
	check_log "old node deleted" $m

	echo "=== 4. rB logs in again with a new node key (same node)"
	m=$(mark); old=$(HS nodes list -o json | jq -r '.[] | select(.given_name=="siteb") | .node_key')
	gots rB up --force-reauth --login-server=$CTRL --auth-key="$(cat $D/hs/key)" --hostname=siteb \
		--netfilter-mode=off --accept-dns=false --accept-routes --advertise-routes=10.216.0.0/21 \
		--snat-subnet-routes=false --timeout=30s 2>&1 | grep -vi warning
	new=$(HS nodes list -o json | jq -r '.[] | select(.given_name=="siteb") | .node_key')
	[ "$old" != "$new" ] && echo "      node key changed, node id $(node_id siteb)" || echo "      (node key did not change)"
	reach "new key: lanA -> lanB" lanA 10.216.0.10 40
	reach "new key: lanB -> lanA" lanB 10.31.0.10
	check_log "re-login with a new key" $m

	echo "=== 5. rD deleted and back with the same node key under a new node id"
	m=$(mark); idD=$(node_id sited)
	tsrsd_stop rD; HS nodes delete -i "$idD" --force >/dev/null 2>&1; sleep 3
	tsrsd_node rD sited "$TSRSD_D" tsrsd-rD2.log --advertise-routes 10.50.0.0/24
	sleep 10
	echo "      rD node id $idD -> $(node_id sited)"
	reach "same key, new id: rD -> rA" rD "$(jq -r .ipv4 $D/run/status-rA.json)" 40
	reach "same key, new id: lanA -> lanC via rD" lanA 10.50.0.10 40
	check_log "same key under a new id" $m

	echo "=== 6. same as 5 while rA can't reach control, then one full update"
	m=$(mark); idD=$(node_id sited)
	# Keep rA off control (and DERP, same port), restart headscale so its connection ends.
	x rA nft -f - <<-'EOT'
	table inet cut {
	  chain o { type filter hook output priority 0; ip daddr 44.1.0.10 tcp dport 8443 reject with tcp reset; }
	}
	EOT
	hs_restart
	tsrsd_stop rD; HS nodes delete -i "$idD" --force >/dev/null 2>&1; sleep 2
	tsrsd_node rD sited "$TSRSD_D" tsrsd-rD3.log --advertise-routes 10.50.0.0/24
	sleep 12
	x rA nft delete table inet cut
	echo "      rD node id $idD -> $(node_id sited); rA back on control"
	reach "after reconnect: rD -> rA" rD "$(jq -r .ipv4 $D/run/status-rA.json)" 60
	reach "after reconnect: lanA -> lanB" lanA 10.216.0.10
	reach "after reconnect: lanA -> lanC via rD" lanA 10.50.0.10 40
	check_log "same key, new id, full update" $m
	pgrep -f "$D/state/rA.json" >/dev/null && ok "rA tsrsd still running" || bad "rA tsrsd exited"

	echo "=== rA log: repairs and errors"
	alog | grep -E "out of step|no peer id stored|panicked|moved to another peer id" | cut -c1-230 | sort | uniq -c | sort -rn | head -12
	echo "fails: $fails"
	[ "${KEEP:-0}" = 1 ] || down
}

run_cases
