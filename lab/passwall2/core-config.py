#!/usr/bin/env python3
"""Core config like the one PassWall2 generates (util_xray.lua / util_sing-box.lua) for a global
proxy node. usage: core-config.py xray|sing-box tproxy|redirect [fakedns 0|1]"""
import json, os, sys

core, way = sys.argv[1], sys.argv[2]
fake = len(sys.argv) > 3 and sys.argv[3] == "1"
W = os.environ.get("W", "/home/claude/lab")
PORT, DNS_PORT = 12345, 15353

if core == "xray":
    mark = {"sockopt": {"mark": 255}}

    def redir(tag, net, tproxy):
        return {"tag": tag, "port": PORT, "protocol": "dokodemo-door",
                "settings": {"network": net, "followRedirect": True},
                "streamSettings": {"sockopt": {"tproxy": tproxy}},
                "sniffing": {"enabled": fake, "destOverride": ["fakedns"], "metadataOnly": True}}

    cfg = {
        "log": {"loglevel": "info"},
        "dns": {"servers": ["fakedns"] if fake else ["tcp://44.1.0.53:53"], "queryStrategy": "UseIPv4", "tag": "dns-global"},
        "inbounds": [
            redir("tcp_redir", "tcp", way), redir("udp_redir", "udp", "tproxy"),
            {"tag": "dns-in", "listen": "127.0.0.1", "port": DNS_PORT, "protocol": "dokodemo-door",
             "settings": {"address": "44.1.0.53", "port": 53, "network": "tcp,udp"}},
        ],
        "outbounds": [
            {"tag": "default", "protocol": "shadowsocks", "streamSettings": mark,
             "settings": {"servers": [{"address": "44.1.0.20", "port": 8388, "method": "aes-256-gcm", "password": "lab"}]}},
            {"tag": "direct", "protocol": "freedom", "streamSettings": mark},
            {"tag": "dns-out", "protocol": "dns"},
        ],
        "routing": {"rules": [{"type": "field", "inboundTag": ["dns-in"], "outboundTag": "dns-out"}]},
    }
    if fake:
        cfg["fakedns"] = [{"ipPool": "198.18.0.0/16", "poolSize": 65535}]
else:
    tp = {"type": "tproxy", "tag": "tproxy", "listen": "::", "listen_port": PORT}
    inb = [tp]
    if way != "tproxy":
        inb.insert(0, {"type": "redirect", "tag": "redirect_tcp", "listen": "::", "listen_port": PORT})
        tp.update(tag="tproxy_udp", network="udp")
    inb.append({"type": "direct", "tag": "dns-in", "listen": "127.0.0.1", "listen_port": DNS_PORT})
    servers = [{"type": "tcp", "tag": "remote", "server": "44.1.0.53", "detour": "default"}]
    if fake:
        servers.append({"type": "fakeip", "tag": "fake", "inet4_range": "198.18.0.0/16", "inet6_range": "2001:2::/48"})
    cfg = {
        "log": {"level": "info", "timestamp": True},
        "dns": {"servers": servers, "strategy": "ipv4_only",
                "rules": [{"query_type": ["A", "AAAA"], "server": "fake"}] if fake else [], "final": "remote"},
        "inbounds": inb,
        "outbounds": [
            {"type": "shadowsocks", "tag": "default", "server": "44.1.0.20", "server_port": 8388,
             "method": "aes-256-gcm", "password": "lab", "detour": "direct"},
            {"type": "direct", "tag": "direct", "routing_mark": 255},
        ],
        "route": {"rules": [{"action": "sniff"}, {"inbound": "dns-in", "action": "hijack-dns"}], "final": "default"},
        "experimental": {"cache_file": {"enabled": True, "store_fakeip": True, "path": W + "/cur/run/sb.db"}},
    }
print(json.dumps(cfg, indent=1))
