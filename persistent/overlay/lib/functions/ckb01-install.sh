#!/bin/sh
# Explicit, unified CKB01 installer. Never called on ordinary boot.
# Requires the SAME running release from a single PC-verified ITB.
. /lib/functions/ckb01-install-transaction.sh
. /lib/functions/ckb01-install-fit.sh
IUSB=/tmp/ckb01-install-usb
IBACK= IINPUT= IOLD= ISIZE= ISECTORS= IFREE= IKIND= ICANDIDATE=
IVOLBYTES=0 IOEMITB_REMOTE=/data/ckb01-itb-backups/ipqimage.bin.first
IOEMITB_BYTES=0 IOEMITB_SHA= IOEMMASTER_BYTES=0 IOEMMASTER_SHA= IOEMMASTER_REMOTE=
IOEMARCHIVED=0 IOEMREMOVED=0 IOVERLAY_OLD_HASH= IOVERLAY_GROWN=0 IBOOTCOMMITTED=0
IGOTLOCK=0 IUSBMOUNT=0 IREMOTE= IREMOTELOCK=0 IAMBIGUOUS=0
install_message() { printf '%s\n' "$*" >&2; }
install_fail() { install_message "INSTALL STOPPED: $*"; return 1; }
install_hash() { sha256sum "$1" | awk '{print $1}'; }
install_cleanup() {
    if [ "$IUSBMOUNT" = 0 ] && [ "$IREMOTELOCK" = 1 ] && [ "$IBOOTCOMMITTED" = 0 ] && [ "$IAMBIGUOUS" = 0 ]; then
        install_reopen_backup || IAMBIGUOUS=1
    fi
    # Before a verified boot-volume commit, restore OEM copies from the USB.
    # If any remote state is ambiguous, keep the USB backups untouched.
    if [ "$IOVERLAY_GROWN" = 1 ] && [ "$IBOOTCOMMITTED" = 0 ] && [ "$IAMBIGUOUS" = 0 ]; then
        install_restore_old_overlay || install_message "WARNING: old overlay remains backed up on USB; do not reboot blindly"
    fi
    if [ "$IOEMARCHIVED" = 1 ] && [ "$IREMOTELOCK" = 1 ] &&
       [ "$IBOOTCOMMITTED" = 0 ] && [ "$IAMBIGUOUS" = 0 ]; then
        install_restore_oem_backups || install_message "WARNING: OEM backups remain on USB; do not delete them"
    fi
    if [ "$IREMOTELOCK" = 1 ] && [ "$IAMBIGUOUS" = 0 ]; then
        install_remote 'if [ -d /tmp/wonta-ckb01-install.lock ] && [ ! -L /tmp/wonta-ckb01-install.lock ] && [ -f /tmp/wonta-ckb01-install.lock/token ] && [ ! -L /tmp/wonta-ckb01-install.lock/token ] && [ "$(cat /tmp/wonta-ckb01-install.lock/token 2>/dev/null)" = "'"$ITOKEN"'" ]; then rm /tmp/wonta-ckb01-install.lock/token && rmdir /tmp/wonta-ckb01-install.lock; else exit 1; fi' >/dev/null || :
    fi
    if [ "$IUSBMOUNT" = 1 ]; then sync; umount "$IUSB" || install_message "WARNING: USB still mounted; do not unplug while powered"; fi
    cleanup
}
# Executing only fixed local snippets, or snippets with validated hex/nonce.
# File transfers use the exact old public OEM ABI, with bounded slow operations.
install_rpc() (
    unset LD_PRELOAD LD_LIBRARY_PATH
    timeout 300 "$R/lib/ld-musl-aarch64.so.1" --library-path "$R/lib" "$R/bin/oatprsync" "$@"
)
install_remote() (
    umask 077
    p="$(mktemp -d /tmp/ckb01-install-rpc.XXXXXX)" || exit 1
    trap 'rm -rf -- "$p"' EXIT
    name="/tmp/${p##*/}"
    script="umask 077; ( $1
) </dev/null > '$name.out' 2> '$name.err'; rc=\$?; printf '%s\\n' \"\$rc\" > '$name.rc'; exit 0"
    install_rpc -e "$HOST" "$script" >/dev/null 2>&1 || :
    install_rpc -g "$HOST" "$p/rc" "$name.rc" >/dev/null 2>&1 || exit 74
    rc="$(cat "$p/rc")"
    case "$rc" in ''|*[!0-9]*) exit 74;; esac
    [ "$rc" -le 255 ] || exit 74
    install_rpc -g "$HOST" "$p/out" "$name.out" >/dev/null 2>&1 || exit 74
    # Do not emit potentially private remote text in build or upload logs.
    cat "$p/out"
    install_rpc -e "$HOST" "rm -f '$name.out' '$name.err' '$name.rc'; exit 0" >/dev/null 2>&1 || :
    exit "$rc"
)
install_owned_remote() {
    [ "$IREMOTELOCK" = 1 ] || return 1
    install_remote '[ -d /tmp/wonta-ckb01-install.lock ] && [ ! -L /tmp/wonta-ckb01-install.lock ] && [ -f /tmp/wonta-ckb01-install.lock/token ] && [ ! -L /tmp/wonta-ckb01-install.lock/token ] && [ "$(cat /tmp/wonta-ckb01-install.lock/token 2>/dev/null)" = "'"$ITOKEN"'" ] || exit 73
'"$1"
}
install_node() {
    local n="$1" dev hex
    printf '%s\n' "$n" | grep -Eq '^sd[a-z]+[0-9]*$' || return 1
    dev="$(cat "/sys/class/block/$n/dev")" || return 1
    printf '%s\n' "$dev" | grep -Eq '^[0-9]+:[0-9]+$' || return 1
    [ ! -L "/dev/$n" ] || return 1
    [ -e "/dev/$n" ] || mknod "/dev/$n" b "${dev%%:*}" "${dev##*:}" || return 1
    [ -b "/dev/$n" ] || return 1
    hex="$(stat -c '%t:%T' "/dev/$n")" || return 1
    [ "$(printf '%d:%d' "0x${hex%%:*}" "0x${hex##*:}")" = "$dev" ] || return 1
    printf '%s\n' "/dev/$n"
}
install_usb() {
    local s n p count=0 parts=0 usb= disk= d dev
    # Exactly one physical USB disk; never mount a modem disk as an install stick.
    for s in /sys/bus/scsi/devices/*:*:*:*; do
        [ -d "$s/block" ] || continue
        case "$(readlink -f "$s")" in */usb[0-9]*/*) ;; *) continue;; esac
        if [ "$(tr -d ' \t\r\n\v\f' <"$s/vendor")" = Linux ]; then
            case "$(cat "$s/model")" in File-Stor*) continue;; esac
        fi
        set -- "$s"/block/*
        [ "$#" = 1 ] && [ -e "$1" ] || return 1
        n="$(basename "$1")"
        printf '%s\n' "$n" | grep -Eq '^sd[a-z]+$' || return 1
        count=$((count+1)); disk="$n"; usb="$s"
    done
    [ "$count" = 1 ] || install_fail "exactly one external USB disk required" || return 1
    # Existing mounts and swaps of the entire USB target must be absent.
    d="$TARGET"; TARGET="${usb%:*}"; target_clear || { TARGET="$d"; return 1; }; TARGET="$d"
    for p in "/sys/class/block/$disk/"*; do
        [ -f "$p/partition" ] || continue
        parts=$((parts+1)); n="$(basename "$p")"
    done
    case "$parts" in 0) n="$disk";; 1) ;; *) return 1;; esac
    dev="$(install_node "$n")" || return 1
    [ ! -L "$IUSB" ] && ! at_mount "$IUSB" || return 1
    mkdir -p "$IUSB" || return 1
    mount -t vfat -o ro,nosuid,nodev,noexec "$dev" "$IUSB" || return 1
    IUSBMOUNT=1
}
install_verify_bundle() {
    # Only one root-level FIT. The .ram basename is the safe rename of
    # the identical published ITB. No sidecar file is needed or read.
    local dir="$1" explicit="${2:-}" f count=0 sum expected_commit
    for f in "$dir"/*.itb "$dir"/*.ITB "$dir"/CKB01-install.ram; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        [ -f "$f" ] && [ ! -L "$f" ] || return 1
        count=$((count+1)); IINPUT="$f"
    done
    [ "$count" = 1 ] || return 1
    ISIZE="$(wc -c < "$IINPUT")" || return 1
    case "$ISIZE" in ''|*[!0-9]*) return 1;; esac
    [ "$ISIZE" -gt 0 ] && [ "$ISIZE" -lt 35000000 ] || return 1
    # The full file digest identifies this transaction's exact bytes.
    # Without an independently supplied SHA it does not prove release origin.
    sum="$(install_hash "$IINPUT")" || return 1
    ckb01_sha_valid "$sum" || return 1
    if [ -n "$explicit" ]; then ckb01_sha_valid "$explicit" && [ "$sum" = "$explicit" ] || return 1; fi
    [ "$(dd if="$IINPUT" bs=1 count=4 2>/dev/null | od -An -tx1 | tr -d ' \t\r\n\v\f')" = d00dfeed ] || return 1
    expected_commit="$(sed -n 's/^Repository commit: //p' /rom/etc/ckb01-release)"
    ckb01_fit_release "$IINPUT" "$BUILD $expected_commit oppo,ckb01" || return 1
    ICANDIDATE="$sum"
}
install_verify_input() {
    [ "$#" -le 1 ] || return 1
    [ "$#" = 0 ] || ckb01_sha_valid "$1" || return 1
    board_ok || return 1
    BUILD="$(sed -n 's/^Version: //p' /rom/etc/ckb01-release)"
    ckb01_id_valid "$BUILD" || return 1
    # Never operate on a mounted active persistent namespace.
    ! at_mount "$P" || install_fail "already active; boot selected new release from RAM" || return 1
    claim || return 1
    trap install_cleanup EXIT
    install_usb && install_verify_bundle "$IUSB" "${1:-}" || install_fail "USB root candidate, FIT release identity or SHA rejected"
}
# The factory LUN may not be the 35 MiB size of an INSTALLED candidate.
# Require actual master and /run bytes to match, FAT and FIT readable.
INSTALL_PROBE='g=/sys/kernel/config/usb_gadget/g1
f=$g/functions/mass_storage.0
c=$g/configs/c.1
img=/data/ckb01-overlay.img
[ -d /data ] && [ ! -L /data ] && [ -r /data ] && [ -x /data ] || exit 11
master=/usr/lib/oppo/ipqimage.bin
run=/run/ipqimage.bin
[ -f "$master" ] && [ ! -L "$master" ] && [ -f "$run" ] && [ ! -L "$run" ] &&
[ -f /usr/lib/oppo/init_ipq_image2.sh ] &&
[ ! -e /data/uImage-initramfs.itb ] && [ ! -L /data/uImage-initramfs.itb ] &&
[ ! -e /usr/lib/oppo/uImage-initramfs.itb ] && [ ! -L /usr/lib/oppo/uImage-initramfs.itb ] || exit 11
case "$(readlink "$c/f1")" in */mass_storage.0) ;; *) exit 11;; esac
[ -n "$(cat "$g/UDC")" ] && [ "$(cat "$f/lun.0/file")" = "$run" ] || exit 11
current=
if [ -e "$f/lun.1" ] || [ -L "$f/lun.1" ]; then
    [ -d "$f/lun.1" ] && [ -r "$f/lun.1/file" ] || exit 11
    current=$(cat "$f/lun.1/file") || exit 11
fi
overlay_bytes=0
if [ ! -e "$img" ] && [ ! -L "$img" ]; then
    [ -z "$current" ] || exit 11
    kind=absent
else
    [ -f "$img" ] && [ ! -L "$img" ] || exit 11
    overlay_bytes=$(wc -c < "$img")
    case "$overlay_bytes" in 100663296|167772160) ;; *) exit 11;; esac
    case "$current" in ""|"$img") ;; *) exit 11;; esac
    kind=existing
