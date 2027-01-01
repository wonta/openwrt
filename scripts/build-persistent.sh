#!/usr/bin/env bash
# Build the distinct persistent candidate only on an isolated GitHub-hosted runner.
set -Eeuo pipefail
umask 022
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
test "${GITHUB_ACTIONS:-}" = true
test "${RUNNER_ENVIRONMENT:-}" = github-hosted
LOCK="$ROOT/source-lock.json"
WORK="$ROOT/build-work"
SRC="$WORK/ckb01"
OW="$WORK/openwrt"
AUDIT="$WORK/audit"
OUT="$ROOT/release-out"
NSS="9521-wifi-ath11k-apply-the-160-MHz-NSS-ratio-to-the-radio.patch"
JOBS="${JOBS:-$(nproc)}"
test "$JOBS" -ge 1
test ! -e "$OUT"
mkdir -p "$WORK" "$AUDIT"
test "$(df -Pk "$WORK" | tail -1 | awk '{print $4}')" -ge 27262976 || { echo "Need at least 26 GiB free before full build"; exit 1; }

# Fetch exact immutable public commit IDs, not branch HEADs.
checkout_locked() {
    local target="$1" url="$2" rev="$3"
    test ! -d "$target/.git"
    mkdir -p "$target"
    git -C "$target" init -q
    git -C "$target" remote add origin "$url"
    git -C "$target" fetch --depth=1 origin "$rev"
    git -C "$target" checkout -q --detach FETCH_HEAD
    test "$(git -C "$target" rev-parse HEAD)" = "$rev"
}
read_lock() { jq -er "$1" "$LOCK"; }
checkout_locked "$SRC" "$(read_lock '.ckb01_source.url')" "$(read_lock '.ckb01_source.commit')"
checkout_locked "$OW" "$(read_lock '.openwrt_source.url')" "$(read_lock '.openwrt_source.commit')"
(cd "$SRC"; python3 -m unittest discover -s tests -v)

# Exact feed revisions; no broad/rolling dependency substitution.
cp "$ROOT/feeds.fixed.conf" "$OW/feeds.conf"
(cd "$OW"; ./scripts/feeds update -a; ./scripts/feeds install -a)
for feed in packages luci routing telephony video; do
    expected="$(jq -er --arg name "$feed" '.feeds[$name].commit' "$LOCK")"
    test "$(git -C "$OW/feeds/$feed" rev-parse HEAD)" = "$expected"
done
(cd "$OW"; ./scripts/feeds list -s -f) > "$AUDIT/feeds.actual.conf"

# Rebuild board-data archive solely from a pinned PUBLIC source; no upload
# or inclusion of any private device ART or user-provided backup.
BDF="$WORK/ckb01-ipq8074.7z"
curl --fail --show-error --silent --location "$(read_lock '.board_data.archive_url')" -o "$BDF"
printf '%s  %s\n' "$(read_lock '.board_data.archive_sha256')" "$BDF" | sha256sum -c -
mkdir -p "$WORK/bdf"
7z x "-o$WORK/bdf" "$BDF" >/dev/null
python3 "$SRC/tools/mkboard.py" "$WORK/bdf/ckb01-ipq8074/files" "$WORK/board-oppo_ckb01.ipq8074"

# CKB01 hardware adaptations from the pinned project.
cp "$SRC/patches/0995-mhi.patch" "$SRC/patches/0996-mhi-pci_generic-ckb01-no-runtime-pm.patch" "$OW/target/linux/qualcommax/patches-6.18/"
git -C "$OW" apply --check "$SRC/patches/0997-ckb01-dts-msi-gicv2m.patch"
git -C "$OW" apply "$SRC/patches/0997-ckb01-dts-msi-gicv2m.patch"
test ! -e "$OW/package/ckb01-heartbeat"
test ! -e "$OW/package/libs/libffi"
cp -a "$SRC/package/ckb01-heartbeat" "$OW/package/"
cp -a "$SRC/package/libffi" "$OW/package/libs/"
python3 "$SRC/tools/apply_wifi.py" "$OW" "$WORK/board-oppo_ckb01.ipq8074"
# Only the exact public OEM ABI closure is extracted; never private device files.
RUNTIME="$ROOT/persistent/runtime-lock.json"
curl --fail --show-error --silent --location "$(jq -er '.source.url' "$RUNTIME")" -o "$WORK/askbox-public-v1.0.0.itb"
printf '%s  %s\n' "$(jq -er '.source.sha256' "$RUNTIME")" "$WORK/askbox-public-v1.0.0.itb" | sha256sum -c -
cp "$OW/target/linux/qualcommax/ipq807x/base-files/etc/board.d/02_network" "$AUDIT/02_network.before"
python3 "$ROOT/scripts/prepare_persistent.py"
make -C "$OW" defconfig
for key in LUCI_LANG_zh_Hans LUCI_LANG_zh_Hant LUCI_LANG_ja PACKAGE_luci PACKAGE_ckb01-heartbeat TARGET_qualcommax_ipq807x_DEVICE_oppo_ckb01; do
    grep -qx "CONFIG_$key=y" "$OW/.config" || { echo "Required setting missing: $key"; exit 1; }
