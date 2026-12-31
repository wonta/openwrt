#!/bin/sh
# Test only the production transaction controller, never device helpers.
set -eu
[ "$#" = 1 ] || { echo "usage: $0 controller.sh" >&2; exit 2; }
controller="$(realpath "$1")"
. "$controller"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT HUP INT TERM
fail() { echo "FAIL: $*" >&2; exit 1; }
sha() { sha256sum "$1" | awk '{print $1}'; }
mark() { printf '%s\n' "$1" >>"$case_dir/calls"; }
step() { mark "$1"; [ "$inject" != "$1" ]; }
install_message() { mark "MESSAGE:$*"; }
install_verify_input() { step input && [ "$#" = 1 ] && [ "$1" = expected ]; }
install_discover_storage() { step discover; }
install_already_active() { mark already; [ "$branch" = already ]; }
install_check_capacity() { step capacity; }
install_backup() {
    step backup || return 1
    cp "$case_dir/master" "$case_dir/backup" || return 1
    [ "$(sha "$case_dir/backup")" = "$old_sha" ]
}
install_prepare_volume() {
    step volume || return 1
    [ "$branch" != fresh ] || printf 'new 160MiB volume\n' >"$case_dir/new-volume"
}
install_prepare_namespace() {
    step namespace || return 1
    printf 'separate new namespace\n' >"$case_dir/new-namespace"
}
install_stage_boot() {
    step stage || return 1
    printf 'new candidate\n' >"$case_dir/staged"
}
install_commit_boot() {
    mark commit
    [ -f "$case_dir/backup" ] && [ -f "$case_dir/new-namespace" ] && [ -f "$case_dir/staged" ] || return 1
    case "$inject" in
      commit_precommit|commit_precommit_checkpoint) return 3;;
      commit_rollback|commit_rollback_checkpoint) 
        # Production permits rollback only if the old master is unchanged.
        cp "$case_dir/staged" "$case_dir/lun0"
        cp "$case_dir/master" "$case_dir/lun0"
        return 2;;
      commit_uncertain|commit_uncertain_checkpoint)
        cp "$case_dir/staged" "$case_dir/master"
        return 1;;
      *)
        cp "$case_dir/staged" "$case_dir/master"
        cp "$case_dir/staged" "$case_dir/lun0";;
    esac
}
# Checkpoint can fail at any point, including when reporting a rollback or uncertainty.
install_checkpoint() {
    mark "$1"
    case "$inject:$1" in
      "$1:$1"|commit_rollback_checkpoint:ROLLBACK_VERIFIED|commit_uncertain_checkpoint:COMMIT_UNCERTAIN|commit_precommit_checkpoint:PRECOMMIT_REFUSED|readback_checkpoint:READBACK_UNCERTAIN) return 1;;
    esac
    printf '%s\n' "$1" >>"$case_dir/checkpoints"
}
# Include a failure of the diagnostic checkpoint after final readback fails.
install_verify_boot() {
    mark readback
    case "$inject" in readback|readback_checkpoint) return 1;; esac
    cmp -s "$case_dir/master" "$case_dir/staged" && cmp -s "$case_dir/lun0" "$case_dir/staged"
}
install_finish() { step finish; }
expect_calls() {
    actual="$(cat "$case_dir/calls")"
    [ "$actual" = "$expected_calls" ] || fail "$name calls expected [$expected_calls], actual [$actual]"
}
run_case() {
    name="$1"; branch="$2"; inject="$3"; expected_rc="$4"; expected_storage="$5"; expected_calls="$6"
    case_dir="$root/$name"; mkdir "$case_dir"
    printf 'old master and lun0\n' >"$case_dir/master"
    cp "$case_dir/master" "$case_dir/lun0"
    old_sha="$(sha "$case_dir/master")"
    printf 'legacy namespace; unchanged\n' > "$case_dir/legacy"
    legacy_sha="$(sha "$case_dir/legacy")"
    rc=0
    # Intentionally use a conditional function invocation: each check must be explicit.
    ckb01_install_transaction expected || rc="$?"
    [ "$rc" = "$expected_rc" ] || fail "$name rc $rc expected $expected_rc"
    expect_calls
    [ "$(sha "$case_dir/legacy")" = "$legacy_sha" ] || fail "$name changed legacy"
    case "$expected_storage" in
      old) [ "$(sha "$case_dir/master")" = "$old_sha" ] && [ "$(sha "$case_dir/lun0")" = "$old_sha" ] || fail "$name changed original";;
      split) [ "$(sha "$case_dir/master")" != "$old_sha" ] && [ "$(sha "$case_dir/lun0")" = "$old_sha" ] || fail "$name simulated ambiguity not preserved";;
      new) cmp -s "$case_dir/master" "$case_dir/staged" && cmp -s "$case_dir/lun0" "$case_dir/staged" || fail "$name incorrect candidate";;
      *) fail "unknown expected storage";;
    esac
    # Old existing storage may never be replaced: mock fresh path creates only own volume.
    if [ "$branch" != fresh ]; then [ ! -e "$case_dir/new-volume" ] || fail "$name created existing volume"; fi
    # A recorded rollback/uncertainty must not be mistaken for install success.
    case "$name" in success_*|fail_finish) grep -qx INSTALLED_NO_REBOOT "$case_dir/checkpoints" || fail "$name missing completion";;
      *) ! grep -qx INSTALLED_NO_REBOOT "$case_dir/checkpoints" 2>/dev/null || fail "$name false completion";;
    esac
    printf 'PASS %s (rc=%s, storage=%s)\n' "$name" "$rc" "$expected_storage"
}
# Prefixes of the expected production transaction. No duplicate commit/retry.
p1='input'
p2="$p1
discover"
p3="$p2
already"
p4="$p3
capacity"
p5="$p4
backup"
p6="$p5
BACKUP_VERIFIED"
p7="$p6
volume"
p8="$p7
VOLUME_VERIFIED"
p9="$p8
namespace"
p10="$p9
NAMESPACE_VERIFIED"
p11="$p10
stage"
p12="$p11
CANDIDATE_STAGED"
p13="$p12
commit"
p14="$p13
readback"
p15="$p14
INSTALLED_NO_REBOOT"
run_case reject_input existing input 1 old "$p1"
run_case reject_discover existing discover 1 old "$p2"
run_case already_no_rewrite already none 0 old "$p3
MESSAGE:ALREADY_INSTALLED; no storage changes"
run_case reject_capacity fresh capacity 1 old "$p4"
run_case fail_backup existing backup 1 old "$p5"
run_case fail_backup_checkpoint existing BACKUP_VERIFIED 1 old "$p6"
run_case fail_volume fresh volume 1 old "$p7"
run_case fail_volume_checkpoint existing VOLUME_VERIFIED 1 old "$p8"
run_case fail_namespace existing namespace 1 old "$p9"
run_case fail_namespace_checkpoint existing NAMESPACE_VERIFIED 1 old "$p10"
run_case fail_stage existing stage 1 old "$p11"
run_case fail_stage_checkpoint existing CANDIDATE_STAGED 1 old "$p12"
run_case commit_precommit existing commit_precommit 1 old "$p13
PRECOMMIT_REFUSED"
run_case commit_precommit_checkpoint existing commit_precommit_checkpoint 1 old "$p13
PRECOMMIT_REFUSED"
run_case commit_rollback existing commit_rollback 1 old "$p13
ROLLBACK_VERIFIED"
run_case commit_rollback_checkpoint existing commit_rollback_checkpoint 1 old "$p13
ROLLBACK_VERIFIED"
run_case commit_uncertain existing commit_uncertain 2 split "$p13
COMMIT_UNCERTAIN"
run_case commit_uncertain_checkpoint existing commit_uncertain_checkpoint 2 split "$p13
COMMIT_UNCERTAIN"
run_case fail_readback existing readback 2 new "$p14
READBACK_UNCERTAIN"
run_case fail_readback_checkpoint existing readback_checkpoint 2 new "$p14
READBACK_UNCERTAIN"
run_case fail_final_checkpoint existing INSTALLED_NO_REBOOT 2 new "$p15"
run_case fail_finish existing finish 2 new "$p15
finish"
run_case success_existing existing none 0 new "$p15
finish
MESSAGE:INSTALLED_NO_REBOOT; power off, remove installation USB, power on"
run_case success_fresh fresh none 0 new "$p15
finish
MESSAGE:INSTALLED_NO_REBOOT; power off, remove installation USB, power on"
printf '%s\n' 'PASS: 24 production-controller branch/order/return-code tests; mocked device transport only.'
