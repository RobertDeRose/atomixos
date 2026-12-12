# DP105F firmware blobs

Keep the frame's proprietary files in this ignored directory. Use your own verified backup.
Do not add these files to Git. A Git flake omits ignored files, including during impure evaluation.
The [frame build commands](../../docs/src/dp105f.md) select individual inputs through
`scripts/nix-with-build-config.sh`. Nix stores the selected files and may send them to the configured
builder. Use a trusted builder and keep these outputs out of public caches.

- `mise run build --board dp105f` requires both RK915 files. It includes the Silead file when present.
  Without it, touch is unavailable. The microSD build never consumes `boot.img`.
- `mise run build:chainload` uses only `boot.img` from this directory. Verify it is the original
  Android v0 image with a Rockchip resource payload from this unit. Preserve the original off-device.

| File                  | Installed as                                  | Source                                       |
|-----------------------|-----------------------------------------------|----------------------------------------------|
| `gsl3676-frame156.fw` | `lib/firmware/silead/gsl3676-frame156.fw`     | Extracted from the stock kernel (below)      |
| `rk915_fw.bin`        | `lib/firmware/rockchip/rk915_fw.bin`          | Stock `/vendor/etc/firmware/rk915_fw.bin`    |
| `rk915_patch.bin`     | `lib/firmware/rockchip/rk915_patch.bin`       | Stock `/vendor/etc/firmware/rk915_patch.bin` |
| `boot.img`            | build input only (`nix/chainload-dp105f.nix`) | Stock `boot` partition image                 |

The RK915 pair is a straight copy out of the stock firmware (read-only
`adb pull` of `/vendor/etc/firmware/` on a rooted unit, or from a stock
firmware backup). The driver requests both files under `rockchip/`.

The chain-load package reuses the `boot.img` resource image (the stock device tree and boot logos the stock U-Boot
needs) verbatim when wrapping the mainline U-Boot, and the same file is
the restore image for the stock boot partition.

## Extracting the GSL3676 touch firmware

The mainline `silead` driver loads the touch controller's firmware and
config as one file of `{u32 register, u32 value}` records. That data
ships inside the stock kernel image: the stock `gslX680` driver keeps a
table of `0x60`-byte entries

```c
struct {
    char name[64];          // e.g. "Kingvina_FG1509_2_GSL3676_1920x1080"
    const u32 *fw;          // register/value records
    u32 fw_len;             // record count
    const u32 *config;
    u32 config_len;
};
```

and the firmware file is the `fw` array verbatim. The
framarchy project used exactly this method on the FRAME157: find the
panel's name string in the decompressed kernel image, read the entry
after it, and dump `fw_len * 8` bytes at the `fw` pointer (kernel
virtual addresses map to image offsets via the image's link base, which
the ARM64 header and the pointer values themselves pin down).

For the FRAME156's stock kernel the name string and entry are present
(`Kingvina_FG1509_2_GSL3676_1920x1080`, with plausible lengths of 4851
firmware records and 512 config values), but the `fw` pointer does not
lead directly to the record array as it does on the FRAME157 build —
this unit's driver build stores the data behind a further indirection
that has not been decoded yet. Until it is, `gsl3676-frame156.fw`
cannot be produced from this unit's kernel by the documented method
alone; the alternatives are decoding that indirection or taking the
same panel's table from the Rockchip 4.4 BSP `gslX680` driver sources,
which ship per-panel firmware tables for this controller family. Verify a blob from another
unit or BSP against the actual panel before use.
