# Upstream Radxa CM3 (RK3566) U-Boot, with RAUC bootmeth and persistent eMMC
# environment. The SPI NOR component is optional on CM3, so do not assume it
# exists. The first 16 MiB of the eMMC user area is reserved by image layout.
{
  pkgs,
}:
(pkgs.ubootRock3C.override {
  defconfig = "radxa-cm3-io-rk3566_defconfig";
  # The rk3568 clock driver has no enable op, so the DesignWare watchdog's
  # clk_enable() fails and watchdog@fe600000 never probes or starts.
  extraPatches = [ ./patches/uboot-rk3568-wdt-clk-enable.patch ];
  filesToInstall = [
    "idbloader.img"
    "u-boot.itb"
  ];
  # The CM3 boots eMMC (mmc0). Its optional SPI NOR need not be populated.
  # At 24 MHz the watchdog rounds a 44 s request up to 2^30 ticks (44.7 s).
  extraConfig = ''
    CONFIG_ENV_IS_IN_SPI_FLASH=n
    CONFIG_USB_DWC3_GADGET=y
  ''
  + (import ./uboot-mmc.nix).extraConfig {
    mmc = 0;
    watchdogMs = 44000;
  };
}).overrideAttrs
  (old: {
    # Ship the resolved Kconfig: U-Boot silently drops unknown or renamed
    # symbols, and the cm3-board check compares this against extraConfig.
    postInstall = (old.postInstall or "") + ''
      install -m0444 .config "$out/u-boot.config"
    '';
  })
