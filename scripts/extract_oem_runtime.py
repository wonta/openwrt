#!/usr/bin/env python3
"""Extract only the pinned public askbox v1.0.0 OEM ABI closure into a fresh build overlay.

This operates on the publicly released ITB, NOT router backups or live devices.
It does not extract a filesystem wholesale, execute OEM binaries, or write any
device storage. The caller downloads the known release artifact.
"""
import argparse
import ctypes as C
import gzip
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import struct
import tempfile

DEFAULT_LOCK = Path(__file__).resolve().parents[1] / "persistent/runtime-lock.json"
PUBLIC_SHA = "20109c55eda6f46de0791d5541bc79b9e95307cde983751bc685850b409ed0e7"
PUBLIC_SIZE = 15_843_236
PREFIX = "usr/lib/ckb01-oem/runtime"
EXPECTED = {
    "bin/oatprsync", "lib/ld-musl-aarch64.so.1", "lib/libc.so",
    "lib/libconfigapi.so", "lib/libcrypto.so.1.1", "lib/libgcc_s.so.1",
    "lib/libjsoncpp.so.21", "lib/liboatpsec.so", "lib/libservicesdk.so",
    "lib/libssl.so.1.1", "lib/libstdc++.so.6", "lib/libthrift-0.12.0.so",
    "lib/libz.so",
}


