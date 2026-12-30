"""Inspect the exact Linux 6.18 initramfs payload embedded in the final kernel."""
import bz2
import gzip
import lzma
import subprocess
import zlib


def decode_payload(data):
    # Linux usr/Makefile writes initramfs_inc_data without a suffix.
    if data.startswith(b"070701"):
        return data
    try:
        if data.startswith(b"\x28\xb5\x2f\xfd"):
            command = "zstd"
        elif data.startswith((b"\x04\x22\x4d\x18", b"\x02\x21\x4c\x18")):
            command = "lz4"
        elif data.startswith(b"\x1f\x8b"):
            return gzip.decompress(data)
        elif data.startswith(b"\xfd7zXZ\x00"):
            return lzma.decompress(data)
        elif data.startswith(b"BZh"):
            return bz2.decompress(data)
        else:
            raise ValueError("Unknown initramfs_inc_data compression magic")
        return subprocess.run([command, "-dc"], input=data, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, check=True).stdout
    except (OSError, EOFError, lzma.LZMAError, zlib.error, subprocess.CalledProcessError) as exc:
        raise ValueError("Cannot decompress exact embedded initramfs_inc_data") from exc


def cpio_archive(data, wanted):
    """Read exactly one newc/CRC archive; reject hidden trailing entries."""
    def align(x):
        return (x + 3) & ~3
    pos = 0
    entries = {}
    for _ in range(4096):
        # The pinned kernel gen_init_cpio is invoked without -c (newc, not CRC).
        if data[pos:pos+6] != b"070701" or pos + 110 > len(data):
            break
        try:
            digits = data[pos+6:pos+110]
            if any(ch not in b"0123456789abcdefABCDEF" for ch in digits):
                break
            fields = [int(digits[8*i:8*i+8], 16) for i in range(13)]
        except ValueError:
            break
        size, name_size = fields[6], fields[11]
        if not 0 < name_size <= 4096 or fields[12] != 0:
            break
        name_start = pos + 110
        name_raw = data[name_start:name_start+name_size]
        if not name_raw.endswith(b"\0") or b"\0" in name_raw[:-1]:
            break
        try:
            name = name_raw[:-1].decode("utf-8", errors="strict")
        except UnicodeDecodeError:
            break
        if not name or any(part in ("", ".", "..") for part in name.split("/")):
            break
        file_start = align(name_start + name_size)
        if file_start + size > len(data) or any(data[name_start + name_size:file_start]):
            break
        end = align(file_start + size)
        if end > len(data) or any(data[file_start+size:end]):
            break
        if name == "TRAILER!!!":
            if (size == 0 and len(data) == ((end + 511) & ~511)
                    and not any(data[end:]) and wanted in entries):
                return entries
            break
        if name in entries:
            break
        entries[name] = (fields[1], data[file_start:file_start+size],
                         fields[2], fields[3], fields[9], fields[10])
        pos = end
    raise ValueError("Embedded payload is not one complete expected newc archive")


def recover_embedded_archive(kernel, candidates):
    """Require one actual usr/initramfs_inc_data byte sequence in the FIT Image.

    A candidate is (path label, compressed payload, sibling raw cpio).
    No build-directory-only file can satisfy this test.
    """
    matches = []
    for label, payload, original_cpio in candidates:
        if not payload:
            continue
        index = kernel.find(payload)
        print(f"Initramfs payload candidate: {label}, bytes={len(payload)}, "
              f"magic={payload[:6].hex()}, embedded_offset={index}", flush=True)
        if index < 0:
            continue
        if kernel.find(payload, index + 1) >= 0:
            raise ValueError("Embedded initramfs_inc_data occurs more than once in the final kernel")
        matches.append((label, payload, original_cpio))
    if len(matches) != 1:
        raise ValueError(f"Expected exactly one embedded initramfs_inc_data, found {len(matches)}")
    label, payload, original_cpio = matches[0]
    decoded = decode_payload(payload)
    if original_cpio is None:
        raise ValueError("Missing raw initramfs_data.cpio paired with embedded payload")
    if decoded != original_cpio:
        raise ValueError("Embedded initramfs_inc_data differs from its raw initramfs_data.cpio")
    return cpio_archive(decoded, "rootfs.squashfs")
