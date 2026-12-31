#!/bin/sh
# Real target commands on isolated ordinary files, NEVER devices/mounts/RPC.
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
BUILD="$1"; commit="$2"; sha="$3"
. /lib/functions/ckb01-persist.sh
. /lib/functions/ckb01-install.sh
d=/tmp/bundle
expect="$BUILD $commit oppo,ckb01"
f="$d/CKB01-persistent-candidate.itb"
for cmd in awk basename cat chmod cp cut dd df grep head id ln mkdir mktemp mv readlink rm rmdir sed sha256sum sleep sync timeout tr wc e2fsck mkfs.ext4 resize2fs ip mknod mount umount modprobe uci stat od printf; do
    command -v "$cmd" >/dev/null || { echo "missing $cmd"; exit 1; }
done
ckb01_fit_boot_layout "$f"
ckb01_fit_release "$f" "$expect"
if ckb01_fit_release "$f" "$BUILD wrong oppo,ckb01"; then exit 1; fi
printf '\320\015\376\355' > /tmp/malformed-fit
if ckb01_fit_boot_layout /tmp/malformed-fit || ckb01_fit_release /tmp/malformed-fit "$expect"; then exit 1; fi
for bad in /tmp/minimal-invalid.itb /tmp/late-duplicate.itb; do
    if ckb01_fit_boot_layout "$bad" || ckb01_fit_release "$bad" "$expect"; then
        echo "malformed FIT accepted: $bad"; exit 1
    fi
done
# The primary path really has only one file and no sidecars.
[ ! -e "$d/SHA256SUMS" ] && [ ! -e "$d/version.json" ] || exit 1
install_verify_bundle "$d" ""
[ "$ICANDIDATE" = "$sha" ] && [ "$IINPUT" = "$f" ] || exit 1
install_verify_bundle "$d" "$sha"
[ "$ICANDIDATE" = "$sha" ] || exit 1
mv "$f" "$d/CKB01-install.ram"
install_verify_bundle "$d" ""
[ "$ICANDIDATE" = "$sha" ] && [ "$IINPUT" = "$d/CKB01-install.ram" ] || exit 1
# Unrelated old diagnostic sidecars are not input requirements.
printf 'not a manifest\n' > "$d/SHA256SUMS"
install_verify_bundle "$d" ""
printf 'not JSON\n' > "$d/version.json"
install_verify_bundle "$d" ""
rm "$d/SHA256SUMS" "$d/version.json"
cp "$d/CKB01-install.ram" "$d/duplicate.itb"
if install_verify_bundle "$d" ""; then exit 1; fi
rm "$d/duplicate.itb"
if install_verify_bundle "$d" "$(printf '%064d' 0)"; then exit 1; fi
if install_verify_bundle "$d" malformed-sha; then exit 1; fi
saved_build="$BUILD"; BUILD="$BUILD-wrong"
if install_verify_bundle "$d" ""; then exit 1; fi
BUILD="$saved_build"
mv "$d/CKB01-install.ram" /tmp/original-fit
if install_verify_bundle "$d" ""; then exit 1; fi
ln -s /tmp/original-fit "$d/CKB01-install.ram"
if install_verify_bundle "$d" ""; then exit 1; fi
rm "$d/CKB01-install.ram"
# Reject both malicious FIT structures through the no-argument installer,
# rather than merely checking the parser entrypoint.
for bad in /tmp/minimal-invalid.itb /tmp/late-duplicate.itb /tmp/malformed-fit; do
    cp "$bad" "$d/CKB01-install.ram"
    if install_verify_bundle "$d" ""; then echo "malformed single FIT accepted: $bad"; exit 1; fi
    rm "$d/CKB01-install.ram"
done
mv /tmp/original-fit "$d/CKB01-install.ram"
install_verify_bundle "$d" "$sha"
[ "$ICANDIDATE" = "$sha" ] || exit 1
# Fresh regular file only; actual mke2fs/e2fsck and label checks.
f=/tmp/install-new-160MiB.img
[ ! -e "$f" ] && [ ! -L "$f" ]
(set -C; : > "$f")
dd if=/dev/zero of="$f" bs=1M count=160 2>/dev/null
[ "$(wc -c < "$f")" = 167772160 ]
mkfs.ext4 -q -F -L ckb01-overlay -m 0 -E nodiscard,lazy_itable_init=0,lazy_journal_init=0 "$f"
before="$(install_hash "$f")"
e2fsck -fn "$f"
[ "$(install_hash "$f")" = "$before" ]
install_ext4_size "$f" 167772160
[ "$(dd if="$f" bs=1 skip=1080 count=2 2>/dev/null | od -An -tx1 | tr -d ' \t\r\n\v\f')" = 53ef ]
[ "$(dd if="$f" bs=1 skip=1144 count=16 2>/dev/null | tr -d '\000')" = ckb01-overlay ]
# Exercise the same 96-to-160 MiB ext4 growth on an isolated regular file.
grow=/tmp/install-grow-96-to-160MiB.img
[ ! -e "$grow" ] && [ ! -L "$grow" ]
(set -C; : > "$grow")
dd if=/dev/zero of="$grow" bs=1M count=96 2>/dev/null
mkfs.ext4 -q -F -L ckb01-overlay -m 0 -E nodiscard,lazy_itable_init=0,lazy_journal_init=0 "$grow"
dd if=/dev/zero of="$grow" bs=1M seek=159 count=1 conv=notrunc 2>/dev/null
if install_ext4_size "$grow" 167772160; then echo "file length mistaken for ext4 growth"; exit 1; fi
install_resize_overlay "$grow"
[ "$(wc -c < "$grow")" = 167772160 ]
e2fsck -fn "$grow" >/dev/null
[ "$(dd if="$grow" bs=1 skip=1144 count=16 2>/dev/null | tr -d '\000')" = ckb01-overlay ]
# Target-side no-overwrite link behavior on ordinary files, not modem proof.
ln "$f" /tmp/install-link
if ln /tmp/malformed-fit /tmp/install-link 2>/dev/null; then exit 1; fi
[ "$(install_hash /tmp/install-link)" = "$before" ]
. /tmp/test-install-storage.sh
if ckb01-persist install malformed-sha; then exit 1; fi
if ckb01-persist install; then exit 1; fi
[ "$(ckb01-persist status)" = "RAM only" ]
echo 'PASS exact target single ITB, no-argument install, optional SHA, FIT identity, malformed/link negative cases, new 160MiB ext4, 96-to-160MiB resize and no-clobber fixtures'
