#!/usr/bin/env python3
"""Fail-closed inspection of the distinct persistent candidate FIT, actual kernel and rootfs."""
import gzip
import json
import hashlib
import os
import pathlib
import re
import shlex
import subprocess
import sys
from ram_archive import recover_embedded_archive

if len(sys.argv) != 5:
    sys.exit("usage: verify_persistent.py final.itb expected-rootfs.squashfs manifest audit-dir")
fit, expected_sq, manifest, audit = map(pathlib.Path, sys.argv[1:])
def require(ok, message):
    if not ok:
        raise SystemExit(message)
def run(*args):
    return subprocess.check_output([str(x) for x in args])
def text(*args):
    return run(*args).decode(errors="strict").strip()
def sha(data):
    return hashlib.sha256(data).hexdigest()
def fdt_get(node, property_name, kind="s"):
    return text("fdtget", "-t", kind, fit, node, property_name)

require(0 < fit.stat().st_size < 35000000, "FIT size exceeds conservative candidate cap")
(audit / "fit-report.txt").write_bytes(run("dumpimage", "-l", fit))
nodes = text("fdtget", "-l", fit, "/images").splitlines()
images = {}
for i, n in enumerate(nodes):
    t = fdt_get("/images/" + n, "type")
    require(t not in images, "Ambiguous FIT image types")
    images[t] = (i, n)
require(set(images) == {"kernel", "flat_dt"}, "Expected only kernel and DTB in FIT")
ki, kn = images["kernel"]
di, dn = images["flat_dt"]
require(fdt_get("/images/" + kn, "compression") == "gzip", "Unexpected kernel compression")
require(int(fdt_get("/images/" + kn, "load", "x"), 16) == 0x41000000, "Unexpected kernel load")
require(int(fdt_get("/images/" + kn, "entry", "x"), 16) == 0x41000000, "Unexpected kernel entry")
conf = fdt_get("/configurations", "default")
require(fdt_get("/configurations/" + conf, "kernel") == kn, "FIT config does not select verified kernel")
require(fdt_get("/configurations/" + conf, "fdt") == dn, "FIT config does not select verified DTB")
kernel_gz, dtb = audit / "fit-kernel.gz", audit / "fit-device.dtb"
run("dumpimage", "-T", "flat_dt", "-p", str(ki), "-o", kernel_gz, fit)
run("dumpimage", "-T", "flat_dt", "-p", str(di), "-o", dtb, fit)
compat = text("fdtget", "-t", "s", dtb, "/", "compatible")
require("oppo,ckb01" in compat.split(), "Wrong device DTB")
dts = text("dtc", "-I", "dtb", "-O", "dts", dtb)
parts = re.findall(r"partition@[^\s{]+\s*\{([^{}]*)\}", dts, flags=re.DOTALL)
require(len(parts) >= 11, "Expected CKB01 SPI partitions are missing")
require(all(re.search(r"\bread-only\s*;", part) for part in parts), "Writable partition in candidate DTB")
(audit / "device.dts").write_text(dts)
raw = gzip.decompress(kernel_gz.read_bytes())
require(len(raw) < 0x03000000, "Decompressed kernel exceeds conservative U-Boot gap (0x41000000->0x44000000)")

# Linux 6.18 usr/initramfs_data.S includes usr/initramfs_inc_data (no suffix).
# Require the exact payload in the extracted kernel before decompressing it.
build_work = pathlib.Path(__file__).resolve().parents[1] / "build-work"
root = build_work / "openwrt/build_dir"
candidates = []
for blob in sorted(root.glob("target-*/linux-qualcommax_ipq807x/linux-*/usr/initramfs_inc_data")):
    sibling = blob.with_name("initramfs_data.cpio")
    candidates.append((str(blob), blob.read_bytes(),
                       sibling.read_bytes() if sibling.is_file() else None))
try:
    archive = recover_embedded_archive(raw, candidates)
