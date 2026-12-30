#!/usr/bin/env python3
"""Fail-closed inspection of the final FIT, its actual kernel and embedded rootfs."""
import bz2
import gzip
import hashlib
import lzma
import os
import pathlib
import re
import shlex
import subprocess
import sys

if len(sys.argv) != 5:
    sys.exit("usage: verify_ram.py final.itb expected-rootfs.squashfs manifest audit-dir")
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
require("kernel" in images and "flat_dt" in images, "Expected kernel and DTB in FIT")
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

# Find the exact rootfs in a real newc archive. Do not infer contents from
# a pre-packaging build directory or from only the reported kernel size.
def cpio_archive(data, wanted):
    def align(x):
        return (x + 3) & ~3
    for magic in (b"070701", b"070702"):
        start = 0
        while True:
            start = data.find(magic, start)
            if start < 0:
                break
            pos = 0
            entries = {}
            valid = False
            for _ in range(4096):
                idx = start + pos
                if data[idx:idx+6] not in (b"070701", b"070702"):
                    break
                try:
                    f = [int(data[idx+6+8*i:idx+14+8*i], 16) for i in range(13)]
                except ValueError:
                    break
                size, name_size = f[6], f[11]
                if name_size <= 0 or name_size > 4096:
                    break
                name_start = pos + 110
                name_raw = data[start+name_start:start+name_start+name_size]
                if not name_raw.endswith(b"\0"):
                    break
                name = name_raw[:-1].decode("utf-8", errors="replace").lstrip("./")
                file_start = align(name_start + name_size)
                if start + file_start + size > len(data):
                    break
                if name == "TRAILER!!!":
                    valid = True
                    break
                if name in entries:
                    break
                entries[name] = (f[1], data[start+file_start:start+file_start+size])
                pos = align(file_start + size)
            if valid and wanted in entries:
                return entries
            start += 1
    return None

archive = cpio_archive(raw, "rootfs.squashfs")
if archive is None:
    # Linux may compress cpio within the gzip-wrapped ARM Image. Only
    # consider build-time compressed blob(s) whose exact bytes are
    # embedded in the extracted final kernel.
    root = pathlib.Path(__file__).resolve().parents[1] / "build-work/openwrt/build_dir"
    for blob in root.glob("target-*/linux-qualcommax_ipq807x/linux-*/usr/initramfs_data.cpio*"):
        if blob.suffix not in {".gz", ".xz", ".bz2", ".zst", ".lz4", ".cpio"}:
            continue
        data = blob.read_bytes()
        if not data or raw.find(data) < 0:
            continue
        decoded = None
        try:
            if blob.suffix == ".gz":
                decoded = gzip.decompress(data)
            elif blob.suffix == ".xz":
                decoded = lzma.decompress(data)
            elif blob.suffix == ".bz2":
                decoded = bz2.decompress(data)
            elif blob.suffix in {".zst", ".lz4"}:
                decoded = run("zstd" if blob.suffix == ".zst" else "lz4", "-dc", blob)
            else:
                decoded = data
        except (OSError, subprocess.CalledProcessError):
            continue
        archive = cpio_archive(decoded, "rootfs.squashfs")
        if archive is not None:
            break
require(archive is not None, "No verifiable embedded rootfs in final FIT kernel")
# Assert ALL nodes in the actual archive match the generated public
# cpio declaration, including /init bytes and symlink targets.
build_work = pathlib.Path(__file__).resolve().parents[1] / "build-work"
declared = {}
for line in (build_work / "initramfs.cpio-list").read_text().splitlines():
    if line.startswith("#") or not line.strip():
        continue
    words = shlex.split(line)
    kind, name = words[0], words[1].lstrip("./")
    require(name not in declared, f"Duplicate declared CPIO node: {name}")
    declared[name] = (kind, words)