def check(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def align4(value):
    return (value + 3) & ~3


def read_lock(path):
    lock = json.loads(path.read_text(encoding="utf-8"))
    check(lock["source"]["sha256"] == PUBLIC_SHA and
          lock["source"]["size"] == PUBLIC_SIZE, "unexpected source lock")
    check(lock["prefix"] == PREFIX and set(lock["files"]) == EXPECTED,
          "unexpected runtime allowlist")
    for name, item in lock["files"].items():
        check(item["mode"] == 0o755 and item["size"] > 0 and
              len(bytes.fromhex(item["sha256"])) == 32,
              "invalid allowlist metadata: " + name)
    return lock["files"]


def fit_kernel(data):
    # FIT stores its kernel data in an FDT property. Never untar the input.
    check(len(data) >= 40, "short FIT header")
    magic, total, soff, stroff, _, _, _, _, strlen, slen = struct.unpack_from(">10I", data)
    check(magic == 0xD00DFEED and total <= len(data), "invalid FIT magic/size")
    send, strend = soff + slen, stroff + strlen
    check(40 <= soff < send <= total and 40 <= stroff < strend <= total,
          "invalid FIT section bounds")
    stack, nodes, pos = [], {}, soff
    closed = False
    while pos + 4 <= send:
        tag = struct.unpack_from(">I", data, pos)[0]
        pos += 4
        if tag == 1:  # BEGIN_NODE
            end = data.index(b"\0", pos, send)
            stack.append(data[pos:end].decode("ascii"))
            pos = align4(end + 1)
            key = tuple(stack)
            check(key not in nodes, "duplicate FIT node")
            nodes[key] = {}
        elif tag == 2:  # END_NODE
            check(bool(stack), "FIT node underflow")
            stack.pop()
        elif tag == 3:  # PROP
            check(bool(stack) and pos + 8 <= send, "short FIT property")
            size, name_off = struct.unpack_from(">II", data, pos)
            pos += 8
            check(pos + size <= send and name_off < strlen, "FIT property bounds")
            name_end = data.index(b"\0", stroff + name_off, strend)
            name = data[stroff + name_off:name_end].decode("ascii")
            props = nodes[tuple(stack)]
            check(name not in props, "duplicate FIT property")
            props[name] = data[pos:pos + size]
            pos = align4(pos + size)
        elif tag == 4:  # NOP
            continue
        elif tag == 9:  # END
            check(not stack, "unclosed FIT node")
            closed = True
            break
        else:
            raise ValueError("unexpected FIT token: " + str(tag))
    check(closed, "missing FIT end token")
    kernels = [v for v in nodes.values() if v.get("type") == b"kernel\0"]
    check(len(kernels) == 1 and kernels[0].get("compression") == b"gzip\0",
          "unexpected FIT kernel encoding")
    raw = gzip.decompress(kernels[0]["data"])
    check(len(raw) == 24_539_144, "unexpected gzip kernel size")
    return raw


def embedded_cpio(raw):
    # Fixed SHA locks the exact image, including the verified embedded frame.
    offset, expected_compressed = 13_042_312, 10_029_752
    expected_size = 31_909_376
    tail = raw[offset:]
    check(tail.startswith(b"\x28\xb5\x2f\xfd"), "missing pinned initramfs ZSTD frame")
    lib = C.CDLL("libzstd.so.1")
    lib.ZSTD_findFrameCompressedSize.argtypes = [C.c_void_p, C.c_size_t]
    lib.ZSTD_findFrameCompressedSize.restype = C.c_size_t
    lib.ZSTD_isError.argtypes = [C.c_size_t]
    lib.ZSTD_isError.restype = C.c_uint
    lib.ZSTD_decompress.argtypes = [C.c_void_p, C.c_size_t, C.c_void_p, C.c_size_t]
    lib.ZSTD_decompress.restype = C.c_size_t
    inp = C.create_string_buffer(tail)
    frame = lib.ZSTD_findFrameCompressedSize(inp, len(tail))
    check(not lib.ZSTD_isError(frame) and frame == expected_compressed,
          "unexpected ZSTD frame size")
    out = C.create_string_buffer(expected_size)
    size = lib.ZSTD_decompress(out, expected_size, inp, frame)
    check(not lib.ZSTD_isError(size) and size == expected_size,
          "unexpected decompressed initramfs size")
    return out.raw


def runtime_files(cpio, locked):
    # Parse newc in memory. Only exact named regular files ever leave the parser.
    pos, out = 0, {}
    trailer = False
    while pos + 110 <= len(cpio):
        check(cpio[pos:pos + 6] == b"070701", "invalid newc CPIO header")
        fields = [int(cpio[pos + 6 + i * 8:pos + 14 + i * 8], 16) for i in range(13)]
        mode, nlink, size, namesize = fields[1], fields[4], fields[6], fields[11]
        check(1 <= namesize <= 4096, "invalid CPIO filename length")
        name_start = pos + 110
        name_end = name_start + namesize
        check(name_end <= len(cpio), "truncated CPIO filename")
        name_bytes = cpio[name_start:name_end]
        check(name_bytes.endswith(b"\0") and b"\0" not in name_bytes[:-1],
              "invalid CPIO filename")
        name = name_bytes[:-1].decode("utf-8")
        if name.startswith("./"):
            name = name[2:]
        start, end = align4(name_end), align4(name_end) + size
        check(end <= len(cpio), "truncated CPIO file")
        if name == "TRAILER!!!":
            check(size == 0, "bad CPIO trailer")
            trailer = True
            break
        if name.startswith(PREFIX + "/"):
            rel = name[len(PREFIX) + 1:]
            if rel in ("bin", "lib"):
                check(stat.S_ISDIR(mode) and size == 0, "unexpected runtime directory")
            else:
                check(rel in locked and rel not in out, "unexpected or duplicate runtime path: " + rel)
                check(stat.S_ISREG(mode) and nlink == 1, "OEM runtime must be a single regular file")
                blob, meta = cpio[start:end], locked[rel]
                check(size == meta["size"] and stat.S_IMODE(mode) == meta["mode"] and
                      sha(blob) == meta["sha256"], "OEM runtime hash/mode mismatch: " + rel)
                out[rel] = blob
        pos = align4(end)
    check(trailer and set(out) == EXPECTED, "incomplete OEM runtime allowlist")
    return out


def write_runtime(root, locked, blobs):
    # Fresh overlay only. Reject links/overwrites rather than altering an existing tree.
    check(root.is_dir() and not root.is_symlink(), "--rootfs must be an existing regular build directory")
    parent = root
    for component in PurePosixPath(PREFIX).parts[:-1]:
        parent = parent / component
        if not parent.exists():
            parent.mkdir()
        check(parent.is_dir() and not parent.is_symlink(),
              "invalid runtime destination directory: " + str(parent))
    target = parent / "runtime"
    check(not os.path.lexists(target), "OEM runtime destination already exists")
    staging = Path(tempfile.mkdtemp(prefix=".runtime-", dir=parent))
    try:
        for name in sorted(blobs):
            path = staging.joinpath(*PurePosixPath(name).parts)
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as fp:
                fp.write(blobs[name])
            path.chmod(locked[name]["mode"])
            check(path.stat().st_size == locked[name]["size"] and
                  sha(path.read_bytes()) == locked[name]["sha256"], "output verification failed")
        staging.chmod(0o755)
        staging.rename(target)
    finally:
        if staging.exists():
            shutil.rmtree(staging)
    print("OEM runtime verified/extracted:", len(blobs), "files,", sum(map(len, blobs.values())), "bytes")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--itb", required=True, type=Path)
    parser.add_argument("--rootfs", required=True, type=Path)
    parser.add_argument("--lock", type=Path, default=DEFAULT_LOCK)
    args = parser.parse_args()
    try:
        locked = read_lock(args.lock)
        check(args.itb.is_file() and args.itb.stat().st_size == PUBLIC_SIZE,
              "unexpected public ITB file size")
        data = args.itb.read_bytes()
        check(len(data) == PUBLIC_SIZE and sha(data) == PUBLIC_SHA, "public ITB SHA256 mismatch")
        blobs = runtime_files(embedded_cpio(fit_kernel(data)), locked)
        write_runtime(args.rootfs, locked, blobs)
    except (KeyError, OSError, UnicodeError, ValueError, struct.error) as exc:
        parser.exit(1, "OEM runtime extraction failed: " + str(exc) + "\n")


if __name__ == "__main__":
    main()
