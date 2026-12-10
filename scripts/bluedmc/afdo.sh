#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# BluedMC AutoFDO: one store of builds + recordings, one merged profile for every
# kernel built from this tree (GKI AnyKernel3 zips and the full-OSS ROM kernel).
#
# usage: scripts/bluedmc/afdo.sh <command>
#   add-build <dir>...    keep a kernel's vmlinux + System.map so recordings made on it
#                         can be used: a kbuild O= dir (out/bluedmc/gki, the ROM's
#                         out/target/product/amethyst/obj/KERNEL_OBJ, ...) or a Kleaf
#                         dist dir. build.sh does this for its own builds.
#   add-rec <path>...     import phone recordings: /sdcard/bluedmc-afdo pulled with adb,
#                         one session folder, or the WebUI's bluedmc-afdo-*.tar.gz
#   list                  recordings and the build each one was made on
#   merge [out.afdo]      convert every recording against its build and merge them
#                         (default out: <tree>/bluedmc.afdo, the profile builds use)
#   prune                 drop stored builds that no recording was made on
#   module [out.zip]      build the KernelSU recorder module (WebUI) from the
#                         afdo-module branch, where the phone-side scripts live
#
# A recording only needs the vmlinux of the kernel it ran on, so a profile mixes
# recordings from HyperOS (GKI zip) and the ROM freely. Samples are mapped to
# function + source line, which carry over between the two builds of this tree.
#
# env: AFDO_STORE=<dir>  (default ~/.local/share/bluedmc-afdo)
#      CLANG=<dir>       clang with llvm-profdata/llvm-symbolizer (default: as build.sh)
#      WEIGHT_<folder>=N weight of one recording (default: by its sample rate)
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SRC=$(cd "$HERE/../.." && pwd)
STORE=${AFDO_STORE:-$HOME/.local/share/bluedmc-afdo}
[ "$STORE" = none ] && { echo "AFDO_STORE=none"; exit 0; }
B=$STORE/builds R=$STORE/recordings
mkdir -p "$B" "$R"

die(){ echo "afdo: $*" >&2; exit 1; }

llvm_bin(){
  local v c; v=$(tr -d ' \n' < "$SRC/scripts/amethyst-clang-version")
  for c in "${CLANG:-}" "$HOME/toolchains/clang-$v" "$HOME/AmethystGKI/ws138/prebuilts/clang/host/linux-x86/clang-$v" \
           "$HOME"/AndroidBuilds/*/prebuilts/clang/{host,kernel}/linux-x86/clang-"$v"; do
    [ -n "$c" ] && [ -x "$c/bin/llvm-profdata" ] && { echo "$c/bin"; return; }
  done
  die "llvm-profdata from clang-$v not found; set CLANG=<dir>"
}

release_of(){   # release_of <dir>
  local d=$1 img
  if [ -f "$d/include/config/kernel.release" ]; then cat "$d/include/config/kernel.release"; return; fi
  for img in "$d/Image" "$d/arch/arm64/boot/Image"; do
    [ -f "$img" ] || continue
    { strings "$img" | grep -m1 '^Linux version [0-9]' | cut -d' ' -f3; } || true
    return
  done
}

add_build(){
  local d rel id dst
  for d in "$@"; do
    d=${d%/}
    [ -f "$d/vmlinux" ] && [ -f "$d/System.map" ] || { echo "skip $d: needs vmlinux and System.map"; continue; }
    rel=$(release_of "$d"); [ -n "$rel" ] || { echo "skip $d: kernel release unknown"; continue; }
    id=$(readelf -n "$d/vmlinux" 2>/dev/null | sed -n 's/.*Build ID: \([0-9a-f]*\).*/\1/p' | head -1)
    [ -n "$id" ] || id=$(sha256sum "$d/System.map" | cut -c1-40)
    dst=$B/$rel-${id:0:12}
    if [ -f "$dst/vmlinux" ]; then echo "have $rel (${id:0:12})"; continue; fi
    mkdir -p "$dst.tmp"
    cp --reflink=auto "$d/vmlinux" "$d/System.map" "$dst.tmp/"
    echo "$rel" > "$dst.tmp/release"; echo "$d" > "$dst.tmp/source"
    mv "$dst.tmp" "$dst"
    echo "stored $rel (${id:0:12}) from $d"
  done
}

