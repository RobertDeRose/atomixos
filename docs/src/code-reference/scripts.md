# Scripts

Scripts in `scripts/` and `.mise/tasks/` implement the build templates, runtime services, and developer tasks.

## Build Scripts

These templates run inside Nix derivations. Nix substitutes `@name@` placeholders at build time.

### build-squashfs.sh

Builds the squashfs rootfs from a NixOS closure. Called by `nix/squashfs.nix`.

| Input             | Description                                |
|-------------------|--------------------------------------------|
| `@systemClosure@` | Path to `system.build.toplevel`            |
| `@closureInfo@`   | Closure info (contains `store-paths` file) |
| `@maxSize@`       | Maximum image size in bytes                |

Copies the store paths into a pseudo-root, adds init symlinks and mount-point directories, runs `mksquashfs` with zstd
level 19, and fails if the image exceeds `@maxSize@`.

### build-rauc-bundle.sh

Builds the signed RAUC bundle. Called by `nix/rauc-bundle.nix`.

| Input                            | Description                            |
|----------------------------------|----------------------------------------|
| `@bootPartition@`                | Shared boot-slot filesystem derivation |
| `@squashfs@`                     | Squashfs image directory               |
| `@signingCert@` / `@signingKey@` | RAUC signing credentials               |
| `@version@`                      | Bundle version string                  |
| `@compatible@`                   | The board's RAUC compatible string     |
| `@board@`                        | Board name used for the bundle file    |

Copies `boot.vfat` and `rootfs.squashfs`, writes `manifest.raucm`, and signs with `rauc bundle`.

### build-image.sh

Assembles the flashable disk image. Called by `nix/image.nix`.

| Input               | Description                        |
|---------------------|------------------------------------|
| `@bootPartition@`   | Shared boot-slot filesystem        |
| `@squashfs@`        | Squashfs image                     |
| `@imageBootloader@` | U-Boot package or empty for DP105F |
| `@imageName@`       | Output filename                    |

Creates a sparse image with the shared GPT layout, `boot.vfat` in `boot-a` and squashfs in `rootfs-a`.
Gateways also receive `idbloader.img` at sector 64 and `u-boot.itb` at sector 16384. The DP105F leaves
both offsets empty. Initrd `systemd-repart` creates slot B and `/data` on first boot.

### build-chainload-img.py

For [DP105F](../dp105f.md), `nix/chainload-dp105f.nix` packages the mainline U-Boot binary as the kernel
in an Android v0 boot image. The packer extends the arm64 `image_size` in a copy to cover appended
relocations, rounded up to 4 KiB, before calculating the image ID. It validates the stock header and resource
bounds, preserves the stock resources and rejects output that cannot fit the original partition.
Use only with the stock `boot` partition.

### boot.cmd

U-Boot boot script source, compiled to `boot.scr` by `nix/boot-script.nix`. It runs after the RAUC bootmeth has
selected a slot and decremented its tries. A `START_UMS=1` request is normally handled earlier, by U-Boot's `PREBOOT`
(`nix/uboot-start-ums.nix`); the script handles it too for boards whose U-Boot or saved environment predates that
`PREBOOT`, because RAUC bundles update `boot.scr` but never U-Boot.

1. Echo `AtomixOS build: <buildId>` on the serial console.
2. Default `devnum` to `0` when U-Boot did not set it.
3. If `START_UMS=1`, clear it, save the environment, and run `ums` so the OTG port exposes gateway eMMC or frame microSD.
4. On Rock64 only, if the reset button (Linux `gpiochip3` line 4, U-Boot GPIO `100`) is held for 5 seconds, run `ums`.
   CM3 and DP105F leave the recovery pin empty.
5. Rock64 sets `ramdisk_addr_r=0x08000000` to clear the relocated kernel. DP105F uses `0x0a800000` to
   clear reserved firmware RAM. CM3 keeps the U-Boot default.
6. Read the RAUC bootmeth variables for the selected boot and root partitions, then set `rauc.slot` and
   `atomixos.lowerdev`.
7. Load `Image`, the board's DTB, and `initrd` from the boot partition. If any load fails, print the first failing file
   and `reset`, so the decremented try counter falls back instead of booting a stale initrd.