except ValueError as exc:
    raise SystemExit(f"No verifiable embedded rootfs in final FIT kernel: {exc}") from exc
# Assert ALL nodes in the actual archive match the generated public
# cpio declaration, including /init bytes and symlink targets.
declared = {}
for line in (build_work / "initramfs.cpio-list").read_text().splitlines():
    if line.startswith("#") or not line.strip():
        continue
    words = shlex.split(line)
    kind, name = words[0], words[1].lstrip("./")
    require(name not in declared, f"Duplicate declared CPIO node: {name}")
    declared[name] = (kind, words)
require(set(archive) == set(declared), "Actual CPIO nodes differ from declaration")
for name, (kind, args) in declared.items():
    mode, data, uid, gid, major, minor = archive[name]
    mode_index = 3 if kind in {"file", "slink"} else 2
    require(mode & 0o7777 == int(args[mode_index], 8) and
            uid == int(args[mode_index + 1]) and gid == int(args[mode_index + 2]),
            f"Embedded CPIO mode/owner differs: {name}")
    if kind == "file":
        require(mode & 0o170000 == 0o100000, f"Not a regular file: {name}")
        require(data == pathlib.Path(args[2]).read_bytes(), f"Embedded CPIO file changed: {name}")
    elif kind == "slink":
        require(mode & 0o170000 == 0o120000 and data == args[2].encode() + b"\0",
                f"Embedded CPIO link differs: {name}")
    elif kind == "dir":
        require(mode & 0o170000 == 0o040000 and not data, f"Wrong CPIO dir: {name}")
    elif kind == "nod":
        device_type = {"c": 0o020000, "b": 0o060000}.get(args[5])
        require(mode & 0o170000 == device_type and not data and
                major == int(args[6]) and minor == int(args[7]), f"Wrong CPIO node: {name}")
    else:
        raise SystemExit(f"Unexpected CPIO type: {kind}")
require(archive["init"][1] == (build_work / "ckb01/tools/initramfs-init").read_bytes(),
        "Actual FIT /init differs from pinned RAM loader")
sq = archive["rootfs.squashfs"][1]
require(sha(sq) == sha(expected_sq.read_bytes()), "Final embedded rootfs hash mismatch")
sq_path = audit / "verified-rootfs.squashfs"
sq_path.write_bytes(sq)
listing = text("unsquashfs", "-l", sq_path)
files = set()
for line in listing.splitlines():
    if line.startswith("squashfs-root/"):
        files.add(line[len("squashfs-root/"):])
require(files, "Could not list actual SquashFS")
for directory in ("bin", "etc", "lib", "opt", "root", "sbin", "usr", "www"):
    require(directory in files, "Missing persistent lower directory: " + directory)
def actual(path):
    require(path in files, f"Required file not present: {path}")
    return run("unsquashfs", "-cat", sq_path, path).decode(errors="replace")
# Block the known automatic and manual persistence paths.
deny_names = {
    "ckb01-settings", "ckb01-autosave", "ckb01-apps", "ckb01-autosaved",
    "ckb01-save", "ckb01-autopersist", "ckb01-backup-itb",
    "ckb01-overlay", "ckb01-install-itb", "uas.ko",
}
for file in files:
    name = file.rsplit("/", 1)[-1]
    require(name not in deny_names and not any(name.endswith(x) for x in deny_names if x.startswith("ckb01-")),
            f"Forbidden persistence or block storage path: {file}")
    require(not file.startswith("usr/lib/oatp"), "Unexpected OEM RPC runtime")
# Confirm exact public OEM payload in the ACTUAL embedded SquashFS.
repo = pathlib.Path(__file__).resolve().parents[1]
runtime = json.loads((repo / "persistent/runtime-lock.json").read_text())
prefix = runtime["prefix"]
expected = {prefix + "/" + name for name in runtime["files"]}
allowed_runtime_nodes = expected | {prefix, prefix + "/bin", prefix + "/lib"}
require({p for p in files if p == prefix or p.startswith(prefix + "/")} == allowed_runtime_nodes,
        "OEM runtime tree is not exactly the locked public closure")