done
for key in kmod-usb-storage kmod-fs-vfat kmod-fs-ext4 e2fsprogs resize2fs iperf3 coreutils-stat coreutils-od; do
    grep -qx "CONFIG_PACKAGE_$key=y" "$OW/.config" || { echo "Required persistent package missing: $key"; exit 1; }
done
for key in kmod-usb-storage-uas block-mount blockd uboot-envtools; do
    if grep -Eq "^CONFIG_PACKAGE_$key=[ym]$" "$OW/.config"; then
        echo "Forbidden storage package selected: $key"; exit 1
    fi
done

make -C "$OW" download -j"$JOBS"
# Establish a normally prepared baseline tree before adding the NSS patch.
make -C "$OW" tools/install -j"$JOBS"
make -C "$OW" toolchain/install -j"$JOBS"
make -C "$OW" target/linux/prepare -j"$JOBS"
make -C "$OW" package/kernel/mac80211/prepare V=s
find_mac() {
    local paths
    mapfile -t paths < <(find "$OW/build_dir" -type f -path '*/backports-7.2/drivers/net/wireless/ath/ath11k/mac.c')
    test "${#paths[@]}" -eq 1 || { echo "Unexpected prepared mac.c count: ${#paths[@]}" >&2; return 1; }
    printf '%s\n' "${paths[0]}"
}
BASE_MAC="$(find_mac)"
printf '%s  %s\n' "$(read_lock '.ath11k_patch.sha256')" "$ROOT/$NSS" | sha256sum -c -
mkdir -p "$AUDIT/patch-tree/drivers/net/wireless/ath/ath11k"
cp "$BASE_MAC" "$AUDIT/patch-tree/drivers/net/wireless/ath/ath11k/mac.c"
sha256sum "$BASE_MAC" > "$AUDIT/ath11k.before.sha256"
patch --dry-run --batch --forward --fuzz=0 -p1 -d "$AUDIT/patch-tree" < "$ROOT/$NSS" | tee "$AUDIT/patch-dry-run.txt"
patch --batch --forward --fuzz=0 -p1 -d "$AUDIT/patch-tree" < "$ROOT/$NSS" | tee "$AUDIT/patch-apply.txt"
EXPECTED="$(sha256sum "$AUDIT/patch-tree/drivers/net/wireless/ath/ath11k/mac.c" | awk '{print $1}')"
PATCHDIR="$OW/package/kernel/mac80211/patches/ath11k"
test ! -e "$PATCHDIR/$NSS"
test ! -e "$PATCHDIR/series" || { echo 'Existing quilt series requires review'; exit 1; }
install -m644 "$ROOT/$NSS" "$PATCHDIR/$NSS"
make -C "$OW" package/kernel/mac80211/clean V=s
make -C "$OW" package/kernel/mac80211/prepare V=s
ACTUAL="$(sha256sum "$(find_mac)" | awk '{print $1}')"
test "$EXPECTED" = "$ACTUAL"
printf '%s\n' "$ACTUAL" > "$AUDIT/ath11k.after.sha256"
make -C "$OW" -j"$JOBS"

# Reproduce the proven hybrid loader; the separate CKB01 hook controls persistence.
shopt -s nullglob
rootfs_dirs=("$OW"/build_dir/target-*/root-qualcommax)
test "${#rootfs_dirs[@]}" -eq 1
ROOTFS="${rootfs_dirs[0]}"
# The persistent mount uses real directories under /rom as its lower
# layers. Ensure even an otherwise empty /opt exists in actual rootfs.
for dir in bin etc lib opt root sbin usr www; do
    test ! -L "$ROOTFS/$dir"
    mkdir -p "$ROOTFS/$dir"
