#!/usr/bin/env bash
# Build the BluedMC AutoFDO KernelSU module zip: ./make_module.sh [out.zip]
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
V=$(sed -n 's/^version=//p' "$HERE/module/module.prop")
OUTZ=$(realpath -m "${1:-$HERE/BluedMC-AutoFDO-module-$V.zip}")
rm -f "$OUTZ"
(cd "$HERE/module" && zip -qr9 "$OUTZ" .)
echo "$OUTZ"
