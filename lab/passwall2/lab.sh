#!/bin/bash
# tsrsd next to PassWall2, in network namespaces (root needed; nothing touches the host's network).
# PassWall2's own nftables.sh builds the rules (see pw2.sh); real xray / sing-box cores.
#
#   "internet" 44.1.0.0/24 (a public range on purpose: PassWall2 leaves private ones alone)
#     ctl  .10 headscale + DERP + STUN (ctl.ts.test), .53 DNS
#     px   .20 the proxy server PassWall2 sends traffic to (shadowsocks)
#     ech  .40 a web/UDP echo server that says who is asking
#     rB   .12 peer: Go tailscaled, LAN 10.216.0.0/21 plus the public subnet 44.9.0.0/24 (lanB .10)
#     natA .21 the ISP's full cone NAT
#   rA  100.72.1.2 behind natA: tsrsd + PassWall2, LAN 192.168.31.0/24 (lanA .10)
#
# Environment: BIN (dir with xray, sing-box, headscale, tailscale, tailscaled), PW2 (checkout of
# openwrt-passwall2), W (work dir; delete it yourself when done).
set -u
export LC_ALL=C
unset HTTPS_PROXY https_proxy HTTP_PROXY http_proxy ALL_PROXY all_proxy  # the lab has no way out
L=$(cd "$(dirname "$0")" && pwd)
BIN=${BIN:-/home/claude/gobin}
PW2=${PW2:-/home/claude/openwrt-passwall/openwrt-passwall2}
W=${W:-/home/claude/lab}
D=$W/cur     # files of the current run: every "up" starts a new directory, nothing is deleted
P=${P:-p2}   # name prefix; another P and W make a second, independent lab
export W PW2
ALL="wan ctl px ech rB lanB natA rA lanA"
CTRL=https://ctl.ts.test:8443

x() { local ns=$1; shift; ip netns exec $P-$ns "$@"; }
bg() { local ns=$1 log=$2; shift 2; ip netns exec $P-$ns setsid nohup "$@" >"$D/log/$log" 2>&1 </dev/null & disown; }

nskill() { # ns regex: kill processes of this lab only (pkill would hit other labs, too)
	local p
	for p in $(ip netns pids $P-$1 2>/dev/null); do
		tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null | grep -qE "$2" && kill ${3:--TERM} $p 2>/dev/null
	done
}

down() {
	local ns
	for ns in $ALL; do
		ip netns pids $P-$ns 2>/dev/null | xargs -r kill -9 2>/dev/null
		ip netns del $P-$ns 2>/dev/null
		[ -f /etc/netns/$P-$ns/resolv.conf ] && unlink /etc/netns/$P-$ns/resolv.conf && rmdir /etc/netns/$P-$ns
	done
}

VN=0
vlink() { # nsa ifa nsb ifb
	VN=$((VN+1)); local a=${P}v${VN}a b=${P}v${VN}b
	ip link add $a type veth peer name $b
	ip link set $a netns $P-$1; ip -n $P-$1 link set $a name $2; ip -n $P-$1 link set $2 up
	ip link set $b netns $P-$3; ip -n $P-$3 link set $b name $4; ip -n $P-$3 link set $4 up
}
inet() { # ns addr...
	local ns=$1 a; shift
	vlink $ns eth0 wan w-$ns; ip -n $P-wan link set w-$ns master br0
	for a in "$@"; do ip -n $P-$ns addr add $a/24 dev eth0; done
	ip -n $P-$ns route add default via 44.1.0.254
}
resolv() { mkdir -p /etc/netns/$P-$1; echo "nameserver $2" > /etc/netns/$P-$1/resolv.conf; }