long_listing = text("unsquashfs", "-lln", sq_path).splitlines()
# Upper directory metadata must match the actual ROM directories it overlays.
# The fixed modes in ckb01_create_namespace are verified against final bytes,
# not against the unprivileged host user who built/extracted the files.
for dirname in ("etc", "root", "opt", "bin", "lib", "sbin", "usr", "www", "etc/config"):
    node = "squashfs-root/" + dirname
    hits = [line for line in long_listing if line.endswith(" " + node)]
    mode = "drwxr-x---" if dirname == "root" else "drwxr-xr-x"
    require(len(hits) == 1 and re.match(r"^" + mode + r"\s+0/0\s+", hits[0]),
            "ROM directory metadata differs from persistent upper: " + dirname)
for name, item in runtime["files"].items():
    node = "squashfs-root/" + prefix + "/" + name
    hits = [line for line in long_listing if line.endswith(" " + node)]
    require(len(hits) == 1 and re.match(r"^-rwxr-xr-x\s+0/0\s+", hits[0]),
            "OEM runtime is not a root-owned regular 0755 file: " + name)
    data = run("unsquashfs", "-cat", sq_path, prefix + "/" + name)
    require(len(data) == item["size"] and sha(data) == item["sha256"], "Wrong OEM payload: " + name)
# Every new command/hook in the embedded rootfs must match the staged source.
for name in ("lib/functions/ckb01-persist.sh", "lib/functions/ckb01-install.sh", "lib/functions/ckb01-install-fit.sh", "lib/functions/ckb01-install-transaction.sh", "lib/preinit/79_ckb01_persist", "usr/sbin/ckb01-persist",
             "usr/sbin/ckb01-level-led", "etc/init.d/ckb01-level-led", "etc/uci-defaults/98-ckb01-leds", "etc/rc.button/BTN_0"):
    require(run("unsquashfs", "-cat", sq_path, name) ==
            (repo / "persistent/overlay" / name).read_bytes(), "Persistence code differs: " + name)
require("usr/sbin/ckb01-hb" in files and "lib/preinit/06_ckb01_hb" in files, "Lost required heartbeat")
require(not re.search(r"^\s*mount_root\b", actual("etc/init.d/done"), re.M), "Physical mount_root done remains")
require(not re.search(r"^\s*mount_root\b|boot_hook_add", actual("lib/preinit/80_mount_root"), re.M),
        "Physical rootfs preinit remains")
for name in ("sysupgrade", "firstboot", "jffs2reset", "factoryreset", "mtd", "fw_setenv"):
    require("Disabled in CKB01 persistent candidate" in actual("sbin/" + name), f"Flash wrapper missing: {name}")
release_text = actual("etc/ckb01-release")
require(fdt_get("/", "wonta,release") ==
        f"persistent-candidate-{os.environ.get('GITHUB_RUN_ID','')}-{os.environ.get('GITHUB_RUN_ATTEMPT','')} {os.environ.get('GITHUB_SHA','')} oppo,ckb01",
        "Actual external FIT release differs from embedded rootfs")
require(f"Repository commit: {os.environ.get('GITHUB_SHA', '')}" in release_text and
        f"Version: persistent-candidate-{os.environ.get('GITHUB_RUN_ID', '')}-{os.environ.get('GITHUB_RUN_ATTEMPT','')}" in release_text,
        "Actual ITB version provenance mismatch")
luci_config = actual("etc/config/luci")
require(re.search(r"^\s*option\s+lang\s+'zh-cn'\s*$", luci_config, re.M),
        "LuCI default language is not Simplified Chinese")
