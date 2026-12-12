# Two independent copies in the SD gap after the GPT and before boot A.
# Linux and U-Boot number this same controller differently.
{
  device ? "/dev/mmcblk0",
}:
let
  offset = "0x3F8000";
  redundant = "0x3F0000";
  size = "0x8000";
in
{
  fwEnvConfig = ''
    ${device} ${offset} ${size}
    ${device} ${redundant} ${size}
  '';
  extraConfig = ''
    CONFIG_CMD_SAVEENV=y
    CONFIG_ENV_IS_NOWHERE=n
    CONFIG_ENV_IS_IN_FAT=n
    CONFIG_ENV_IS_IN_MMC=y
    CONFIG_ENV_MMC_DEVICE_INDEX=1
    CONFIG_ENV_MMC_EMMC_HW_PARTITION=0
    CONFIG_ENV_OFFSET=${offset}
    CONFIG_ENV_OFFSET_REDUND=${redundant}
    CONFIG_ENV_SIZE=${size}
    CONFIG_ENV_REDUNDANT=y
    CONFIG_FAT_WRITE=y
  '';
}
