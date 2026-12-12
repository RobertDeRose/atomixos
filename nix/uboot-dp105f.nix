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

    # Boot the microSD card only (mmc 1 is the SD slot on this board; the
    # eMMC is mmc 0 and stays with the stock system). Same RAUC contract
    # as the other boards, with the slot partitions on the SD card.
    CONFIG_BOOTSTD=y
    CONFIG_BOOTSTD_FULL=y
    CONFIG_BOOTSTD_DEFAULTS=y
    CONFIG_USE_BOOTCOMMAND=y
    CONFIG_CMD_BOOTMETH=y
    CONFIG_CMD_BOOTFLOW=y
    CONFIG_BOOTCOMMAND="setenv boot_targets mmc1; bootmeth order rauc; bootflow scan -b; reset"

    CONFIG_BOOTMETH_RAUC=y
    CONFIG_BOOTMETH_RAUC_PARTITIONS="1,2 3,4"
    CONFIG_BOOTMETH_RAUC_BOOT_ORDER="A B"
    CONFIG_BOOTMETH_RAUC_DEFAULT_TRIES=3
    CONFIG_BOOTMETH_RAUC_RESET_ALL_ZERO_TRIES=y

    # ── Recovery mode over USB OTG ──────────────────────────────────────
    # Same recovery contract as the other boards: boot.cmd drops into
    # `ums` (via START_UMS, see uboot-start-ums.nix) so a host can
    # rewrite the storage over the OTG cable. The gadget is the DWC2
    # controller. The product ID differs from stock Loader mode's
    # 2207:330d so host tooling cannot mistake one for the other.
    CONFIG_USB=y
    CONFIG_USB_GADGET=y
    CONFIG_USB_GADGET_DOWNLOAD=y
    CONFIG_USB_GADGET_DWC2_OTG=y
    CONFIG_USB_GADGET_PRODUCT_NUM=0x0156
    CONFIG_PHY=y
    CONFIG_PHY_ROCKCHIP_INNO_USB2=y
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

    # ── Boot watchdog ───────────────────────────────────────────────────
    # Start the SoC DesignWare watchdog (ff1e0000) here and leave it
    # running into the kernel, like the other Rockchip boards, so a
    # stalled boot still resets and spends a RAUC try. The timeout is rounded to the hardware's supported period.
    CONFIG_WDT=y
    CONFIG_CMD_WDT=y
    CONFIG_DESIGNWARE_WATCHDOG=y
    CONFIG_WATCHDOG=y
    CONFIG_WATCHDOG_AUTOSTART=y
    CONFIG_WATCHDOG_TIMEOUT_MSECS=44000
    CONFIG_SPL_WATCHDOG=n
    CONFIG_SPL_WDT=n

    CONFIG_EFI_LOADER=n
  ''
  + (import ./dp105f-env.nix { }).extraConfig
  + import ./uboot-start-ums.nix 1;
}).overrideAttrs
  (old: {
    # Give LINUX_KERNEL_IMAGE_HEADER a prompt so extraConfig can set it
    # (the framarchy project's chain-load build does the same sed). The
    # grep fails the build loudly if a future U-Boot renames the symbol
    # or gives it a prompt of its own.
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
      sed -i "/^config LINUX_KERNEL_IMAGE_HEADER$/,/^\tbool$/ s/^\tbool$/\tbool \"Linux kernel image header\"/" arch/arm/Kconfig
      grep -q 'bool "Linux kernel image header"' arch/arm/Kconfig
    '';
    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ pkgs.buildPackages.python3 ];
    # The header's image_size ends at _end, but with POSITION_INDEPENDENT
    # the relocation table extends past it in the file; stock U-Boot
    # copies image_size bytes, which would cut the table off. Raise
    # image_size to cover the whole file, page-aligned (framarchy's fix).
    # Also ship the resolved Kconfig, like the CM3 package: U-Boot
    # silently drops unknown symbols, and the board check compares it.
    postInstall = (old.postInstall or "") + ''
      python3 - "$out/u-boot.bin" <<'PYEOF'
      import struct
      import sys
      from pathlib import Path

      path = Path(sys.argv[1])
      data = bytearray(path.read_bytes())
      if len(data) < 64 or data[56:60] != b"ARMd":
          sys.exit("u-boot.bin has no complete arm64 Image header")
      (image_size,) = struct.unpack_from("<Q", data, 16)
      need = (max(image_size, len(data)) + 4095) // 4096 * 4096
      if need >= 1 << 64:
          sys.exit("aligned arm64 Image size exceeds the 64-bit header field")
      struct.pack_into("<Q", data, 16, need)
      path.write_bytes(data)
      print(f"u-boot.bin {len(data)} bytes, image_size {image_size} -> {need}")
      PYEOF
      install -m0444 .config "$out/u-boot.config"
      install -m0444 dts/dt.dtb "$out/u-boot.dtb"
    '';
  })
