#!/bin/bash
# Install, upgrade and remove the packages in a real ImmortalWrt x86-64 system (procd, netifd, fw4,
# opkg or apk, LuCI). It runs in a docker container that takes the place of router rA in the lab of
# passwall2/lab.sh, so it logs in to a real headscale and routes to a Go tailscaled peer.
#
#   lab/owrt-pkg.sh 24.10.7|25.12.2 NEWDIR [OLDDIR]
#     NEWDIR, OLDDIR: directories with one tsrsd and one luci-app-tsrsd package each. With OLDDIR
#     the old packages are installed first and then upgraded.
#
# kmod-tun and ip-full are stand-ins (the host's kernel and its ip program): no network in the lab.
# Needs root, docker and what passwall2/lab.sh needs (BIN). KEEP=1 leaves everything running.
# JSDOM=/path/to/node_modules/jsdom also runs the LuCI pages' JavaScript (luci-pages.js).
# Two at a time: give each its own name prefix P and work directory W.
V=$1 NEW=$(realpath "$2") OLD=${3:+$(realpath "$3")}
R=$(cd "$(dirname "$0")/.." && pwd)
P=${P:-ow${V%%.*}} W=${W:-/var/tmp/tsrs-owrt-$V}
LAB_SOURCED=1 . $R/lab/passwall2/lab.sh; set +u
C=$P-owrt
PASS=0 FAIL=0
ok() { PASS=$((PASS+1)); echo "PASS  $*"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL  $*"; }
is() { if [ "$2" = "$3" ]; then ok "$1: $2"; else bad "$1: got '$2', expected '$3'"; fi; }
has() { if grep -qE -e "$3" <<<"$2"; then ok "$1"; else bad "$1: no '$3' in: $(head -c 300 <<<"$2")"; fi; }
o() { docker exec $C sh -c "$*"; }
case $V in 24.10*) FMT=ipk ;; *) FMT=apk ;; esac

