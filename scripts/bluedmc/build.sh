#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# BluedMC kernel for amethyst: AnyKernel3 zips from this tree.
#
# usage: scripts/bluedmc/build.sh <target>...
#   gki         GKI Image + KernelSU-Next + SUSFS. For HyperOS and for AOSP ROMs
#               that run the stock (HyperOS) vendor modules. KMI-gated against
#               the stock HyperOS 3 module import list (gate/stock-hyperos3).
#   gki-sukisu  the same with SukiSU Nova instead of KernelSU-Next.
#   gki-noroot  the same without root (SUSFS hooks compiled out).
#   rom         Image with the LineageOS ROM config (our full-OSS ROM), no root.
#               Needs ROM_OBJ=<ROM out>/obj/KERNEL_OBJ: its module signing key
#               is reused so the ROM's own signed modules keep loading, and the
#               new Image is gated against that build's Module.symvers.
#   all         gki gki-sukisu
# The full-OSS ROM itself is still built by the ROM (TARGET_KERNEL_CONFIG); this
# script does not change that path.
#
# Every build is stored for AutoFDO (scripts/bluedmc/afdo.sh add-build), so
# recordings made on it can be merged later.
#
# env: OUT=<dir>      build root (default <tree>/out/bluedmc), one subdir per target
#      CLANG=<dir>    clang directory with bin/ (default: searched, see find_clang)
#      KBT=<dir>      kernel-build-tools/linux-x86 (host libelf; only if the host has none)
#      JOBS=<n>       make -j (default nproc)
#      NOAFDO=1       build without the AutoFDO profile
#      BLUEDMC_AFDO=<file>  build with this profile instead of <tree>/bluedmc.afdo
#      AFDO_STORE=none  do not store builds for AutoFDO
#      LOCALVERSION=<s> version suffix (default -BluedMC, -BluedMC-SukiSU, ...)
#      BMC_VER=<vX.Y>   release build: uname -r 6.1.x-BluedMC-vX.Y[-SukiSU] (no git
#                       hash), zips named BluedMC-vX.Y[-SukiSU]-amethyst-<date>.zip
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SRC=$(cd "$HERE/../.." && pwd)
OUT=${OUT:-$SRC/out/bluedmc}
JOBS=${JOBS:-$(nproc)}
CLANG_VER=$(tr -d ' \n' < "$SRC/scripts/amethyst-clang-version")

