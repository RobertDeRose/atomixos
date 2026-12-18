# Rock64 uses an SPI environment because raw environment writes can corrupt
# the boot area on some budget eMMC modules.
{
  pkgs,
}:

(pkgs.ubootRock64.override {
  extraConfig = ''
    CONFIG_ENV_IS_IN_MMC=n
    CONFIG_ENV_IS_IN_SPI_FLASH=y
    CONFIG_ENV_OFFSET=0x140000
    CONFIG_ENV_SIZE=0x2000
    CONFIG_ENV_SECT_SIZE=0x1000

    # The default "bootflow scan" stops at the prompt when the selected slot
    # fails to boot. Reset instead so the decremented try counter falls back.
    CONFIG_BOOTCOMMAND="bootflow scan; reset"

    CONFIG_USB_GADGET_DWC2_OTG=y
    CONFIG_FASTBOOT_BUF_ADDR=0x0
  ''
  + import ./uboot-common.nix { mmc = 0; };
}).overrideAttrs
  (old: {
    postPatch = (old.postPatch or "") + ''
      perl -0pi -e 's/&usb20_otg \{\n\s*dr_mode = "host";/&usb20_otg {\n\tdr_mode = "peripheral";/g' \
        dts/upstream/src/arm64/rockchip/rk3328-rock64.dts
    '';
  })