fi
bytes=$(wc -c < "$master")
[ "$bytes" -gt 0 ] && [ "$bytes" -le 36700160 ] && [ "$bytes" -eq "$(wc -c < "$run")" ] || exit 11
m=$(sha256sum "$master" | awk "{print \$1}")
r=$(sha256sum "$run" | awk "{print \$1}")
[ "$m" = "$r" ] || exit 11
free=$(df -Pk /data | awk "NR==2{print \$4}")
printf "%s %s %s %s %s\n" "$kind" "$bytes" "$m" "$free" "$overlay_bytes"'
install_read_probe() {
    local info kind bytes hash free overlay_bytes
    info="$(install_remote "$INSTALL_PROBE")" || return 1
    set -- $info
    [ "$#" = 5 ] || return 1
    kind="$1"; bytes="$2"; hash="$3"; free="$4"; overlay_bytes="$5"
    case "$kind" in absent|existing) ;; *) return 1;; esac
    case "$bytes$free$overlay_bytes" in ''|*[!0-9]*) return 1;; esac
    ckb01_sha_valid "$hash" || return 1
    [ "$bytes" -ge 512 ] && [ "$bytes" -le 36700160 ] && [ "$((bytes % 512))" = 0 ] || return 1
    case "$kind:$overlay_bytes" in absent:0|existing:100663296|existing:167772160) ;; *) return 1;; esac
    IKIND="$kind"; IMBYTES="$bytes"; ISECTORS="$((bytes / 512))"; IOLD="$hash"; IFREE="$free"; IVOLBYTES="$overlay_bytes"
}
INSTALL_OEM_PROBE='
set -e
itb=/data/ckb01-itb-backups/ipqimage.bin.first
manifest=/data/ckb01-itb-backups/SHA256SUMS
itbbytes=0; itbsha=-
if [ -e "$itb" ] || [ -L "$itb" ]; then
    [ -f "$itb" ] && [ ! -L "$itb" ] && [ -f "$manifest" ] && [ ! -L "$manifest" ] || exit 11
    itbbytes=$(wc -c < "$itb")
    itbsha=$(sha256sum "$itb" | awk "{print \$1}")
    expected=$(awk "\$2==\"ipqimage.bin.first\" {print \$1}" "$manifest")
    [ "$itbbytes" = 30408704 ] && [ "$expected" = "$itbsha" ] || exit 11
