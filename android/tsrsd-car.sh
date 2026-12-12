#!/system/bin/sh
# tsrsd on the GS5 head unit (Android 4.4.2, kernel 3.0.35, i.MX6).
# Run as root (via smcd), like the existing openvpn/dropbear helpers in EngineerMode:
#   sh tsrsd-car.sh start|stop|restart|status
#
# Paths follow EngineerMode's deployPublic(): binaries live in /data/local/bin (root:1000 0750),
# busybox applets are symlinked there (`busybox --install -s`), so `ip` is the busybox applet.
#
# First login: put an auth key in $CONF_DIR/authkey (delete it once `status` shows an address),
# or leave it out and read the login URL from the log.

BIN=${BIN:-/data/local/bin}
BB=$BIN/busybox
TSRSD=$BIN/tsrsd
CONF_DIR=${CONF_DIR:-/data/local/tsrsd}   # root-only: node keys live here
STATE=$CONF_DIR/state.json
LOG=${LOG:-/data/local/tmp/tsrsd.log}
PIDF=$CONF_DIR/tsrsd.pid
# Extra arguments, e.g. ADVERTISE=192.168.104.0/24 or HOSTNAME=gs5
[ -f $CONF_DIR/env ] && . $CONF_DIR/env

args() {
	echo --state "$STATE" --tun tsrs0 --ip-cmd "$BIN/ip" --accept-routes \
		${HOSTNAME:+--hostname "$HOSTNAME"} \
		${ADVERTISE:+--advertise-routes "$ADVERTISE"} \
		${DNS:+--dns "$DNS"} \
		${CONTROL_URL:+--control-url "$CONTROL_URL"}
}

running() {
	[ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null
}

start() {
	running && { echo "already running ($(cat "$PIDF"))"; return 0; }
	"$BB" mkdir -p "$CONF_DIR"; "$BB" chmod 700 "$CONF_DIR"
	# Kernel-side forwarding for advertised subnets.
	echo 1 > /proc/sys/net/ipv4/ip_forward
	# Supervisor loop: restart tsrsd if it exits (5s backoff). Detached from this shell.
	"$BB" nohup "$BB" sh -c '
		while :; do
			KEY=""; [ -f "'"$CONF_DIR"'/authkey" ] && KEY=$(cat "'"$CONF_DIR"'/authkey")
			TS_AUTH_KEY="$KEY" RUST_LOG="${RUST_LOG:-info}" "'"$TSRSD"'" '"$(args)"' &
			echo $! > "'"$PIDF"'.child"
			wait $!
			echo "tsrsd exited ($?), restarting in 5s"
			sleep 5
		done' >>"$LOG" 2>&1 &
	echo $! > "$PIDF"
	echo "started ($(cat "$PIDF")), log: $LOG"
}

stop() {
	running && kill "$(cat "$PIDF")" 2>/dev/null
	# SIGTERM lets tsrsd remove its ip rules; the TUN device and its routes go with it.
	[ -f "$PIDF.child" ] && kill "$(cat "$PIDF.child")" 2>/dev/null
	"$BB" sleep 2
	rm -f "$PIDF" "$PIDF.child"
	echo stopped
}

status() {
	if running; then echo "running ($(cat "$PIDF"))"; else echo "not running"; fi
	"$BIN/ip" -4 addr show tsrs0 2>/dev/null | "$BB" grep inet
	"$BB" tail -n 5 "$LOG" 2>/dev/null
}

case "$1" in
	start) start ;;
	stop) stop ;;
	restart) stop; start ;;
	status) status ;;
	*) echo "usage: $0 start|stop|restart|status"; exit 2 ;;
esac
