#!/usr/bin/env bash
# Real FAT32 and ext4 ordinary-file fixture. Only the device transport is
# mocked; source the exact production controller. No mount/loop/device usage.
set -Eeuo pipefail
[[ $# = 1 ]] || { echo "usage: $0 TRANSACTION_CONTROLLER" >&2; exit 2; }
controller=$(realpath "$1")
[[ -f $controller && ! -L $controller ]] || exit 2
. "$controller"
for cmd in mkfs.fat fsck.fat mcopy mkfs.ext4 e2fsck resize2fs dumpe2fs debugfs sha256sum truncate stat; do
    command -v "$cmd" >/dev/null || { echo "missing fixture prerequisite: $cmd" >&2; exit 2; }
done
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
die() { echo "FAIL: $*" >&2; exit 1; }
sha() { sha256sum "$1" | awk '{print $1}'; }
plain() { [[ -f $1 && ! -L $1 && $(stat -c %s "$1") = "$2" ]]; }
printf 'synthetic original FIT payload\n' > "$root/original.itb"
printf 'synthetic new FIT payload\n' > "$root/candidate.itb"
old_fit_sha=$(sha "$root/original.itb")
candidate_sha=$(sha "$root/candidate.itb")
# Actual 35MiB FAT32 ordinary file and same 96MiB ext4 as production layout.
truncate -s 36700160 "$root/master.seed"
plain "$root/master.seed" 36700160 || die 'invalid master seed'
mkfs.fat -F32 -s1 -n CKB01BOOT "$root/master.seed" >/dev/null
mcopy -i "$root/master.seed" "$root/original.itb" ::uImage-initramfs.itb
fsck.fat -n "$root/master.seed" >/dev/null
mkvol() {
    [[ ! -e $1 && ! -L $1 ]] || return 1
    truncate -s 100663296 "$1" || return 1
    plain "$1" 100663296 || return 1
    shift_args=(); [[ -z ${2:-} ]] || shift_args=(-d "$2")
    mkfs.ext4 -q -F -L ckb01-overlay -m 0 -E nodiscard,lazy_itable_init=0,lazy_journal_init=0 "${shift_args[@]}" "$1"
}
mkdir -p "$root/legacy/upper/etc/config" "$root/legacy/work"
printf 'synthetic old config\n' > "$root/legacy/upper/etc/config/network"
printf 'synthetic old release\n' > "$root/legacy/.ckb01-release"
printf 'synthetic old reset marker\n' > "$root/legacy/.reset"
printf 'synthetic old work\n' > "$root/legacy/work/sentinel"
mkvol "$root/overlay.seed" "$root/legacy"
e2fsck -fn "$root/overlay.seed" >/dev/null 2>&1
# Real regular-file growth fixture for the production 96-to-160 MiB path.
cp "$root/overlay.seed" "$root/overlay.grow"
truncate -s 167772160 "$root/overlay.grow"
resize2fs "$root/overlay.grow" >/dev/null 2>&1
e2fsck -fn "$root/overlay.grow" >/dev/null 2>&1
plain "$root/overlay.grow" 167772160 || die 'grown ext4 size mismatch'
# The filesystem itself must occupy all 160 MiB and retain the old config.
# These fields are read independently using the host e2fsprogs utilities.
info="$(LC_ALL=C dumpe2fs -h "$root/overlay.grow" 2>/dev/null)"
blocks="$(printf '%s\n' "$info" | awk '/^Block count:/ {print $3}')"
block_size="$(printf '%s\n' "$info" | awk '/^Block size:/ {print $3}')"
free_blocks="$(printf '%s\n' "$info" | awk '/^Free blocks:/ {print $3}')"
[[ $((blocks * block_size)) = 167772160 ]] || die 'ext4 internal block count did not grow'
[[ "$(debugfs -R 'cat /upper/etc/config/network' "$root/overlay.grow" 2>/dev/null)" = 'synthetic old config' ]] || die 'legacy content changed during resize'
echo "PASS ext4 actual total=$((blocks * block_size)) bytes, free=$((free_blocks * block_size)) bytes, old config retained"
old_raw_sha=$(sha "$root/master.seed")
old_overlay_sha=$(sha "$root/overlay.seed")
mark() { printf '%s\n' "$1" >> "$d/calls"; }
guard() { mark "$1"; [[ $inject != "$1" ]]; }
readfit() {
    local image=$1 dest
    plain "$image" 36700160 || return 1
    dest=$(mktemp "$d/readback.XXXXXX") || return 1
    rm "$dest" || return 1
    mcopy -i "$image" ::uImage-initramfs.itb "$dest" || return 1
    sha "$dest"
    rm "$dest"
}
install_verify_input() { guard input && [[ $# = 1 && $1 = "$candidate_sha" ]]; }
install_discover_storage() {
    guard discover || return 1
    plain "$d/master" 36700160 && plain "$d/lun0" 36700160 || return 1
    [[ $(sha "$d/master") = "$(sha "$d/lun0")" ]] || return 1
    [[ $(readfit "$d/master") = "$old_fit_sha" ]] || return 1
    if [[ $branch = existing ]]; then plain "$d/overlay" 100663296 && e2fsck -fn "$d/overlay" >/dev/null 2>&1; else [[ ! -e $d/overlay ]]; fi
}
install_already_active() { mark already; return 1; }
install_check_capacity() { guard capacity; }
install_backup() {
    guard backup || return 1
    mkdir "$d/backup" || return 1
    cp "$d/master" "$d/backup/master" && cp "$d/lun0" "$d/backup/lun0" || return 1
    [[ $(sha "$d/backup/master") = "$old_raw_sha" && $(sha "$d/backup/lun0") = "$old_raw_sha" ]] || return 1
    if [[ $branch = existing ]]; then cp "$d/overlay" "$d/backup/overlay" && [[ $(sha "$d/backup/overlay") = "$old_overlay_sha" ]] || return 1; fi
}
install_checkpoint() { guard "$1"; }
install_prepare_volume() {
    guard volume || return 1
    if [[ $branch = fresh ]]; then mkvol "$d/overlay" || return 1; fi
    local before
    before=$(sha "$d/overlay") || return 1
    e2fsck -fn "$d/overlay" >/dev/null 2>&1 || return 1
    [[ $(sha "$d/overlay") = "$before" ]]
}
install_prepare_namespace() {
    # Actual mounted namespace validation is separately exercised by the exact
    # production namespace library fixture. Do not pretend to mount ext4 here.
    guard namespace || return 1
    printf 'synthetic new activation marker\n' > "$d/new-namespace"
}
install_stage_boot() {
    guard stage || return 1
    cp "$d/master" "$d/staged" || return 1
    mcopy -o -i "$d/staged" "$root/candidate.itb" ::uImage-initramfs.itb || return 1
    fsck.fat -n "$d/staged" >/dev/null || return 1
    [[ $(readfit "$d/staged") = "$candidate_sha" ]]
}
install_commit_boot() {
    mark commit
    [[ -f $d/backup/master && -f $d/new-namespace && -f $d/staged ]] || return 1
    [[ $inject != precommit ]] || return 3
    case "$inject" in
      rollback)
        # Actual production rollback is limited to copying unchanged master to run.
        cp "$d/staged" "$d/lun0" || return 1
        [[ $(sha "$d/master") = "$old_raw_sha" ]] || return 1
        cp "$d/master" "$d/lun0" || return 1
        [[ $(sha "$d/master") = "$old_raw_sha" && $(sha "$d/lun0") = "$old_raw_sha" ]] || return 1
        return 2;;
      ambiguous) cp "$d/staged" "$d/master" || return 1; return 1;;
      *) cp "$d/staged" "$d/master" && cp "$d/staged" "$d/lun0";;
    esac
}
install_verify_boot() { guard readback && [[ $(readfit "$d/master") = "$candidate_sha" && $(readfit "$d/lun0") = "$candidate_sha" ]]; }
install_finish() { guard finish; }
install_message() { mark message; }
run_case() {
    local name=$1 branch=$2 inject=$3 rc_expected=$4 result=$5 rc=0 d="$root/$1"
    mkdir "$d"
    cp "$root/master.seed" "$d/master"
    cp "$root/master.seed" "$d/lun0"
    if [[ $branch = existing ]]; then cp "$root/overlay.seed" "$d/overlay"; fi
    ckb01_install_transaction "$candidate_sha" || rc=$?
    [[ $rc = "$rc_expected" ]] || die "$name returned $rc expected $rc_expected"
    case "$result" in
      old) [[ $(sha "$d/master") = "$old_raw_sha" && $(sha "$d/lun0") = "$old_raw_sha" ]] || die "$name old boot changed";;
      split) [[ $(readfit "$d/master") = "$candidate_sha" && $(sha "$d/lun0") = "$old_raw_sha" ]] || die "$name split state lost";;
      new) [[ $(readfit "$d/master") = "$candidate_sha" && $(readfit "$d/lun0") = "$candidate_sha" ]] || die "$name new boot readback failed";;
      *) die unknown;;
    esac
    fsck.fat -n "$d/master" >/dev/null && fsck.fat -n "$d/lun0" >/dev/null || die "$name FAT inconsistent"
    if [[ $branch = existing ]]; then
        [[ $(sha "$d/overlay") = "$old_overlay_sha" ]] || die "$name original ext4 bytes altered"
    elif [[ -e $d/overlay ]]; then
        plain "$d/overlay" 100663296 && e2fsck -fn "$d/overlay" >/dev/null 2>&1 || die "$name fresh ext4 invalid"
    fi
    if [[ -e $d/backup/master ]]; then [[ $(sha "$d/backup/master") = "$old_raw_sha" ]] || die "$name backup changed"; fi
    if [[ $rc = 0 ]]; then grep -qx INSTALLED_NO_REBOOT "$d/calls" || die "$name completion missing"; else ! grep -qx message "$d/calls" || die "$name false success"; fi
    [[ $(grep -c '^commit$' "$d/calls" || :) -le 1 ]] || die "$name auto-retried commit"
    echo "PASS $name rc=$rc: real FAT32 readback=$result, regular ext4 preserved/verified"
    rm -rf -- "$d"
}
run_case before_backup existing backup 1 old
run_case before_stage existing stage 1 old
run_case after_staging existing CANDIDATE_STAGED 1 old
run_case precommit_refused existing precommit 1 old
run_case rollback_verified existing rollback 1 old
run_case commit_ambiguous existing ambiguous 2 split
run_case final_readback_fails existing readback 2 new
run_case final_finish_fails existing finish 2 new
run_case fresh_success fresh none 0 new
run_case upgrade_success existing none 0 new
echo "PASS real 35MiB FAT32 and 96-to-160MiB ext4 ordinary-file fixtures; production transaction controller with synthetic helper stubs; no device or mount."