done
FIRST=("$OW"/bin/targets/qualcommax/ipq807x/*oppo_ckb01*initramfs*uImage.itb)
test "${#FIRST[@]}" -eq 1
cp "${FIRST[0]}" "$WORK/pass1-initramfs.itb"
SQ="$WORK/rootfs.squashfs"
"$OW/staging_dir/host/bin/mksquashfs4" "$ROOTFS" "$SQ" \
    -noappend -root-owned -no-xattrs -b 256k -comp xz -Xpreset 9 -Xe -Xlc 0 -Xlp 2 -Xpb 2 \
    -p '/dev d 755 0 0' -p '/dev/console c 600 0 0 5 1'
test "$(( $(stat -c%s "$SQ") % 4096 ))" -eq 0
python3 "$SRC/tools/mk_initramfs_list.py" "$ROOTFS" "$SQ" "$SRC/tools/initramfs-init" > "$WORK/initramfs.cpio-list"
sed -i '/^CONFIG_EXTERNAL_CPIO=/d' "$OW/.config"
printf 'CONFIG_EXTERNAL_CPIO="%s"\n' "$WORK/initramfs.cpio-list" >> "$OW/.config"
configs=("$OW"/build_dir/target-*/linux-qualcommax_ipq807x/linux-*/.configured)
test "${#configs[@]}" -eq 1
rm -f -- "${configs[0]}"
make -C "$OW" -j"$JOBS"
test "$(sha256sum "$(find_mac)" | awk '{print $1}')" = "$ACTUAL"
FINAL=("$OW"/bin/targets/qualcommax/ipq807x/*oppo_ckb01*initramfs*uImage.itb)
MANIFEST=("$OW"/bin/targets/qualcommax/ipq807x/*oppo_ckb01*.manifest)
test "${#FINAL[@]}" -eq 1
test "${#MANIFEST[@]}" -eq 1
test "$(sha256sum "${FINAL[0]}" | awk '{print $1}')" != "$(sha256sum "$WORK/pass1-initramfs.itb" | awk '{print $1}')"

# Bind the exact public version/board to the external FIT as well as rootfs.
sh "$ROOT/scripts/stamp_install_fit.sh" "${FINAL[0]}" "persistent-candidate-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT" "$GITHUB_SHA"
# Build output gate: inspect the ACTUAL final FIT and embedded rootfs.
python3 "$ROOT/scripts/verify_persistent.py" "${FINAL[0]}" "$SQ" "${MANIFEST[0]}" "$AUDIT"
# Keep the exact static-verified final FIT separately BEFORE later test/pack/upload gates.
# It is NOT a candidate, and is uploaded only if the normal candidate upload fails.
python3 "$ROOT/scripts/preserve_verified_fit.py" stage "${FINAL[0]}" "$AUDIT/persistent-audit.txt" "$WORK/verified-fit-diagnostic" ||
    echo 'WARNING: unable to preserve static FIT checkpoint; normal verification continues' >&2
# Execute the actual shipped target scripts in disposable copies. Exclude
# /dev from extraction; the fixture creates only its own synthetic /dev/null.
unsquashfs -no-progress -no-xattrs -excludes -d "$AUDIT/dhcp-rootfs" "$AUDIT/verified-rootfs.squashfs" dev
# Check the actual payload, including the compiled LuCI template.
payload="$AUDIT/dhcp-rootfs"
grep -aFq 'ckb01-host-hints' "$payload/www/luci-static/resources/view/status/include/40_dhcp.js"
grep -aFq 'ckb01-etc /etc overlay rw,' "$payload/usr/share/ucode/luci/template/themes/bootstrap/header.ut"
grep -Fq 'network.wan6.reqprefix=auto' "$payload/etc/uci-defaults/99-ckb01-ipv6"
grep -Fq 'dhcp.lan.ra=hybrid' "$payload/etc/uci-defaults/99-ckb01-ipv6"
cmp "$ROOT/persistent/overlay/lib/functions/ckb01-install.sh" "$payload/lib/functions/ckb01-install.sh"
python3 "$ROOT/scripts/verify_network_boot.py" "$AUDIT/dhcp-rootfs" --original-board "$AUDIT/02_network.before" --verify-runtime | tee "$AUDIT/dhcp-execution.txt"
cat "$AUDIT/dhcp-execution.txt" >> "$AUDIT/persistent-audit.txt"
python3 "$ROOT/scripts/verify_install_runtime.py" "$AUDIT/dhcp-rootfs" --actual-fit "${FINAL[0]}" 2>&1 | tee "$AUDIT/installer-execution.txt"
cat "$AUDIT/installer-execution.txt" >> "$AUDIT/persistent-audit.txt"
# Actual mounted OverlayFS permissions and real non-root ARM ubusd exec.
bash "$ROOT/tests/test_overlay_permissions.sh" "$AUDIT/verified-rootfs.squashfs" "$ROOT/persistent/overlay/lib/functions/ckb01-persist.sh" 2>&1 | tee "$AUDIT/overlay-permission-execution.txt"
cat "$AUDIT/overlay-permission-execution.txt" >> "$AUDIT/persistent-audit.txt"
mkdir "$OUT"
install -m644 "${FINAL[0]}" "$OUT/CKB01-persistent-candidate.itb"
install -m644 "${MANIFEST[0]}" "$OUT/manifest.txt"
cp "$LOCK" "$OUT/source-lock.json"
cp "$OW/.config" "$OUT/config.buildinfo"
cp "$AUDIT/feeds.actual.conf" "$OUT/feeds.buildinfo"
cp "$AUDIT/fit-report.txt" "$OUT/fit-report.txt"
cp "$AUDIT/persistent-audit.txt" "$OUT/persistent-audit.txt"
cp "$RUNTIME" "$OUT/runtime-lock.json"
printf '%s\n' '{"persistent_image":"candidate_built","hardware_validation":"not_performed","installation":"not_authorized"}' > "$OUT/persistent-build-status.json"
cp "$AUDIT/patch-dry-run.txt" "$OUT/patch-dry-run.txt"
cp "$AUDIT/ath11k.before.sha256" "$AUDIT/ath11k.after.sha256" "$OUT/"
dpkg-query -W > "$OUT/host-packages.txt"
(cd "$OUT"; sha256sum -- * > SHA256SUMS; sha256sum -c SHA256SUMS)
echo 'Persistent candidate passed offline gates only; hardware/installation not validated.'
