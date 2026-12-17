# Mainline U-Boot for the CL-RK3326-DP105F, built to be chain-loaded by the
# frame's stock Rockchip U-Boot: the stock loader/TF-A/U-Boot on the eMMC are
# untouched, and this binary is packaged as an arm64 kernel image (see
# nix/chainload-dp105f.nix) in the stock `boot` partition, which stock U-Boot
# starts with booti. It therefore runs with DRAM, clocks and PMIC rails
# already set up by stock firmware and must not touch them: no PMIC or
# regulator drivers are compiled in. The AtomixOS system itself is booted
# from the microSD card (U-Boot mmc 1). Keep stock eMMC disabled.
{ pkgs }:
(pkgs.buildUBoot {
  defconfig = "evb-px30_defconfig";
  # Stock firmware already supplies SPL and TF-A.
  extraMakeFlags = [ "u-boot.bin" ];
  filesToInstall = [ "u-boot.bin" ];
  extraConfig = ''
    # Packaged as an arm64 Linux Image (header magic "ARMd"), runnable
    # anywhere stock U-Boot places it. LINUX_KERNEL_IMAGE_HEADER has no
    # Kconfig prompt (platforms select it); postPatch below gives it one
    # so this fragment can enable it.
    CONFIG_LINUX_KERNEL_IMAGE_HEADER=y
    CONFIG_POSITION_INDEPENDENT=y
    CONFIG_OF_EMBED=y
    CONFIG_OF_SEPARATE=n

    # UART2 mux 0 shares pins with the SD slot.
    CONFIG_DEBUG_UART_BASE=0xff160000
    CONFIG_DEBUG_UART_CHANNEL=1
    CONFIG_BAUDRATE=1500000

    # No voltage changes: leave the RK805 rails exactly as stock set them.
    CONFIG_DM_PMIC=n
    CONFIG_PMIC_RK8XX=n
    CONFIG_REGULATOR_RK8XX=n
    CONFIG_DM_REGULATOR_FIXED=n
    CONFIG_DM_REGULATOR_GPIO=n
    CONFIG_REGULATOR_PWM=n
    CONFIG_VIDEO=n
    CONFIG_NO_NET=y
    CONFIG_USB_EHCI_HCD=n

    CONFIG_ENV_IS_IN_FAT=n

    # Keep the recovery gadget distinct from the stock loader.
    CONFIG_USB=y
    CONFIG_USB_GADGET_DWC2_OTG=y
    CONFIG_USB_GADGET_PRODUCT_NUM=0x0156
    CONFIG_PHY=y
    CONFIG_PHY_ROCKCHIP_INNO_USB2=y
    # ── Boot watchdog ───────────────────────────────────────────────────
    # Leave the watchdog running into Linux so stalled boots spend a RAUC try.
    # At 100 MHz, 20 s rounds up to 2^31 ticks (21.47 s). A 44 s request
    # overflows U-Boot's 32-bit millisecond-to-tick calculation.
  ''
  + (import ./uboot-mmc.nix).extraConfig {
    mmc = 1;
    watchdogMs = 20000;
  };
}).overrideAttrs
  (old: {
    postPatch = (old.postPatch or "") + ''
      # The EVB tree is embedded in U-Boot and separate from Linux's DTB.
      # Prevent boot-device detection from redirecting saveenv to eMMC.
      cat >>arch/arm/dts/px30-u-boot.dtsi <<'DTS'
      / { chosen { stdout-path = "serial2:1500000n8"; }; };
      &uart2 { pinctrl-0 = <&uart2m1_xfer>; status = "okay"; };
      &uart5 { status = "disabled"; };
      &emmc { status = "disabled"; };
      &sdio { status = "disabled"; };
      &wdt { status = "okay"; };
      DTS
      # Give the arm64 header option a prompt so extraConfig can enable it.
      sed -i "/^config LINUX_KERNEL_IMAGE_HEADER$/,/^\tbool$/ s/^\tbool$/\tbool \"Linux kernel image header\"/" arch/arm/Kconfig
      grep -q 'bool "Linux kernel image header"' arch/arm/Kconfig
    '';
    # Check the resolved Kconfig and embedded device tree in dp105f-board.
    postInstall = (old.postInstall or "") + ''
      install -m0444 .config "$out/u-boot.config"
      install -m0444 dts/dt.dtb "$out/u-boot.dtb"
    '';
  })