fi
masterpath=-; masterbytes=0; mastersha=-; count=0
for d in /data/.wonta-install-persistent-candidate-*-*; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    f="$d/master.before"
    if [ -e "$f" ] || [ -L "$f" ]; then
        [ -f "$f" ] && [ ! -L "$f" ] || exit 11
        count=$((count+1)); masterpath="$f"
        masterbytes=$(wc -c < "$f")
        mastersha=$(sha256sum "$f" | awk "{print \$1}")
    fi
done
[ "$count" -le 1 ] || exit 11
[ "$count" = 0 ] || [ "$masterbytes" = 36700160 ] || exit 11
printf "%s %s %s %s %s\n" "$itbbytes" "$itbsha" "$masterbytes" "$mastersha" "$masterpath"
'
install_read_oem_backups() {
    local info itbbytes itbsha masterbytes mastersha masterpath
    info="$(install_remote "$INSTALL_OEM_PROBE")" || return 1
    set -- $info
    [ "$#" = 5 ] || return 1
    itbbytes="$1"; itbsha="$2"; masterbytes="$3"; mastersha="$4"; masterpath="$5"
    case "$itbbytes$masterbytes" in ''|*[!0-9]*) return 1;; esac
    [ "$itbbytes" = 0 ] || { [ "$itbbytes" = 30408704 ] && ckb01_sha_valid "$itbsha" || return 1; }
    [ "$masterbytes" = 0 ] || {
        [ "$masterbytes" = 36700160 ] && ckb01_sha_valid "$mastersha" &&
        printf "%s\n" "$masterpath" | grep -Eq '^/data/\.wonta-install-persistent-candidate-[a-zA-Z0-9-]+-[a-zA-Z0-9]+/master\.before$' || return 1
    }
    IOEMITB_BYTES="$itbbytes"; IOEMITB_SHA="$itbsha"
    IOEMMASTER_BYTES="$masterbytes"; IOEMMASTER_SHA="$mastersha"; IOEMMASTER_REMOTE="$masterpath"
}
install_modem_disk() {
    local s count=0 found=
    for s in /sys/bus/scsi/devices/*:*:*:0; do
        [ -d "$s/block" ] || continue
        [ "$(tr -d ' \t\r\n\v\f' <"$s/vendor")" = Linux ] || continue
        case "$(cat "$s/model")" in File-Stor*) ;; *) continue;; esac
        count=$((count+1)); found="$s"
    done
    [ "$count" = 1 ] || return 1
    D0="$(get_disk "$found" "$ISECTORS")" || return 1
    TARGET="${found%:0}"
    target_clear || return 1
    [ "$(install_hash "$D0")" = "$IOLD" ] || return 1
}
install_wait_disk() {
    local n=0
    while [ "$n" -lt 30 ]; do install_modem_disk && return 0; sleep 1; n=$((n+1)); done
    return 1
}
install_attach_existing() {
    target_clear || return 1
    if [ -d "$TARGET:1/block" ]; then find_overlay || return 1
    else
        [ ! -e "$TARGET:1/block" ] || return 1
        remote_call "$ATTACH" || { IAMBIGUOUS=1; return 1; }
        install_wait_disk && find_overlay || return 1
    fi
    target_clear && e2fsck -fn "$D1" >/dev/null 2>&1
}
install_discover_storage() {
    local i=0
    while [ "$i" -lt 240 ]; do
        ip -4 addr show dev mhi_swip0 2>/dev/null | grep -q 'inet 169\.254\.10\.1[/ ]' && break
        sleep 3; i=$((i+3))
    done
    [ "$i" -lt 240 ] || return 1
    install_remote '[ ! -e /tmp/wonta-ckb01-install.lock ] && [ ! -L /tmp/wonta-ckb01-install.lock ]' >/dev/null || install_fail "modem install lock exists or is unknown" || return 1
    install_read_probe && install_wait_disk || install_fail "unknown/inconsistent modem or boot volume" || return 1
    IOLDITB="$(master_hash)" || return 1
    install_read_oem_backups || install_fail "OEM backup files are ambiguous or failed checksum validation" || return 1
    [ ! -L "$B" ] && ! at_mount "$B" || return 1
    mount -t vfat -o ro,nosuid,nodev,noexec "$D0" "$B" || return 1
    local old_valid=0
    if [ -f "$B/uImage-initramfs.itb" ] && [ ! -L "$B/uImage-initramfs.itb" ] &&
       ckb01_fit_boot_layout "$B/uImage-initramfs.itb"; then old_valid=1; fi
    umount "$B" || return 1
    [ "$old_valid" = 1 ] || return 1
    if [ "$IKIND" = existing ]; then install_attach_existing || install_fail "existing volume is not clean/identified" || return 1
    else [ ! -e "$TARGET:1/block" ] || return 1; fi
    # Even if underlying image is unknown, no overwrite until physical identity,
    # exact matching boot-volume backups and storage shape have been established.
    return 0
}
install_already_active() {
    [ "$IOLDITB" = "$ICANDIDATE" ] && [ "$IKIND" = existing ] || return 1
    [ ! -L "$P" ] && ! at_mount "$P" || return 1
    mkdir -p "$P" || return 1
    mount -t ext4 -o ro,noload,noatime,nosuid,nodev "$D1" "$P" || return 1
    local rc=0
    ckb01_namespace_valid "$P" "$BUILD" "$ICANDIDATE" || rc=1
    umount "$P" || return 1
    [ "$rc" = 0 ]
}
install_archive_oem_backups() {
    local dir
    # A factory device may have neither historical backup. There is no
    # manifest to verify in that case; the boot-volume backup is still mandatory.
    if [ "$IOEMITB_BYTES" = 0 ] && [ "$IOEMMASTER_BYTES" = 0 ]; then
        IOEMARCHIVED=1
        return 0
    fi
    dir="$IBACK/oem-data"
    mkdir "$dir" || return 1
    : > "$dir/OEM-SHA256SUMS" || return 1
    if [ "$IOEMITB_BYTES" != 0 ]; then
        install_rpc -g "$HOST" "$dir/ipqimage.bin.first" "$IOEMITB_REMOTE" >/dev/null 2>&1 || return 1
        [ -f "$dir/ipqimage.bin.first" ] && [ ! -L "$dir/ipqimage.bin.first" ] &&
        [ "$(wc -c < "$dir/ipqimage.bin.first")" = "$IOEMITB_BYTES" ] &&
        [ "$(install_hash "$dir/ipqimage.bin.first")" = "$IOEMITB_SHA" ] || return 1
        printf '%s  ipqimage.bin.first\n' "$IOEMITB_SHA" >> "$dir/OEM-SHA256SUMS" || return 1
    fi
    if [ "$IOEMMASTER_BYTES" != 0 ]; then
        install_rpc -g "$HOST" "$dir/master.before" "$IOEMMASTER_REMOTE" >/dev/null 2>&1 || return 1
        [ -f "$dir/master.before" ] && [ ! -L "$dir/master.before" ] &&
        [ "$(wc -c < "$dir/master.before")" = "$IOEMMASTER_BYTES" ] &&
        [ "$(install_hash "$dir/master.before")" = "$IOEMMASTER_SHA" ] || return 1
        printf '%s  master.before\n' "$IOEMMASTER_SHA" >> "$dir/OEM-SHA256SUMS" || return 1
    fi
    (cd "$dir" && sha256sum -c OEM-SHA256SUMS) || return 1
    sync || return 1
    IOEMARCHIVED=1
}
install_remove_oem_backups() {
    local cmd
    [ "$IOEMARCHIVED" = 1 ] || return 1
    cmd='set -e
itb=/data/ckb01-itb-backups/ipqimage.bin.first
'
    if [ "$IOEMITB_BYTES" != 0 ]; then
        cmd="$cmd"'[ -f "$itb" ] && [ ! -L "$itb" ] &&
[ "$(wc -c < "$itb")" = '"$IOEMITB_BYTES"' ] &&
[ "$(sha256sum "$itb" | cut -c1-64)" = '"$IOEMITB_SHA"' ] || exit 11
rm "$itb"
'
    fi
    if [ "$IOEMMASTER_BYTES" != 0 ]; then
        cmd="$cmd"'[ -f "'"$IOEMMASTER_REMOTE"'" ] && [ ! -L "'"$IOEMMASTER_REMOTE"'" ] &&
[ "$(wc -c < "'"$IOEMMASTER_REMOTE"'")" = '"$IOEMMASTER_BYTES"' ] &&
[ "$(sha256sum "'"$IOEMMASTER_REMOTE"'" | cut -c1-64)" = '"$IOEMMASTER_SHA"' ] || exit 11
rm "'"$IOEMMASTER_REMOTE"'"
'
    fi
    cmd="$cmd"'sync
[ ! -e "$itb" ] && [ ! -L "$itb" ] || exit 11
'
    if [ "$IOEMMASTER_BYTES" != 0 ]; then
        cmd="$cmd"'[ ! -e "'"$IOEMMASTER_REMOTE"'" ] && [ ! -L "'"$IOEMMASTER_REMOTE"'" ] || exit 11
'
    fi
    cmd="$cmd"'echo OEM_BACKUPS_REMOVED'
    [ "$(install_owned_remote "$cmd")" = OEM_BACKUPS_REMOVED ] || { IAMBIGUOUS=1; return 1; }
    IOEMREMOVED=1
}
install_restore_oem_file() {
    local local_file="$1" remote_file="$2" bytes="$3" sum="$4" tmp state cmd
    tmp="$remote_file.restore-$ITOKEN"
    cmd='set -e
d="'"$remote_file"'"; t="'"$tmp"'"
if [ -f "$d" ] && [ ! -L "$d" ] && [ "$(wc -c < "$d")" = "'"$bytes"'" ] &&
   [ "$(sha256sum "$d" | cut -c1-64)" = "'"$sum"'" ]; then echo PRESENT
elif [ ! -e "$d" ] && [ ! -L "$d" ]; then echo ABSENT
else exit 11
fi'
    state="$(install_owned_remote "$cmd")" || { IAMBIGUOUS=1; return 1; }
    [ "$state" = PRESENT ] && return 0
    [ "$state" = ABSENT ] || { IAMBIGUOUS=1; return 1; }
    install_rpc -p "$HOST" "$local_file" "$tmp" >/dev/null 2>&1 || { IAMBIGUOUS=1; return 1; }
    cmd='set -e
d="'"$remote_file"'"; t="'"$tmp"'"
[ -f "$t" ] && [ ! -L "$t" ] && [ "$(wc -c < "$t")" = "'"$bytes"'" ] &&
[ "$(sha256sum "$t" | cut -c1-64)" = "'"$sum"'" ] || exit 11
if [ -e "$d" ] || [ -L "$d" ]; then
    [ -f "$d" ] && [ ! -L "$d" ] && [ "$(wc -c < "$d")" = "'"$bytes"'" ] &&
    [ "$(sha256sum "$d" | cut -c1-64)" = "'"$sum"'" ] || exit 11
    rm "$t"
else mv "$t" "$d"; fi
sync'
    install_owned_remote "$cmd" >/dev/null || { IAMBIGUOUS=1; return 1; }
}
install_restore_oem_backups() {
    [ "$IREMOTELOCK" = 1 ] || return 0
    [ "$IOEMARCHIVED" = 1 ] || return 0
    if [ "$IOEMITB_BYTES" != 0 ]; then
        install_restore_oem_file "$IBACK/oem-data/ipqimage.bin.first" "$IOEMITB_REMOTE" "$IOEMITB_BYTES" "$IOEMITB_SHA" || return 1
    fi
    if [ "$IOEMMASTER_BYTES" != 0 ]; then
        install_restore_oem_file "$IBACK/oem-data/master.before" "$IOEMMASTER_REMOTE" "$IOEMMASTER_BYTES" "$IOEMMASTER_SHA" || return 1
    fi
    IOEMREMOVED=0
}
# Read the actual ext4 superblock, not the length of its backing file.
# CKB01 is little-endian ARM64. All supported images fit in 32-bit block counts.
install_ext4_size() {
    local dev="$1" expected="$2" blocks log hi
    [ "$(od -An -tx1 -j 1080 -N 2 "$dev" | tr -d ' \t\r\n')" = 53ef ] || return 1
    blocks="$(od -An -tu4 -j 1028 -N 4 "$dev" | tr -d ' \t\r\n')" || return 1
    log="$(od -An -tu4 -j 1048 -N 4 "$dev" | tr -d ' \t\r\n')" || return 1
    hi="$(od -An -tu4 -j 1360 -N 4 "$dev" | tr -d ' \t\r\n')" || return 1
    case "$log" in 0|1|2|3|4|5|6) ;; *) return 1;; esac
    [ "$hi" = 0 ] && [ "$blocks" = "$((expected / (1024 << log)))" ]
}
install_resize_overlay() {
    # Replay a pending journal on the offline, backed-up grown filesystem only.
    local rc=0
    e2fsck -fp "$1" || rc=$?
    case "$rc" in 0|1) ;; *) return 1;; esac
    resize2fs "$1" &&
    e2fsck -fn "$1" >/dev/null 2>&1 &&
    install_ext4_size "$1" 167772160
}
install_refresh_grown_capacity() {
    local free
    # Keep the original transaction identity if the read fails or differs.
    # A failed read-only probe does not itself make the previous write unknown.
    free="$(
        before_bytes="$IMBYTES"; before_hash="$IOLD"
        install_read_probe &&
        [ "$IKIND" = existing ] && [ "$IVOLBYTES" = 167772160 ] &&
        [ "$IMBYTES" = "$before_bytes" ] && [ "$IOLD" = "$before_hash" ] &&
        printf '%s\n' "$IFREE"
    )" || return 1
    IFREE="$free"; IVOLBYTES=167772160
    [ "$IFREE" -ge "$((ISIZE / 1024 + 8192))" ]
}
install_reopen_backup() {
    local tries=0
    while ! install_usb; do
        tries=$((tries+1))
        [ "$tries" -lt 30 ] || return 1
        sleep 1
    done
    [ -d "$IBACK" ] && [ ! -L "$IBACK" ] &&
    [ "$(install_hash "$IINPUT")" = "$ICANDIDATE" ] &&
    [ "$(install_hash "$IBACK/overlay-before.img")" = "$IOVERLAY_OLD_HASH" ] &&
    [ "$(install_hash "$IBACK/master-and-lun0.img")" = "$IOLD" ] &&
    [ "$(install_hash "$IBACK/original.itb")" = "$IOLDITB" ] || return 1
    if [ "$IOEMITB_BYTES" != 0 ]; then
        [ "$(install_hash "$IBACK/oem-data/ipqimage.bin.first")" = "$IOEMITB_SHA" ] || return 1
    fi
    if [ "$IOEMMASTER_BYTES" != 0 ]; then
        [ "$(install_hash "$IBACK/oem-data/master.before")" = "$IOEMMASTER_SHA" ] || return 1
    fi
    mount -o remount,rw,nosuid,nodev,noexec "$IUSB"
}
install_expand_existing_volume() {
    local cmd
    [ "$IKIND" = existing ] || return 1
    [ "$IVOLBYTES" = 167772160 ] && return 0
    [ "$IVOLBYTES" = 100663296 ] || return 1
    target_clear && find_overlay || return 1
    [ "$OVLSECTORS" = 196608 ] && install_ext4_size "$D1" 100663296 &&
    [ "$(install_hash "$D1")" = "$IOVERLAY_OLD_HASH" ] &&
    e2fsck -fn "$D1" >/dev/null 2>&1 || return 1
    cmd='mkdir "'"$IREMOTE"'" && printf "%s\\n" "'"$ITOKEN"'" >"'"$IREMOTE"'/transaction.token"'
    install_owned_remote "$cmd" >/dev/null || return 1
    # Modem re-enumeration can also reset the external USB controller.
    sync && umount "$IUSB" || return 1
    IUSBMOUNT=0
    cmd='set -e
img=/data/ckb01-overlay.img
g=/sys/kernel/config/usb_gadget/g1
f=$g/functions/mass_storage.0
c=$g/configs/c.1
lun=$f/lun.1
[ -f "$img" ] && [ ! -L "$img" ] && [ "$(wc -c < "$img")" = 100663296 ] &&
[ "$(sha256sum "$img" | cut -c1-64)" = "'"$IOVERLAY_OLD_HASH"'" ] || exit 11
[ "$(cat "$lun/file")" = "$img" ] || exit 11
case "$(readlink "$c/f1")" in */mass_storage.0) ;; *) exit 11;; esac
udc=$(cat "$g/UDC")
[ -n "$udc" ] || exit 11
command -v dd >/dev/null || exit 11
printf "%s\\n" "$udc" >"'"$IREMOTE"'/overlay.udc" || exit 11
sync || exit 11
printf "\\n" > "$g/UDC" || exit 11
rm "$c/f1" || exit 11
printf "\\n" > "$lun/file" || exit 11
dd if=/dev/zero of="$img" bs=1M seek=159 count=1 conv=notrunc 2>/dev/null || exit 11
sync || exit 11
[ "$(wc -c < "$img")" = 167772160 ] || exit 11'
    install_owned_remote "$cmd" >/dev/null || { IAMBIGUOUS=1; return 1; }
    cmd='set -e