up() {
	local ns new
	down; new=up-$(date +%Y%m%d-%H%M%S.%N); mkdir -p $W/$new/log $W/$new/run $W/$new/state $W/$new/hs; ln -sfn $new $D
	for ns in $ALL; do ip netns add $P-$ns; ip -n $P-$ns link set lo up; done
	ip -n $P-wan link add br0 type bridge; ip -n $P-wan link set br0 up
	ip -n $P-wan addr add 44.1.0.254/24 dev br0
	inet ctl 44.1.0.10 44.1.0.53; inet px 44.1.0.20; inet ech 44.1.0.40; inet rB 44.1.0.12; inet natA 44.1.0.21

	vlink natA in0 rA eth0
	ip -n $P-natA addr add 100.72.1.1/24 dev in0
	ip -n $P-rA addr add 100.72.1.2/24 dev eth0; ip -n $P-rA route add default via 100.72.1.1
	x natA sysctl -qw net.ipv4.ip_forward=1
	x natA nft -f - <<-'EOT'
	table ip nat {
	  chain pre { type nat hook prerouting priority dstnat; iifname "eth0" udp dport 41641 dnat to 100.72.1.2; }
	  chain post { type nat hook postrouting priority srcnat; oifname "eth0" masquerade; }
	}
	EOT
	vlink rA br-lan lanA eth0
	ip -n $P-rA addr add 192.168.31.1/24 dev br-lan
	ip -n $P-lanA addr add 192.168.31.10/24 dev eth0; ip -n $P-lanA route add default via 192.168.31.1
	vlink rB lan0 lanB eth0
	ip -n $P-rB addr add 10.216.0.1/21 dev lan0; ip -n $P-rB addr add 44.9.0.1/24 dev lan0
	ip -n $P-lanB addr add 10.216.0.10/21 dev eth0; ip -n $P-lanB addr add 44.9.0.10/24 dev eth0
	ip -n $P-lanB route add default via 10.216.0.1
	ip -n $P-px route add 44.9.0.0/24 via 44.1.0.12   # the public subnet is on the internet, too
	for ns in rA rB; do
		x $ns sysctl -qw net.ipv4.ip_forward=1; x $ns sysctl -qw net.ipv6.conf.all.forwarding=1 2>/dev/null
	done
	fw4

	resolv rA 127.0.0.1; resolv lanA 192.168.31.1; resolv rB 44.1.0.53; resolv px 44.1.0.53; resolv ctl 127.0.0.1

	dns ctl ctl --listen-address=44.1.0.53,127.0.0.1 --address=/ctl.ts.test/44.1.0.10
	# who.test tells which server answered: .1 the router's own dnsmasq, .3 PassWall2's copy of it.
	dns rA main --listen-address=127.0.0.1,192.168.31.1,100.72.1.2 --server=44.1.0.53 --address=/who.test/9.9.9.1
	dns lanB lanB --address=/who.test/9.9.9.2
	dns lanA lanA --address=/who.test/9.9.9.4
	for ns in ech lanA lanB rA; do
		bg $ns http-$ns.log socat TCP4-LISTEN:80,fork,reuseaddr SYSTEM:'echo $SOCAT_PEERADDR'
	done
	bg ech udp-ech.log socat UDP4-RECVFROM:41641,fork,reuseaddr SYSTEM:'echo $SOCAT_PEERADDR'
	cat > $D/run/px.json <<-'EOT'
	{"log":{"loglevel":"warning"},
	 "inbounds":[{"port":8388,"protocol":"shadowsocks","settings":{"method":"aes-256-gcm","password":"lab","network":"tcp,udp"}}],
	 "outbounds":[{"protocol":"freedom"}]}
	EOT
	bg px px.log $BIN/xray run -c $D/run/px.json
	count; headscale
}

dns() { # ns name args...
	local ns=$1 n=$2; shift 2
	bg $ns dns-$n.log dnsmasq -k -C /dev/null -R -h --bind-interfaces --log-facility=- --pid-file= --port=53 "$@"
}

# The router's firewall as fw4 has it where it matters: input_wan drops, own chains are included.
fw4() {
	x rA nft -f - <<-'EOT'
	table inet fw4 {}
	flush table inet fw4
	table inet fw4 {
	  chain input { type filter hook input priority filter; policy accept;
	    ct state established,related accept
	    iifname "eth0" udp dport 41641 accept comment "tsrsd: direct UDP"
	    iifname "eth0" counter drop
	  }
	  chain srcnat { type nat hook postrouting priority srcnat; policy accept;
	    oifname "eth0" masquerade
	  }
	}
	EOT
}

# Count where tsrsd's traffic comes from, the ISP's NAT (direct) or the proxy server: control and
# DERP (tcp 8443) and STUN at ctl, tunnel and hole punching packets at the peer.
count() {
	local ns
	for ns in ctl rB; do x $ns nft -f - <<-'EOT'
	table inet cnt {}
	delete table inet cnt
	table inet cnt {
	  counter tcp_direct {}
	  counter tcp_proxy {}
	  counter stun_direct {}
	  counter stun_proxy {}
	  counter p2p_direct {}
	  counter p2p_proxy {}
	  chain in { type filter hook input priority 0;
	    ip saddr 44.1.0.21 tcp dport 8443 tcp flags & (syn|ack) == syn counter name tcp_direct
	    ip saddr 44.1.0.20 tcp dport 8443 tcp flags & (syn|ack) == syn counter name tcp_proxy
	    ip saddr 44.1.0.21 udp dport 3478 counter name stun_direct
	    ip saddr 44.1.0.20 udp dport 3478 counter name stun_proxy
	    ip saddr 44.1.0.21 udp dport 41641 counter name p2p_direct
	    ip saddr 44.1.0.20 udp dport 41641 counter name p2p_proxy
	  }
	}
	EOT
	done
}
cnt() { x $1 nft list counter inet cnt $2 | awk '/packets/{print $2}'; }