add_rec(){
  local a t
  for a in "$@"; do
    if [ -f "$a" ]; then
      t=$(mktemp -d); tar -xf "$a" -C "$t" || die "cannot unpack $a"
      import_dir "$t"; rm -rf "$t"
    elif [ -d "$a" ]; then import_dir "$a"
    else echo "skip $a: not found"; fi
  done
}
import_dir(){   # every folder below $1 that holds a finished recording
  local r name
  while IFS= read -r r; do
    r=$(dirname "$r")
    [ -f "$r/uname.txt" ] && [ -f "$r/kallsyms_text.txt" ] || { echo "skip $r: incomplete"; continue; }
    name=$(basename "$r")
    [[ $name =~ ^[0-9]{8}-[0-9]{6}$ ]] || name=loose-$(sha256sum "$r/report_vaddr.txt" | cut -c1-12)
    if [ -d "$R/$name" ]; then
      cmp -s "$r/report_vaddr.txt" "$R/$name/report_vaddr.txt" && { echo "have $name"; continue; }
      name=$name-$(sha256sum "$r/report_vaddr.txt" | cut -c1-8)
      [ -d "$R/$name" ] && { echo "have $name"; continue; }
    fi
    cp -r "$r" "$R/$name"; echo "added $name ($(tr -d '\r\n' < "$r/uname.txt"))"
  done < <(find "$1" -name report_vaddr.txt | sort)
}

# match <recording>...: prints "<recording>\t<build dir or ->"
match(){ python3 -I - "$B" "$@" <<'PY'
import os, sys
store, recs = sys.argv[1], sys.argv[2:]
builds = []
for b in sorted(os.listdir(store)):
    p = os.path.join(store, b)
    if os.path.isfile(os.path.join(p, "vmlinux")) and os.path.isfile(os.path.join(p, "release")):
        builds.append((p, open(os.path.join(p, "release")).read().strip()))
maps = {}
def sysmap(p):
    if p not in maps:
        m = {}
        for l in open(os.path.join(p, "System.map")):
            f = l.split()
            if len(f) >= 3 and f[2] not in m: m[f[2]] = int(f[0], 16)
        maps[p] = m
    return maps[p]
for r in recs:
    rel = open(os.path.join(r, "uname.txt")).read().strip()
    ks = {}
    for l in open(os.path.join(r, "kallsyms_text.txt")):
        f = l.split()
        if len(f) >= 3: ks.setdefault(f[2], int(f[0], 16))
    if "_text" not in ks:
        print("%s\t-" % r); continue
    want = {k: v - ks["_text"] for k, v in ks.items()}
    hit = "-"
    for p, brel in builds:
        if brel != rel: continue
        have = sysmap(p)
        if "_text" in have and all(k in have and have[k] - have["_text"] == v for k, v in want.items()):
            hit = p; break
    print("%s\t%s" % (r, hit))
PY
}

recordings(){ find "$R" -mindepth 2 -maxdepth 2 -name report_vaddr.txt -printf '%h\n' | sort; }

