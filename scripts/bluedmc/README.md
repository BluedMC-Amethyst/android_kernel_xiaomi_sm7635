# BluedMC builds from this tree

One kernel tree, three kinds of output:

| Output | For | How |
|---|---|---|
| Full-OSS ROM kernel (Image, DTB/DTBO, every module) | our LineageOS ROM | the ROM build (`TARGET_KERNEL_CONFIG`), unchanged |
| GKI AnyKernel3 zip, KernelSU-Next + SUSFS | HyperOS, and AOSP ROMs that use the stock vendor modules | `scripts/bluedmc/build.sh gki` |
| GKI AnyKernel3 zip, SukiSU Nova + SUSFS | same | `scripts/bluedmc/build.sh gki-sukisu` |
| ROM AnyKernel3 zip (Image only) | our ROM, to update just the kernel | `ROM_OBJ=… scripts/bluedmc/build.sh rom` |

The AutoFDO profile (`bluedmc.afdo` at the tree root) is shared by all of them. Recordings made on any of these kernels can be merged into it.

## GKI zips (`gki`, `gki-sukisu`, `gki-noroot`)
- Config: `gki_defconfig`, then the BluedMC block at the end of `vendor/amethyst_GKI.config` (the same feature set the ROM gets), then `gki.config`, then `ksun.config` or `sukisu.config`. Every requested option has to survive `olddefconfig`, or the build stops. Options don't get silently dropped.
- Root: KernelSU-Next (pershoot dev-susfs, v3.4.2) or SukiSU Nova (builtin-new, v3.0.0), both pinned, fetched into `drivers/kernelsu` for the build and removed afterwards. Without that directory, `drivers/Kconfig` sources `Kconfig.noroot` (no options). The ROM build therefore never gets root.
  The SUSFS v2.4.0 kernel hooks (susfs4ksu `gki-android14-6.1` f76b81f) are committed in the tree. Every hook is under `CONFIG_KSU_SUSFS*`, so with root off they compile out.
- KMI gate: every symbol that the stock HyperOS 3 modules (vendor_boot, vendor_dlkm, system_dlkm, 715 modules) import must exist in the new `vmlinux.symvers` with the same CRC. `gate/stock-hyperos3` holds only symbol names, CRCs and module names, no vendor code. A failed gate means no zip.
- Protected exports: the stock system_dlkm modules are signed with Google's GKI key, which this Image doesn't carry. Without an empty protected-exports list, `bluetooth.ko`, `cfg80211.ko` and the others couldn't export their own symbols on HyperOS. The GKI build passes `ABI_PROTECTED_EXPORTS_FILE=` on the make command line (as every custom GKI kernel for this phone does). The tree and the ROM build keep the list.
- The zip only replaces the kernel in `boot` (AnyKernel3, WildKernels gki-2.0 fork with arm64 tools). ramdisk, init_boot, vendor_boot, dtbo and system_dlkm stay as they are.

## ROM zip (`rom`)
For people already on our ROM who only want a newer kernel. Needs `ROM_OBJ=<ROM out>/obj/KERNEL_OBJ` from the ROM build whose modules are on the phone:
- That build's module signing key is reused, so the ROM's signed modules keep loading with `MODULE_SIG_PROTECT` intact.
- The release string has to match the ROM's (`uname -r`).
- Every vmlinux export in the ROM's `Module.symvers` must have the same CRC, or no zip is made. In that case, flash a full ROM.

## Environment
- `OUT` is the build root (default `out/bluedmc`).
- `CLANG` is the clang directory. The default is `clang-$(cat scripts/amethyst-clang-version)`, searched under `~/toolchains`, the AmethystGKI workspace, and `~/AndroidBuilds/*/prebuilts`.
- `KBT` is only needed when the host has no libelf headers.
- `NOAFDO=1` builds without the profile; `BLUEDMC_AFDO=<file>` builds with another profile.

## AutoFDO
amethyst has no ETM/SPE, so profiles are made from plain `cpu-cycles:k` samples. `afdo/afdo_convert.py` maps each sample to a function, source line and inline chain (with idle samples dropped and a 99.9th-percentile clamp for IRQs-off skid).

The phone side (KernelSU recorder module with WebUI, `afdo_record.sh`, `afdo_workload.sh`) lives on the `afdo-module` branch of this repo. This directory keeps only the PC side.

A recording is only useful together with the `vmlinux` of the kernel it ran on. `afdo.sh` keeps both in one store, outside git: `~/.local/share/bluedmc-afdo`, or set `AFDO_STORE`.

```
scripts/bluedmc/afdo.sh module                     # KernelSU recorder module (WebUI), from the afdo-module branch
# record on the phone (WebUI: start/stop, "pack" saves Download/bluedmc-afdo-*.tar.gz), then on the PC:
adb pull /sdcard/bluedmc-afdo
scripts/bluedmc/afdo.sh add-rec bluedmc-afdo       # or the .tar.gz
scripts/bluedmc/afdo.sh list                       # each recording and whether its build is stored
scripts/bluedmc/afdo.sh merge                      # -> bluedmc.afdo (commit it)
```

- `build.sh` stores each of its builds automatically.
- For a ROM kernel, store it once after the ROM build: `scripts/bluedmc/afdo.sh add-build <ROM out>/obj/KERNEL_OBJ`. The ROM config keeps full DWARF, which the converter needs. `scripts/amethyst-los-kernel-build.sh` does this after its kernel stage.
- Recordings from HyperOS (GKI zip) and from the ROM merge into one profile. The profile is keyed by function and source line, which both builds share. Code that only one of them has just gets no samples from the other.
- Weights: each recording counts by its sample rate (4 kHz short runs and 1 kHz long runs come out equal per second). `WEIGHT_<folder>=N` overrides one recording.
- `afdo.sh prune` deletes stored builds that no recording was made on.

A stale profile only matches less code. It never makes the kernel incorrect, and the gate still checks every build.
