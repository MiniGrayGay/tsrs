#!/usr/bin/env python3
"""Compare case.sh results of this package (modes direct/proxy) with what they should be.
usage: check.py OUTDIR"""
import glob, os, re, sys

DIRECT_PATH = r"44\.1\.0\.21:41641"
EXPECT = {
    "direct UDP port": r"0\.0\.0\.0:41641",
    "LAN -> peer LAN": "0% loss, then 0% loss",
    "tunnel packets reach the peer": r"direct [1-9]\d*, proxy 0",
    "peer's path to us": "direct " + DIRECT_PATH,
    "STUN mapping": DIRECT_PATH + r" x\d+ *",
    "LAN UDP to :41641, before tsrsd": r"44\.1\.0\.20",
    "LAN UDP to :41641, tsrsd running": r"44\.1\.0\.20",
    "LAN -> peer's private subnet, seen as": r"192\.168\.31\.10",
    "LAN -> peer's public subnet, seen as": r"192\.168\.31\.10",
    "router -> peer's public subnet, seen as": r"100\.64\.0\.2",
    "peer LAN -> our LAN, seen as": r"10\.216\.0\.10",
    "DNS: LAN asks peer's server": "siteB",
    "DNS: peer asks our LAN's server": "lanA",
    "DNS: peer asks this router": "PassWall2",
    "still proxied: LAN web, router web": r"44\.1\.0\.20, 44\.1\.0\.20",
    "PassWall2 restart, tunnel meanwhile": "0% loss",
    "after it, tunnel packets": r"direct [1-9]\d*, proxy 0, path direct " + DIRECT_PATH,
    "STUN requests": r"direct [1-9]\d*, proxy 0",
    "state": "running",
}
bad = 0
files = [f for f in sorted(glob.glob(sys.argv[1] + "/*.txt")) if not os.path.basename(f).startswith("old")]
for f in files:
    name = os.path.basename(f)[:-4]
    text = open(f).read()
    want = dict(EXPECT)
    # Control + DERP: as the switch says; with FakeDNS control's name still leads through the proxy.
    want["control + DERP connections"] = (
        r"direct 0, proxy [1-9]\d*" if name.startswith("proxy")
        else r"direct [1-9]\d*, proxy [1-9]\d*" if name.endswith("-1")
        else r"direct [1-9]\d*, proxy 0")
    for key, value in want.items():
        got = [l[len(key) + 2:] for l in text.splitlines() if l.startswith(key + ": ")]
        if len(got) != 1 or not re.fullmatch(value, got[0]):
            print(f"{name}: {key}: {got}")
            bad += 1
print(f"{len(files)} cases, {len(EXPECT) + 1} checks each, {bad} mismatches")
sys.exit(bad != 0)
