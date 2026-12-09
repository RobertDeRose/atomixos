# C-Link CL-RK3326-DP105F V1.3 (Rockchip RK3326), the board in the Pastigio
# FRAME156 photo frame. Unlike the other boards, the boot chain is not ours:
# the stock Rockchip loader, TF-A and U-Boot stay on the eMMC untouched, and a
# mainline U-Boot packaged as an Android boot image in the stock `boot`
# partition chain-loads from them (see nix/uboot-dp105f.nix and
# nix/chainload-dp105f.nix). The AtomixOS layout itself lives on a microSD
# card: under the mainline kernel's aliases (mmc0 = SD, mmc1 = SDIO,
# mmc2 = eMMC) that is /dev/mmcblk0, with the same A/B slot numbering as the
# CM3. Running the rootfs from the eMMC is a later step; the stock system on
# the eMMC must stay recoverable until then.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # microSD card. The shared storage module defaults to the first partition
  # of this device for /data and repart.
  sd = "/dev/mmcblk0";

  kernelConfig = import ./kernel-config.nix { inherit lib; };

  # RK3326 drivers on top of the shared Rockchip layer, in the CM3 style:
  # forcing keeps boot-critical hardware built in if the upstream defconfig
  # changes. Display, touch, WiFi and PMIC/backlight symbols live in their
  # own fragments further down, one per hardware component.
  dp105fKernelConfig = with lib.kernel; {
    # dw-mmc storage is in the shared Rockchip layer; the IO voltage
    # domains and power domains are board-level (CM3 forces them too).
    ROCKCHIP_IODOMAIN = lib.mkForce yes;
    ROCKCHIP_PM_DOMAINS = lib.mkForce yes;

    # I2C0 carries the PMIC, I2C1 the bridge, touch and sensors.
    I2C_RK3X = lib.mkForce yes;
    GPIO_ROCKCHIP = lib.mkForce yes;

    # U-Boot starts the watchdog (nix/uboot-dp105f.nix); the watchdog core
    # must feed it from driver probe until systemd opens it.
    WATCHDOG_HANDLE_BOOT_ENABLED = lib.mkForce yes;

    # USB: DWC2 in dual-role mode on the OTG port (UMS recovery in
    # U-Boot, host for peripherals under Linux) and the EHCI/OHCI host
    # controller on the USB-A port, both on the Inno USB2 PHY.
    USB_DWC2 = lib.mkForce yes;
    USB_DWC2_DUAL_ROLE = lib.mkForce yes;
    USB_EHCI_HCD = lib.mkForce yes;
    USB_EHCI_HCD_PLATFORM = lib.mkForce yes;
    USB_OHCI_HCD = lib.mkForce yes;
    USB_OHCI_HCD_PLATFORM = lib.mkForce yes;
    PHY_ROCKCHIP_INNO_USB2 = lib.mkForce yes;

    # Planned expansion headroom, deliberately not built into the image:
    # a USB camera/microphone must be plug-and-play later, so uvcvideo
    # and snd-usb-audio are built as modules (udev loads them by
    # modalias when a device appears). The camera Robert plans to use
    # is an ESP32-class network module, which needs nothing here.
    MEDIA_SUPPORT = lib.mkForce yes;
    MEDIA_CAMERA_SUPPORT = lib.mkForce yes;
    MEDIA_USB_SUPPORT = lib.mkForce yes;
    USB_VIDEO_CLASS = lib.mkForce module;
    SND_USB_AUDIO = lib.mkForce module;

    # Audio: the CS4344 playback path on I2S0 (playback only; the board
    # has no microphone or capture path populated). I2S capture and the
    # PDM controller stay available for the planned raw I2S MEMS
    # microphone pair and I2S amplifier: the Rockchip I2S driver does
    # capture as-is, and the PDM driver is a module so the option is
    # not foreclosed.
    SND_SOC_ROCKCHIP_I2S = lib.mkForce yes;
    SND_SOC_ROCKCHIP_PDM = lib.mkForce module;
    SND_SOC_CS4344 = lib.mkForce yes;

    # Thermal and CPU frequency scaling.
    ROCKCHIP_THERMAL = lib.mkForce yes;
    CPUFREQ_DT = lib.mkForce yes;
    ARM_ROCKCHIP_CPUFREQ = lib.mkForce yes;

    # Sensors: the MC3230 accelerometer has a mainline IIO driver. The
    # STK3410 ambient light sensor in the device tree has none yet (the
    # stk3310 family driver rejects its chip ID), so there is no symbol
    # to enable for it here.
    IIO = lib.mkForce yes;
    MC3230 = lib.mkForce yes;
  };

  # Display: the frame is a kiosk, so unlike the gateway boards it needs
  # the DRM stack the base config forces off. DSI out of the VOP through
  # the LT8911EXB bridge (driver patched in below) to the LVDS panel,
  # plus Panfrost for the Mali GPU.
  dp105fDisplayKernelConfig = with lib.kernel; {
    DRM = lib.mkForce yes;
    DRM_ROCKCHIP = lib.mkForce yes;
    DRM_DW_MIPI_DSI = lib.mkForce yes;
    DRM_PANEL_SIMPLE = lib.mkForce yes;
    DRM_LONTIUM_LT8911EXB = lib.mkForce yes;
    DRM_PANFROST = lib.mkForce yes;
    BACKLIGHT_CLASS_DEVICE = lib.mkForce yes;
  };

  # Touch: the mainline silead driver for the GSL3676. Its firmware is a
  # proprietary blob staged by nix/dp105f-firmware.nix (extraction from
  # the stock kernel is documented in firmware/dp105f/README.md).
  dp105fTouchKernelConfig = with lib.kernel; {
    TOUCHSCREEN_SILEAD = lib.mkForce yes;
  };

  # Power: RK805 PMIC (MFD, regulators, clock outputs for the SDIO
  # pwrseq, power key), both RTC candidates, and the PWM backlight.
  # The base config forces RTC_DRV_HYM8563 off; this board has the
  # chip populated, so turn it back on.
  dp105fPowerKernelConfig = with lib.kernel; {
    MFD_RK808 = lib.mkForce yes;
    REGULATOR_RK808 = lib.mkForce yes;
    COMMON_CLK_RK808 = lib.mkForce yes;
    INPUT_RK805_PWRKEY = lib.mkForce yes;
    RTC_DRV_HYM8563 = lib.mkForce yes;
    PWM = lib.mkForce yes;
    PWM_ROCKCHIP = lib.mkForce yes;
    BACKLIGHT_PWM = lib.mkForce yes;
  };
