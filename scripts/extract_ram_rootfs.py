#!/usr/bin/env python3
"""Extract exactly the same-lock public RAM candidate's verified SquashFS.

Input must be the exact public release candidate-52803177208-1 asset:
https://github.com/wonta/openwrt/releases/download/candidate-52803177208-1/CKB01-RAM-NSS-candidate.itb
No device files or private backups. Output is one new regular file only.
"""
import argparse
import ctypes as C
import gzip
import hashlib
from pathlib import Path
import stat
import struct

ITB_BYTES = 15_363_744
ITB_SHA = "b5aceecbfae2eb5424a4d6bf3cada46613d70f1924a86dbec11df1fda2576e9a"
FRAME_OFFSET, FRAME_BYTES, CPIO_BYTES = 13_238_924, 9_493_584, 10_126_336
SQ_BYTES = 8_970_240
SQ_SHA = "73ddc03bf88c529a13144ba7de932c772e4cee357ca899b7492ff3ab1d9ae214"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def align4(value):
    return (value + 3) & ~3


def kernel_from_fit(data):
    require(len(data) == ITB_BYTES and sha(data) == ITB_SHA,
            "not the pinned public RAM candidate")
    magic, total, soff, stroff, _, _, _, _, strlen, slen = struct.unpack_from(">10I", data)
    send, strend = soff + slen, stroff + strlen
    require(magic == 0xD00DFEED and total <= len(data) and
            40 <= soff < send <= total and 40 <= stroff < strend <= total,
            "invalid FIT header")
    nodes, stack, pos, done = {}, [], soff, False
    while pos + 4 <= send:
        tag = struct.unpack_from(">I", data, pos)[0]
        pos += 4
        if tag == 1:
            end = data.index(b"\0", pos, send)
            stack.append(data[pos:end].decode("ascii"))
            pos = align4(end + 1)
            key = tuple(stack)
            require(key not in nodes, "duplicate FIT node")
            nodes[key] = {}
        elif tag == 2:
            require(bool(stack), "unmatched FIT node")
            stack.pop()
        elif tag == 3:
            require(bool(stack) and pos + 8 <= send, "invalid FIT property")
            size, offset = struct.unpack_from(">II", data, pos)
            pos += 8
            require(pos + size <= send and offset < strlen, "FIT property bounds")
            end = data.index(b"\0", stroff + offset, strend)
            name = data[stroff + offset:end].decode("ascii")
            prop = nodes[tuple(stack)]
            require(name not in prop, "duplicate FIT property")
            prop[name] = data[pos:pos + size]
            pos = align4(pos + size)
        elif tag == 4:
            continue
        elif tag == 9:
            require(not stack, "FIT node unclosed")
            done = True
            break
        else:
            raise ValueError("invalid FIT token")
    require(done, "FIT end missing")
    kernels = [p for p in nodes.values() if p.get("type") == b"kernel\0"]
    require(len(kernels) == 1 and kernels[0].get("compression") == b"gzip\0",
            "expected one gzip kernel")
    raw = gzip.decompress(kernels[0]["data"])
    require(len(raw) < 0x03000000 and len(raw) >= FRAME_OFFSET + FRAME_BYTES,
            "kernel size outside proven bounds")
    return raw


def embedded_cpio(kernel):
    data = kernel[FRAME_OFFSET:]
    require(data.startswith(b"\x28\xb5\x2f\xfd"), "pinned ZSTD frame missing")
    lib = C.CDLL("libzstd.so.1")
    lib.ZSTD_findFrameCompressedSize.argtypes = [C.c_void_p, C.c_size_t]
    lib.ZSTD_findFrameCompressedSize.restype = C.c_size_t
    lib.ZSTD_decompress.argtypes = [C.c_void_p, C.c_size_t, C.c_void_p, C.c_size_t]
    lib.ZSTD_decompress.restype = C.c_size_t
    lib.ZSTD_isError.argtypes = [C.c_size_t]
    lib.ZSTD_isError.restype = C.c_uint
    inp = C.create_string_buffer(data)
    frame = lib.ZSTD_findFrameCompressedSize(inp, len(data))
    require(not lib.ZSTD_isError(frame) and frame == FRAME_BYTES,
            "pinned ZSTD frame size mismatch")
    out = C.create_string_buffer(CPIO_BYTES)
    size = lib.ZSTD_decompress(out, CPIO_BYTES, inp, frame)
    require(not lib.ZSTD_isError(size) and size == CPIO_BYTES,
            "pinned CPIO size mismatch")
    return out.raw


def extract_sq(cpio):
    names, pos, result, trailer = set(), 0, None, False
    while pos + 110 <= len(cpio):
        require(cpio[pos:pos + 6] == b"070701", "invalid newc header")
        f = [int(cpio[pos + 6 + 8*i:pos + 14 + 8*i], 16) for i in range(13)]
        mode, nlink, size, namesize = f[1], f[4], f[6], f[11]
        require(1 <= namesize <= 4096, "invalid newc name size")
        nb, ne = pos + 110, pos + 110 + namesize
        require(ne <= len(cpio), "truncated newc name")
        name = cpio[nb:ne]
        require(name.endswith(b"\0") and b"\0" not in name[:-1], "invalid newc name")
        name = name[:-1].decode("utf-8").removeprefix("./")
        start, end = align4(ne), align4(ne) + size
        require(end <= len(cpio), "truncated newc data")
        if name == "TRAILER!!!":
            require(size == 0, "invalid CPIO trailer")
            trailer = True
            break
        require(name not in names, "duplicate newc name")
        names.add(name)
        if name == "rootfs.squashfs":
            require(result is None and stat.S_ISREG(mode) and nlink == 1,
                    "rootfs must be one regular CPIO file")
            result = cpio[start:end]
            require(size == SQ_BYTES and result.startswith(b"hsqs") and sha(result) == SQ_SHA,
                    "rootfs size/magic/SHA256 mismatch")
        pos = align4(end)
    require(trailer and len(names) == 36 and result is not None,
            "missing or unexpected CPIO rootfs")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--itb", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    try:
        require(args.itb.is_file() and args.itb.stat().st_size == ITB_BYTES, "input size mismatch")
        require(args.out.parent.is_dir() and not args.out.parent.is_symlink(), "invalid output directory")
        sq = extract_sq(embedded_cpio(kernel_from_fit(args.itb.read_bytes())))
        with args.out.open("xb") as fp:
            fp.write(sq)
        require(args.out.stat().st_size == SQ_BYTES and sha(args.out.read_bytes()) == SQ_SHA,
                "written rootfs verification failed")
        print("Verified public RAM rootfs:", SQ_BYTES, SQ_SHA, args.out)
    except (KeyError, OSError, UnicodeError, ValueError, struct.error) as err:
        parser.exit(1, "RAM rootfs extraction refused: " + str(err) + "\n")


if __name__ == "__main__":
    main()