wifi_generator = actual("lib/wifi/mac80211.uc")
require("country = 'JP';\n\t\tdefaults = null;" in wifi_generator and
        "set ${si}.disabled='${defaults ? 0 : 1}'" in wifi_generator,
        "JP and default disabled wireless generation are not present")
defaults = actual("bin/config_generate")
require(defaults.count("set system.@system[-1].timezone='JST-9'") == 1 and
        defaults.count("set system.@system[-1].zonename='Asia/Tokyo'") == 1 and
        "set system.@system[-1].timezone='GMT0'" not in defaults and
        "set system.@system[-1].zonename='UTC'" not in defaults and
        "if [ ! -s /etc/config/system ]; then" in defaults,
        "Tokyo fresh-system defaults missing")
network = actual("etc/config/network")
require("192.168.2.1" in network and
        network.count("list ports 'lan2'") == 1 and
        network.count("list ports 'lan1'") == 1 and
        "option name 'br-wan'" in network and "option device 'br-wan'" in network and
        "option proto 'dhcp'" in network, "Unexpected LAN/WAN configuration")
board_script = actual("etc/board.d/02_network")
require(board_script.count("oppo,ckb01)") == 1 and
        'ucidef_set_interface "lan" device "lan2" protocol "static" ipaddr "192.168.2.1" netmask "255.255.255.0"' in board_script and
        'ucidef_set_interface "wan" device "lan1" protocol "dhcp"' in board_script,
        "Missing exact CKB01 static management board defaults")
for key in ("anon_mount", "anon_swap", "auto_mount", "auto_swap"):
    require("option " + key + " '0'" in actual("etc/config/fstab"), "Unexpected automatic storage")


pkgs = {line.split()[0] for line in manifest.read_text().splitlines() if line.strip()}
for lang in ("zh-cn", "zh-tw", "ja"):
    for app in ("base", "firewall", "package-manager"):
        package = f"luci-i18n-{app}-{lang}"
        require(package in pkgs, f"Missing language package: {package}")
        name = f"{app}.{lang}.lmo"
        hits = [x for x in files if x.endswith("/i18n/" + name)]
        require(len(hits) == 1, f"Missing or ambiguous language file: {name}")
        actual_file = run("unsquashfs", "-cat", sq_path, hits[0])
        require(len(actual_file) > 0, f"Empty language file: {name}")
for pkg in ("kmod-usb-storage", "kmod-fs-vfat", "kmod-fs-ext4", "e2fsprogs", "resize2fs", "iperf3", "coreutils-stat", "coreutils-od"):
    require(pkg in pkgs, f"Required persistent manifest entry missing: {pkg}")
for name in ("bin/stat", "usr/bin/od", "usr/libexec/stat-coreutils", "usr/libexec/od-coreutils", "usr/sbin/resize2fs"):
    require(name in files, f"Required persistent command missing: {name}")
for pkg in ("kmod-usb-storage-uas", "block-mount", "blockd", "uboot-envtools"):
    require(pkg not in pkgs, f"Forbidden manifest entry: {pkg}")
(audit / "persistent-audit.txt").write_text(
    f"FIT SHA256: {sha(fit.read_bytes())}\n"
    f"Rootfs recovered from final kernel SHA256: {sha(sq)}\n"
    f"Device: {compat}\nRead-only DTB partitions: {len(parts)}\n"
    "OEM runtime: exact 13-file public source closure; separate ext4 namespace hook equals reviewed source.\n"
    "Explicit unified installer only; no known automatic installation or legacy overlay paths; flash wrappers and generic mount suppression present.\n"
    "LAN2 static management, LAN1 isolated bridge WAN; execution fixture is a separate build stage.\n"
    "LuCI default zh-cn; catalogs zh-cn, zh-tw, ja; English built-in.\n"
    "Newly generated wireless radios: JP; default hotspot disabled.\n"
    "Offline inspection only. No actual persistent boot, write, cold restart or stability result.\n")
print("Verified final FIT/rootfs offline gates")
