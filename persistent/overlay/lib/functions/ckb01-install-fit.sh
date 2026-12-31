# Bounded reader of a real FIT using target dd/od/tr/head only. The actual
# published SHA and external build marker are checked separately.
ckb01_fit_u32() {
    local x
    x="$(dd if="$1" bs=1 skip="$2" count=4 2>/dev/null | od -An -tx1 | tr -d ' \t\r\n\v\f')" || return 1
    case "$x" in *[!0-9a-f]*) return 1;; esac
    [ "${#x}" = 8 ] || return 1
    printf '%d\n' "0x$x"
}
ckb01_fit_byte() {
    dd if="$1" bs=1 skip="$2" count=1 2>/dev/null | od -An -tx1 | tr -d ' \t\r\n\v\f'
}
ckb01_fit_zstring() {
    local f="$1" off="$2" max="$3" x
    [ "$max" -gt 0 ] || return 1
    [ "$max" -le 128 ] || max=128
    x="$(dd if="$f" bs=1 skip="$off" count="$max" 2>/dev/null | tr '\000' '\n' | head -n 1)" || return 1
    [ "${#x}" -lt "$max" ] && [ "$(ckb01_fit_byte "$f" "$((off+${#x}))")" = 00 ] || return 1
    printf '%s\n' "$x"
}
ckb01_fit_value() {
    local f="$1" off="$2" size="$3" x
    [ "$size" -gt 0 ] && [ "$size" -le 256 ] || return 1
    x="$(dd if="$f" bs=1 skip="$off" count="$size" 2>/dev/null | tr -d '\000')" || return 1
    [ "${#x}" = "$((size-1))" ] && [ "$(ckb01_fit_byte "$f" "$((off+size-1))")" = 00 ] || return 1
    printf '%s\n' "$x"
}
ckb01_fit_name() {
    case "$1" in ''|*[!a-zA-Z0-9@._,+#-]*) return 1;; esac
    [ "${#1}" -le 127 ]
}
ckb01_fit_validate() {
    local f="$1" expect="$2" n total so st sl ss se te pos tag depth=0 kids=0 name nn off sz parent="" cur="" type="" data=0 prefix="" comp="" kref="" fref="" default="" cfgs="" kernels="" fdts="" all_images="" all_configs="" roots=0 images=0 configs=0 marker=0 value limit=0 entry found=0
    [ -f "$f" ] && [ ! -L "$f" ] || return 1
    n="$(wc -c < "$f")" || return 1
    [ "$n" -ge 40 ] && [ "$n" -lt 36700160 ] || return 1
    [ "$(ckb01_fit_u32 "$f" 0)" = 3490578157 ] || return 1
    total="$(ckb01_fit_u32 "$f" 4)" && so="$(ckb01_fit_u32 "$f" 8)" && st="$(ckb01_fit_u32 "$f" 12)" &&
    sl="$(ckb01_fit_u32 "$f" 32)" && ss="$(ckb01_fit_u32 "$f" 36)" || return 1
    se=$((so+ss)); te=$((st+sl))
    [ "$total" -le "$n" ] && [ "$so" -ge 40 ] && [ "$st" -ge 40 ] &&
    [ "$se" -le "$total" ] && [ "$te" -le "$total" ] &&
    { [ "$se" -le "$st" ] || [ "$te" -le "$so" ]; } &&
    [ "$ss" -ge 8 ] && [ "$sl" -gt 0 ] || return 1
    pos="$so"
    while [ "$pos" -le "$((se-4))" ] && [ "$limit" -lt 4096 ]; do
        limit=$((limit+1))
        tag="$(ckb01_fit_u32 "$f" "$pos")" || return 1
        pos=$((pos+4))
        case "$tag" in
          1)
            name="$(ckb01_fit_zstring "$f" "$pos" "$((se-pos))")" || return 1
            pos=$(((pos+${#name}+4)/4*4))
            [ "$pos" -le "$se" ] || return 1
            [ "$depth" = 0 ] || kids=$((kids | (1<<depth)))
            depth=$((depth+1)); [ "$depth" -le 16 ] || return 1
            kids=$((kids & ~(1<<depth)))
            if [ "$depth" = 1 ]; then
                [ -z "$name" ] && [ "$roots" = 0 ] || return 1
                roots=1
            else
                ckb01_fit_name "$name" || return 1
                if [ "$depth" = 2 ]; then
                    case "$name" in
                        images) images=$((images+1)); parent=images;;
                        configurations) configs=$((configs+1)); parent=configurations;;
                        *) parent=other;;
                    esac
                elif [ "$depth" = 3 ]; then
                    cur="$name"; type=; data=0; prefix=; comp=; kref=; fref=
                    case "$parent" in
                      images) case "$all_images" in *"|$cur|"*) return 1;; esac; all_images="$all_images|$cur|";;
                      configurations) case "$all_configs" in *"|$cur|"*) return 1;; esac; all_configs="$all_configs|$cur|";;
                    esac
                fi
            fi
            ;;
          2)
            [ "$depth" -gt 0 ] || return 1
            if [ "$depth" = 3 ] && [ "$parent" = images ]; then
                case "$type" in
                    kernel)
                        [ "$data" -ge 65536 ] || return 1
                        if [ "$comp" = gzip ]; then case "$prefix" in 1f8b*) ;; *) return 1;; esac; fi
                        case "$kernels" in *"|$cur|"*) return 1;; esac
                        kernels="$kernels|$cur|";;
                    flat_dt)
                        [ "$data" -ge 40 ] && [ "$prefix" = d00dfeed ] || return 1
                        case "$fdts" in *"|$cur|"*) return 1;; esac
                        fdts="$fdts|$cur|";;
                esac
            elif [ "$depth" = 3 ] && [ "$parent" = configurations ]; then
                [ -n "$kref" ] && [ -n "$fref" ] || return 1
                for entry in $cfgs; do [ "${entry%%:*}" != "$cur" ] || return 1; done
                cfgs="$cfgs $cur:$kref:$fref"
            fi
            kids=$((kids & ~(1<<depth))); depth=$((depth-1))
            ;;
          3)
            [ "$depth" -gt 0 ] && [ "$pos" -le "$((se-8))" ] && [ "$((kids & (1<<depth)))" = 0 ] || return 1
            sz="$(ckb01_fit_u32 "$f" "$pos")" && off="$(ckb01_fit_u32 "$f" "$((pos+4))")" || return 1
            pos=$((pos+8))
            [ "$sz" -le "$((se-pos))" ] && [ "$off" -lt "$sl" ] || return 1
            name="$(ckb01_fit_zstring "$f" "$((st+off))" "$((sl-off))")" || return 1
            ckb01_fit_name "$name" || return 1
            if [ "$depth" = 1 ] && [ "$name" = "wonta,release" ]; then
                marker=$((marker+1)); [ "$marker" = 1 ] || return 1
                value="$(ckb01_fit_value "$f" "$pos" "$sz")" || return 1
                [ -z "$expect" ] || [ "$value" = "$expect" ] || return 1
            elif [ "$depth" = 2 ] && [ "$parent" = configurations ] && [ "$name" = default ]; then
                [ -z "$default" ] || return 1
                default="$(ckb01_fit_value "$f" "$pos" "$sz")" && ckb01_fit_name "$default" || return 1
            elif [ "$depth" = 3 ] && [ "$parent" = images ]; then
                case "$name" in
                    type) [ -z "$type" ] || return 1; type="$(ckb01_fit_value "$f" "$pos" "$sz")" || return 1;;
                    compression) [ -z "$comp" ] || return 1; comp="$(ckb01_fit_value "$f" "$pos" "$sz")" || return 1;;
                    data) [ "$data" = 0 ] && [ "$sz" -ge 4 ] || return 1; data="$sz"
                        prefix="$(dd if="$f" bs=1 skip="$pos" count=4 2>/dev/null | od -An -tx1 | tr -d ' \t\r\n\v\f')" || return 1;;
                esac
            elif [ "$depth" = 3 ] && [ "$parent" = configurations ]; then
                case "$name" in
                    kernel) [ -z "$kref" ] || return 1; kref="$(ckb01_fit_value "$f" "$pos" "$sz")" && ckb01_fit_name "$kref" || return 1;;
                    fdt) [ -z "$fref" ] || return 1; fref="$(ckb01_fit_value "$f" "$pos" "$sz")" && ckb01_fit_name "$fref" || return 1;;
                esac
            fi
            pos=$(((pos+sz+3)/4*4))
            ;;
          4) ;;
          9)
            [ "$depth" = 0 ] && [ "$roots" = 1 ] && [ "$images" = 1 ] && [ "$configs" = 1 ] && [ -n "$default" ] || return 1
            [ -z "$expect" ] || [ "$marker" = 1 ] || return 1
            for entry in $cfgs; do
                [ "${entry%%:*}" = "$default" ] || continue
                found=$((found+1))
                entry="${entry#*:}"; kref="${entry%%:*}"; fref="${entry#*:}"
                case "$kernels" in *"|$kref|"*) ;; *) return 1;; esac
                case "$fdts" in *"|$fref|"*) ;; *) return 1;; esac
            done
            [ "$found" = 1 ] && [ "$pos" = "$se" ]; return $?;;
          *) return 1;;
        esac
    done
    return 1
}
ckb01_fit_release() { ckb01_fit_validate "$1" "$2"; }
ckb01_fit_boot_layout() { ckb01_fit_validate "$1" ""; }
