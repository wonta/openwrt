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