headscale() {
	(cd $D/hs
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 -subj /CN=labca -keyout ca.key -out ca.pem
	openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=ctl.ts.test -keyout ctl.key -out ctl.csr
	printf 'subjectAltName=DNS:ctl.ts.test,IP:44.1.0.10' > ext
	openssl x509 -req -in ctl.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 -extfile ext -out ctl.pem) 2>/dev/null
	cat > $D/hs/policy.json <<-'EOT'
	{"acls":[{"action":"accept","src":["*"],"dst":["*:*"]}],
	 "autoApprovers":{"routes":{"0.0.0.0/0":["lab@"]}}}
	EOT
	cat > $D/hs/config.yaml <<-EOT
	server_url: $CTRL
	listen_addr: 44.1.0.10:8443
	metrics_listen_addr: 127.0.0.1:9090
	noise: {private_key_path: $D/hs/noise.key}
	prefixes: {v4: 100.64.0.0/10, v6: fd7a:115c:a1e0::/48, allocation: sequential}
	derp:
	  server:
	    enabled: true
	    region_id: 999
	    region_code: lab
	    region_name: lab
	    verify_clients: false
	    stun_listen_addr: "44.1.0.10:3478"
	    private_key_path: $D/hs/derp.key
	    automatically_add_embedded_derp_region: true
	    ${DERP_IPV4-ipv4: 44.1.0.10}
	  urls: []
	  paths: []
	disable_check_updates: true
	database: {type: sqlite, sqlite: {path: $D/hs/db.sqlite}}
	tls_cert_path: $D/hs/ctl.pem
	tls_key_path: $D/hs/ctl.key
	log: {level: info}
	policy: {mode: file, path: $D/hs/policy.json}
	dns: {magic_dns: false, base_domain: tail.test, override_local_dns: false, nameservers: {global: []}}
	unix_socket: $D/hs/hs.sock
	EOT
	bg ctl headscale.log $BIN/headscale -c $D/hs/config.yaml serve
	local i; for i in $(seq 40); do [ -S $D/hs/hs.sock ] && x ctl $BIN/headscale -c $D/hs/config.yaml users create lab >/dev/null 2>&1 && break; sleep 0.25; done
	x ctl $BIN/headscale -c $D/hs/config.yaml preauthkeys create -u 1 --reusable -e 24h 2>/dev/null | tail -1 > $D/hs/key
	grep -q . $D/hs/key || { echo "headscale: no key"; tail -5 $D/log/headscale.log; return 1; }
}

peer() { # site B
	mkdir -p $D/state/B
	bg rB tailscaled.log env SSL_CERT_FILE=$D/hs/ca.pem TS_NO_LOGS_NO_SUPPORT=true \
		$BIN/tailscaled --state=$D/state/B/state --socket=$D/state/B/sock --port=41641 --tun=tailscale0
	sleep 1
	x rB env SSL_CERT_FILE=$D/hs/ca.pem $BIN/tailscale --socket=$D/state/B/sock up --login-server=$CTRL \
		--auth-key="$(cat $D/hs/key)" --hostname=siteb --netfilter-mode=off --accept-dns=false --accept-routes \
		--advertise-routes=10.216.0.0/21,44.9.0.0/24 --snat-subnet-routes=false --timeout=30s 2>&1 | grep -vi warning
}
ts() { x rB $BIN/tailscale --socket=$D/state/B/sock "$@"; }

tsrsd_stop() {
	local i; nskill rA ' --state '
	for i in $(seq 60); do ip -n $P-rA link show tsrs0 >/dev/null 2>&1 || break; sleep 0.1; done
}
tsrsd() { # binary args...
	local b=$1; shift
	tsrsd_stop
	bg rA tsrsd.log env TS_EXTRA_CA_FILE=$D/hs/ca.pem TS_AUTH_KEY="$(cat $D/hs/key)" \
		RUST_LOG=info,ts_runtime=debug,tsrsd=debug $b --state $D/state/A.json --control-url $CTRL --hostname sitea \
		--tun tsrs0 --advertise-routes 192.168.31.0/24 --accept-routes --status-file $D/run/status.json "$@"
}
tslog() { sed 's/\x1b\[[0-9;]*m//g' $D/log/tsrsd.log; }

core_stop() { nskill rA 'run/core.json|port=11400' -9; sleep 0.2; }
core() { # xray|sing-box tproxy|redirect fakedns(0|1)
	core_stop
	$L/core-config.py "$@" > $D/run/core.json
	case $1 in
	xray) bg rA core.log $BIN/xray run -c $D/run/core.json ;;
	sing-box) bg rA core.log $BIN/sing-box run -c $D/run/core.json ;;
	esac
	# PassWall2's copy of dnsmasq, asked through the DNS redirect.
	bg rA dns-copy.log dnsmasq -k -C /dev/null -R -h --cache-size=0 --port=11400 --pid-file=$D/run/dns-copy.pid \
		--log-facility=- --address=/who.test/9.9.9.3 "--server=127.0.0.1#15353"
}
pw2() { x rA busybox ash $L/pw2.sh "$@"; }

[ "${LAB_SOURCED:-0}" = 1 ] || "$@"