stubs() { # kmod-tun and ip-full packages in $D/stub
	mkdir -p $D/stub
	OUT=$D/stub sh -ec '. "$(dirname "$0")/pack-common.sh"; VERSION=1-r1
	if [ $1 = ipk ]; then make_ipk kmod-tun x86_64 kmod-tun.ipk libc kernel stub; else make_apk kmod-tun x86_64 kmod-tun.apk --info description:stub; fi >/dev/null
	rm -r $I $A; mkdir $I $A
	d=$I/usr/lib/lab-ip; mkdir -p $d $I/usr/libexec; ip=$(readlink -f "$(command -v ip)")
	cp -L $ip $(ldd $ip | grep -o "/[^ ]*lib[^ ]*" | grep -v /usr/local) $d/
	printf "#!/bin/sh\nexec /usr/lib/lab-ip/ld-linux-x86-64.so.2 --library-path /usr/lib/lab-ip /usr/lib/lab-ip/ip \"\$@\"\n" > $I/usr/libexec/ip-full
	chmod 755 $I/usr/libexec/ip-full
	echo "ln -sf /usr/libexec/ip-full /sbin/ip" > $A/postinst-pkg
	if [ $1 = ipk ]; then make_ipk ip-full x86_64 ip-full.ipk libc net stub; else make_apk ip-full x86_64 ip-full.apk --info description:stub; fi >/dev/null
	' $R/x $FMT
	mv $D/stub/24.10/* $D/stub/ 2>/dev/null
}

router() { # the container becomes netns $P-rA
	local pid
	docker rm -f $C >/dev/null 2>&1
	docker create --name $C --hostname owrt --privileged --network none \
		immortalwrt/rootfs:x86-64-openwrt-$V /sbin/init >/dev/null || return 1
	cat > $D/network <<-'EOT'
	config interface 'loopback'
		option device 'lo'
		option proto 'static'
		option ipaddr '127.0.0.1'
		option netmask '255.0.0.0'
	config interface 'wan'
		option device 'eth0'
		option proto 'static'
		option ipaddr '100.72.1.2'
		option netmask '255.255.255.0'
		option gateway '100.72.1.1'
		list dns '44.1.0.53'
	config interface 'lan'
		option device 'eth1'
		option proto 'static'
		option ipaddr '192.168.31.1'
		option netmask '255.255.255.0'
	EOT
	docker cp -q $D/network $C:/etc/config/network
	docker cp -q $D/hs/ca.pem $C:/root/ca.pem
	docker cp -q $D/stub $C:/root/stub
	docker cp -q $NEW $C:/root/new
	[ -z "$OLD" ] || docker cp -q $OLD $C:/root/old
	docker start $C >/dev/null; pid=$(docker inspect -f '{{.State.Pid}}' $C)
	ip netns pids $P-rA | xargs -r kill -9 2>/dev/null
	ip -n $P-rA link set br-lan down; ip -n $P-rA link set br-lan name eth1
	ip -n $P-rA link set eth0 netns $pid; ip -n $P-rA link set eth1 netns $pid
	ip netns del $P-rA; ip netns attach $P-rA $pid
	local i; for i in $(seq 40); do o "ubus list network.interface.wan" >/dev/null 2>&1 && break; sleep 0.5; done
	# docker's resolv.conf hides OpenWrt's. The name is a local one: OpenWrt's dnsmasq doesn't forward
	# .test, and the lab's DNS server refuses AAAA questions, which musl takes for no answer at all.
	sleep 3; o "echo nameserver 127.0.0.1 > /etc/resolv.conf; uci add dhcp domain; uci set dhcp.@domain[-1].name=ctl.ts.test; uci set dhcp.@domain[-1].ip=44.1.0.10; uci commit dhcp
		uci set firewall.@defaults[0].flow_offloading=0; uci set firewall.@defaults[0].fullcone=0; uci commit firewall   # needs kernel modules
		/etc/init.d/network restart; sleep 2; /etc/init.d/dnsmasq restart; /etc/init.d/firewall restart" >/dev/null 2>&1; sleep 2
	has "lab: fw4 loads its rules" "$(o "nft list chain inet fw4 forward")" forward_lan
	is "lab: the router resolves names" "$(o "nslookup ctl.ts.test 127.0.0.1 2>/dev/null" | grep -c 44.1.0.10)" 1
}

if [ $FMT = ipk ]; then
	inst() { o "opkg install $* 2>&1"; }
	del() { o "opkg remove $* 2>&1"; }
	ver() { o "opkg status $1" | sed -n 's/^Version: //p'; }
else
	inst() { o "apk add --allow-untrusted --no-network $* 2>&1"; }
	del() { o "apk del --no-network $* 2>&1"; }
	ver() { o "apk list -I $1 2>/dev/null" | sed "s/^$1-\([^ ]*\) .*/\1/"; }
fi
running() { # wait until logged in, then print "pid ip"
	local i; for i in $(seq 100); do o "grep -q '\"state\": *\"running\"' /var/run/tsrsd/status.json" 2>/dev/null && break; sleep 0.3; done
	echo "$(o "pidof /usr/sbin/tsrsd") $(o "/sbin/ip -4 -o addr show tsrs0 2>/dev/null" | awk '{print $4}')"
}
pinged() { x lanA ping -c5 -i0.2 -W2 10.216.0.10 | sed -n 's/.* \([0-9]*\) received.*/\1/p'; }
tunnel() { # name: LAN -> peer's LAN through the package
	local i; for i in $(seq 30); do x lanA ping -c1 -W1 10.216.0.10 >/dev/null 2>&1 && break; done
	is "$1: LAN -> peer's LAN, pings answered" "$(pinged)" 5
}

mkdir -p $W; up || exit 1
peer >/dev/null; stubs; router || exit 1
echo "--- $(o ". /etc/openwrt_release; echo \$DISTRIB_DESCRIPTION \$DISTRIB_ARCH"), $FMT"
out=$(inst /root/stub/*); echo "$out" | sed "/WARNING: opening/d; s/^/    /"; [ -n "$(ver ip-full)" ] || { echo "$out"; exit 1; }

first=${OLD:+old}; first=${first:-new}
echo "--- install ($first)"
out=$(inst /root/$first/*); echo "$out" | sed "/WARNING: opening/d; s/^/    /"
has "installed: tsrsd $(ver tsrsd), luci-app-tsrsd $(ver luci-app-tsrsd)" "$(o "ls /root/$first" | tr '\n' ' ')" "tsrsd.$(ver tsrsd)"
is "enabled at boot" "$(o "ls /etc/rc.d | grep -c tsrsd")" 2
is "not started before it is turned on" "$(o "pidof /usr/sbin/tsrsd")" ""
is "fw4 zone" "$(o "uci -q get firewall.tsrsd.name")" tailscale
o "mkdir -p /etc/tsrsd; cp /root/ca.pem /etc/tsrsd/ca.pem
   uci set tsrsd.main.control_url='$CTRL'; uci set tsrsd.main.hostname=owrt
   uci set tsrsd.main.extra_ca_file=/etc/tsrsd/ca.pem
   uci add_list tsrsd.main.advertise_routes=192.168.31.0/24
   uci commit tsrsd; /etc/init.d/firewall restart" >/dev/null 2>&1
# headscale's keys don't start with tskey-, which tsrsd-login asks for: do what it does by hand.
if o "[ -x /usr/libexec/tsrsd-login ]"; then o "mkdir -p /var/run/tsrsd; echo '$(cat $D/hs/key)' > /var/run/tsrsd/authkey"
else o "uci set tsrsd.main.auth_key='$(cat $D/hs/key)'"; fi
o "uci set tsrsd.main.enabled=1; uci commit tsrsd; /etc/init.d/tsrsd start"
if [ $first = new ]; then set -- $(running)
else sleep 12; set -- $(o "pidof /usr/sbin/tsrsd") $(o "/sbin/ip -4 -o addr show tsrs0 2>/dev/null" | awk '{print $4}'); fi
pid=$1 addr=$2; has "running, pid $pid, address $addr" "$addr" '^100\.64\.'
tunnel "first start"

if [ -n "$OLD" ]; then
	echo "--- upgrade"
	id=$(o "wc -c < /etc/tsrsd/state.json")
	out=$(inst /root/new/*); echo "$out" | sed "/WARNING: opening/d; s/^/    /"
	has "installed: tsrsd $(ver tsrsd), luci-app-tsrsd $(ver luci-app-tsrsd)" "$(o "ls /root/new" | tr '\n' ' ')" "tsrsd.$(ver tsrsd)"
	set -- $(running)
	is "same address" "$2" "$addr"
	is "same state file" "$([ -n "$id" ] && o "test -s /etc/tsrsd/state.json && ls /etc/tsrsd | grep -c bak")" 0
	is "the new program is the one running" "$(o "readlink /proc/$1/exe")" /usr/sbin/tsrsd
	pid=$1
	is "control_url kept" "$(o "uci get tsrsd.main.control_url")" $CTRL
	is "routes kept" "$(o "uci get tsrsd.main.advertise_routes")" 192.168.31.0/24
	is "auth key gone from UCI" "$(o "uci -q get tsrsd.main.auth_key")" ""
	is "still enabled at boot" "$(o "ls /etc/rc.d | grep -c tsrsd")" 2
	is "one fw4 zone" "$(o "uci show firewall" | grep -c "name='tailscale'")" 1
	tunnel "after the upgrade"
fi

echo "--- service"
has "command line" "$(o "tr '\\0' ' ' < /proc/$pid/cmdline")" '--accept-routes --passwall2 --fwmark 0x800ff'
has "fw4: tsrs0 in the zone" "$(o "nft list chain inet fw4 forward")" tsrs0
has "fw4: direct UDP port open on wan" "$(o "nft list chain inet fw4 input_wan")" 'udp dport 41641 .*accept'
has "fw4: DNS across the tailnet" "$(o "nft list chain inet fw4 tsrsd_dns")" 'tsrsd: DNS into the tailnet'
has "peer reaches the router" "$(x rB ping -c3 -i0.2 -W2 ${addr%/*})" ' [123] received'
is "peer LAN -> our LAN" "$(x lanB ping -c3 -i0.2 -W2 192.168.31.10 | grep -c ' 3 received')" 1
has "path to the peer" "$(ts status)" 'owrt.*direct 44\.1\.0\.21:41641'
has "log" "$(o "logread -e tsrsd | tail -n 200")" 'tsrsd\[[0-9]+\]'
o "kill -9 $pid"; sleep 6; set -- $(running)
[ -n "$1" ] && [ "$1" != "$pid" ] && ok "procd restarts it after kill -9" || bad "not restarted"
o "/etc/init.d/tsrsd stop"; sleep 2
is "stop: interface and rules gone" "$(o "/sbin/ip link show tsrs0 2>/dev/null; /sbin/ip rule" | grep -cE 'tsrs0|^52[0-9][0-9]:')" 0
o "/etc/init.d/tsrsd start"; set -- $(running); is "start again: same address" "$2" "$addr"
has "kept by sysupgrade" "$(o "sysupgrade -l" | tr '\n' ' ')" '/etc/config/tsrsd .*/etc/tsrsd/state.json'
echo "    $(o "grep -E 'VmRSS|RssAnon' /proc/$1/status" | tr -s '\t ' ' ' | tr '\n' ' ')"

o "/usr/libexec/tsrsd-login --new browser" | sed 's/^/    /'; sleep 6
has "tsrsd-login --new browser: login link" "$(o "cat /var/run/tsrsd/status.json" | tr '\n' ' ')" 'needs_login.*https://ctl.ts.test:8443/register'
o "/usr/libexec/tsrsd-login restore" | sed 's/^/    /'; set -- $(running); is "tsrsd-login restore: same address" "$2" "$addr"
echo "--- LuCI"
jar=$D/run/cookies; web() { x lanA curl -s --noproxy '*' -m 10 -b $jar -c $jar "$@"; }
web -o /dev/null -d 'luci_username=root&luci_password=' http://192.168.31.1/cgi-bin/luci/
sid=$(awk '/sysauth/{print $7}' $jar | tail -1)
for p in overview settings log; do has "page $p" "$(web http://192.168.31.1/cgi-bin/luci/admin/services/tsrsd/$p)" "tsrsd/$p"; done
rpc() { web -H 'Content-Type: application/json' -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"call\",\"params\":[\"$sid\",\"file\",\"exec\",{\"command\":\"$1\",\"params\":[$2],\"env\":null}]}" http://192.168.31.1/ubus/; }
st=$(rpc /usr/libexec/tsrsd-status "" | jq -r '.result[1].stdout')
is "status page: running, registered" "$(jq -r '"\(.running) \(.registered) \(.daemon | fromjson | .state)"' <<<"$st")" "true true running"
has "log page" "$(rpc /usr/libexec/tsrsd-log '"100"' | jq -r '.result[1].stdout')" 'tsrsd\['
rpc /usr/libexec/tsrsd-ctl '"stop"' >/dev/null; sleep 1
is "stop button" "$(o "pidof /usr/sbin/tsrsd; uci get tsrsd.main.enabled")" 0
rpc /usr/libexec/tsrsd-ctl '"start"' >/dev/null; set -- $(running); is "start button" "$2" "$addr"
if [ -n "${JSDOM:-}" ]; then
	while read -r l; do
		echo "$l" | cut -c1-200
		case $l in PASS*) PASS=$((PASS+1)) ;; FAIL*) FAIL=$((FAIL+1)) ;; esac
	done < <(x lanA env JSDOM="$JSDOM" node "$R/lab/luci-pages.js" "$sid" 2>&1)
fi

echo "--- remove"
out=$(del luci-app-tsrsd tsrsd); echo "$out" | sed "/WARNING: opening/d; s/^/    /"
is "process gone" "$(o "pidof /usr/sbin/tsrsd")" ""
is "files gone" "$(o "find /usr/sbin /usr/libexec /usr/share/luci /usr/share/rpcd /www /etc/init.d /etc/rc.d /lib/upgrade -name '*tsrsd*' ! -type d")" ""
is "node identity still there" "$(o "ls /etc/tsrsd/state.json")" /etc/tsrsd/state.json
echo "    config after removal: $(o "ls /etc/config/tsrsd* 2>/dev/null" | tr '\n' ' ')"
out=$(inst /root/new/*); o "uci set tsrsd.main.control_url='$CTRL'; uci set tsrsd.main.extra_ca_file=/etc/tsrsd/ca.pem; uci set tsrsd.main.enabled=1; uci commit tsrsd; /etc/init.d/tsrsd restart" >/dev/null 2>&1
set -- $(running); is "installed again: same address" "$2" "$addr"

echo "=== $V: PASS=$PASS FAIL=$FAIL"
[ "${KEEP:-0}" = 1 ] || { down; docker rm -f $C >/dev/null; }
[ $FAIL = 0 ]