img=/data/ckb01-overlay.img
g=/sys/kernel/config/usb_gadget/g1
f=$g/functions/mass_storage.0
c=$g/configs/c.1
lun=$f/lun.1
udc=$(cat "'"$IREMOTE"'/overlay.udc")
[ -n "$udc" ] && [ "$(wc -c < "$img")" = 167772160 ] || exit 11
[ ! -e "$c/f1" ] && [ ! -L "$c/f1" ] || exit 11
printf "%s\\n" "$img" > "$lun/file" || exit 11
ln -s "$f" "$c/f1" || exit 11
printf "%s\\n" "$udc" > "$g/UDC" || exit 11
sync || exit 11'
    install_owned_remote "$cmd" >/dev/null || { IAMBIGUOUS=1; return 1; }
    # Both remote mutations returned a definitive success. Local failures
    # from here can attempt verified restoration of the exact old USB image.
    IOVERLAY_GROWN=1
    install_wait_disk && find_overlay && target_clear || return 1
    install_reopen_backup || { IAMBIGUOUS=1; install_fail "reconnect original verified backup USB; do not reboot"; return 1; }
    [ "$OVLSECTORS" = 327680 ] || return 1
    install_resize_overlay "$D1" || return 1
    install_refresh_grown_capacity
}
install_restore_old_overlay() {
    local cmd
    [ "$IOVERLAY_GROWN" = 1 ] || return 0
    [ -f "$IBACK/overlay-before.img" ] && [ ! -L "$IBACK/overlay-before.img" ] &&
    [ "$(wc -c < "$IBACK/overlay-before.img")" = 100663296 ] &&
    [ "$(install_hash "$IBACK/overlay-before.img")" = "$IOVERLAY_OLD_HASH" ] || { IAMBIGUOUS=1; return 1; }
    # Re-identify the unchanged boot device and the enlarged LUN by raw
    # capacity, even if a failed resize left the ext4 superblock unreadable.
    install_wait_disk && target_clear || { IAMBIGUOUS=1; return 1; }
    D1="$(get_disk "$TARGET:1" 327680)" || { IAMBIGUOUS=1; return 1; }
    cmd='set -e
img=/data/ckb01-overlay.img
g=/sys/kernel/config/usb_gadget/g1
f=$g/functions/mass_storage.0
c=$g/configs/c.1
lun=$f/lun.1
[ -f "$img" ] && [ ! -L "$img" ] && [ "$(wc -c < "$img")" = 167772160 ] || exit 11
master=/usr/lib/oppo/ipqimage.bin
run=/run/ipqimage.bin
[ -f "$master" ] && [ ! -L "$master" ] && [ -f "$run" ] && [ ! -L "$run" ] &&
[ "$(sha256sum "$master" | cut -c1-64)" = "'"$IOLD"'" ] &&
[ "$(sha256sum "$run" | cut -c1-64)" = "'"$IOLD"'" ] &&
[ "$(cat "$f/lun.0/file")" = "$run" ] || exit 11
[ "$(cat "$lun/file")" = "$img" ] || exit 11
case "$(readlink "$c/f1")" in */mass_storage.0) ;; *) exit 11;; esac
udc=$(cat "$g/UDC")
[ -n "$udc" ] || exit 11
printf "%s\\n" "$udc" >"'"$IREMOTE"'/overlay.restore.udc" || exit 11
sync || exit 11
printf "\\n" > "$g/UDC" || exit 11
rm "$c/f1" || exit 11
printf "\\n" > "$lun/file" || exit 11
rm "$img" || exit 11
sync || exit 11'
    install_owned_remote "$cmd" >/dev/null || { IAMBIGUOUS=1; return 1; }
    install_rpc -p "$HOST" "$IBACK/overlay-before.img" "$IREMOTE/overlay.rollback" >/dev/null 2>&1 || { IAMBIGUOUS=1; return 1; }
    cmd='set -e
