#!/bin/sh
# What the package's init script does with a given config, without OpenWrt: prints the tsrsd
# command line and writes the nftables files into a directory.
#   init-args.sh DIR [option=value ...]
INIT=${INIT:-$(dirname "$0")/../../openwrt/tsrsd/files/tsrsd.init}
DIR=$1; shift; OPTS="$*"
mkdir -p "$DIR"
opt() { local o; for o in $OPTS; do case $o in "$1="*) echo "${o#*=}"; return ;; esac; done; echo "$2"; }
config_load() { :; }
config_get() { eval "$1=\$(opt \"$3\" \"$4\")"; }
config_get_bool() { eval "$1=\$(opt \"$3\" \"$4\")"; }
config_list_foreach() { local v; for v in $(opt "$2" "" | tr , ' '); do $3 "$v"; done; }
uci() { return 1; }
nft() { return 0; }
procd_open_instance() { CMD=; }
procd_set_param() { [ "$1" = command ] && { shift; CMD="$*"; }; }
procd_append_param() { [ "$1" = command ] && { shift; CMD="$CMD $*"; }; }
procd_close_instance() { echo "$CMD"; }
. "$INIT"
RUN_DIR=$DIR STATUS_FILE=$DIR/status.json KEY_FILE=$DIR/authkey
SNAT_FILE=$DIR/90-tsrsd-snat.nft DNS_FILE=$DIR/90-tsrsd-dns.nft PORT_FILE=$DIR/90-tsrsd-port.nft
OPTS="$OPTS state_file=$DIR/state.json"
start_service
