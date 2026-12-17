# Redundant MMC environment for Linux and U-Boot, single-disk bootflow,
# USB gadget restrictions and the DesignWare watchdog on CM3 and DP105F.
let
  offset = "0x3F8000";
  redundant = "0x3F0000";
  size = "0x8000";
in
{
  fwEnvConfig = device: ''
    ${device} ${offset} ${size}
    ${device} ${redundant} ${size}
  '';
  extraConfig =
    { mmc, watchdogMs }:
    ''
      CONFIG_ENV_IS_IN_MMC=y
      CONFIG_ENV_MMC_DEVICE_INDEX=${toString mmc}
      CONFIG_ENV_MMC_EMMC_HW_PARTITION=0
      CONFIG_ENV_OFFSET=${offset}
      CONFIG_ENV_OFFSET_REDUND=${redundant}
      CONFIG_ENV_SIZE=${size}
      CONFIG_ENV_REDUNDANT=y

      # Scan the chosen disk only. Passing a label to bootflow would skip the
      # global RAUC bootmeth and its persistent decrement of the try counter.
      CONFIG_BOOTSTD=y
      CONFIG_BOOTSTD_FULL=y
      CONFIG_BOOTSTD_DEFAULTS=y
      CONFIG_USE_BOOTCOMMAND=y
      CONFIG_CMD_BOOTMETH=y
      CONFIG_CMD_BOOTFLOW=y
      CONFIG_BOOTCOMMAND="setenv boot_targets mmc${toString mmc}; bootmeth order rauc; bootflow scan -b; reset"

      CONFIG_CMD_ROCKUSB=n
      CONFIG_USB_FUNCTION_ROCKUSB=n

      CONFIG_WDT=y
      CONFIG_CMD_WDT=y
      CONFIG_DESIGNWARE_WATCHDOG=y
      CONFIG_WATCHDOG=y
      CONFIG_WATCHDOG_AUTOSTART=y
      CONFIG_WATCHDOG_TIMEOUT_MSECS=${toString watchdogMs}
      CONFIG_SPL_WATCHDOG=n
      CONFIG_SPL_WDT=n
    ''
    + import ./uboot-common.nix { inherit mmc; };
}
