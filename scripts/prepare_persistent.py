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
# Do not change other boards or generic odhcpd. board.json must agree with
# the shipped static management LAN; the old DHCP board default disabled
# the DHCP server during first boot.
old = ('\tnetgear,rbs750|\\\n'
       '\tnetgear,wax630|\\\n'
       '\toppo,ckb01)\n'
       '\t\tucidef_set_interface_lan "lan1 lan2" "dhcp"\n'
       '\t\t;;')
new = ('\tnetgear,rbs750|\\\n'
       '\tnetgear,wax630)\n'
       '\t\tucidef_set_interface_lan "lan1 lan2" "dhcp"\n'
       '\t\t;;\n'
       '\toppo,ckb01)\n'
       '\t\tucidef_set_interface "lan" device "lan2" protocol "static" ipaddr "192.168.2.1" netmask "255.255.255.0"\n'
       '\t\tucidef_set_interface "wan" device "lan1" protocol "dhcp"\n'
       '\t\t;;')
put(BOARD, replace_once(BOARD.read_text(), old, new), executable=True)
network = OVERLAY / "etc/config/network"
s = network.read_text()
need("192.168.2.1" in s and "list ports 'lan2'" in s and "list ports 'lan1'" not in s, "Unexpected baseline LAN")
need(not re.search(r"^\s*config interface ['\"]?wan['\"]?\s*$", s, re.M), "Unexpected WAN in RAM baseline")
put(network, s.rstrip() + """
    
config device
	option name 'br-wan'
	option type 'bridge'
	list ports 'lan1'

config interface 'wan'
	option device 'br-wan'
	option proto 'dhcp'
""")
release = OVERLAY / "etc/ckb01-release"
release_text = replace_once(release.read_text(), "CKB01 RAM-only Wi-Fi candidate: NOT FOR FLASHING",
                            "CKB01 persistent Wi-Fi candidate: NOT HARDWARE VALIDATED")
release_text = replace_once(release_text, "Version: ram-candidate-", "Version: persistent-candidate-")
put(release, release_text + "No automatic installation; new namespace requires explicit activation.\n")
for command in ("sysupgrade", "firstboot", "jffs2reset", "factoryreset", "mtd", "fw_setenv"):
    put(OVERLAY / "sbin" / command, '#!/bin/sh\nprintf "%s\\n" "Disabled in CKB01 persistent candidate" >&2\nexit 1\n', True)
# Preserve generic mount_root/fstab suppression; only the narrow CKB01 hook
# may mount the pre-existing SDX55 ext4 volume.
files = {
    "lib/functions/ckb01-persist.sh": False,
    "lib/preinit/79_ckb01_persist": False,
    "usr/sbin/ckb01-persist": True,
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
