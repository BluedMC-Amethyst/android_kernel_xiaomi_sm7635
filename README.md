# BluedMC AutoFDO recorder (KernelSU module)

Records kernel CPU samples (`cpu-cycles:k`, kernel addresses only, no app data) on
amethyst for the BluedMC AutoFDO profile. Works on any kernel from the amethyst
kernel tree: the GKI AnyKernel3 zips on HyperOS and the full-OSS ROM kernel.

- `module/` is the module itself (WebUI: start/stop, My usage or Automated, list,
  delete, pack to Download/bluedmc-afdo-*.tar.gz).
- `module/afdo_record.sh` also works by hand:
  `adb push module/afdo_record.sh /data/local/tmp/ && adb shell 'su -c "sh /data/local/tmp/afdo_record.sh 900"'`
- `./make_module.sh [out.zip]` builds the flashable zip.

Turning recordings into a profile happens on the PC, in the kernel branch:
`scripts/bluedmc/afdo.sh add-rec <pulled dir or .tar.gz>` then `afdo.sh merge`
(see scripts/bluedmc/README.md there). `afdo.sh module` builds this zip straight
from this branch.
