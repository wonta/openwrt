#!/usr/bin/env bash
# Real Linux OverlayFS, exact public/produced ARM rootfs, and non-root ubusd.
# All mounts are private tmpfs-backed test directories, never any physical disk.
set -Eeuo pipefail
fail() { printf 'FAIL overlay fixture: %s\n' "$*" >&2; exit 1; }
if [[ ${1:-} != --isolated ]]; then
    [[ $# == 2 ]] || fail "usage: $0 ROOTFS_SQUASHFS NAMESPACE_HELPER"
    sq=$(realpath -- "$1"); helper=$(realpath -- "$2"); self=$(realpath -- "$0")
    [[ -f $sq && -f $helper ]] || fail 'fixture inputs unavailable'
    ns=$(readlink /proc/self/ns/mnt)
    exec sudo unshare --mount --fork --propagation private bash "$self" --isolated "$ns" "$sq" "$helper"
fi
[[ $# == 4 && $EUID == 0 ]] || fail 'requires root inside own mount namespace'
[[ $(readlink /proc/self/ns/mnt) != "$2" ]] || fail 'mount namespace unchanged'
sq=$3; helper=$4
export LC_ALL=C
. "$helper"
[[ $CKB01_PERSIST_DIRS == 'etc root opt bin lib sbin usr www' ]] || fail 'unexpected production overlay directory list'
# All paths below are newly created inside this private mount namespace.
base=$(mktemp -d /tmp/ckb01-overlay-permissions.XXXXXXXX)
active=(); tmpfs=0
cleanup() {
    local rc=$? i
    trap - EXIT
    set +e
    for ((i=${#active[@]}-1; i>=0; i--)); do umount -- "${active[i]}" || rc=1; done
    if ((tmpfs)); then umount -- "$base" || rc=1; fi
    rmdir -- "$base" || rc=1
    exit "$rc"
}
trap cleanup EXIT
mount -t tmpfs -o size=256m,mode=0700 tmpfs "$base"
tmpfs=1
lower=$base/lower; merged=$base/merged; volume=$base/volume
# Root ownership is essential; non-root unpack/copy alone would mask this bug.
unsquashfs -no-progress -no-xattrs -excludes -d "$lower" "$sq" dev >/dev/null
mkdir "$volume"
cp -a -- "$lower" "$merged"
stat_key() { stat -c '%a:%u:%g' -- "$1"; }
assert_key() { [[ $(stat_key "$1") == "$2" ]] || fail "metadata $1 expected=$2 actual=$(stat_key "$1")"; }
for d in $CKB01_PERSIST_DIRS; do
    [[ -d $lower/$d && ! -L $lower/$d ]] || fail "lower /$d missing or symlink"
    expected=755:0:0; [[ $d != root ]] || expected=750:0:0
    assert_key "$lower/$d" "$expected"
done
[[ -d $lower/etc/config && ! -L $lower/etc/config ]] || fail 'lower /etc/config missing or symlink'
assert_key "$lower/etc/config" 755:0:0
# Exactly model the old mkdir+umask bug without involving a device.
old=$base/legacy-mode-fixture
( umask 077; mkdir -p "$old/upper" "$old/work"; for d in $CKB01_PERSIST_DIRS; do mkdir "$old/upper/$d" "$old/work/$d"; done )
mount_layers() {
    local ns=$1 d
    for d in $CKB01_PERSIST_DIRS; do
        mount -t overlay overlay -o "lowerdir=$lower/$d,upperdir=$ns/upper/$d,workdir=$ns/work/$d" "$merged/$d"
        active+=("$merged/$d")
    done
}
unmount_layers() {
    local i
    for ((i=${#active[@]}-1; i>=0; i--)); do umount -- "${active[i]}"; unset 'active[i]'; done
    active=()
}
run_as_ubus() { chroot --userspec=81:81 --groups=81 "$merged" "$@"; }
mount_layers "$old"
for d in $CKB01_PERSIST_DIRS; do assert_key "$merged/$d" 700:0:0; done
set +e
out=$(run_as_ubus /sbin/ubusd -h 2>&1); rc=$?
set -e
printf 'OLD ubusd exit=%s: %s\n' "$rc" "$out"
[[ $rc == 126 && $out == *'Permission denied'* ]] || fail 'old mode should prevent real unprivileged ubusd exec'
unmount_layers
# The exact candidate production helper must now create correct mode and owner.
build=persistent-candidate-999999-1
sha=$(printf '%064d' 1)
ckb01_create_namespace "$volume" "$build" "$sha" fresh "$lower"
ckb01_namespace_valid "$volume" "$build" "$sha" || fail 'new namespace reports invalid'
ns=$volume/wonta-persistent/v1/$build
for p in "$volume/wonta-persistent" "$volume/wonta-persistent/v1" "$ns" "$ns/upper" "$ns/work"; do assert_key "$p" 700:0:0; done
assert_key "$ns/activation.sha256" 600:0:0
for d in $CKB01_PERSIST_DIRS; do
    assert_key "$ns/upper/$d" "$(stat_key "$lower/$d")"
    assert_key "$ns/work/$d" 700:0:0
done
mount_layers "$ns"
for d in $CKB01_PERSIST_DIRS; do assert_key "$merged/$d" "$(stat_key "$lower/$d")"; done
# Use shipped ARM shell and BusyBox id; UID81 must traverse service paths,
# not /root. chroot's real --userspec applies UID/GID before exec.
run_as_ubus /bin/sh -c '
    set -eu
    [ "$(id -u)" = 81 ] && [ "$(id -g)" = 81 ] || exit 1
    for d in etc opt bin lib sbin usr www usr/sbin etc/config; do [ -x "/$d" ]; done
    [ ! -x /root ]
'
set +e
out=$(run_as_ubus /sbin/ubusd -h 2>&1); rc=$?
set -e
printf 'NEW ubusd exit=%s: %s\n' "$rc" "$out"
# This actual ubusd has no -h flag; it prints its usage and returns 1.
[[ $rc == 1 && $out == *'Usage: /sbin/ubusd'* && $out == *'unix domain socket'* ]] || fail 'real ARM ubusd usage not reached'
unmount_layers
# Original lower and legacy roots stay unchanged; no durable writes or device.
for d in $CKB01_PERSIST_DIRS; do
    assert_key "$old/upper/$d" 700:0:0
    expected=755:0:0; [[ $d != root ]] || expected=750:0:0
    assert_key "$lower/$d" "$expected"
done
printf '%s\n' 'PASS old real OverlayFS denies UID81 ubusd; new namespace preserves actual lower modes and UID81 executes shipped ARM ubusd usage'
