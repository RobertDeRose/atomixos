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
| `gsl3676-frame156.fw` | `lib/firmware/silead/gsl3676-frame156.fw`     | Verified matching-panel BSP table (optional) |
| `rk915_fw.bin`        | `lib/firmware/rockchip/rk915_fw.bin`          | Stock `/vendor/etc/firmware/rk915_fw.bin`    |
| `rk915_patch.bin`     | `lib/firmware/rockchip/rk915_patch.bin`       | Stock `/vendor/etc/firmware/rk915_patch.bin` |
| `boot.img`            | build input only (`nix/chainload-dp105f.nix`) | Stock `boot` partition image                 |

The RK915 pair is a straight copy out of the stock firmware (read-only
`adb pull` of `/vendor/etc/firmware/` on a rooted unit, or from a stock
firmware backup). The driver requests both files under `rockchip/`.

The chain-load package reuses the `boot.img` resource image (the stock device tree and boot logos the stock U-Boot
needs) verbatim when wrapping the mainline U-Boot, and the same file is
the restore image for the stock boot partition.

## GSL3676 touch firmware

Use a firmware table verified for the FRAME156 panel (`Kingvina_FG1509_2_GSL3676_1920x1080`).
The Silead driver expects a sequence of little-endian `u32` register and `u32` value pairs, eight bytes
per record, without a header or the driver's separate configuration array. A panel name in the stock
kernel does not identify the table location. Do not substitute a FRAME157 blob based on controller
or resolution alone. Omit the file if you cannot verify the panel match.