# Pinned root solutions (same pins as the BluedMC HyperOS kernel v1.6)
KSUN_REPO=${KSUN_REPO:-https://github.com/pershoot/KernelSU-Next}
KSUN_REF=${KSUN_REF:-4776e7cd67663a532ca49ec9523cc6e9739d6cf2}   # dev-susfs 2026-11-14
KSUN_VERSION=${KSUN_VERSION:-33554}; KSUN_TAG=${KSUN_TAG:-v3.4.2}
SUKI_REPO=${SUKI_REPO:-https://github.com/SukiSU-Nova/SukiSU-Nova}
SUKI_REF=${SUKI_REF:-5a3ec4145059ed2c4f22c70a16a28a616e104c33}   # builtin-new 2026-11-16
SUKI_VERSION=${SUKI_VERSION:-30007}; SUKI_TAG=${SUKI_TAG:-v3.0.0}
# AnyKernel3: WildKernels' fork has arm64 busybox/magiskboot (SM7635 has no AArch32)
AK3_REPO=${AK3_REPO:-https://github.com/WildKernels/AnyKernel3}
AK3_REF=${AK3_REF:-e1e9dce}

say(){ printf '\n\033[1;36m[bluedmc] %s\033[0m\n' "$*"; }
die(){ printf '\n\033[1;31m[bluedmc] ERROR: %s\033[0m\n' "$*" >&2; exit 1; }

usage(){ sed -n '3,28p' "$0" >&2; exit 2; }
[ $# -gt 0 ] || usage

find_clang(){
  local c
  for c in "${CLANG:-}" "$HOME/toolchains/clang-$CLANG_VER" \
           "$HOME/AmethystGKI/ws138/prebuilts/clang/host/linux-x86/clang-$CLANG_VER" \
           "$HOME"/AndroidBuilds/*/prebuilts/clang/{host,kernel}/linux-x86/clang-"$CLANG_VER"; do
    [ -n "$c" ] && [ -x "$c/bin/clang" ] && { echo "$c"; return; }
  done
  die "clang-$CLANG_VER not found; set CLANG=<dir> (AOSP prebuilts/clang/host/linux-x86/clang-$CLANG_VER)"
}
find_kbt(){
  local k
  for k in "${KBT:-}" "$HOME/toolchains/kernel-build-tools/linux-x86" \
           "$HOME/AmethystGKI/ws138/prebuilts/kernel-build-tools/linux-x86" \
           "$HOME"/AndroidBuilds/*/prebuilts/kernel-build-tools/linux-x86; do
    [ -n "$k" ] && [ -f "$k/include/gelf.h" ] && { echo "$k"; return; }
  done
}

CL=$(find_clang)
MAKEFLAGS_ARR=(ARCH=arm64 LLVM=1 LLVM_IAS=1 -j"$JOBS")
if ! echo '#include <gelf.h>' | cc -E -x c - >/dev/null 2>&1; then
  K=$(find_kbt) || true
  [ -n "${K:-}" ] || die "host libelf headers missing: install libelf-dev or set KBT=<kernel-build-tools/linux-x86>"
  export PATH=$K/bin:$PATH
  MAKEFLAGS_ARR+=(HOSTCFLAGS="-I$K/include" HOSTLDFLAGS="-L$K/lib64 -Wl,-rpath,$K/lib64")
fi
export PATH=$CL/bin:$PATH

# Same anonymous build identity as Kleaf, so published Images don't carry the
# builder's user and host name (uname -v / /proc/version).
export KBUILD_BUILD_USER=${KBUILD_BUILD_USER:-build-user} KBUILD_BUILD_HOST=${KBUILD_BUILD_HOST:-build-host}
kmake(){ make -C "$SRC" O="$O" "${MAKEFLAGS_ARR[@]}" "$@"; }

# --------------------------------------------------------------------------- config
# Fragment = config lines; every line must survive olddefconfig, or the build stops
# (a silently dropped option is how features go missing).
merge_frag(){
  local f=$1
  (cd "$O" && "$SRC/scripts/kconfig/merge_config.sh" -m -O "$O" "$O/.config" "$f" >/dev/null)
  kmake olddefconfig >/dev/null
}
check_frag(){
  local f=$1 line k bad=0
  while IFS= read -r line; do
    case $line in
      CONFIG_*=*) k=${line%%=*}; grep -qxF "$line" "$O/.config" || { echo "  wanted $line, got: $(grep -E "^(# )?$k[= ]" "$O/.config" || echo unset)"; bad=1; } ;;
      "# CONFIG_"*" is not set") k=${line#\# }; k=${k%% *}; ! grep -q "^$k=" "$O/.config" || { echo "  wanted $line, got: $(grep "^$k=" "$O/.config")"; bad=1; } ;;
    esac
  done < "$f"
  return $bad
}

gki_config(){   # gki_config <root: ksun|sukisu|none>
  local frag=$O/frag; mkdir -p "$frag"
  sed -n '/^# BluedMC features/,$p' "$SRC/arch/arm64/configs/vendor/amethyst_GKI.config" > "$frag/bluedmc.config"
  [ -s "$frag/bluedmc.config" ] || die "BluedMC block not found in vendor/amethyst_GKI.config"
  cp "$HERE/gki.config" "$frag/gki.config"
  local frags=("$frag/bluedmc.config" "$frag/gki.config")
  case $1 in
    ksun) frags+=("$HERE/ksun.config") ;;
    sukisu) frags+=("$HERE/sukisu.config") ;;
    none) printf '# CONFIG_KSU is not set\n' > "$frag/noroot.config"; frags+=("$frag/noroot.config") ;;
  esac
  cp "$SRC/arch/arm64/configs/gki_defconfig" "$O/.config"
  kmake olddefconfig >/dev/null
  local f; for f in "${frags[@]}"; do merge_frag "$f"; done
  local bad=0; for f in "${frags[@]}"; do check_frag "$f" || bad=1; done
  [ $bad = 0 ] || die "config options were dropped (see above)"
}

rom_config(){
  local c; local list=(gki_defconfig vendor/pineapple_GKI.config vendor/amethyst_GKI.config vendor/amethyst_standalone.config)
  cp "$SRC/arch/arm64/configs/${list[0]}" "$O/.config"
  kmake olddefconfig >/dev/null
  for c in "${list[@]:1}"; do merge_frag "$SRC/arch/arm64/configs/$c"; done
}

# --------------------------------------------------------------------------- root
# drivers/kernelsu exists only while a rooted build runs (osource in drivers/Kconfig),
# so the ROM build and plain builds of this tree never pick it up.
KSU_DIR=$SRC/drivers/kernelsu
KSU_STAMP=$KSU_DIR/.bluedmc-stamp
ksu_cleanup(){ [ -f "$KSU_STAMP" ] && rm -rf "$KSU_DIR"; return 0; }
trap ksu_cleanup EXIT

fetch_tree(){   # fetch_tree <repo> <ref> <cache dir>   (shallow, pinned)
  local repo=$1 ref=$2 d=$3
  if [ ! -d "$d/.git" ] || ! git -C "$d" cat-file -e "$ref^{commit}" 2>/dev/null; then
    rm -rf "$d"; mkdir -p "$d"; git -C "$d" init -q
    git -C "$d" fetch -q --depth 1 "$repo" "$ref" || die "fetch $repo $ref"
    git -C "$d" update-ref refs/bluedmc/pin FETCH_HEAD
  fi
}

stage_root(){   # stage_root ksun|sukisu
  [ -e "$KSU_DIR" ] && { [ -f "$KSU_STAMP" ] || die "$KSU_DIR exists and was not made by this script; move it away"; rm -rf "$KSU_DIR"; }
  mkdir -p "$KSU_DIR"
  case $1 in
  ksun)
    local c=$OUT/.cache/ksun-$KSUN_REF; fetch_tree "$KSUN_REPO" "$KSUN_REF" "$c"
    git -C "$c" archive refs/bluedmc/pin kernel | tar -x -C "$KSU_DIR" --strip-components=1
    rm -f "$KSU_DIR/include/uapi"; mkdir -p "$KSU_DIR/include/uapi"     # upstream: symlink to ../../uapi
    git -C "$c" archive refs/bluedmc/pin uapi | tar -x -C "$KSU_DIR/include/uapi" --strip-components=1
    # Kbuild takes the version from git only when drivers/kernelsu is its own repo;
    # here it falls back to these, so pin them to the real release.
    sed -i "s/^KSU_VERSION_FALLBACK := .*/KSU_VERSION_FALLBACK := $KSUN_VERSION/; s/^KSU_VERSION_TAG_FALLBACK := .*/KSU_VERSION_TAG_FALLBACK := $KSUN_TAG/" "$KSU_DIR/Kbuild"
    grep -q "^KSU_VERSION_FALLBACK := $KSUN_VERSION$" "$KSU_DIR/Kbuild" || die "KernelSU-Next version not pinned"
    echo "KernelSU-Next $KSUN_TAG ($KSUN_VERSION, ${KSUN_REF:0:8})" > "$KSU_STAMP" ;;
  sukisu)
    local c=$OUT/.cache/sukisu-$SUKI_REF; fetch_tree "$SUKI_REPO" "$SUKI_REF" "$c"
    git -C "$c" archive refs/bluedmc/pin kernel | tar -x -C "$KSU_DIR" --strip-components=1
    # The Makefile asks git and the GitHub API for the version; use fixed values.
    python3 -I - "$KSU_DIR/Makefile" "$SUKI_VERSION" "$SUKI_TAG-${SUKI_REF:0:8}@builtin-new" <<'PY'
import sys
p, ver, full = sys.argv[1:]
s = open(p).read()
a = s.index("git_short_sha    =")
b = s.index("KSU_VERSION_FULL :=")
b = s.index("\n", b) + 1
s = s[:a] + "# BluedMC: fixed version (no git/GitHub API calls at build time)\nKSU_VERSION     := %s\nKSU_VERSION_FULL := %s\n" % (ver, full) + s[b:]
open(p, "w").write(s)
PY
    grep -q "^KSU_VERSION     := $SUKI_VERSION$" "$KSU_DIR/Makefile" || die "SukiSU version not pinned"
    ! grep -q 'CURL_BIN)' "$KSU_DIR/Makefile" || die "SukiSU Makefile still calls curl"
    echo "SukiSU Nova $SUKI_TAG ($SUKI_VERSION, ${SUKI_REF:0:8})" > "$KSU_STAMP" ;;
  esac
  grep -q 'SUSFS_VERSION "v2.4.0"' "$SRC/include/linux/susfs.h" || die "tree has no SUSFS v2.4.0 hooks"
  say "root: $(cat "$KSU_STAMP") + SUSFS v2.4.0"
}

