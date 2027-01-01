#!/usr/bin/env python3
"""Stage an independent persistent candidate; RAM staging remains unchanged."""
import os
import pathlib
import re
import shutil
import subprocess
import sys

REPO = pathlib.Path(__file__).resolve().parents[1]
OW = REPO / "build-work/openwrt"
OVERLAY = OW / "files"
BOARD = OW / "target/linux/qualcommax/ipq807x/base-files/etc/board.d/02_network"

def need(ok, message):
    if not ok:
        raise SystemExit(message)

def replace_once(s, old, new):
    need(s.count(old) == 1, "Pinned source anchor changed")
    return s.replace(old, new, 1)

def put(path, data, executable=False):
    need(not path.is_symlink(), f"Unexpected symlink: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(data, encoding="utf-8")
    if executable:
        path.chmod(0o755)

subprocess.run([sys.executable, str(REPO / "scripts/prepare_ram.py")], check=True)
# Board-level static LAN + isolated WAN, shared with public-rootfs preflight.
from stage_persistent_network import stage
stage(BOARD, OVERLAY / "etc/config/network", OW / "package/base-files/files/bin/config_generate")
release = OVERLAY / "etc/ckb01-release"
release_text = replace_once(release.read_text(), "CKB01 RAM-only Wi-Fi candidate: NOT FOR FLASHING",
                            "CKB01 persistent Wi-Fi candidate: NOT HARDWARE VALIDATED")
release_text = replace_once(release_text, "Version: ram-candidate-", "Version: persistent-candidate-")
put(release, release_text + "No automatic installation; explicit install creates the compatible namespace before committing the verified boot image.\n")
for command in ("sysupgrade", "firstboot", "jffs2reset", "factoryreset", "mtd", "fw_setenv"):
    put(OVERLAY / "sbin" / command, '#!/bin/sh\nprintf "%s\\n" "Disabled in CKB01 persistent candidate" >&2\nexit 1\n', True)
# Preserve generic mount_root/fstab suppression; only the narrow CKB01 hook
# may mount the pre-existing SDX55 ext4 volume.
files = {
    "lib/functions/ckb01-persist.sh": False,
    "lib/functions/ckb01-install.sh": False,
    "lib/functions/ckb01-install-fit.sh": False,
    "lib/functions/ckb01-install-transaction.sh": False,
    "lib/preinit/79_ckb01_persist": False,
    "usr/sbin/ckb01-persist": True,
    "usr/sbin/ckb01-level-led": True,
    "etc/init.d/ckb01-level-led": True,
    "etc/uci-defaults/98-ckb01-leds": True,
    "etc/rc.button/BTN_0": True,
}
for rel, executable in files.items():
    src = REPO / "persistent/overlay" / rel
    need(src.is_file() and not src.is_symlink(), "Unexpected source " + rel)
    put(OVERLAY / rel, src.read_text(), executable)
itb = REPO / "build-work/askbox-public-v1.0.0.itb"
subprocess.run([sys.executable, str(REPO / "scripts/extract_oem_runtime.py"),
                "--itb", str(itb), "--rootfs", str(OVERLAY)], check=True)
fragment = (REPO / "config-persistent.fragment").read_text()
keys = {m.group(1) for line in fragment.splitlines()
        if (m := re.match(r"(?:# )?(CONFIG_[A-Za-z0-9_+-]+)(?:=| is not set)", line))}
cfg = OW / ".config"
lines = [line for line in cfg.read_text().splitlines()
         if not any(line.startswith(k + "=") or line == "# " + k + " is not set" for k in keys)]
put(cfg, "\n".join(lines) + "\n" + fragment)
print("Prepared distinct persistent candidate: old ext4 retained, explicit activation required")

# Patch the pinned template before LuCI compiles it.
header = OW / "feeds/luci/themes/luci-theme-bootstrap/ucode/template/themes/bootstrap/header.ut"
template = header.read_text()
anchor = "\tconst darkpref"
template = replace_once(template, anchor, "\t// CKB01: the root stays in RAM; settings live on a separate ext4 overlay.\n\tconst ckbfs = require('fs');\n\tconst active = trim(ckbfs.readfile('/tmp/ckb01-persist.state') || '');\n\tconst mounts = ckbfs.readfile('/proc/mounts') || '';\n\tconst saved = boardinfo.board_name == 'oppo,ckb01' &&\n\t\tindex(active, 'PERSISTENT_ACTIVE ') == 0 &&\n\t\tindex(mounts, ' /mnt/ckb01-persist ext4 rw,') >= 0 &&\n\t\tindex(mounts, 'ckb01-etc /etc overlay rw,') >= 0 &&\n\t\tindex(mounts, 'upperdir=/mnt/ckb01-persist/wonta-persistent/v1/' + substr(active, 18) + '/upper/etc,') >= 0;\n" + anchor)
put(header, replace_once(template, 'boardinfo.rootfs_type == "initramfs"',
                         'boardinfo.rootfs_type == "initramfs" && !saved'))
put(OVERLAY / "etc/uci-defaults/99-ckb01-ipv6", """#!/bin/sh
(
set -e
if uci -q get network.wan6 >/dev/null; then exit 0; fi
uci set network.wan6=interface
uci set network.wan6.device=@wwan
uci set network.wan6.proto=dhcpv6
uci set network.wan6.reqaddress=try
uci set network.wan6.reqprefix=auto
uci commit network
uci set dhcp.wan6=dhcp
uci set dhcp.wan6.interface=wan6
uci set dhcp.wan6.master=1
uci set dhcp.wan6.ra=hybrid
uci set dhcp.wan6.ndp=hybrid
uci set dhcp.wan6.dhcpv6=hybrid
uci set dhcp.lan.ra=hybrid
uci set dhcp.lan.ndp=hybrid
uci set dhcp.lan.dhcpv6=hybrid
uci commit dhcp
)
""", True)

# Keep the two stock tables. Observations never become DHCP leases.
luci = OW / "feeds/luci"
view = luci / "modules/luci-mod-status/htdocs/luci-static/resources/view/status/include/40_dhcp.js"
source = view.read_text()
source = replace_once(source, "network.fetchFingerprints(),", "network.fetchFingerprints(),\n\t\t\tL.resolveDefault(network.fetchHostHints(), {}),")
source = replace_once(source, "host_hints, ufp_list])", "host_hints, ufp_list, raw])")
source = replace_once(source, "host_hints, ufp_list);", "host_hints, ufp_list, raw);")
source = replace_once(source, "renderLeases(leaseinfo, hosts, macaddr)", "renderLeases(leaseinfo, hosts, macaddr, raw)")
source = replace_once(source, "\t\tif (leases4.length == 0 && leases6.length == 0)", r"""		const known = new Set();
		const key = addr => validation.parseIPv6(String(addr).split('/')[0])?.join(':');
		for (const lease of leases6)
			for (const addr of L.toArray(lease.ip6addrs ?? lease.ip6addr))
				known.add(key(addr));

		const detected = [];
		for (const [mac, hint] of Object.entries(raw || {})) {
			const addresses = [];
			for (const entry of L.toArray(hint?.ip6addrs ?? hint?.ipv6)) {
				const addr = String(entry).split('/')[0];
				const id = key(addr);
				if (!id || known.has(id) || !/^(?:[23][0-9a-f]{3}|f[cd][0-9a-f]{2}):/i.test(addr))
					continue;
				known.add(id);
				addresses.push(E('div', {}, document.createTextNode(addr)));
			}
			if (addresses.length)
				detected.push([
					...(dhcptools.odhcpdServesDHCPv6() ? ['-'] : []),
					document.createTextNode(hint.name || mac), E('div', { 'data-source': 'ckb01-host-hints' }, addresses),
					'-', '-', ...(L.hasViewPermission() ? [''] : [])
				]);
		}
		if (!detected.length && leases4.length == 0 && leases6.length == 0)""")
source = replace_once(source, "if (dhcptools.odhcpdServesDHCPv6())", "if (detected.length || dhcptools.odhcpdServesDHCPv6())")
source = replace_once(source, "}),\n\t\t\t\tE('em', _('No self-generated", "}).concat(detected),\n\t\t\t\tE('em', _('No self-generated")
put(view, source)

# Rotate the compiled LuCI asset query even when rebuilding the same feed.
mk = luci / "luci.mk"
rule = '?v=$(if $(PKG_VERSION),$(PKG_VERSION),$(PKG_SRC_VERSION))'
data = mk.read_text()
need(data.count(rule) == 2, "LuCI asset rules changed")
put(mk, data.replace(rule, rule + "-ckb01v2"))
