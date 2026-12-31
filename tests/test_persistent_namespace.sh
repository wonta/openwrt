#!/usr/bin/env bash
# Test only a synthetic, disposable namespace. Never accept a device/mount target.
# Default: actual 96 MiB ext4 loop fixture on a disposable GitHub-hosted runner.
# --directory-only: local pure-function coverage; DOES NOT demonstrate ext4 behavior.
set -Eeuo pipefail
if (( $# < 1 || $# > 2 )); then echo "usage: $0 LIBRARY [--directory-only]" >&2; exit 2; fi
lib=$(realpath "$1")
[[ -f $lib && ! -L $lib ]] || { echo "Missing library"; exit 2; }
mode=${2:-}
[[ -z $mode || $mode == --directory-only ]] || exit 2
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ckb01-persist-fixture.XXXXXXXX")
mounted=0
cleanup() {
    local rc=$?
    trap - EXIT
    if (( mounted )); then
        if ! sudo -n umount -- "$tmp/mnt"; then
            echo "Could not unmount private test image; retained $tmp" >&2
            exit 1
        fi
    fi
    rm -rf -- "$tmp"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
sha=$(printf fixture-good | sha256sum | awk '{print $1}')
other_sha=$(printf fixture-other | sha256sum | awk '{print $1}')
mkdir -p "$tmp/mock" "$tmp/seed/upper/etc/config" "$tmp/seed/upper/etc/dropbear" "$tmp/seed/upper/usr/sbin" "$tmp/seed/work" "$tmp/mnt"
# This host-side test isolates namespace filesystem behavior from UCI parsing.
# UCI on the actual image must be tested separately (e.g. target/QEMU fixture).
cat > "$tmp/mock/uci" <<'MOCK'
#!/bin/sh
[ "$#" -eq 4 ] && [ "$1" = -c ] && [ "$3" = show ] || exit 90
[ -f "$2/$4" ] || exit 91
[ "${CKB01_TEST_UCI_FAIL:-}" != "$4" ] || exit 92
! grep -q '^INVALID-FIXTURE$' "$2/$4"
MOCK
chmod 700 "$tmp/mock/uci"
write_config() {
    local d=$1
    mkdir -p "$d/etc/config" "$d/etc/dropbear" "$d/usr/sbin"
    printf "config system\n\toption hostname 'fixture-only'\n" > "$d/etc/config/system"
    printf "config core 'main'\n\toption lang 'ja'\n" > "$d/etc/config/luci"
    printf "config wifi-device 'radio0'\n\toption disabled '0'\n" > "$d/etc/config/wireless"
    printf "config interface 'legacy_fixture'\n" > "$d/etc/config/network"
    printf "not imported\n" > "$d/etc/config/firewall"
    printf "not imported\n" > "$d/etc/config/dhcp"
    printf "synthetic-key-not-real\n" > "$d/etc/dropbear/dropbear_rsa_host_key"
    printf "synthetic-old-binary\n" > "$d/usr/sbin/old-tool"
    printf "synthetic-password-data\n" > "$d/etc/shadow"
    chmod 600 "$d/etc/config/system" "$d/etc/config/luci" "$d/etc/shadow"
}
write_config "$tmp/seed/upper"
printf 'legacy-fixture-unchanged\n' > "$tmp/seed/.ckb01-release"
printf 'fixture-marker-not-a-real-reset\n' > "$tmp/seed/.reset"
printf 'legacy-work\n' > "$tmp/seed/work/sentinel"
ln -s etc/config/system "$tmp/seed/upper/system-link"
if [[ $mode == --directory-only ]]; then
    root="$tmp/seed"
    echo "DIRECTORY-ONLY: not an ext4 mount; UCI syntax mocked"
else
    for cmd in mkfs.ext4 e2fsck blkid mount umount findmnt sudo; do command -v "$cmd" >/dev/null || fail "Missing CI prerequisite: $cmd"; done
    [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || fail "Ext4 loop test allowed only on disposable GitHub-hosted runner"
    sudo -n true || fail "Non-interactive CI mount unavailable"
    image="$tmp/fixture.ext4"
    truncate -s $((96 * 1024 * 1024)) "$image"
    [[ -f $image && ! -L $image && $(stat -c %s "$image") -eq 100663296 ]] || fail "Not the disposable image"
    # -F applies only to this newly created ordinary file, never a device.
    mkfs.ext4 -q -F -L ckb01-overlay -d "$tmp/seed" "$image"
    [[ $(blkid -p -o value -s TYPE "$image") == ext4 ]] || fail "Synthetic image type"
    [[ $(blkid -p -o value -s LABEL "$image") == ckb01-overlay ]] || fail "Synthetic overlay label"
    root="$tmp/mnt"
    sudo -n mount -t ext4 -o loop,nodev,nosuid,noexec "$image" "$root"
    mounted=1
    [[ $(findmnt -rn -M "$root" -o FSTYPE) == ext4 ]] || fail "Not an ext4 mount"
    source_dev=$(findmnt -rn -M "$root" -o SOURCE)
    [[ $source_dev == /dev/loop* ]] || fail "Not a loop source"
    sudo -n chown "$(id -u):$(id -g)" "$root"
    echo "EXT4: actual 96 MiB synthetic image; UCI syntax mocked"
fi
call() { PATH="$tmp/mock:$PATH" /bin/sh -c '. "$1"; shift; rc=0; "$@" || rc=$?; exit "$rc"' fixture "$lib" "$@"; }
expect_fail() {
    if call "$@" ; then fail "Unexpected success: $1"; fi
}
# Snapshot file contents and relevant metadata of selected trees. No time fields:
# atime/mtime can change during a read-only check; modes/owners/types/hash must not.
fingerprint() {
    python3 - "$@" <<'PY'
import hashlib,json,os,stat,sys
result=[]
def walk(root, label):
    s=os.lstat(root)
    if stat.S_ISREG(s.st_mode):
        with open(root,"rb") as f: value=hashlib.file_digest(f,"sha256").hexdigest()
    elif stat.S_ISLNK(s.st_mode): value=os.readlink(root)
    elif stat.S_ISDIR(s.st_mode): value=None
    else: value=[s.st_rdev]
    result.append([label, s.st_mode,s.st_uid,s.st_gid,value])
    if stat.S_ISDIR(s.st_mode):
        for name in sorted(os.listdir(root)): walk(os.path.join(root,name),label+"/"+name)
for p in sys.argv[1:]: walk(p,os.path.basename(p))
print(hashlib.sha256(json.dumps(result,sort_keys=True).encode()).hexdigest())
PY
}
prior=$(fingerprint "$root/upper" "$root/work" "$root/.reset" "$root/.ckb01-release")
check_legacy() {
    [[ $(fingerprint "$root/upper" "$root/work" "$root/.reset" "$root/.ckb01-release") == "$prior" ]] || fail "Legacy data changed"
}
check_new_modes() {
    local n=$1 d want uidgid
    uidgid="$(id -u):$(id -g)"
    for d in etc root opt bin lib sbin usr www; do
        want=755; [[ $d != root ]] || want=750
        [[ $(stat -c '%a %u:%g' "$n/upper/$d") == "$want $uidgid" ]] || fail "Incorrect upper directory metadata: $d"
        [[ $(stat -c %a "$n/work/$d") == 700 ]] || fail "Work directory no longer private: $d"
    done
    for d in "$n" "$n/upper" "$n/work" "$n/.." "$n/../.."; do
        [[ $(stat -c %a "$d") == 700 ]] || fail "Namespace parent no longer private: $d"
    done
    [[ $(stat -c %a "$n/activation.sha256") == 600 ]] || fail "Activation marker no longer private"
}
parent="$root/wonta-persistent/v1"
fresh=persistent-candidate-1-1
legacy=persistent-candidate-1-2
current=persistent-candidate-1-3
call ckb01_create_namespace "$root" "$fresh" "$sha" fresh "$tmp/not-needed"
call ckb01_namespace_valid "$root" "$fresh" "$sha"
check_new_modes "$parent/$fresh"
expect_fail ckb01_namespace_valid "$root" "$fresh" "$other_sha"
[[ ! -e "$parent/$fresh/upper/etc/config" ]] || fail "Fresh import not empty"
check_legacy
call ckb01_create_namespace "$root" "$legacy" "$sha" legacy "$root/upper"
call ckb01_namespace_valid "$root" "$legacy" "$sha"
current_src="$tmp/current-root"
write_config "$current_src"
call ckb01_create_namespace "$root" "$current" "$other_sha" current "$current_src"
call ckb01_namespace_valid "$root" "$current" "$other_sha"
for build in "$legacy" "$current"; do
    check_new_modes "$parent/$build"
    n="$parent/$build/upper"
    [[ $(stat -c %a "$n/etc/config") == 755 ]] || fail "Imported config directory metadata"
    [[ $(stat -c %a "$n/etc/config/system") == 600 && $(stat -c %a "$n/etc/config/luci") == 600 ]] || fail "Imported config file no longer private"
    test -f "$n/etc/config/system" && test -f "$n/etc/config/luci" || fail "Whitelisted import missing"
    for name in wireless network firewall dhcp; do [[ ! -e "$n/etc/config/$name" ]] || fail "Forbidden config imported: $name"; done
    [[ ! -e "$n/etc/shadow" && ! -e "$n/etc/dropbear/dropbear_rsa_host_key" && ! -e "$n/usr/sbin/old-tool" ]] || fail "Secret or old executable imported"
done
cmp "$root/upper/etc/config/system" "$parent/$legacy/upper/etc/config/system"
cmp "$current_src/etc/config/luci" "$parent/$current/upper/etc/config/luci"
check_legacy
# Existing independent namespaces and a new site must never be overwritten.
before=$(fingerprint "$parent")
expect_fail ckb01_create_namespace "$root" "$legacy" "$other_sha" fresh "$tmp/not-needed"
expect_fail ckb01_create_namespace "$root" '../invalid-fixture' "$sha" fresh "$tmp/not-needed"
expect_fail ckb01_create_namespace "$root" 'invalid' "$sha" fresh "$tmp/not-needed"
expect_fail ckb01_create_namespace "$root" 'persistent-candidate-9-1' 'bad-hash' fresh "$tmp/not-needed"
expect_fail ckb01_create_namespace "$root" 'persistent-candidate-9-2' "$sha" invalid "$tmp/not-needed"
[[ $(fingerprint "$parent") == "$before" ]] || fail "Invalid/repeated activation changed namespaces"
[[ ! -e "$root/wonta-persistent/invalid-fixture" ]] || fail "Path traversal escaped v1"
# Import failures must not publish a marker or leave a stage behind.
ln -s "$current_src" "$tmp/linked-root"
expect_fail ckb01_create_namespace "$root" 'persistent-candidate-9-3' "$sha" legacy "$tmp/linked-root"
bad="$tmp/bad"
write_config "$bad"
rm "$bad/etc/config/system"
ln -s "$current_src/etc/config/system" "$bad/etc/config/system"
expect_fail ckb01_create_namespace "$root" 'persistent-candidate-9-4' "$sha" legacy "$bad"
rm "$bad/etc/config/system"
truncate -s 262145 "$bad/etc/config/system"
expect_fail ckb01_create_namespace "$root" 'persistent-candidate-9-5' "$sha" legacy "$bad"
printf 'INVALID-FIXTURE\n' > "$bad/etc/config/system"
expect_fail ckb01_create_namespace "$root" 'persistent-candidate-9-6' "$sha" legacy "$bad"
# Inject failure on second import (after system has been staged).
export CKB01_TEST_UCI_FAIL=luci
expect_fail ckb01_create_namespace "$root" 'persistent-candidate-9-7' "$sha" current "$current_src"
unset CKB01_TEST_UCI_FAIL
[[ $(fingerprint "$parent") == "$before" ]] || fail "Import failure published/altered a namespace"
[[ -z $(find "$parent" -mindepth 1 -maxdepth 1 -name '.staged-*' -print -quit) ]] || fail "Unexpected abandoned staging directory"
check_legacy
# The new explicit-mode mkdir must fail closed as well. Interpose only this
# one synthetic directory operation, leaving the real production helper intact.
cat > "$tmp/mock/mkdir" <<'MOCK'
#!/bin/sh
for arg; do
    case "$arg" in */.staged-*/upper/lib) exit 93;; esac
done
exec /bin/mkdir "$@"
MOCK
chmod 700 "$tmp/mock/mkdir"
expect_fail ckb01_create_namespace "$root" 'persistent-candidate-9-11' "$sha" fresh "$tmp/not-needed"
rm "$tmp/mock/mkdir"
[[ $(fingerprint "$parent") == "$before" ]] || fail "Failed upper creation published/altered a namespace"
[[ -z $(find "$parent" -mindepth 1 -maxdepth 1 -name '.staged-*' -print -quit) ]] || fail "Failed upper creation left stage"
# Invalid activation and ancestor symlinks; never point at real data.
mkdir -p "$tmp/evilroot" "$tmp/outside"
printf 'outside\n' > "$tmp/outside/sentinel"
external=$(fingerprint "$tmp/outside")
ln -s "$tmp/outside" "$tmp/evilroot/wonta-persistent"
expect_fail ckb01_create_namespace "$tmp/evilroot" 'persistent-candidate-9-8' "$sha" fresh "$tmp/not-needed"
expect_fail ckb01_namespace_valid "$tmp/evilroot" 'persistent-candidate-9-8' "$sha"
[[ $(fingerprint "$tmp/outside") == "$external" ]] || fail "Symlink ancestor modified unrelated tree"
# A partial/corrupt activation must be rejected by the boot-side validation.
cp "$parent/$fresh/activation.sha256" "$tmp/saved-marker"
printf '%s\n' "$other_sha" > "$parent/$fresh/activation.sha256"
expect_fail ckb01_namespace_valid "$root" "$fresh" "$sha"
cp "$tmp/saved-marker" "$parent/$fresh/activation.sha256"
mv "$parent/$fresh/work/opt" "$tmp/held-work-opt"
expect_fail ckb01_namespace_valid "$root" "$fresh" "$sha"
mv "$tmp/held-work-opt" "$parent/$fresh/work/opt"
call ckb01_namespace_valid "$root" "$fresh" "$sha"
check_legacy
if [[ $mode != --directory-only ]]; then
    # Test real read-only mount, not chmod alone. This verifies namespace
    # creation fails without altering the old upper/work.
    sudo -n umount -- "$root"
    mounted=0
    e2fsck -fn "$image"
    sudo -n mount -t ext4 -o loop,ro,noload,nodev,nosuid,noexec "$image" "$root"
    mounted=1
    [[ $(findmnt -rn -M "$root" -o OPTIONS) == ro,* ]] || fail "Expected read-only image"
    expect_fail ckb01_create_namespace "$root" 'persistent-candidate-9-9' "$sha" fresh "$tmp/not-needed"
    call ckb01_namespace_valid "$root" "$fresh" "$sha"
    check_legacy
    sudo -n umount -- "$root"
    mounted=0
    e2fsck -fn "$image"
fi
echo "PASS: namespace validation/activation, upper permission/ownership, private work/marker, isolated versions, narrow import, rollback on synthetic failures, legacy untouched"
echo "NOT tested here: real router mount/boot fallback, actual UCI parser, real installation/power-loss durability."
