# Update and Rollback

A new image has to prove itself before the device keeps it. RAUC writes the update to the inactive slot, U-Boot gives
that slot a fixed number of tries, and `os-verification.service` commits it only after the device stays healthy. If
the slot never proves itself, U-Boot goes back to the previous one.

## Normal Update Cycle

```mermaid
sequenceDiagram
    participant Upgrade as os-upgrade.service
    participant RAUC
    participant Boot as U-Boot
    participant Verify as os-verification.service

    Upgrade->>RAUC: Download and install a newer bundle
    RAUC->>RAUC: Write boot + rootfs to the inactive slot pair
    RAUC->>Boot: Set BOOT_ORDER=B A and BOOT_B_LEFT=3
    Boot->>Boot: Reboot into the updated slot and decrement BOOT_B_LEFT
    Boot->>Verify: Start the updated system
    Verify->>Verify: Check services and network for 60 s
    alt Checks pass
        Verify->>RAUC: rauc status mark-good
        RAUC->>Boot: Commit the updated slot
    else Checks fail on 3 boots
        Verify-->>Boot: Exit non-zero
        Boot->>Boot: Tries run out
        Boot->>Boot: Fall back to the previous good slot
    end
```

## Boot-Count Mechanism

U-Boot keeps three variables in its environment, which is in SPI flash on ROCK64 and on eMMC on the CM3.
The [DP105F frame](../dp105f.md) keeps redundant copies in the microSD boot gap.

| Variable      | Purpose                            | Example |
|---------------|------------------------------------|---------|
| `BOOT_ORDER`  | Slot priority, first is preferred  | `"A B"` |
| `BOOT_A_LEFT` | Remaining boot attempts for slot A | `3`     |
| `BOOT_B_LEFT` | Remaining boot attempts for slot B | `3`     |

On every boot, U-Boot's RAUC boot method picks the first slot in `BOOT_ORDER` that still has tries left, decrements its
counter, and runs `boot.scr`. The script:

1. Reads the boot and root partitions chosen by the boot method.
2. Sets `rauc.slot` and `atomixos.lowerdev` for that slot.
3. Loads the kernel, initrd, and DTB from the slot's boot partition.
4. Boots with the NixOS kernel parameters (`boot.kernelParams`, such as `lsm=bpf`), the board's console arguments, and
   `root=fstab`, so the initrd mounts the selected squashfs as the lower layer.

If the selected slot fails to load or boot, the U-Boot boot command ends with `reset`, so the board restarts with the
counter already decremented instead of stopping at the U-Boot prompt. A slot whose counter reaches 0 is skipped, so
three failed boots in a row move the device back to the other slot.

A kernel panic counts as a failed boot without anyone power-cycling the device: `panic=10` is on the kernel command
line, so the kernel reboots itself 10 seconds after a panic. Because it is a kernel parameter rather than a sysctl, it
also covers panics in early boot and in the initrd, before `systemd-sysctl` runs.