in
{
  imports = [ ./hardware-rockchip.nix ];

  atomixos.board = "dp105f";

  # Same stripped mainline kernel as the other boards, plus the DP105F
  # fragments. The fragments merge in component order: core (above),
  # then display, touch, WiFi and power fragments added below by their
  # own changes.
  boot.kernelPackages =
    (pkgs.linuxPackagesFor (
      pkgs.linux_latest.override {
        enableCommonConfig = false;
        autoModules = false;
        ignoreConfigErrors = true;
      }
    )).extend
      (
        self: _super: {
          # RK915 WiFi, out of tree (see nix/rk915.nix).
          rk915 = self.callPackage ../nix/rk915.nix { };
        }
      );
  boot.extraModulePackages = [ config.boot.kernelPackages.rk915 ];
  boot.kernelPatches = [
    {
      name = "dp105f-stripped";
      patch = null;
      structuredExtraConfig =
        kernelConfig.baseKernelConfig
        // kernelConfig.optionalKernelConfig
        // kernelConfig.rockchipKernelConfig
        // dp105fKernelConfig
        // dp105fDisplayKernelConfig
        // dp105fTouchKernelConfig
        // dp105fPowerKernelConfig;
    }
    {
      # Lontium LT8911EXB DSI bridge driver, written by the framarchy
      # project for this board family (no mainline driver exists) and
      # carried here unchanged apart from the filename.
      name = "lt8911exb-bridge";
      patch = ../nix/patches/kernel-lt8911exb-bridge.patch;
    }
    {
      # SDIO card quirks the RK915 needs (framarchy/rei512 patch, kept
      # with its authorship header): without them the SDIO interface
      # wedges under load.
      name = "rk915-mmc-quirks";
      patch = ../nix/patches/kernel-rk915-mmc-quirks.patch;
    }
  ];

  hardware.deviceTree = {
    enable = true;
    # The board DTS is maintained in this repo (nix/dts) and compiled
    # against the configured kernel's tree; it is not in mainline.
    package = pkgs.callPackage ../nix/dtb-dp105f.nix {
      inherit (config.boot.kernelPackages) kernel;
    };
    name = "rockchip/rk3326-dp105f.dtb";
  };

  # Board firmware blobs (touch now, WiFi with its own change), staged
  # from the owner's stock firmware; see firmware/dp105f/README.md.
  hardware.firmware = [ (pkgs.callPackage ../nix/dp105f-firmware.nix { }) ];

  # The kernel loads the root squashfs and overlays from the microSD card.
  boot.initrd.availableKernelModules = lib.mkForce [
    "mmc_block"
    "dw_mmc"
    "dw_mmc_rockchip"
    "squashfs"
    "f2fs"
    "overlay"
    "dm_mod"
  ];

  storage.fileSystems = {
    "/boot" = {
      device = "${sd}p1";
      fsType = "vfat";
      options = [ "nofail" ];
    };
    "/data".device = lib.mkForce "${sd}p5";
  };
  storage.repart.device = sd;

  # The chain-loaded U-Boot keeps its environment in a file on the SD boot
  # slot (FAT), not in raw eMMC sectors: the stock GPT stays untouched, and
  # the environment travels with the slot it boots. fw_setenv from Linux
  # writes the copy on the currently mounted /boot, which is slot A in the
  # stock layout; see docs/src/dp105f.md for the limitation that implies.
  atomixos.fwEnvConfig = "/boot/uboot.env 0x0000 0x20000";

  rauc = {
    enable = lib.mkDefault true;
    compatible = "pastigio-frame156";
    slots = {
      boot0.device = "${sd}p1";
      boot1.device = "${sd}p3";
      rootfs0.device = "${sd}p2";
      rootfs1.device = "${sd}p4";
    };
  };

  # The RK915 WiFi is on the SDIO controller; it is the frame's only uplink.
  atomixos.wanLinkMatch.Path = "platform-ff380000.mmc";

  # The SoC DesignWare watchdog (ff1a0000), like the other Rockchip boards.
  # The chain-loaded U-Boot starts it before the kernel (see
  # nix/uboot-dp105f.nix), so the os-verification contract holds.
  atomixos.watchdog.device = "/dev/watchdog-internal";
  atomixos.watchdog.bootloaderStarted = true;
  services.udev.extraRules = ''
    SUBSYSTEM=="watchdog", KERNEL=="watchdog*", KERNELS=="ff1a0000.watchdog", SYMLINK+="watchdog-internal"
  '';

  # fw_printenv/fw_setenv for the FAT environment file (config.atomixos
  # .ubootEnvTools, from this board's U-Boot package), plus i2c-tools for
  # bring-up debugging (touch controller, PMIC and sensors share I2C1).
  # Brightness must be user-adjustable at runtime, not fixed: the
  # device tree carries the stock 256-step table (default 200), these
  # rules make the backlight's brightness controls writable by the
  # video group (the kiosk user is in it), and brightnessctl is the
  # userspace control. The dashboard, Home Assistant or a
  # night-dimming schedule can then set brightness over
  # /sys/class/backlight without root.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="backlight", KERNEL=="backlight", RUN+="${pkgs.coreutils}/bin/chgrp video /sys/class/backlight/backlight/brightness /sys/class/backlight/backlight/bl_power"
    ACTION=="add", SUBSYSTEM=="backlight", KERNEL=="backlight", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys/class/backlight/backlight/brightness /sys/class/backlight/backlight/bl_power"
  '';

  environment.systemPackages = [
    config.atomixos.ubootEnvTools
    pkgs.i2c-tools
    pkgs.brightnessctl
  ];
}
