#!/usr/bin/env bash
# Pure simulated control-flow test for the actual boot_persist function.
# No actual CLI dispatch, RPC, device probing, mount, umount, or host paths.
set -Eeuo pipefail
[[ $# = 1 && -f $1 ]] || { echo "usage: $0 path/to/ckb01-persist" >&2; exit 2; }
cli=$1
# Fail closed if the exact reviewed function boundaries cannot be located.
body=$(awk '
    /^boot_persist\(\) \{$/ { seen++; active=1 }
    /^activate\(\) \{$/ { if(active) ended++; active=0 }
    active { print }
    END { if (seen!=1 || ended!=1 || active) exit 1 }
' "$cli")
[[ $body == boot_persist\(\)* ]] || exit 1
# Avoid accidental evaluation if future code adds hardware primitives to this
# function. Source only this one function, and mock each reviewed operation.
if grep -Eq '(^|[[:space:];])(rpc|remote_call|mknod|modprobe|dd|mkfs|e2fsck|eval|source|exec|sudo|sh|bash)[[:space:]]' <<< "$body"; then
    echo "Unexpected direct operation in boot function; review mock harness" >&2; exit 1
fi
eval "$body"
declare -a trace=()
P=/__ckb01_fixture__/volume
BUILD=persistent-candidate-1-1
SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
CKB01_PERSIST_DIRS="etc root opt bin lib sbin usr www"
# All dependencies are mocks. The fake directories are not created on host.
function [ {
    if [[ $# = 4 && $1 == '!' && $2 == -d && ( $3 == /rom/* || $3 == /etc || $3 == /root || $3 == /opt || $3 == /bin || $3 == /lib || $3 == /sbin || $3 == /usr || $3 == /www ) ]]; then
        [[ ${ABSENT_DIR:-} == "$3" ]]
        return
    fi
    if [[ $# = 3 && $1 == -d && ( $2 == /rom/* || $2 == /etc || $2 == /root || $2 == /opt || $2 == /bin || $2 == /lib || $2 == /sbin || $2 == /usr || $2 == /www ) ]]; then
        [[ ${ABSENT_DIR:-} != "$2" ]]
        return
    fi
    builtin [ "$@"
}
claim() { trace+=("claim"); [[ $CLAIM == ok ]]; }
prepare_disk() { trace+=("prepare"); [[ $# == 1 && -z $1 && $PREPARE == ok ]]; }
ckb01_namespace_valid() {
    trace+=("validate")
    [[ $# = 3 && $1 = "$P" && $2 = "$BUILD" && $3 = "$SHA" && $VALID == ok ]]
}
open_rw() { trace+=("open_rw"); [[ $RW == ok ]]; }
at_mount() { trace+=("at_mount $1"); [[ $1 == "$P" && $PHYS_MOUNTED == yes ]]; }
mount() {
    [[ $# = 6 && $1 == -t && $2 == overlay && $3 == -o ]] || { echo "unexpected mocked mount shape" >&2; return 90; }
    local dir="${6#/}" ns="$P/wonta-persistent/v1/$BUILD"
    [[ $4 == "noatime,lowerdir=/rom/$dir,upperdir=$ns/upper/$dir,workdir=$ns/work/$dir" && $5 == "ckb01-$dir" ]] || { echo "unexpected mocked mount paths" >&2; return 91; }
    trace+=("mount $6")
    [[ $6 != "$BAD_MOUNT" ]]
}
umount() { trace+=("umount $1"); [[ $1 != "$BAD_UMOUNT" ]]; }
log() { trace+=("log $*"); }
die() { log "$*; RAM only"; return 1; }
setup() {
    trace=() CLAIM=ok PREPARE=ok VALID=ok RW=ok PHYS_MOUNTED=yes BAD_MOUNT='' BAD_UMOUNT='' ABSENT_DIR=''
    CKB01_PREINIT=1
}
check() {
    local expected_rc=$1 got=0; shift
    boot_persist || got=$?
    [[ $got == "$expected_rc" ]] || { printf 'Unexpected boot rc %s expected %s\n' "$got" "$expected_rc" >&2; exit 1; }
    local got_trace want_trace
    got_trace=$(printf '%s\n' "${trace[@]}")
    want_trace=$(printf '%s\n' "$@")
    [[ $got_trace == "$want_trace" ]] || { printf 'Unexpected mock trace:\n%s\nExpected:\n%s\n' "$got_trace" "$want_trace" >&2; exit 1; }
}
setup; CKB01_PREINIT=0
check 1 "log boot is a preinit hook only"
setup; CLAIM=bad
check 1 claim "log modem storage not verified; RAM only"
setup; PREPARE=bad
check 1 claim prepare "log modem storage not verified; RAM only"
setup; VALID=bad
check 1 claim prepare validate "umount $P" "log no activation for this build and installed boot SHA; RAM only"
setup; VALID=bad; BAD_UMOUNT=$P
check 2 claim prepare validate "umount $P" "log FATAL: physical unmount failed"
setup; RW=bad; PHYS_MOUNTED=no
check 1 claim prepare validate open_rw "at_mount $P" "log volume cannot be safely opened; RAM only"
setup; RW=bad
check 1 claim prepare validate open_rw "at_mount $P" "umount $P" "log volume cannot be safely opened; RAM only"
setup; RW=bad; BAD_UMOUNT=$P
check 2 claim prepare validate open_rw "at_mount $P" "umount $P" "log FATAL: physical unmount failed"
setup; BAD_MOUNT=/opt
check 1 claim prepare validate open_rw "mount /etc" "mount /root" "mount /opt" "umount /root" "umount /etc" "umount $P" "log directory overlay mount failed; RAM only"
setup; ABSENT_DIR=/rom/opt
check 1 claim prepare validate open_rw "mount /etc" "mount /root" "umount /root" "umount /etc" "umount $P" "log directory overlay mount failed; RAM only"
setup; BAD_MOUNT=/opt; BAD_UMOUNT=/root
check 2 claim prepare validate open_rw "mount /etc" "mount /root" "mount /opt" "umount /root" "log FATAL: overlay rollback failed; power cycle and inspect from serial console"
setup; BAD_MOUNT=/opt; BAD_UMOUNT=$P
check 2 claim prepare validate open_rw "mount /etc" "mount /root" "mount /opt" "umount /root" "umount /etc" "umount $P" "log FATAL: physical unmount failed; power cycle and inspect from serial console"
setup
check 0 claim prepare validate open_rw "mount /etc" "mount /root" "mount /opt" "mount /bin" "mount /lib" "mount /sbin" "mount /usr" "mount /www" "log PERSISTENT_ACTIVE $BUILD"
echo "PASS: 13 simulated boot paths incl. reverse rollback, fatal vs RAM fallback and complete activation."
echo "Mock control flow only: no real block storage, overlay mount, modem RPC, boot timing or power-cycle result."