An initrd failure that sends systemd into emergency mode, such as a missing or unmountable root slot, does not panic by
itself: emergency mode waits on the console. The `boot.panic_on_fail` kernel parameter makes the initrd panic when
emergency mode starts, so such a failure also reboots and spends a boot try, and the console shows the failing unit's
error before the reboot. A failed unit that does not lead to emergency mode neither panics nor reboots; its error
appears on the console and boot continues. To debug an emergency-mode failure, set `_RUT_OH_=1`
([Physical Recovery](authentication.md#physical-recovery)): the initrd then keeps a serial root shell instead of
panicking.

### Boot stalls

On the CM3, a boot that stalls without panicking also counts as a failed boot: for example, a kernel whose core driver
fails to probe, or an initrd that waits forever for its root device. U-Boot starts the RK3566 watchdog before every
kernel, and something feeds it at every stage until systemd takes it over:

| Stage                                             | Feeds the watchdog                                  | A stall resets the board          |
|---------------------------------------------------|-----------------------------------------------------|-----------------------------------|
| U-Boot: prompt, autoboot, `ums`, loading the slot | U-Boot, every second                                | Never; U-Boot keeps feeding it    |
| Kernel, before its watchdog driver registers      | Nothing                                             | 44.7 s after U-Boot's last feed   |
| Kernel and initrd, after the driver registers     | The kernel, for 180 s (`watchdog.open_timeout=180`) | Up to 44.7 s after those 180 s    |
| systemd, from the start of stage 2                | systemd, as its runtime watchdog                    | After the runtime watchdog period |

Each stalled try ends in a reset within about four minutes and spends a boot try, so three stalled tries fall back to
the other slot with no manual reset. The 180-second open timeout covers the kernel and the initrd on a slow first
boot, when the initrd creates slot B and formats `/data`. It also bounds the initrd emergency shell; see
[CM3 Watchdog](../cm3.md#watchdog).

The watchdog driver (`dw_wdt`) is built into the kernel and needs only the clock controller. A kernel that gets past
its late initialization without that driver turns off the watchdog's clock as unused, which stops the watchdog, so such
a kernel is not reset.

The 44.7-second period is the hardware step that U-Boot's 44-second request rounds up to: the RK3566 watchdog counts a
24 MHz clock and supports only periods of 2^16 to 2^31 cycles, up to about 89.5 seconds. Maskrom flashing is not
affected, because the BootROM runs Maskrom before U-Boot and never starts the watchdog, and SPL does not start it
either.

On the DP105F, the chain-loaded U-Boot requests 20 seconds. At the nominal 100 MHz watchdog clock,
the hardware rounds this up to 2^31 ticks (about 21.47 seconds). This is the window for Linux to
take over after U-Boot's last feed.

The ROCK64's U-Boot does not start a watchdog, so a ROCK64 boot that stalls before systemd still waits for a manual
reset.

### Bootloader updates

RAUC bundles update the boot and root slots, including `boot.scr`, but never U-Boot itself. U-Boot changes, such as the
`; reset` boot command or the `START_UMS` `PREBOOT`, reach a device only when it is flashed with a new image. So
`boot.cmd` must keep working with the U-Boot already on deployed devices:

- New U-Boot features are additive. `boot.cmd` does not rely on them, and keeps any behavior that older U-Boot builds
  provide only through the script, such as the `START_UMS` handler.
- `boot.cmd` resets the board itself when a boot file fails to load or `booti` fails, so a ROCK64 whose boot command
  lacks `; reset` still falls back after a bad kernel, DTB, or initrd. Only an unreadable `boot.scr` on such a device
  stops at the U-Boot prompt.

The boot command and `PREBOOT` are U-Boot's default `bootcmd` and `preboot` variables, and the RAUC boot method saves
the whole environment on every boot. A saved environment keeps the `bootcmd` and `preboot` of the U-Boot that first
saved it, so a newer U-Boot's defaults apply only once that environment is reset:

- **DP105F** keeps both environment copies on microSD. Reflashing that card clears them.
- **CM3:** flashing a new image clears the eMMC environment.
- **ROCK64:** the environment is in SPI flash, which flashing the eMMC never touches. After flashing a newer U-Boot, run
  `env default bootcmd preboot; saveenv` at the U-Boot prompt to adopt its defaults.

`/boot` is slot A's boot partition, which RAUC overwrites while slot B runs, and RAUC refuses to install to a mounted
slot. Its fstab entry uses `noauto`. During initial provisioning `first-boot.sh` mounts it read-only to read
`/boot/config.toml` and unmounts it. On DP105F, `kiosk-seed.service` first reads WiFi and dashboard settings
through its own read-only mount. The frame retries interrupted provisioning until the first-boot sentinel
exists. Automounting would let services with `ProtectSystem=` keep slot A mounted during updates.

## Health Check Details

After first boot, `os-verification.service` (`scripts/os-verification.sh`) checks the local role. The
[DP105F kiosk](../dp105f.md) requires Cage, the wireless supplicant, networkd and resolved in place of
the gateway's dnsmasq, LAN address and LAN apply checks. Both roles retain chrony, firewall application,
WAN interface, required units, stability and any bootloader watchdog checks. The gateway checks follow.

1. **Services:** `dnsmasq` and `chronyd` are active, and `lan-gateway-apply.service` and
   `provisioned-firewall-inbound.service` completed without failing.
2. **WAN:** the `wan` interface exists and its networkd configuration has not failed. A missing WAN address only
   warns, so an upstream outage does not roll back a working image.
3. **LAN:** the `lan` interface has the provisioned LAN gateway address.
4. **Required units:** every unit listed in `/data/config/health-required.json` is active.
5. **Stability:** all of the above keep passing for 60 seconds, checked every 5 seconds, which catches restart loops.

When everything passes, the service runs `rauc status mark-good`, which resets the slot's counter and commits it. It
does this on every healthy boot, not only after an update, because U-Boot spends a try on every boot.

## First Boot Exception

On first boot, `first-boot.service` imports and validates the configuration and checks required applications.
With RAUC enabled, the DP105F also checks the kiosk, wireless supplicant, networkd and resolved every
5 seconds for 60 seconds, then rechecks required applications before confirming the slot. A failed check
leaves the slot unconfirmed and provisioning eligible for retry. The frame can pass without WiFi association,
a DHCP lease or a reachable dashboard.

After these checks, `first-boot.service` marks the slot good if RAUC is enabled, then writes
`/data/.completed_first_boot`. Every later boot uses the full health check.

## Watchdog Integration

On the ROCK64, hardware watchdog enforcement is off by default and is turned on in `build.toml`, which also picks the
watchdog device and timeouts; see [Watchdog Backend Selection](../reference/build-configuration.md#watchdog-backend-selection).
On the CM3 and DP105F, enforcement is always on, because U-Boot starts the watchdog before every kernel (see
[Boot stalls](#boot-stalls)); `build.toml` still sets its timeouts.

Once stage-2 systemd starts, it is the only process that drives the watchdog. Its runtime timeout resets the board if
systemd hangs, and its reboot timeout resets the board if a reboot hangs.

If enforcement is on but no usable device exists, `watchdog-device-check.service` logs a warning and exits successfully.
On the ROCK64, boot and update verification continue without changing RAUC state. The CM3 and DP105F
require systemd to hold the bootloader-started watchdog. Otherwise `os-verification` leaves the slot
unconfirmed. Once the kernel stops feeding the watchdog, the board resets and uses another boot attempt.

Watchdog resets feed the same boot counter as any other failed boot. U-Boot spends a try on every boot, and
`os-verification` restores the counter only after a healthy boot, so any slot that resets three boots in a row, whether
newly updated or previously confirmed, uses up its tries and U-Boot falls back to the other slot.

## Update Polling

`os-upgrade.service` runs from a systemd timer: first 5 minutes after boot, then every hour by default
(`atomixos.os-upgrade.pollingInterval`), with up to 10 minutes of random delay so a fleet does not poll in step.

It reads its server from `/data/config/os-upgrade.json` and does nothing when no server is provisioned. Otherwise it
sends `GET <server_url>/api/v1/updates/latest` with these headers:

| Header              | Value                                                                                            |
|---------------------|--------------------------------------------------------------------------------------------------|
| `X-Device-ID`       | The [device ID](authentication.md#device-identity), or `unknown` when the WAN MAC cannot be read |
| `X-Current-Version` | The booted bundle version from `rauc status`                                                     |
| `X-Compatible`      | The board's RAUC compatible: `rock64` or `radxa-cm3-io`                                          |

The server answers with a JSON object containing `version`, `bundle_url` (HTTPS), and optionally `compatible`. It must
choose a bundle built for the device's `X-Compatible`. Devices running images from before the header existed send none;
all of them are ROCK64, so the server must treat a missing `X-Compatible` as `rock64`. If the response names a different
`compatible`, the device skips the update without downloading it. A response without `compatible` is still accepted, and
`rauc install` rejects a bundle built for another board. If a newer matching bundle is available, the service downloads
it to `/data`, installs it with `rauc install`, and reboots.

## Clock and Signature Checks

`rauc install` checks the bundle's signing certificate against the system clock, and refuses a certificate that is not
yet valid. A board without a battery-backed RTC, or before NTP has synchronized, would otherwise boot with the clock at
systemd's compiled-in date, which can be earlier than the certificate. `atomixos-clock.service` prevents that: at boot,
before `time-set.target`, it moves the clock forward to the later of a build-time floor and the last known time in
`/data/clock/last-known`. The floor, in `/etc/atomixos/clock-floor`, is the latest of the AtomixOS source commit time
and the validity start of each certificate in `atomixos.clock.floorCertificates`, which defaults to the RAUC keyring CA
(and the development signing certificate with the development keyring). The last known time is saved every 15 minutes
and at shutdown, only while the clock is at or after the floor, and each save is flushed to storage before it counts.
Once chrony synchronizes, `rtcsync` lets the kernel copy the time to the RTC every 11 minutes.

hawkBit is not a working update path. Setting `atomixos.os-upgrade.useHawkbit` turns polling off and installs
`rauc-hawkbit-updater`, but AtomixOS configures no hawkBit server, credentials, or service for it.
