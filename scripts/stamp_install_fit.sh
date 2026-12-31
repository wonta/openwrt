#!/bin/sh
# Shared production and quick-preflight FIT provenance stamping.
set -eu
[ "$#" = 3 ] || exit 64
fit="$1"; build="$2"; commit="$3"
[ -f "$fit" ] && [ ! -L "$fit" ] || exit 1
printf '%s\n' "$build" | grep -Eq '^persistent-candidate-[0-9]+-[0-9]+$'
printf '%s\n' "$commit" | grep -Eq '^[0-9a-f]{40}$'
fdtput -t s "$fit" / wonta,release "$build $commit oppo,ckb01"
test "$(fdtget -t s "$fit" / wonta,release)" = "$build $commit oppo,ckb01"