img=/data/ckb01-overlay.img
part="'"$IREMOTE"'/overlay.rollback"
g=/sys/kernel/config/usb_gadget/g1
f=$g/functions/mass_storage.0
c=$g/configs/c.1
lun=$f/lun.1
[ -f "$part" ] && [ ! -L "$part" ] && [ "$(wc -c < "$part")" = 100663296 ] &&
[ "$(sha256sum "$part" | cut -c1-64)" = "'"$IOVERLAY_OLD_HASH"'" ] || exit 11
[ ! -e "$img" ] && [ ! -L "$img" ] || exit 11
ln "$part" "$img" || exit 11
rm "$part" || exit 11
udc=$(cat "'"$IREMOTE"'/overlay.restore.udc")
[ -n "$udc" ] || exit 11
printf "%s\\n" "$img" > "$lun/file" || exit 11
ln -s "$f" "$c/f1" || exit 11
printf "%s\\n" "$udc" > "$g/UDC" || exit 11
sync || exit 11'
    install_owned_remote "$cmd" >/dev/null || { IAMBIGUOUS=1; return 1; }
    install_wait_disk && find_overlay && target_clear || { IAMBIGUOUS=1; return 1; }
    [ "$OVLSECTORS" = 196608 ] && [ "$(install_hash "$D1")" = "$IOVERLAY_OLD_HASH" ] &&
    install_ext4_size "$D1" 100663296 && e2fsck -fn "$D1" >/dev/null 2>&1 || { IAMBIGUOUS=1; return 1; }
    IVOLBYTES=100663296
    IOVERLAY_GROWN=0
}
install_check_capacity() {
    local free external new_image
    [ "$IOLDITB" != "$ICANDIDATE" ] || install_fail "same boot image without valid marker; inspect interruption" || return 1
    free="$(df -Pk "$IUSB" | awk 'NR==2{print $4}')"
    case "$free" in ''|*[!0-9]*) return 1;; esac
    new_image=0
    [ "$IKIND" = absent ] && new_image=163840
    external="$((IMBYTES / 1024 + 35000 + IVOLBYTES / 1024 + IOEMITB_BYTES / 1024 + IOEMMASTER_BYTES / 1024 + new_image + 8192))"
    [ "$free" -ge "$external" ] || install_fail "insufficient USB backup capacity for verified rollback copies"
}
install_backup() {
    local before_kind="$IKIND" before_bytes="$IMBYTES" before_hash="$IOLD" before_volume="$IVOLBYTES"
    # New per-install directory; never replace original backups.
    target_clear || return 1
    mount -o remount,rw,nosuid,nodev,noexec "$IUSB" || return 1
    [ "$(install_hash "$IINPUT")" = "$ICANDIDATE" ] || return 1
    IBACK="$(mktemp -d "$IUSB/backup-unified-$(printf %s "$IOLDITB" | cut -c1-12).XXXXXX")" || return 1
    [ -d "$IBACK" ] && [ ! -L "$IBACK" ] || return 1
    ITOKEN="${IBACK##*.}"
    case "$ITOKEN" in ''|*[!a-zA-Z0-9]*) return 1;; esac
    IREMOTE="/data/.wonta-install-$BUILD-$ITOKEN"
    [ ! -L "$B" ] && ! at_mount "$B" || return 1
    mkdir -p "$B" || return 1
    mount -t vfat -o ro,nosuid,nodev,noexec "$D0" "$B" || return 1
    local rc=0
    cp "$B/uImage-initramfs.itb" "$IBACK/original.itb" || rc=1
    umount "$B" || return 1
    [ "$rc" = 0 ] && [ "$(install_hash "$IBACK/original.itb")" = "$IOLDITB" ] || return 1
    dd if="$D0" of="$IBACK/master-and-lun0.img" bs=1M 2>/dev/null || return 1
    [ "$(wc -c < "$IBACK/master-and-lun0.img")" = "$IMBYTES" ] &&
    [ "$(install_hash "$IBACK/master-and-lun0.img")" = "$IOLD" ] || return 1
    if [ "$IKIND" = existing ]; then
        dd if="$D1" of="$IBACK/overlay-before.img" bs=1M 2>/dev/null || return 1
        [ "$(wc -c < "$IBACK/overlay-before.img")" = "$IVOLBYTES" ] &&
        [ "$(install_hash "$IBACK/overlay-before.img")" = "$(install_hash "$D1")" ] || return 1
        IOVERLAY_OLD_HASH="$(install_hash "$IBACK/overlay-before.img")" || return 1
    fi
    (cd "$IBACK" && sha256sum -- *.img original.itb > SHA256SUMS && sha256sum -c SHA256SUMS) || return 1
    install_archive_oem_backups || return 1
    sync || return 1
    # Claim a remote ephemeral lock only after verified external backup.
    local cmd='mkdir /tmp/wonta-ckb01-install.lock && printf "%s\\n" "'"$ITOKEN"'" >/tmp/wonta-ckb01-install.lock/token'
    install_remote "$cmd" >/dev/null || return 1
    IREMOTELOCK=1
    install_remove_oem_backups || return 1
    # Re-read /data only after the verified USB copies exist and the source
    # backup files have been removed. The volume and boot identity must stay
    # unchanged; the returned IFREE is the real post-reclaim capacity.
    install_read_probe || { IAMBIGUOUS=1; return 1; }
    [ "$IKIND" = "$before_kind" ] && [ "$IMBYTES" = "$before_bytes" ] &&
    [ "$IOLD" = "$before_hash" ] && [ "$IVOLBYTES" = "$before_volume" ] || { IAMBIGUOUS=1; return 1; }
}
install_checkpoint() {
    [ -d "$IBACK" ] && [ ! -L "$IBACK" ] || return 1
    printf '%s %s %s %s\n' "$1" "$BUILD" "$IOLDITB" "$ICANDIDATE" >>"$IBACK/install-state.txt" || return 1
    sync
}
install_prepare_volume() {
    local need="$((ISIZE / 1024 + 8192))"
    # A fresh 160 MiB image is copied into /data in full. Check this before
    # creating it so a capacity refusal can restore the OEM backups safely.
    case "$IKIND:$IVOLBYTES" in
        absent:0) need="$((need + 163840))";;
        existing:100663296) need="$((need + 65536))";;
        existing:167772160) ;;
        *) return 1;;
    esac
    [ "$IFREE" -ge "$need" ] || install_fail "insufficient data capacity after archiving backups" || return 1
    if [ "$IKIND" = existing ]; then
        target_clear && find_overlay && e2fsck -fn "$D1" >/dev/null 2>&1 || return 1
        [ "$((OVLSECTORS * 512))" = "$IVOLBYTES" ] && install_ext4_size "$D1" "$IVOLBYTES" || return 1
        [ "$IVOLBYTES" = 167772160 ] && return 0
        install_expand_existing_volume
        return $?
    fi
    local img="$IBACK/overlay-new.img" sum cmd
    [ ! -e "$img" ] && [ ! -L "$img" ] || return 1
    # Format only a NEW ordinary external-USB file, not any block device.
    (set -C; : > "$img") || return 1
    dd if=/dev/zero of="$img" bs=1M count=160 2>/dev/null || return 1
    [ -f "$img" ] && [ ! -L "$img" ] && [ "$(wc -c < "$img")" = 167772160 ] || return 1
    mkfs.ext4 -q -F -L ckb01-overlay -m 0 -E nodiscard,lazy_itable_init=0,lazy_journal_init=0 "$img" || return 1
    e2fsck -fn "$img" >/dev/null 2>&1 && install_ext4_size "$img" 167772160 || return 1
    sum="$(install_hash "$img")"; ckb01_sha_valid "$sum" || return 1
    # Publish a new 160 MiB file only when no volume exists.
    cmd='set -e