require(set(archive) - {""} == set(declared), "Actual CPIO nodes differ from declaration")
for name, (kind, args) in declared.items():
    mode, data = archive[name]
    if kind == "file":
        require(mode & 0o170000 == 0o100000, f"Not a regular file: {name}")
        require(data == pathlib.Path(args[2]).read_bytes(), f"Embedded CPIO file changed: {name}")
    elif kind == "slink":
        require(mode & 0o170000 == 0o120000 and data == args[2].encode(),
                f"Embedded CPIO link differs: {name}")
    elif kind == "dir":
        require(mode & 0o170000 == 0o040000 and not data, f"Wrong CPIO dir: {name}")
    elif kind == "nod":
        require(mode & 0o170000 in (0o020000, 0o060000) and not data, f"Wrong CPIO node: {name}")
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
def actual(path):
    require(path in files, f"Required file not present: {path}")
    return run("unsquashfs", "-cat", sq_path, path).decode(errors="replace")
# Block the known automatic and manual persistence paths.
deny_names = {
    "ckb01-settings", "ckb01-autosave", "ckb01-apps", "ckb01-autosaved",
    "ckb01-save", "ckb01-autopersist", "ckb01-backup-itb",
    "ckb01-overlay", "oatprsync", "usb-storage.ko", "uas.ko",
}
for file in files:
    name = file.rsplit("/", 1)[-1]
    require(name not in deny_names and not any(name.endswith(x) for x in deny_names if x.startswith("ckb01-")),
            f"Forbidden persistence or block storage path: {file}")
    require(not file.startswith("usr/lib/oatp"), "Unexpected OEM RPC runtime")
require("usr/sbin/ckb01-hb" in files and "lib/preinit/06_ckb01_hb" in files, "Lost required heartbeat")
require(not re.search(r"^\s*mount_root\b", actual("etc/init.d/done"), re.M), "Physical mount_root done remains")
require(not re.search(r"^\s*mount_root\b|boot_hook_add", actual("lib/preinit/80_mount_root"), re.M),
        "Physical rootfs preinit remains")
for name in ("sysupgrade", "firstboot", "jffs2reset", "factoryreset", "mtd", "fw_setenv"):
    require("Disabled in RAM-only test image" in actual("sbin/" + name), f"Flash wrapper missing: {name}")
release_text = actual("etc/ckb01-release")
require(f"Repository commit: {os.environ.get('GITHUB_SHA', '')}" in release_text and
        f"Version: ram-candidate-{os.environ.get('GITHUB_RUN_ID', '')}-{os.environ.get('GITHUB_RUN_ATTEMPT','')}" in release_text,
        "Actual ITB version provenance mismatch")
luci_config = actual("etc/config/luci")
require(re.search(r"^\s*option\s+lang\s+'zh-cn'\s*$", luci_config, re.M),
        "LuCI default language is not Simplified Chinese")
wifi_generator = actual("lib/wifi/mac80211.uc")
require("country = 'JP';\n\t\tdefaults = null;" in wifi_generator and
        "set ${si}.disabled='${defaults ? 0 : 1}'" in wifi_generator,
        "JP and default disabled wireless generation are not present")
network = actual("etc/config/network")
require("192.168.2.1" in network and "list ports 'lan1'" not in network, "Unsafe LAN isolation")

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
for pkg in ("kmod-usb-storage", "kmod-usb-storage-uas", "kmod-fs-vfat", "block-mount", "blockd", "uboot-envtools"):
    require(pkg not in pkgs, f"Forbidden manifest entry: {pkg}")
(audit / "ram-audit.txt").write_text(
    f"FIT SHA256: {sha(fit.read_bytes())}\n"
    f"Rootfs recovered from final kernel SHA256: {sha(sq)}\n"
    f"Device: {compat}\nRead-only DTB partitions: {len(parts)}\n"
    "No known persistence/OEM runtime paths; flash wrappers present; RAM mount guards pass.\n"
    "LuCI default zh-cn; catalogs zh-cn, zh-tw, ja; English built-in.\n"
    "Newly generated wireless radios: JP; default hotspot disabled.\n"
    "Offline inspection only. No actual boot, Wi-Fi or stability result.\n")
print("Verified final FIT/rootfs offline gates")
