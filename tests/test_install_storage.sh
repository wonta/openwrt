# Sourced by the target installer fixture. All remote paths and gadget
# attributes are mapped to ordinary files; no real RPC, mount or device access.
test_install_storage() (
    set -eu
    root="$(mktemp -d /tmp/ckb01-storage-fixture.XXXXXX)"
    trap 'rm -rf "$root"' EXIT
    HOST=fixture; TARGET=fixture
    remote_path() {
        case "$1" in /data/*) printf '%s%s\n' "$X" "$1";; *) return 1;; esac
    }
    install_remote() (
        # Run the exact production snippet after relocating its fixed paths.
        # A synthetic df permits deterministic, including malformed, capacity.
        df() {
            printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
            printf 'fixture 500000 100000 %s 20%% /data\n' "$TEST_FREE"
        }
        cmd="$(printf '%s\n' "$1" | sed \
            -e "s|/sys/kernel/config/usb_gadget/g1|$X/g|g" \
            -e "s|/usr/lib/oppo|$X/oem|g" \
            -e "s|/data|$X/data|g" \
            -e "s|/run/ipqimage.bin|$X/run/ipqimage.bin|g" \
            -e "s|/tmp/wonta-ckb01-install.lock|$X/lock|g")"
        # Preserve remote status and convert paths returned by the OEM probe
        # back to the production names the caller must validate.
        rc=0
        output="$( (eval "$cmd") )" || rc=$?
        printf '%s\n' "$output" | sed "s|$X/data|/data|g"
        exit "$rc"
    )
    install_rpc() {
        [ "$2" = "$HOST" ] || return 1
        case "$1" in
            -g) cp "$(remote_path "$4")" "$3";;
            -p) cp "$3" "$(remote_path "$4")";;
            *) return 1;;
        esac
    }
    install_owned_remote() {
        [ "$IREMOTELOCK" = 1 ] && [ "$(cat "$X/lock/token")" = "$ITOKEN" ] || return 73
        install_remote "$1"
    }
    target_clear() { return 0; }
    install_wait_disk() {
        [ -n "$(cat "$X/g/UDC")" ] &&
        [ -L "$X/g/configs/c.1/f1" ] &&
        [ "$(install_hash "$X/oem/ipqimage.bin")" = "$IOLD" ] &&
        [ "$(install_hash "$X/run/ipqimage.bin")" = "$IOLD" ]
    }
    get_disk() {
        [ "$1" = "$TARGET:1" ] &&
        [ -f "$X/data/ckb01-overlay.img" ] &&
        [ "$(wc -c < "$X/data/ckb01-overlay.img")" = "$(($2 * 512))" ] &&
        [ "$(cat "$X/g/functions/mass_storage.0/lun.1/file")" = "$X/data/ckb01-overlay.img" ] || return 1
        printf '%s\n' "$X/data/ckb01-overlay.img"
    }
    find_overlay() {
        for sectors in 327680 196608; do
            D1="$(get_disk "$TARGET:1" "$sectors")" || continue
            OVLSECTORS="$sectors"; return 0
        done
        return 1
    }
    install_attach_existing() {
        printf '%s\n' "$X/data/ckb01-overlay.img" >"$X/g/functions/mass_storage.0/lun.1/file"
        find_overlay
    }
    cleanup() { :; }
    # Synthetic USB transport. Keep production backup hash verification intact.
    umount() { [ "$1" = "$IUSB" ] && [ "$IUSBMOUNT" = 1 ]; }
    install_usb() { [ "$IUSBMOUNT" = 0 ] || return 1; IUSBMOUNT=1; }
    mount() { [ "$1" = -o ] && [ "$3" = "$IUSB" ] && [ "$IUSBMOUNT" = 1 ]; }
    init_case() {
        X="$root/$1"
        mkdir -p "$X/data" "$X/usb" "$X/oem" "$X/run" "$X/lock" \
            "$X/g/functions/mass_storage.0/lun.0" "$X/g/functions/mass_storage.0/lun.1" "$X/g/configs/c.1"
        g="$X/g"; f="$g/functions/mass_storage.0"
        ln -s "$f" "$g/configs/c.1/f1"
        printf 'fixture-udc\n' >"$g/UDC"
        printf '%s\n' "$X/run/ipqimage.bin" >"$f/lun.0/file"
        : >"$f/lun.1/file"
        dd if=/dev/zero of="$X/oem/ipqimage.bin" bs=512 count=1 2>/dev/null
        cp "$X/oem/ipqimage.bin" "$X/run/ipqimage.bin"
        : >"$X/oem/init_ipq_image2.sh"
        IBACK="$X/usb"; ITOKEN=fixture1
        printf '%s\n' "$ITOKEN" >"$X/lock/token"
        IREMOTE=/data/.wonta-install-persistent-candidate-123-1-fixture1
        IINPUT="$X/candidate.itb"; printf 'synthetic candidate' >"$IINPUT"
        ISIZE="$(wc -c <"$IINPUT")"; ICANDIDATE="$(install_hash "$IINPUT")"
        TEST_FREE=400000; IREMOTELOCK=1; IAMBIGUOUS=0; IOVERLAY_GROWN=0
        IUSB="$IBACK"
        cp "$X/oem/ipqimage.bin" "$IBACK/master-and-lun0.img"
        printf 'fixture original' > "$IBACK/original.itb"
        IOLDITB="$(install_hash "$IBACK/original.itb")"
        IBOOTCOMMITTED=0; IUSBMOUNT=1; IOEMARCHIVED=0; IOEMREMOVED=0
        install_read_probe
        [ "$IKIND" = absent ] && [ "$IVOLBYTES" = 0 ]
    }
    archive_and_remove() {
        install_read_oem_backups
        install_archive_oem_backups
        [ "$IOEMARCHIVED" = 1 ]
        install_remove_oem_backups
        install_read_probe
    }
    # No historical files: no empty manifest is sent to sha256sum -c.
    init_case factory
    archive_and_remove
    [ "$IOEMITB_BYTES" = 0 ] && [ "$IOEMMASTER_BYTES" = 0 ]
    [ ! -e "$IBACK/oem-data/OEM-SHA256SUMS" ]
    if [ "${CKB01_STORAGE_ARCHIVE_ONLY:-0}" != 1 ]; then
        install_prepare_volume
        install_ext4_size "$D1" 167772160
        install_stage_boot
        [ "$(wc -c < "$X$IREMOTE/master.before.sha256")" = 65 ]
        [ "$(cat "$X$IREMOTE/master.before.sha256")" = "$IOLD" ]
        [ ! -e "$X$IREMOTE/master.before" ]
        echo 'PASS factory no-history path, actual new ext4 160MiB and SHA-only internal master marker'
    fi
    # Exercise actual archive/copy/delete/restore for both known files.
    init_case existing
    mkdir "$X/data/ckb01-itb-backups" "$X/data/.wonta-install-persistent-candidate-12-1-old1"
    old_itb="$X/data/ckb01-itb-backups/ipqimage.bin.first"
    old_master="$X/data/.wonta-install-persistent-candidate-12-1-old1/master.before"
    dd if=/dev/zero of="$old_itb" bs=1M seek=28 count=1 2>/dev/null
    dd if=/dev/zero of="$old_master" bs=1M seek=34 count=1 2>/dev/null
    itb_sha="$(install_hash "$old_itb")"; master_sha="$(install_hash "$old_master")"
    printf '%s  ipqimage.bin.first\n' "$itb_sha" >"$X/data/ckb01-itb-backups/SHA256SUMS"
    archive_and_remove
    [ ! -e "$old_itb" ] && [ ! -e "$old_master" ]
    [ "$(install_hash "$IBACK/oem-data/ipqimage.bin.first")" = "$itb_sha" ]
    [ "$(install_hash "$IBACK/oem-data/master.before")" = "$master_sha" ]
    if [ "${CKB01_STORAGE_ARCHIVE_ONLY:-0}" = 1 ]; then
        # Execute the fixed capacity probe with both valid and malformed df
        # output after a synthetic raw size change; no ext4 tool is needed.
        dd if=/dev/zero of="$X/data/ckb01-overlay.img" bs=1M seek=159 count=1 2>/dev/null
        printf '%s\n' "$X/data/ckb01-overlay.img" >"$X/g/functions/mass_storage.0/lun.1/file"
        install_refresh_grown_capacity
        [ "$IVOLBYTES" = 167772160 ] && [ "$IFREE" = 400000 ]
        TEST_FREE=invalid
        if install_refresh_grown_capacity; then exit 1; fi
        [ "$IAMBIGUOUS" = 0 ] && [ "$IFREE" = 400000 ]
        install_restore_oem_backups
        [ "$(install_hash "$old_itb")" = "$itb_sha" ] && [ "$(install_hash "$old_master")" = "$master_sha" ]
        echo 'PASS production OEM archive, absent-history branch, verified deletion and restoration (synthetic transport)'
        exit 0
    fi
    # A grown backing file is not a grown filesystem.
    seed="$IBACK/overlay-before.img"
    dd if=/dev/zero of="$seed" bs=1M seek=95 count=1 2>/dev/null
    mkfs.ext4 -q -F -L ckb01-overlay -m 0 -E nodiscard,lazy_itable_init=0,lazy_journal_init=0 "$seed"
    install_ext4_size "$seed" 100663296
    cp "$seed" "$X/data/ckb01-overlay.img"
    D1="$X/data/ckb01-overlay.img"
    IOVERLAY_OLD_HASH="$(install_hash "$seed")"
    printf '%s\n' "$D1" >"$X/g/functions/mass_storage.0/lun.1/file"
    install_read_probe
    # Fail only the read after the actual growth: the original boot SHA is
    # unchanged, so cleanup must restore old bytes and both archived files.
    TEST_FREE=invalid
    IFREE=400000
    if install_prepare_volume; then echo 'accepted invalid capacity'; exit 1; fi
    [ "$IAMBIGUOUS" = 0 ] && [ "$IOVERLAY_GROWN" = 1 ]
    install_ext4_size "$D1" 167772160
    install_cleanup
    [ "$IAMBIGUOUS" = 0 ] && [ "$IOVERLAY_GROWN" = 0 ]
    [ "$(install_hash "$D1")" = "$IOVERLAY_OLD_HASH" ]
    install_ext4_size "$D1" 100663296
    [ "$(install_hash "$old_itb")" = "$itb_sha" ] && [ "$(install_hash "$old_master")" = "$master_sha" ]
    echo 'PASS grown-volume probe failure restores exact 96MiB ext4 and both OEM files'
    # Successful existing-volume branch, using the same production snippets.
    saved_seed="$seed"
    init_case success
    cp "$saved_seed" "$IBACK/overlay-before.img"
    IOVERLAY_OLD_HASH="$(install_hash "$IBACK/overlay-before.img")"
    cp "$IBACK/overlay-before.img" "$X/data/ckb01-overlay.img"
    D1="$X/data/ckb01-overlay.img"
    printf '%s\n' "$D1" >"$X/g/functions/mass_storage.0/lun.1/file"
    install_read_probe
    archive_and_remove
    install_prepare_volume
    [ "$IVOLBYTES" = 167772160 ] && [ "$IFREE" = 400000 ]
    install_ext4_size "$D1" 167772160
    install_stage_boot
    [ ! -e "$X$IREMOTE/master.before" ] && [ "$(wc -c <"$X$IREMOTE/master.before.sha256")" = 65 ]
    echo 'PASS existing 96MiB production growth and capacity probe, SHA-only internal master marker'
)
test_install_storage