# --------------------------------------------------------------------------- AFDO profile
afdo_note(){
  if [ "${NOAFDO:-0}" = 1 ]; then
    MAKEFLAGS_ARR+=(BLUEDMC_AFDO=none); echo "AutoFDO: off (NOAFDO=1)"
  elif [ -n "${BLUEDMC_AFDO:-}" ]; then
    [ -f "$BLUEDMC_AFDO" ] || die "BLUEDMC_AFDO=$BLUEDMC_AFDO not found"
    MAKEFLAGS_ARR+=(BLUEDMC_AFDO="$(realpath "$BLUEDMC_AFDO")")
    echo "AutoFDO: $BLUEDMC_AFDO $(sha256sum "$BLUEDMC_AFDO" | cut -c1-12)"
  elif [ -f "$SRC/bluedmc.afdo" ]; then
    echo "AutoFDO: bluedmc.afdo $(sha256sum "$SRC/bluedmc.afdo" | cut -c1-12)"
  else
    echo "AutoFDO: no profile in the tree"
  fi
}

# --------------------------------------------------------------------------- pack
pack(){   # pack <target> <root label>
  local t=$1 root=$2 rel A Z
  rel=$(cat "$O/include/config/kernel.release")
  A=$OUT/.cache/AnyKernel3; Z=$O/ak3
  if [ ! -d "$A/.git" ] || ! git -C "$A" cat-file -e "$AK3_REF^{commit}" 2>/dev/null; then
    rm -rf "$A"; git clone -q -b gki-2.0 "$AK3_REPO" "$A" || die "clone $AK3_REPO"
  fi
  rm -rf "$Z"; mkdir -p "$Z"
  git -C "$A" archive "$AK3_REF" | tar -x -C "$Z"
  rm -rf "$Z/.github" "$Z/README.md" "$Z/ramdisk" "$Z/patch" "$Z/modules" "$Z/banner"
  file -b "$Z/tools/busybox" | grep -q aarch64 || die "AnyKernel3 busybox is not arm64"
  sed "s|@REL@|$rel|g; s|@ROOT@|$root|g; s|@TARGET@|$t|g" "$HERE/anykernel.sh" > "$Z/anykernel.sh"
  cp "$O/arch/arm64/boot/Image" "$Z/Image"
  local zip=$OUT/dist/BluedMC-$rel-$t-$(date -u +%Y%m%d).zip
  [ -n "${BMC_VER:-}" ] && [ "$t" != rom ] && zip=$OUT/dist/BluedMC-${rel#*-BluedMC-}-amethyst-$(date -u +%Y%m%d).zip
  mkdir -p "$OUT/dist"; rm -f "$zip"
  (cd "$Z" && zip -qr9 "$zip" . -x '.git*')
  cp "$O/.config" "$OUT/dist/$(basename "$zip" .zip).config"
  (cd "$OUT/dist" && sha256sum "$(basename "$zip")" >> SHA256SUMS)
  say "zip: $zip"
}

store_afdo(){
  [ "${AFDO_STORE:-}" = none ] && return 0
  "$HERE/afdo.sh" add-build "$O" || echo "warning: could not store this build for AutoFDO"
}

# --------------------------------------------------------------------------- targets
build_gki(){   # build_gki <target> <ksun|sukisu|none> <suffix>
  local t=$1 root=$2
  O=$OUT/$t; mkdir -p "$O"
  say "$t: configure"
  [ "$root" != none ] && stage_root "$root"
  gki_config "$root"
  local lv=${LOCALVERSION:-$3}
  if [ -n "${BMC_VER:-}" ]; then   # release: fixed version string, no -g<sha>
    lv=-BluedMC-$BMC_VER${3#-BluedMC}
    "$SRC/scripts/config" --file "$O/.config" --disable LOCALVERSION_AUTO
    kmake olddefconfig >/dev/null
  fi
  afdo_note
  say "$t: build ($(basename "$CL"))"
  # Stock system_dlkm modules are signed with Google's GKI build key, which this
  # Image does not carry, so the kernel sees them as unsigned. With the protected-
  # exports list, an unsigned bluetooth.ko/cfg80211.ko/... may not export its own
  # symbols and fails to load. An empty list (as in every custom GKI kernel for
  # this phone) is passed for the GKI Image only; the tree and the ROM build keep it.
  kmake LOCALVERSION="$lv" ABI_PROTECTED_EXPORTS_FILE= Image
  say "$t: KMI gate (stock HyperOS 3 modules)"
  "$HERE/kmi_gate.sh" "$O/vmlinux.symvers" "$O/gate" "@$HERE/gate/stock-hyperos3" \
    || die "KMI gate FAILED: stock vendor modules would not load. Not packing. See $O/gate/mismatch.txt"
  store_afdo
  local label; case $root in ksun) label="KernelSU-Next $KSUN_TAG + SUSFS v2.4.0";; sukisu) label="SukiSU Nova $SUKI_TAG + SUSFS v2.4.0";; *) label="no root";; esac
  ksu_cleanup
  pack "$t" "$label"
}