8. Set the kernel command line (NixOS `boot.kernelParams`, the board's base arguments, and `root=fstab`) and `booti`.
   If `booti` returns, `reset`.

Console: `console=ttyS2,1500000` (UART2 on all Rockchip boards).

## Runtime Scripts

These scripts run on the device, started by the systemd units in [NixOS Modules](modules.md).

### first-boot.sh

`first-boot.service` owns initial activation and confirmation. See [first-boot exceptions](../architecture/update-rollback.md#first-boot-exception).

1. Exit if `/data/.completed_first_boot` exists.
2. Reuse a valid saved configuration or try boot A (fresh flash or `ATOMIXOS_RETRY_BOOT_SEED=1`),
   labeled USB storage, then the bootstrap console. Mount boot A read-only for seed discovery.
3. Import a selected seed with promotion pending. For every source, apply users, synchronize Quadlets
   and check required services. Complete the seed promotion and validate the saved configuration.
4. With RAUC enabled, run `ATOMIXOS_FIRST_BOOT_VERIFY --no-commit` if configured, initialize any
   missing boot environment and mark the current slot good.
5. Write a timestamp to `/data/.completed_first_boot`.

### import-boot-seed.sh

`nix/boot-seed.nix` runs `import-boot-seed.sh <target> <group> required|optional` once per
[frame setting](../dp105f.md#configure-wifi-and-the-dashboard). A nonempty saved file takes precedence.
Otherwise the script mounts boot A read-only, looks for a file with the target's basename and publishes
a complete copy with mode `0640` and the requested group. A missing or empty source fails only a
required import. The script releases its mount on exit, including after a failed copy.

### kiosk-launcher.py

Inside Cage, `kiosk-launcher.py` attempts the configured transform, reports the selected output
or failure in the journal, validates the URL and starts Chromium. A missing or invalid URL opens
`about:blank`. Failure to rotate does not prevent browser startup.

### os-verification.sh

`os-verification.service` runs the script on every boot after provisioning. First boot can call
`--no-commit` to skip steps 1 and 6 while retaining the same checks.

1. Read and validate the booted slot from RAUC status.
2. Require every unit in `ATOMIXOS_VERIFY_SERVICES` to stay active. Nix combines `chronyd.service`
   with the units modules add to [`atomixos.verification.services`](modules.md#os-verificationnix).
3. Check firewall application and WAN presence. Failed networkd setup fails verification. With
   `requireManagedWan` (`ATOMIXOS_REQUIRE_MANAGED_WAN=1`), an unlisted or unmanaged uplink also fails.
   A missing address only warns. When `lanApplyUnit` sets `ATOMIXOS_LAN_APPLY_UNIT`, check that unit
   and require the configured LAN address.
4. Run `first-boot-provision check-health` against `/data/config/activation-policy.json`, falling back
   to `health-required.json` when the policy is absent. Check required rootful and rootless services.
   If `ATOMIXOS_REQUIRE_WATCHDOG=1`, require PID 1 to hold a watchdog device.
5. Repeat steps 2–4 every 5 seconds for 60 seconds (`ATOMIXOS_VERIFICATION_CHECK_INTERVAL` and
   `ATOMIXOS_VERIFICATION_SUSTAIN_DURATION`). A failed sample stops verification.
6. Run `rauc status mark-good` for the booted slot to restore its tries.

### os-upgrade.sh

Update polling, run by `os-upgrade.service`.

| Variable                     | Purpose                                           |
|------------------------------|---------------------------------------------------|
| `ATOMIXOS_OS_UPGRADE_CONFIG` | Provisioned JSON config path                      |
| `ATOMIXOS_RAUC_BUNDLE_DIR`   | Download directory (default `/data/rauc/bundles`) |

1. Read the current version and RAUC compatible from `rauc status`, and the device ID: the `wan` MAC as 12 lowercase
   hex digits.
2. Query `<update URL>/api/v1/updates/latest` with the `X-Device-ID`, `X-Current-Version`, and `X-Compatible` headers.
3. Skip a response whose `compatible` names another board.
4. If the response names a newer `version` and a `bundle_url`, download the bundle, run `rauc install`, and reboot.
5. Exit successfully on network errors; the timer retries later.

### watchdog-boot-count.sh

Logs boot-count and rollback state for the configured RAUC backend, run by `watchdog-boot-count.service`.

1. Read the backend from `ATOMIXOS_RAUC_BOOTLOADER`.
2. For the `custom` backend, decrement `/var/lib/rauc/boot-count.<slot>`, and mark the slot bad and switch the primary
   slot when the count is exhausted.
3. For the `uboot` backend, read the post-boot `BOOT_*_LEFT` value with `fw_printenv`.
4. Print lifecycle lines to stdout for the journal.

### quadlet-sync.sh

Syncs rendered rootful and rootless Quadlet units and starts them, run by `quadlet-sync.service`.

### apply-users.py

Creates managed local users from `/data/config/users.json` with the right groups, and locks users that were removed from
the config. Runs on every boot and after a config re-apply. The `root`, `appsvc` and `kiosk` accounts stay
outside managed state.

### lan-gateway-apply.py

Renders the management address and host entries from `/data/config/lan-settings.json` with defaults
from `defaults/lan.json`. With `ATOMIXOS_LAN_SERVE_CLIENTS=1`, it also renders dnsmasq and chrony
LAN serving settings. The frame sets this flag to `0`.

### provisioned-firewall-inbound.py

Applies `/data/config/firewall-inbound.json` as nftables rules tagged `ATOMIXOS_PROVISIONED_INBOUND`. Ports must be
integers from 1 to 65535. Provisioned `lan` ports replace the default-open LAN rule and always include the
platform-required LAN ports.

### ssh-wan-toggle.sh and ssh-wan-reload.sh

If `/data/config/ssh-wan-enabled` exists, add `iifname "wan" tcp dport 22 accept` with comment `SSH-WAN-dynamic`.
The reload script first deletes any existing `SSH-WAN-dynamic` rule by handle, so it can run repeatedly.

### boot-storage-debug.sh

Prints boot storage state, including `/etc/fw_env.config`, to the journal.

### atomixos_provision

Litestar provisioning service package in `scripts/atomixos_provision/`, used by first boot and by later re-apply.

| Module                                                     | Responsibility                                                     |
|------------------------------------------------------------|--------------------------------------------------------------------|
| `app.py`                                                   | Wires the Litestar application                                     |
| `settings.py`                                              | Loads environment-backed settings                                  |
| `deps.py`                                                  | Litestar dependency providers                                      |
| `domain/*/controller.py`                                   | Route handlers for the `auth`, `config`, `jobs`, and `system` APIs |
| `domain/config/coordinator.py`                             | Direct-versus-staged submission and admission policy               |
| `domain/config/service.py`                                 | Config apply and validate facade                                   |
| `schemas.py`                                               | Typed API response shapes                                          |
| `exceptions.py`                                            | Maps domain errors to API response bodies                          |
| `provision.py`, `bundle.py`, `quadlet.py`, `activation.py` | Safe apply pipeline                                                |
| `export_worker.py`                                         | UUID export requests, privileged snapshots, atomic results, expiry |
| `ui.py`                                                    | First-boot browser Boot UI and its static images                   |

`POST /api/config` is asynchronous and returns a job URL. The job reports provisioning steps, service deployment and
status events, the final result, and rollback status.

The `atomixos-provision` CLI also provides these maintenance commands:

| Command                                               | Purpose                                                                  |
|-------------------------------------------------------|--------------------------------------------------------------------------|
| `serve`                                               | Run the socket-activated Litestar service                                |
| `validate PATH`                                       | Validate a TOML file or supported bundle                                 |
| `import SOURCE CONFIG_ROOT`                           | Import a source through the maintenance path                             |
| `apply-staged CONFIG_ROOT`                            | Consume one or all queued jobs as the root worker                        |
| `finalize-staged CONFIG_ROOT`                         | Recover and finalize jobs left by an interrupted worker                  |
| `export-worker [--finalize]`                          | Drain fixed-path export requests or finalize interrupted exports as root |
| `recover CONFIG_ROOT`                                 | Recover an interrupted atomic promotion                                  |
| `sync-quadlet CONFIG_ROOT QUADLET_DIR [ROOTLESS_DIR]` | Sync rendered Quadlet units                                              |
| `check-health CONFIG_ROOT`                            | Check required provisioned services                                      |
| `complete-initial CONFIG_ROOT`                        | Finish initial promotion after first-boot checks                         |

Operators export bundles with the authenticated `GET /api/config/export` operation. The root-only `export-worker`
command is started by systemd and takes no config, request-directory, or output-path arguments; `--finalize` records
interrupted exports without starting new work. The behavior of exported bundles is described in
[Privileged bundle export](../provisioning.md#export-a-configuration).

### run-e2e-check.sh

Shared launcher for the named E2E tasks. It validates its check and description arguments, selects the host check
namespace, optionally enters Lima, runs the check or the interactive driver, filters known SQLite lock noise, and
reports a consistent result. The files under `.mise/tasks/e2e/` hold the task metadata and delegate here.

### Developer scripts

| Script                      | Purpose                                                                                                            |
|-----------------------------|--------------------------------------------------------------------------------------------------------------------|
| `build.sh`                  | `mise run build --board <board>`: atomic build that retains the last two builds per board                          |
| `boards.sh`                 | Validates build and flash targets against `boards.txt`                                                             |
| `build-artifact.sh`         | Builds one `.#<board>.<artifact>` locally or in Lima and links `result-<board>-<artifact>`                         |
| `nix-with-build-config.sh`  | Supplies local build overrides, the serial root password hash and, for explicit DP105F targets, `firmware/dp105f/` |
| `enable-docs-deployment.py` | `mise run docs:deployment:enable`: configures GitHub Pages through `gh`                                            |

## mise Task Scripts

File tasks in `.mise/tasks/`, run with `mise run <task>`. Tasks defined inline in `mise.toml`, including the docs
tasks, are listed in the [Developer Tooling](../development/tooling.md#tasks).

### flash

Flashes an image to a disk (macOS and Linux).

| Argument             | Description                                                            |
|----------------------|------------------------------------------------------------------------|
| `[disk]`             | Target device (for example `/dev/disk4` on macOS, `/dev/sdb` on Linux) |
| `-i, --image <path>` | Image file (default `.gcroots/<board>/current/image`)                  |
| `--board <board>`    | `rock64`, `cm3` or `dp105f`                                            |
| `-y, --yes`          | Skip the confirmation prompt                                           |

Without `--image` or `--board` the task selects a sole retained gateway build. A DP105F image requires
`--board dp105f` and an explicit native SD card. The task rejects Android boot images and recognized stock
partitions even with `--yes`. It rechecks the target before writing. macOS uses the raw disk and ejects
it afterward. Linux requires an unused whole disk. See [Flash an image](../provisioning/flash-image.md).

### flash:maskrom

Flashes an image to the CM3 eMMC over Rockchip Maskrom with `rkdeveloptool`, resolved through the flake's pinned
nixpkgs (`nix build --inputs-from . nixpkgs#rkdeveloptool`). It needs no working U-Boot, so it recovers a board whose
bootloader is broken.

| Flag                 | Default                          | Description                  |
|----------------------|----------------------------------|------------------------------|
| `-i, --image <path>` | `.gcroots/<board>/current/image` | Image file                   |
| `--board <board>`    | `cm3`                            | Board in Maskrom mode        |
| `-y, --yes`          | Off                              | Skip the confirmation prompt |

It checks the board's loader against `loaders/SHA256SUMS` and requires exactly one Rockchip USB device with the board's
SoC ID (`0x350a` for the RK3566). It downloads `loaders/rk356x_spl_loader_ddr1056_v1.10.111.bin` unless a loader is
already running, then waits until `rkdeveloptool rfi` can read the eMMC. The RK3566 still reports `Maskrom` in
`rkdeveloptool ld` once the loader runs, so the task probes the eMMC rather than the reported mode. It then writes the
image from sector 0 with `rkdeveloptool wl 0` and resets the board. With this loader, `rkdeveloptool rl` returns filler
past the first 32 MiB, so verify a flash from the booted system rather than by reading it back over USB.

### serial:capture

Captures the board's serial console (UART2, 1.5 Mbaud) with minicom, resolved through `nix build nixpkgs#minicom`.

| Flag                | Default                             | Description                                                          |
|---------------------|-------------------------------------|----------------------------------------------------------------------|
| `-p, --port <path>` | Auto-detected `/dev/cu.usbserial-*` | Serial device                                                        |
| `-l, --log <path>`  | `/tmp/rock64-serial.log`            | Log file                                                             |
| `--bg`              | Off                                 | Run in the background, replacing any running capture; prints the PID |

### serial:shell

Interactive serial console with minicom at 1.5 Mbaud. Takes the same `-p` flag; its `-l` log
defaults to `/tmp/rock64-serial-<buildid>-<timestamp>.log`.

### config:lan-range

Updates the built-in fallback LAN gateway and DHCP fields in `defaults/lan.json`, which the Nix modules, Python
services, and boot-time scripts all read. To change the LAN on a running device, set `[network.dnsmasq]` or
`[network.interfaces.lan]` in `config.toml` instead.

| Flag             | Default          | Description           |
|------------------|------------------|-----------------------|
| `--gateway-cidr` | `172.20.30.1/24` | Gateway IP and subnet |
| `--dhcp-start`   | `172.20.30.10`   | DHCP pool start       |
| `--dhcp-end`     | `172.20.30.254`  | DHCP pool end         |

### e2e:*

One task per E2E check (`e2e:rauc-slots` through `e2e:ssh-wan-toggle`) plus `e2e:debug` for interactive QEMU
debugging. Each delegates to `scripts/run-e2e-check.sh`.
