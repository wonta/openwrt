#!/usr/bin/env python3
"""Stage only the known RAM-test overlay in an isolated OpenWrt build tree."""
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

REPO = pathlib.Path(__file__).resolve().parents[1]
LOCK = json.loads((REPO / "source-lock.json").read_text(encoding="utf-8"))
WORK = REPO / "build-work"
SOURCE = WORK / "ckb01"
OPENWRT = WORK / "openwrt"

def require(condition, message):
    if not condition:
        raise SystemExit(message)

def git_head(path):
    return subprocess.check_output(["git", "-C", str(path), "rev-parse", "HEAD"], text=True).strip()

def write(path, data, executable=False):
    require(not path.is_symlink(), f"Unexpected symlink: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(data, encoding="utf-8")
    if executable:
        path.chmod(0o755)

def replace_once(data, old, new, name):
    require(data.count(old) == 1, f"Expected exact source anchor for {name}")
    return data.replace(old, new, 1)

for path, obj in [(SOURCE, LOCK["ckb01_source"]), (OPENWRT, LOCK["openwrt_source"])]:
    require(path.resolve() == path and path.is_dir(), f"Unexpected tree: {path}")
    require(git_head(path) == obj["commit"], f"Wrong pinned commit: {path}")
overlay = OPENWRT / "files"
require(not overlay.exists(), "Refusing to overwrite an existing rootfs overlay")
whitelist = (
    "etc/ckb01-release", "etc/config/dhcp", "etc/config/firewall",
    "etc/config/network", "etc/config/uhttpd", "etc/inittab", "etc/preinit",
    "etc/sysctl.d/12-zram.conf", "etc/uci-defaults/99-ckb01-zram",
    "lib/preinit/06_ckb01_hb", "lib/preinit/82_config_generate",
    "usr/sbin/ckb01-hb-start",
)
for relative in whitelist:
    src, dst = SOURCE / "files" / relative, overlay / relative
    require(src.is_file() and not src.is_symlink(), f"Missing or linked public source file: {relative}")
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst)

# Never copy the OEM RPC runtime, settings restoration, apps or autosave.
# Set a LuCI default, not a language lock. The four language choices remain
# available. The pinned dispatcher maps this catalog key to zh-cn.
luci_decl = OPENWRT / "feeds/luci/modules/luci-base/root/etc/config/luci"
luci = replace_once(luci_decl.read_text(), "option lang 'auto'", "option lang 'zh-cn'", "LuCI default")
write(overlay / "etc/config/luci", luci)
# Apply only to newly generated radio sections of this device image. The
# stock generator skips radios already configured; existing settings are not
# overwritten. Country JP is retained when a radio appears later via hotplug.
wifi_decl = OPENWRT / "package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
wifi = wifi_decl.read_text()
wifi = replace_once(wifi,
                    "if (provision_country)\n\t\t\tcountry = provision_country;",
                    "if (provision_country)\n\t\t\tcountry = provision_country;\n"
                    "\n\t\t// CKB01 candidate: use Japanese regulatory country, no open default AP.\n"
                    "\t\tcountry = 'JP';\n\t\tdefaults = null;",
                    "CKB01 wireless defaults")
write(overlay / "lib/wifi/mac80211.uc", wifi, executable=True)

network = overlay / "etc/config/network"
s = network.read_text()
s = replace_once(s, "\tlist ports 'lan1'\n", "", "isolated LAN2")
s = replace_once(s, "option ipaddr '192.168.1.1'", "option ipaddr '192.168.2.1'", "LAN")
write(network, s)
repo_commit = os.environ.get("GITHUB_SHA", "")
run_id = os.environ.get("GITHUB_RUN_ID", "")
run_attempt = os.environ.get("GITHUB_RUN_ATTEMPT", "")
require(re.fullmatch(r"[0-9a-f]{40}", repo_commit), "Invalid GitHub build commit")
require(run_id.isdecimal() and run_attempt.isdecimal(), "Invalid GitHub run identity")
write(overlay / "etc/ckb01-release",
      "CKB01 RAM-only Wi-Fi candidate: NOT FOR FLASHING\n"
      f"Version: ram-candidate-{run_id}-{run_attempt}\n"
      f"Repository commit: {repo_commit}\n"
      f"OpenWrt: {LOCK['openwrt_source']['commit']}\n"
      f"CKB01 adaptations: {LOCK['ckb01_source']['commit']}\n"
      "No device-specific settings; candidate requires actual hardware validation.\n")
write(overlay / "etc/config/fstab",
      "config global\n\toption anon_mount '0'\n\toption anon_swap '0'\n"
      "\toption auto_mount '0'\n\toption auto_swap '0'\n")
# The hybrid init script makes the RAM tmpfs + read-only squashfs itself.
# Remove the two known generic preinit/late boot physical storage paths.
base = OPENWRT / "package/base-files/files"
mount_root = (base / "lib/preinit/80_mount_root").read_text()
require('boot_hook_add preinit_main do_mount_root' in mount_root,
        "Unreviewed preinit mount_root source")
write(overlay / "lib/preinit/80_mount_root",
      "# Air5 RAM test: never mount or restore a physical rootfs.\n:\n")
done = (base / "etc/init.d/done").read_text()
done = replace_once(done, "\tmount_root done\n",
                    "\t# RAM test: no persistent mount_root transition.\n", "done")
write(overlay / "etc/init.d/done", done, executable=True)
for command in ("sysupgrade", "firstboot", "jffs2reset", "factoryreset", "mtd", "fw_setenv"):
    write(overlay / f"sbin/{command}",
          '#!/bin/sh\nprintf "%s\\n" "Disabled in RAM-only test image" >&2\nexit 1\n',
          executable=True)
seed = (SOURCE / "config.seed").read_text()
fragment = (REPO / "config-ram.fragment").read_text()
keys = set()
for line in fragment.splitlines():
    m = re.match(r"(?:# )?(CONFIG_[A-Za-z0-9_+-]+)(?:=| is not set)", line)
    if m:
        keys.add(m.group(1))
lines = [line for line in seed.splitlines() if not any(
    line.startswith(key + "=") or line == "# " + key + " is not set" for key in keys)]
write(OPENWRT / ".config", "\n".join(lines) + "\n" + fragment)
print("Prepared RAM overlay: explicit public whitelist; no automatic modem backup/restore/save")