[ ! -e /data/ckb01-overlay.img ] && [ ! -L /data/ckb01-overlay.img ] || exit 11
lun=/sys/kernel/config/usb_gadget/g1/functions/mass_storage.0/lun.1
if [ -e "$lun" ] || [ -L "$lun" ]; then
    [ -d "$lun" ] && [ -r "$lun/file" ] || exit 11
    current=$(cat "$lun/file") || exit 11
    [ -z "$current" ] || exit 11
fi
mkdir "'"$IREMOTE"'" && printf "%s\\n" "'"$ITOKEN"'" >"'"$IREMOTE"'/transaction.token" || exit 11'
    install_owned_remote "$cmd" >/dev/null || { IAMBIGUOUS=1; return 1; }
    install_rpc -p "$HOST" "$img" "$IREMOTE/overlay.new" >/dev/null 2>&1 || { IAMBIGUOUS=1; return 1; }
    cmd='set -e
part="'"$IREMOTE"'/overlay.new"
img=/data/ckb01-overlay.img
[ -f "$part" ] && [ ! -L "$part" ] && [ "$(wc -c < "$part")" -eq 167772160 ] || exit 11
[ "$(sha256sum "$part" | cut -c1-64)" = "'"$sum"'" ] || exit 11
[ ! -e "$img" ] && [ ! -L "$img" ] || exit 11
ln "$part" "$img" || exit 11
[ -f "$img" ] && [ ! -L "$img" ] && [ "$(sha256sum "$img" | cut -c1-64)" = "'"$sum"'" ] || exit 11
sync || exit 11'
    install_owned_remote "$cmd" >/dev/null || { IAMBIGUOUS=1; return 1; }
    install_owned_remote 'rm "'"$IREMOTE"'/overlay.new" && sync' >/dev/null || { IAMBIGUOUS=1; return 1; }
    install_attach_existing || return 1
    [ "$OVLSECTORS" = 327680 ] && [ "$(install_hash "$D1")" = "$sum" ] && install_ext4_size "$D1" 167772160 || return 1
}
install_prepare_namespace() {
    local n="$P/wonta-persistent/v1/$BUILD" rc=0
    target_clear && e2fsck -fn "$D1" >/dev/null 2>&1 || return 1
    [ ! -L "$P" ] && ! at_mount "$P" || return 1
    mkdir -p "$P" || return 1
    mount -t ext4 -o ro,noload,noatime,nosuid,nodev "$D1" "$P" || return 1
    # Exact marker is allowed to be reused after a verified precommit stop.
    if ckb01_namespace_valid "$P" "$BUILD" "$ICANDIDATE"; then umount "$P"; return $?; fi
    if [ -e "$n" ] || [ -L "$n" ]; then umount "$P" || :; return 1; fi
    open_rw || { at_mount "$P" && umount "$P"; return 1; }
    ckb01_create_namespace "$P" "$BUILD" "$ICANDIDATE" fresh / || rc=1
    ckb01_namespace_valid "$P" "$BUILD" "$ICANDIDATE" || rc=1
    sync || rc=1
    umount "$P" || rc=1
    [ "$rc" = 0 ]
}
install_stage_boot() {
    local cmd rc
    # Keep room for the incoming ITB and metadata after volume expansion.
    cmd='set -e
free=$(df -Pk /data | awk "NR==2{print \$4}")
[ "$free" -gt "'"$((ISIZE/1024+8192))"'" ] || exit 11
[ -f /usr/lib/oppo/ipqimage.bin ] && [ ! -L /usr/lib/oppo/ipqimage.bin ] || exit 11
[ "$(sha256sum /usr/lib/oppo/ipqimage.bin | awk "{print \$1}")" = "'"$IOLD"'" ] || exit 11
[ ! -e /data/uImage-initramfs.itb ] && [ ! -L /data/uImage-initramfs.itb ] || exit 11
[ ! -e /usr/lib/oppo/uImage-initramfs.itb ] && [ ! -L /usr/lib/oppo/uImage-initramfs.itb ] || exit 11
d="'"$IREMOTE"'"
if [ ! -e "$d" ] && [ ! -L "$d" ]; then mkdir "$d" && printf "%s\n" "'"$ITOKEN"'" >"$d/transaction.token" || exit 11; fi
[ -d "$d" ] && [ ! -L "$d" ] && [ -f "$d/transaction.token" ] && [ ! -L "$d/transaction.token" ] && [ "$(cat "$d/transaction.token")" = "'"$ITOKEN"'" ] || exit 11
[ ! -e "$d/master.before.sha256" ] && [ ! -L "$d/master.before.sha256" ] || exit 11
[ ! -e "$d/candidate.part" ] && [ ! -L "$d/candidate.part" ] || exit 11
printf "%s\n" "'"$IOLD"'" >"$d/master.before.sha256" || exit 11
[ "$(cat "$d/master.before.sha256")" = "'"$IOLD"'" ] || exit 11
sync || exit 11'
    # This command only checks capacity/identity and creates transaction
    # metadata, never the boot image. A definitive refusal permits rollback.
    rc=0
    install_owned_remote "$cmd" >/dev/null || rc=$?
    case "$rc" in 0) ;; 11|73) return 1;; *) IAMBIGUOUS=1; return 1;; esac
    [ "$(install_hash "$IINPUT")" = "$ICANDIDATE" ] || return 1
    install_rpc -p "$HOST" "$IINPUT" "$IREMOTE/candidate.part" >/dev/null 2>&1 || { IAMBIGUOUS=1; return 1; }
    install_owned_remote 'p="'"$IREMOTE"'/candidate.part"; [ -f "$p" ] && [ ! -L "$p" ] && [ "$(wc -c < "$p")" -eq "'"$ISIZE"'" ] && [ "$(sha256sum "$p" | awk "{print \$1}")" = "'"$ICANDIDATE"'" ]' >/dev/null || return 1
}
install_commit_boot() {
    # Stock modem helper performs the actual installation. Use only verified
    # input and a verified private backup. On an explicit known mismatch try
    # a verified raw master rollback; unknown RPC status is never replayed.
    local cmd result rc
    target_clear || return 3
    cmd='
set -u
master=/usr/lib/oppo/ipqimage.bin
run=/run/ipqimage.bin
backup="'"$IREMOTE"'/master.before.sha256"
part="'"$IREMOTE"'/candidate.part"
itb=/data/uImage-initramfs.itb
targetsha="'"$ICANDIDATE"'"
oldsha="'"$IOLD"'"
sha(){ sha256sum "$1" | awk "{print \$1}"; }
[ -f "$backup" ] && [ ! -L "$backup" ] && [ "$(wc -c < "$backup")" = 65 ] && [ "$(cat "$backup")" = "$oldsha" ] || exit 1
[ "$(sha "$master")" = "$oldsha" ] && [ "$(sha "$run")" = "$oldsha" ] || exit 1
[ -f "$part" ] && [ ! -L "$part" ] && [ "$(sha "$part")" = "$targetsha" ] || exit 1
[ ! -e "$itb" ] && [ ! -L "$itb" ] && [ ! -e /usr/lib/oppo/uImage-initramfs.itb ] && [ ! -L /usr/lib/oppo/uImage-initramfs.itb ] || exit 1
check=$(mktemp -d /run/wonta-ckb01-check.XXXXXX) || exit 1
fit_sha(){
    mount -t vfat -o ro "$1" "$check" || return 1
    local h
    h=$(sha "$check/uImage-initramfs.itb" 2>/dev/null)
    umount "$check" || return 1
    [ -n "$h" ] || return 1
    printf "%s\n" "$h"
}
# The original stock helper consumes this unique known input.
ln "$part" "$itb" || exit 1
[ -f "$itb" ] && [ ! -L "$itb" ] && [ "$(sha "$itb")" = "$targetsha" ] || exit 1
sync || exit 1
sh /usr/lib/oppo/init_ipq_image2.sh >/dev/null 2>&1 || :
sync
mount -o remount,ro / 2>/dev/null || :
awk "\$2==\"/\" && \$4 ~ /(^|,)ro(,|$)/ {ok=1} END{exit !ok}" /proc/mounts || exit 3
gotmaster=$(fit_sha "$master") || exit 3
gotrun=$(fit_sha "$run") || exit 3
if [ "$gotmaster" = "$targetsha" ] && [ "$gotrun" = "$targetsha" ]; then
    for pending in "$itb" /usr/lib/oppo/uImage-initramfs.itb; do
        if [ -e "$pending" ] || [ -L "$pending" ]; then
            [ -f "$pending" ] && [ ! -L "$pending" ] && [ "$(sha "$pending")" = "$targetsha" ] && rm "$pending" || exit 3
        fi
    done
    [ -f "$part" ] && [ ! -L "$part" ] && [ "$(sha "$part")" = "$targetsha" ] && rm "$part" || exit 3
    rmdir "$check" || exit 3
    sync || exit 3
    echo COMMITTED
    exit 0
fi
# Do not replay the stock helper. Restore only bytes backed up by THIS transaction.
# Remove only a known trigger file from this transaction, never an unknown file.
for pending in "$itb" /usr/lib/oppo/uImage-initramfs.itb; do
    if [ -e "$pending" ] || [ -L "$pending" ]; then
        [ -f "$pending" ] && [ ! -L "$pending" ] && [ "$(sha "$pending")" = "$targetsha" ] && rm "$pending" || exit 3
    fi
done
# Only the original installer known rollback: old master is
# still unchanged and can be copied to its runtime LUN. Never raw-overwrite
# the master if its new state is unknown; preserve the external and modem backups.
[ -f "$master" ] && [ ! -L "$master" ] && [ -f "$run" ] && [ ! -L "$run" ] || exit 3
[ "$(sha "$master")" = "$oldsha" ] || exit 3
cp "$master" "$run" && sync || exit 3
[ "$(sha "$master")" = "$oldsha" ] && [ "$(sha "$run")" = "$oldsha" ] || exit 3
rmdir "$check" || :
echo ROLLED_BACK
exit 2'
    result="$(install_owned_remote "$cmd")"; rc=$?
    case "$rc:$result" in
        0:COMMITTED) IBOOTCOMMITTED=1; return 0;;
        73:) return 3;;
        2:ROLLED_BACK)
            if install_wait_disk && [ "$(master_hash)" = "$IOLDITB" ]; then return 2; fi
            IAMBIGUOUS=1; return 1;;
        *) IAMBIGUOUS=1; install_fail "boot update not verified; preserve backup; do not reboot or retry"; return 1;;
    esac
}
install_verify_boot() {
    # Re-enumerate the actual new 35MiB volume and independently read FIT.
    sleep 2
    local i=0
    while [ "$i" -lt 30 ]; do
        if find_master && target_clear && [ "$(master_hash)" = "$ICANDIDATE" ]; then
            local beforehash="$IOLD" curinfo
            curinfo="$(install_remote "$INSTALL_PROBE")" || { IAMBIGUOUS=1; return 1; }
            set -- $curinfo
            [ "$#" = 5 ] && [ "$1" = existing ] && [ "$2" = 36700160 ] && ckb01_sha_valid "$3" &&
                [ "$(install_hash "$D0")" = "$3" ] && [ "$5" = 167772160 ] || { IAMBIGUOUS=1; return 1; }
            SHA="$ICANDIDATE"
            attach_if_needed && target_clear && [ "$OVLSECTORS" = 327680 ] &&
            e2fsck -fn "$D1" >/dev/null 2>&1 && install_ext4_size "$D1" 167772160 || { IAMBIGUOUS=1; return 1; }
            [ ! -L "$P" ] && ! at_mount "$P" || { IAMBIGUOUS=1; return 1; }
            mount -t ext4 -o ro,noload,noatime,nosuid,nodev "$D1" "$P" || { IAMBIGUOUS=1; return 1; }
            local rc=0
            ckb01_namespace_valid "$P" "$BUILD" "$ICANDIDATE" || rc=1
            umount "$P" || rc=1
            [ "$rc" = 0 ] || { IAMBIGUOUS=1; return 1; }
            return 0
        fi
        sleep 1; i=$((i+1))
    done
    IAMBIGUOUS=1
    return 1
}
install_finish() {
    sync || return 1
    [ "$IUSBMOUNT" = 1 ] && at_mount "$IUSB" || return 1
    umount "$IUSB" || return 1
    IUSBMOUNT=0
}
ckb01_unified_install() {
    ckb01_install_transaction "$@"
    local rc=$?
    if [ "$rc" != 0 ]; then install_message "INSTALL STOPPED (stage/backup retained); do not power off after an uncertain boot-volume write"; fi
    return "$rc"
}
