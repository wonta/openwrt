#!/bin/sh
# Only synthetic ordinary directories inside a disposable target rootfs.
set -eu
. /lib/functions/ckb01-persist.sh
f=$(mktemp -d /tmp/ckb01-target-fixture.XXXXXX)
trap 'rm -rf -- "$f"' EXIT
mkdir -p "$f/volume/upper/etc/config" "$f/volume/work" "$f/current/etc/config" "$f/bad/etc/config"
printf 'legacy-sentinel\n' > "$f/volume/work/sentinel"
printf "config system\n\toption hostname 'legacy-fixture-only'\n" > "$f/volume/upper/etc/config/system"
printf "config core 'main'\n\toption lang 'ja'\n" > "$f/volume/upper/etc/config/luci"
printf "config wifi-device 'radio0'\n" > "$f/volume/upper/etc/config/wireless"
printf "config system\n\toption hostname 'current-fixture-only'\n" > "$f/current/etc/config/system"
printf "config core 'main'\n\toption lang 'zh-cn'\n" > "$f/current/etc/config/luci"
printf 'INVALID-FIXTURE\n' > "$f/bad/etc/config/system"
hash=$(printf fixture-a | sha256sum | awk '{print $1}')
alt=$(printf fixture-b | sha256sum | awk '{print $1}')
vol="$f/volume"
parent="$vol/wonta-persistent/v1"
before=$(sha256sum "$vol/upper/etc/config/system" "$vol/upper/etc/config/luci" "$vol/work/sentinel")
mode_string() { ls -ld "$1" | awk '{print $1}'; }
check_modes() {
    local n="$1" d want
    for d in etc root opt bin lib sbin usr www; do
        want=drwxr-xr-x; [ "$d" != root ] || want=drwxr-x---
        [ "$(mode_string "$n/upper/$d")" = "$want" ] || return 1
        [ "$(mode_string "$n/work/$d")" = drwx------ ] || return 1
    done
    [ "$(mode_string "$n")" = drwx------ ] &&
    [ "$(mode_string "$n/upper")" = drwx------ ] &&
    [ "$(mode_string "$n/work")" = drwx------ ] &&
    [ "$(mode_string "$n/activation.sha256")" = -rw------- ]
}
ckb01_create_namespace "$vol" persistent-candidate-1-1 "$hash" fresh "$f/nonexistent" || exit 31
ckb01_namespace_valid "$vol" persistent-candidate-1-1 "$hash" || exit 32
check_modes "$parent/persistent-candidate-1-1" || exit 49
[ ! -e "$parent/persistent-candidate-1-1/upper/etc/config" ] || exit 33
if ckb01_namespace_valid "$vol" persistent-candidate-1-1 "$alt"; then exit 34; fi
ckb01_create_namespace "$vol" persistent-candidate-1-2 "$hash" legacy "$vol/upper" || exit 35
ckb01_namespace_valid "$vol" persistent-candidate-1-2 "$hash" || exit 36
check_modes "$parent/persistent-candidate-1-2" || exit 50
[ "$(mode_string "$parent/persistent-candidate-1-2/upper/etc/config")" = drwxr-xr-x ] || exit 51
[ "$(uci -c "$parent/persistent-candidate-1-2/upper/etc/config" get system.@system[0].hostname)" = legacy-fixture-only ] || exit 37
[ ! -e "$parent/persistent-candidate-1-2/upper/etc/config/wireless" ] || exit 38
ckb01_create_namespace "$vol" persistent-candidate-1-3 "$alt" current "$f/current" || exit 39
ckb01_namespace_valid "$vol" persistent-candidate-1-3 "$alt" || exit 40
check_modes "$parent/persistent-candidate-1-3" || exit 52
[ "$(mode_string "$parent/persistent-candidate-1-3/upper/etc/config")" = drwxr-xr-x ] || exit 53
[ "$(uci -c "$parent/persistent-candidate-1-3/upper/etc/config" get luci.main.lang)" = zh-cn ] || exit 41
if ckb01_create_namespace "$vol" persistent-candidate-1-2 "$alt" current "$f/current"; then exit 42; fi
if ckb01_create_namespace "$vol" persistent-candidate-2-1 "$alt" current "$f/bad"; then exit 43; fi
[ ! -e "$parent/persistent-candidate-2-1" ] || exit 44
ln -s "$f/current" "$f/linked"
if ckb01_create_namespace "$vol" persistent-candidate-2-2 "$alt" current "$f/linked"; then exit 45; fi
[ ! -e "$parent/persistent-candidate-2-2" ] || exit 46
for p in "$parent"/.staged-*; do [ ! -e "$p" ] || exit 47; done
[ "$(sha256sum "$vol/upper/etc/config/system" "$vol/upper/etc/config/luci" "$vol/work/sentinel")" = "$before" ] || exit 48
echo 'PASS actual ARM BusyBox shell + actual UCI namespace helper; fresh/current/legacy, upper/private directory modes, wrong SHA, no overwrite, invalid UCI, linked source, no stale stage, legacy unchanged.'
