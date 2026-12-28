#!/bin/sh
# Run PassWall2's real nftables.sh outside OpenWrt: stand-ins for uci, ubus, jsonfilter and the
# parts of app.sh around it. The rules it creates are PassWall2's own.
#   pw2.sh start tproxy|redirect [ipv6_tproxy] | stop | restart ...
PW2=${PW2:-/home/claude/openwrt-passwall/openwrt-passwall2}
SRC=$PW2/luci-app-passwall2/root/usr/share/passwall2
RUN=${W:-/home/claude/lab}/cur/run/pw2
mkdir -p $RUN/bin /usr/share/passwall2 /lib/functions /var/lock /tmp/log
[ -e /usr/share/passwall2/direct_ip ] || ln -sf $SRC/* /usr/share/passwall2/
: > /lib/functions/network.sh
cat > $RUN/config <<EOC
passwall2.@global[0].enabled='1'
passwall2.@global[0].dns_redirect='${DNS_REDIRECT:-1}'
passwall2.@global[0].localhost_proxy='1'
passwall2.@global[0].client_proxy='1'
passwall2.@global_forwarding[0].accept_icmp='0'
passwall2.mynode.address='44.1.0.20'
passwall2.mynode.port='8388'
passwall2.mynode.protocol='shadowsocks'
firewall.passwall2.path='$RUN/fw.include'
firewall.cfg1=zone
firewall.cfg1.name='lan'
firewall.cfg1.network='lan'
EOC
cat > $RUN/bin/uci <<'EOC'
#!/bin/sh
[ "$1" = -q ] && shift
c=$(dirname "$0")/../config
case $1 in
get) awk -v k="$2" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2); gsub(/^\047|\047$/, "", v); print v; f = 1 } END { exit !f }' "$c" ;;
show) awk -v k="$2" 'index($0, k ".") == 1' "$c" ;;
esac
EOC
printf '#!/bin/sh\n' > $RUN/bin/ubus
cat > $RUN/bin/jsonfilter <<'EOC'
#!/bin/sh
case "$*" in
*'.acl[*].flag'*) echo acl_default ;;
*interface*) echo wan ;;
esac
EOC
chmod +x $RUN/bin/*; PATH=$RUN/bin:$PATH

action=$1; TCP_PROXY_WAY=${2:-tproxy}; PROXY_IPV6=${3:-0}
. /usr/share/passwall2/utils.sh
# One set of run-time files per lab.
TMP_PATH=$RUN/etc TMP_PATH2=$RUN/etc_tmp LOCK_PATH=$RUN LOG_FILE=$RUN/passwall2.log
TMP_ACL_PATH=$TMP_PATH/acl TMP_IFACE_PATH=$TMP_PATH/iface
i18n() { printf "$@"; echo; }
network_get_device() { case $2 in lan) eval "$1=br-lan" ;; wan) eval "$1=eth0" ;; esac; }
network_get_gateway() { eval "$1=100.72.1.1"; }
network_get_ipaddr() { eval "$1=100.72.1.2"; }
network_get_ipaddr6() { eval "$1="; }

# app.sh starts the cores here; lab.sh does that. What the rules need is the DNS port.
acl_node() { set_cache_var ACL_acl_default_dns_port 11400; }

pw2_start() {
	ENABLED_DEFAULT_ACL=1 ENABLED_ACLS=0 NODE=mynode ISP_DNS=44.1.0.53 ACL_JSON=x
	mkdir -p $TMP_PATH $TMP_ACL_PATH/acl_default $TMP_PATH2
	# as app_acl.lua writes them from the default settings
	cat > $TMP_ACL_PATH/acl_default/var <<-EOC
	flag="acl_default"
	remarks="Default"
	tcp_redir_ports="1:65535"
	udp_redir_ports="1:65535"
	node="mynode"
	local_proxy="1"
	client_proxy="1"
	use="acl_default"
	node_remarks="lab"
	redir_port="12345"
	EOC
	printf any > $TMP_ACL_PATH/acl_default/source_list
	source /usr/share/passwall2/nftables.sh start
	wait
}
pw2_stop() { source /usr/share/passwall2/nftables.sh stop; : > $TMP_PATH/var; }
case $action in
start) pw2_start ;;
stop) pw2_stop ;;
restart) (pw2_stop); pw2_start ;;
esac