build_rom(){
  local t=rom
  [ -n "${ROM_OBJ:-}" ] && [ -f "$ROM_OBJ/Module.symvers" ] || die "rom: set ROM_OBJ=<ROM out>/obj/KERNEL_OBJ (needs Module.symvers and certs/signing_key.pem)"
  [ -f "$ROM_OBJ/certs/signing_key.pem" ] || die "rom: $ROM_OBJ/certs/signing_key.pem missing"
  O=$OUT/$t; mkdir -p "$O/certs"
  say "rom: configure (ROM config list)"
  rom_config
  afdo_note
  # Same key as the ROM build, so its signed modules stay sig_ok (MODULE_SIG_PROTECT stays on).
  cp "$ROM_OBJ/certs/signing_key.pem" "$O/certs/signing_key.pem"
  [ -f "$ROM_OBJ/certs/signing_key.x509" ] && cp "$ROM_OBJ/certs/signing_key.x509" "$O/certs/"
  # The ROM kernel's release string (no git in the ROM's kernel copy, so usually
  # without -g<sha>); keep it identical so nothing keyed by uname -r changes.
  local want have; want=$(cat "$ROM_OBJ/include/config/kernel.release")
  kmake LOCALVERSION= include/config/kernel.release >/dev/null
  have=$(cat "$O/include/config/kernel.release")
  if [ "$have" != "$want" ]; then
    "$SRC/scripts/config" --file "$O/.config" --disable LOCALVERSION_AUTO
    kmake olddefconfig >/dev/null; kmake LOCALVERSION= include/config/kernel.release >/dev/null
    have=$(cat "$O/include/config/kernel.release")
  fi
  [ "$have" = "$want" ] || die "rom: release $have differs from the ROM's $want"
  say "rom: build $have"
  kmake LOCALVERSION= Image
  say "rom: KMI gate (ROM build $ROM_OBJ)"
  # Every vmlinux export the ROM's modules could import must be unchanged.
  python3 -I - "$ROM_OBJ/Module.symvers" "$O/vmlinux.symvers" <<'PY' || die "rom: CRCs differ from the ROM build; flash a full ROM instead"
import sys
def load(p):
    d = {}
    for l in open(p):
        f = l.rstrip("\n").split("\t")
        if len(f) >= 3: d[f[1]] = (f[0], f[2])
    return d
old, new = load(sys.argv[1]), load(sys.argv[2])
bad = [s for s, (c, o) in old.items() if o == "vmlinux" and (s not in new or new[s][0] != c)]
for s in bad[:30]: print("  %s: ROM %s, new %s" % (s, old[s][0], new.get(s, ("missing",))[0]))
print("vmlinux exports: %d in ROM, %d changed or missing" % (sum(1 for v in old.values() if v[1] == "vmlinux"), len(bad)))
sys.exit(1 if bad else 0)
PY
  store_afdo
  pack rom "no root"
}

targets=("$@"); [ "${targets[0]}" = all ] && targets=(gki gki-sukisu)
for t in "${targets[@]}"; do
  case $t in
    gki)        build_gki gki ksun -BluedMC ;;
    gki-sukisu) build_gki gki-sukisu sukisu -BluedMC-SukiSU ;;
    gki-noroot) build_gki gki-noroot none -BluedMC-noroot ;;
    rom)        build_rom ;;
    *) usage ;;
  esac
done
