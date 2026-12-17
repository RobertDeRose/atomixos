# Adding Board Support

AtomixOS supports boards one at a time. Each board gets its own hardware module, bootloader, flake outputs, build
choices, evaluation test, and guide; the image layout, update flow, and provisioning stay the same on every board. The
Radxa CM3 IO board is a complete worked example: `modules/hardware-cm3.nix`, `nix/uboot-cm3.nix`,
`nix/tests/cm3-board.nix`, and the [Radxa CM3 IO Board](../cm3.md) guide.

Below, `<board>` is the board's short name, such as `rock64` or `cm3`. It names the flake outputs, the build
artifacts, and the `.gcroots/<board>/` directory.

## 1. Name the board

Add `<board>` to the space-separated line in `scripts/boards.txt`. This supplies the physical board
names for `atomixos.board` in `modules/base.nix` and the shared Bash validator in `scripts/boards.sh`. The
option selects the board's U-Boot environment
tools and names its RAUC bundle, image, and other artifacts.

## 2. Write the hardware module

Create `modules/hardware-<board>.nix` and set `atomixos.board = "<board>";`. For a Rockchip SoC, import
`./hardware-rockchip.nix`, which supplies what the Rockchip boards share:

- no NixOS-managed bootloader, because U-Boot boots the slots;
- a `noauto` `/boot` that stays unmounted at runtime, so RAUC can write boot slot A while slot B runs;
- systemd-repart without discard, so it never trims the SPL and U-Boot area before the first partition;
- the Realtek USB NIC firmware, the `boot_to_ums` helper, and the serial console on `ttyS2`;
- the `_RUT_OH_` serial root recovery.

A board on another SoC family must provide the equivalents itself.

The module then sets the board-specific parts:

| Concern            | What to set                                                                                       |
|--------------------|---------------------------------------------------------------------------------------------------|
| Kernel             | Use the Rockchip package and add board-specific `boot.kernelPatches`                              |
| Device tree        | `hardware.deviceTree.name`, plus any overlays the board needs                                     |
| Initrd             | `boot.initrd.availableKernelModules` for the storage host controller and `squashfs`               |
| Storage            | `boot.initrd.systemd.repart.device`. Rockchip derives mounts and slots from this disk.            |
| U-Boot environment | `environment.etc."fw_env.config"`, matching U-Boot's environment offset, size, and redundant copy |
| RAUC               | `atomixos.rauc.compatible`, unique to the board                                                   |
| WAN port           | `atomixos.network.wanLinkMatch`, usually the onboard NIC's platform `Path`                        |
| Watchdog           | a udev rule that links the SoC watchdog to `/dev/watchdog-internal`                               |

Select `atomixos.role` (`gateway` by default). Declare required units in the modules that own them
using [verification options](../code-reference/modules.md#os-verificationnix). Enable `onFirstBoot`
for kiosks and test confirmation without a LAN adapter. Verify removable media
by controller and card type before repartitioning. Keep the environment outside both update slots and
ensure PREBOOT and the boot script expose the same AtomixOS disk.

Use fixed device paths with explicit aliases instead of partition labels because every AtomixOS image
has the same GPT labels. A label could resolve to an SD card or USB stick.
The partition layout itself comes from `nix/partition-layout.nix` and is the same on
every board; [Partition Layout](../architecture/partition-layout.md) explains it. [Network
Topology](../architecture/network-topology.md#nic-naming) explains how `wanLinkMatch` names the WAN port `wan`.

## 3. Build the bootloader

Add `nix/uboot-<board>.nix`. The U-Boot build must keep the features the update and recovery flows rely on:

- the RAUC A/B boot method and a persistent environment, in the place `fw_env.config` names;
- `bootcmd` ending in `reset`, so a failed load counts as a failed boot attempt;
- USB mass storage (`CONFIG_CMD_USB_MASS_STORAGE`) and its USB gadget driver, for `START_UMS` recovery;
- `import ./uboot-common.nix { mmc = 0; }` with the U-Boot MMC index of the system disk.

For a redundant MMC environment, use `nix/uboot-mmc.nix` for both U-Boot settings (including
`PREBOOT`) and Linux `fw_env.config`. For SPI, see `nix/uboot.nix`.

## 4. Wire it into the flake

Add a `boards.<board>` entry to `flake.nix`. The flake derives `nixosConfigurations.<board>`
and the package set from this entry.

- Set `modules` to the hardware and role modules. `mkSystem` adds the common modules.
- Set `uboot` to the bootloader package. For a separate boot chain, set `imageBootloader = null`
  and expose the standalone wrapper through `extraPackages` outside the board package's `result/` links.
- Set `bootScript.bootargsBase`, `recoveryButtonPin` (empty to disable) and `ramdiskAddr` (empty
  for U-Boot's default). If firmware reserves memory, supply `loadLimits` with the kernel address,
  reserved device tree node and RAM limit.

`mkBoardPackages` then builds `.#<board>` and each artifact on its own, such as `.#<board>.image` and
`.#<board>.rauc-bundle`.

## 5. Add it to the build tasks

The build tasks use the shared board list. Check the target disk rules in `.mise/tasks/flash/_default`.
For a different storage layout, add explicit device checks and refusal cases in `nix/tests/flash-task.sh`
before enabling writes.

## 6. Test it

Add `nix/tests/<board>-board.nix`, an evaluation check like `nix/tests/cm3-board.nix`. It should assert the board name,
device tree, RAUC compatible, repart device, `wan` link match, and that `fw_env.config` agrees with the U-Boot
environment settings. Register it in both check sets in `flake.nix`, then run:

```sh
nix build .#checks.aarch64-linux.<board>-board
mise run build --board <board>
```

Then flash a board and work through [Hardware Testing](../hardware-testing.md), including an update, a rollback, and USB
mass storage recovery.

## 7. Document it

- Write a board guide like the [Radxa CM3 IO Board](../cm3.md) page: building, first boot, ports, and serial pins.
  Register it in `docs/sidebars.ts`.
- Add the board to the supported-hardware table on the introduction page (`docs/src/README.mdx`), to
  [Flake Outputs](../reference/flake-outputs.md), and to the boards table on the product page (`product/index.html`).
