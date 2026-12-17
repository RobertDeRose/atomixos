# Redundant MMC environment shared by Linux tools and U-Boot.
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
      CONFIG_CMD_SAVEENV=y
      CONFIG_ENV_IS_NOWHERE=n
      CONFIG_ENV_IS_IN_MMC=y
      CONFIG_ENV_MMC_DEVICE_INDEX=${toString mmc}
      CONFIG_ENV_MMC_EMMC_HW_PARTITION=0
      CONFIG_ENV_OFFSET=${offset}
      CONFIG_ENV_OFFSET_REDUND=${redundant}
      CONFIG_ENV_SIZE=${size}
      CONFIG_ENV_REDUNDANT=y
      CONFIG_FAT_WRITE=y

      # Scan the chosen disk only. Passing a label to bootflow would skip the
      # global RAUC bootmeth and its persistent decrement of the try counter.
      CONFIG_BOOTSTD=y
      CONFIG_BOOTSTD_FULL=y
      CONFIG_BOOTSTD_DEFAULTS=y
      CONFIG_USE_BOOTCOMMAND=y
      CONFIG_CMD_BOOTMETH=y
      CONFIG_CMD_BOOTFLOW=y
      CONFIG_BOOTCOMMAND="setenv boot_targets mmc${toString mmc}; bootmeth order rauc; bootflow scan -b; reset"

      CONFIG_BOOTMETH_RAUC=y
      CONFIG_BOOTMETH_RAUC_PARTITIONS="1,2 3,4"
      CONFIG_BOOTMETH_RAUC_BOOT_ORDER="A B"
      CONFIG_BOOTMETH_RAUC_DEFAULT_TRIES=3
      CONFIG_BOOTMETH_RAUC_RESET_ALL_ZERO_TRIES=y

      # Keep the recovery gadget limited to mass storage.
      CONFIG_USB_GADGET=y
      CONFIG_USB_GADGET_DOWNLOAD=y
      CONFIG_CMD_USB_MASS_STORAGE=y
      CONFIG_USB_FUNCTION_MASS_STORAGE=y
      CONFIG_CMD_UMS_ABORT_KEYED=n
      CONFIG_CMD_FASTBOOT=n
      CONFIG_USB_FUNCTION_FASTBOOT=n
      CONFIG_CMD_USB_SDP=n
      CONFIG_USB_FUNCTION_SDP=n
      CONFIG_CMD_THOR_DOWNLOAD=n
      CONFIG_USB_FUNCTION_THOR=n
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

      CONFIG_EFI_LOADER=n
    ''
    + import ./uboot-start-ums.nix { inherit mmc; };
}