cmd_list(){
  local r b n=0 ok=0
  while IFS=$'\t' read -r r b; do
    n=$((n+1)); [ "$b" = - ] || ok=$((ok+1))
    printf '%-24s %-48s %s\n' "$(basename "$r")" "$(tr -d '\r\n' < "$r/uname.txt")" "$([ "$b" = - ] && echo 'NO BUILD (add-build its vmlinux)' || echo "$(cat "$r/session.txt" 2>/dev/null || echo manual)")"
  done < <(mapfile -t a < <(recordings); [ ${#a[@]} -gt 0 ] && match "${a[@]}")
  echo "$n recording(s), $ok usable; $(ls "$B" | wc -l) build(s) in $STORE ($(du -sh "$STORE" | cut -f1))"
}

cmd_merge(){
  local out=${1:-$SRC/bluedmc.afdo} L W r b sess f wv wgt n=0 inputs=()
  L=$(llvm_bin); W=$(mktemp -d); trap 'rm -rf "$W"' RETURN
  mapfile -t a < <(recordings); [ ${#a[@]} -gt 0 ] || die "no recordings in $R (add-rec first)"
  while IFS=$'\t' read -r r b; do
    [ "$b" = - ] && { echo "skip $(basename "$r"): no stored build of $(tr -d '\r\n' < "$r/uname.txt")"; continue; }
    sess=$(cat "$r/session.txt" 2>/dev/null || echo "manual f=4000")
    f=$(echo "$sess" | sed -n 's/.* f=\([0-9]*\).*/\1/p'); f=${f:-4000}
    wv="WEIGHT_$(basename "$r" | tr -c 'A-Za-z0-9\n' _)"
    wgt=${!wv:-$(( 4000 / f ))}; [ "$wgt" -lt 1 ] && wgt=1
    n=$((n+1)); echo "== [$n] $(basename "$r"): $(tr -d '\r\n' < "$r/uname.txt") ($sess), weight $wgt"
    python3 -I "$HERE/afdo/afdo_convert.py" --vmlinux "$b/vmlinux" --sysmap "$b/System.map" \
      --report "$r/report_vaddr.txt" --kallsyms "$r/kallsyms_text.txt" \
      --symbolizer "$L/llvm-symbolizer" --profdata "$L/llvm-profdata" --out "$W/p$n.afdo" \
      | grep -E '^(samples|dropped|functions)' || true
    inputs+=("--weighted-input=$wgt,$W/p$n.afdo")
  done < <(match "${a[@]}")
  [ $n -gt 0 ] || die "no usable recordings"
  "$L/llvm-profdata" merge --sample --extbinary "${inputs[@]}" -o "$W/merged.afdo"
  mv "$W/merged.afdo" "$out"
  echo "merged $n recording(s) -> $out ($(sha256sum "$out" | cut -c1-12))"
}

cmd_prune(){
  local used b
  mapfile -t a < <(recordings)
  used=$([ ${#a[@]} -gt 0 ] && match "${a[@]}" | cut -f2 | sort -u)
  for b in "$B"/*/; do
    b=${b%/}; grep -qxF "$b" <<<"$used" && continue
    echo "drop $(basename "$b")"; rm -rf "$b"
  done
}

cmd_module(){   # the recorder module lives on its own branch (afdo-module)
  local br=${AFDO_MODULE_BRANCH:-afdo-module} ref OUTZ S V
  for ref in "$br" "origin/$br"; do git -C "$SRC" rev-parse -q --verify "$ref^{commit}" >/dev/null && break; ref=; done
  [ -n "$ref" ] || die "branch $br not found (git fetch origin $br)"
  S=$(mktemp -d); git -C "$SRC" archive "$ref" module | tar -x -C "$S"
  V=$(sed -n 's/^version=//p' "$S/module/module.prop")
  OUTZ=$(realpath -m "${1:-$SRC/out/bluedmc/dist/BluedMC-AutoFDO-module-$V.zip}")
  mkdir -p "$(dirname "$OUTZ")"; rm -f "$OUTZ"
  (cd "$S/module" && zip -qr9 "$OUTZ" .)
  rm -rf "$S"; echo "$OUTZ ($ref)"
}

c=${1:-}; [ $# -gt 0 ] && shift
case $c in
  add-build) [ $# -gt 0 ] || die "add-build <dir>..."; add_build "$@" ;;
  add-rec)   [ $# -gt 0 ] || die "add-rec <path>..."; add_rec "$@" ;;
  list)      cmd_list ;;
  merge)     cmd_merge "$@" ;;
  prune)     cmd_prune ;;
  module)    cmd_module "$@" ;;
  *) sed -n '3,26p' "$0"; exit 2 ;;
esac
