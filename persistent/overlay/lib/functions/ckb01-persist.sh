#!/bin/sh
# Pure namespace helpers: this file never selects, mounts or formats a disk.
CKB01_PERSIST_DIRS="etc root opt bin lib sbin usr www"
ckb01_id_valid() {
    case "$1" in ''|*[!a-z0-9-]*) return 1;; esac
    [ "${#1}" -le 64 ] && printf '%s\n' "$1" | grep -Eq '^persistent-candidate-[0-9]+-[0-9]+$'
}
ckb01_sha_valid() {
    case "$1" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#1}" = 64 ]
}
ckb01_dir_safe() { [ -d "$1" ] && [ ! -L "$1" ]; }
ckb01_namespace_valid() {
    local root="$1" build="$2" sha="$3" n d
    ckb01_id_valid "$build" && ckb01_sha_valid "$sha" || return 1
    n="$root/wonta-persistent/v1/$build"
    for d in "$root" "$root/wonta-persistent" "$root/wonta-persistent/v1" "$n" "$n/upper" "$n/work"; do
        ckb01_dir_safe "$d" || return 1
    done
    [ -f "$n/activation.sha256" ] && [ ! -L "$n/activation.sha256" ] &&
        [ "$(wc -c < "$n/activation.sha256")" = 65 ] &&
        [ "$(cat "$n/activation.sha256")" = "$sha" ] || return 1
    for d in $CKB01_PERSIST_DIRS; do
        ckb01_dir_safe "$n/upper/$d" && ckb01_dir_safe "$n/work/$d" || return 1
    done
}
ckb01_create_namespace() (
    # MODE=fresh/current/legacy; SOURCE is exact current root or old upper.
    # No old binaries, scripts, keys, passwords or arbitrary paths are imported.
    set -eu
    umask 077
    root="$1"; build="$2"; sha="$3"; mode="$4"; source="$5"
    ckb01_id_valid "$build" || exit 1
    ckb01_sha_valid "$sha" || exit 1
    case "$mode" in fresh|current|legacy) ;; *) exit 1;; esac
    ckb01_dir_safe "$root" || exit 1
    for dir in "$root/wonta-persistent" "$root/wonta-persistent/v1"; do
        if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then mkdir "$dir" || exit 1; fi
        ckb01_dir_safe "$dir" || exit 1
    done
    parent="$root/wonta-persistent/v1"
    dest="$parent/$build"
    [ ! -e "$dest" ] && [ ! -L "$dest" ] || exit 1 # never reuse/overwrite an existing namespace
    stage=$(mktemp -d "$parent/.staged-$build.XXXXXX") || exit 1
    [ -n "$stage" ] && ckb01_dir_safe "$stage" || exit 1
    # Remove only the unique directory created by THIS invocation if it fails;
    # never remove an older namespace, the legacy upper/work, or a marker.
    trap 'if [ -n "$stage" ]; then rm -rf -- "$stage"; fi' EXIT
    mkdir "$stage/upper" "$stage/work" || exit 1
    # OverlayFS reports the upper root's metadata, not the ROM directory's.
    # The actual shipped rootfs has root:root, seven 0755 roots and /root
    # 0750. The final FIT audit verifies these exact lower modes and owners.
    for d in $CKB01_PERSIST_DIRS; do
        case "$d" in root) mode_bits=0750;; *) mode_bits=0755;; esac
        mkdir -m "$mode_bits" "$stage/upper/$d" || exit 1
        if [ "$(id -u)" = 0 ]; then chown 0:0 "$stage/upper/$d" || exit 1; fi
        mkdir "$stage/work/$d" || exit 1
    done
    if [ "$mode" != fresh ]; then
        # Explicit opt-in import; validate UCI syntax, not a complete compatibility
        # guarantee. Network/firewall/DHCP stay the reviewed defaults, to avoid
        # restoring the previous disabled DHCP state or an incompatible port map.
        ckb01_dir_safe "$source" || exit 1
        ckb01_dir_safe "$source/etc" || exit 1
        ckb01_dir_safe "$source/etc/config" || exit 1
        # This optional imported directory also overlays a 0755 ROM root.
        # The individual imported UCI files remain private (0600).
        mkdir -m 0755 "$stage/upper/etc/config" || exit 1
        if [ "$(id -u)" = 0 ]; then chown 0:0 "$stage/upper/etc/config" || exit 1; fi
        for name in system luci; do
            src="$source/etc/config/$name"
            if [ ! -e "$src" ] && [ ! -L "$src" ]; then continue; fi
            [ -f "$src" ] && [ ! -L "$src" ] && [ "$(wc -c < "$src")" -le 262144 ] || exit 1
            uci -c "$source/etc/config" show "$name" >/dev/null 2>&1 || exit 1
            cp "$src" "$stage/upper/etc/config/$name" || exit 1
            chmod 600 "$stage/upper/etc/config/$name" || exit 1
        done
    fi
    printf '%s\n' "$sha" > "$stage/activation.sha256" || exit 1
    chmod 600 "$stage/activation.sha256" || exit 1
    sync || exit 1
    [ ! -e "$dest" ] && [ ! -L "$dest" ] || exit 1
    mv -T "$stage" "$dest" || exit 1
    stage=""
    sync || exit 1
)

