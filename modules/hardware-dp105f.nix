# The stock loader on eMMC chain-loads U-Boot from the Android boot partition.
# AtomixOS and both copies of the U-Boot environment live on microSD.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Linux mmc0 is the SD slot (ff370000). U-Boot numbers that slot mmc 1.
  sd = "/dev/mmcblk0";

  kernelConfig = import ./kernel-config.nix { inherit lib; };

  dp105fKernelConfig = with lib.kernel; {
    # The initrd reads the SD card and uses loop devices to format new partitions.
    MMC_BLOCK = lib.mkForce yes;
    BLK_DEV_LOOP = lib.mkForce yes;
    ROCKCHIP_IODOMAIN = lib.mkForce yes;
    ROCKCHIP_PM_DOMAINS = lib.mkForce yes;
    GPIO_ROCKCHIP = lib.mkForce yes;

    # Feed a running bootloader watchdog until systemd opens it.
    WATCHDOG = lib.mkForce yes;
    WATCHDOG_HANDLE_BOOT_ENABLED = lib.mkForce yes;

    # RK915 is soldered to the SDIO bus. The external driver uses mac80211.
    PWRSEQ_SIMPLE = lib.mkForce yes;
    WIRELESS = lib.mkForce yes;
    WLAN = lib.mkForce yes;
    # Match the modular RFKILL dependency in the arm64 defconfig.
    CFG80211 = lib.mkForce module;
    MAC80211 = lib.mkForce module;
    RFKILL = lib.mkForce module;
    RESET_GPIO = lib.mkForce yes;

    # Leave playback disabled until the codec and wiring are verified.
    SOUND = lib.mkForce no;

    # Thermal and CPU frequency scaling.
    ROCKCHIP_THERMAL = lib.mkForce yes;
    CPUFREQ_DT = lib.mkForce yes;
    ARM_ROCKCHIP_CPUFREQ = lib.mkForce yes;

    IIO = lib.mkForce yes;
    MC3230 = lib.mkForce yes;
  };

  # VOP drives the panel through the DSI host and LT8911EXB bridge.
  dp105fDisplayKernelConfig = with lib.kernel; {
    DRM = lib.mkForce yes;
    DRM_ROCKCHIP = lib.mkForce yes;
    IOMMU_SUPPORT = lib.mkForce yes;
    ROCKCHIP_IOMMU = lib.mkForce yes;
    ROCKCHIP_VOP = lib.mkForce yes;
    ROCKCHIP_DW_MIPI_DSI = lib.mkForce yes;
    PHY_ROCKCHIP_INNO_DSIDPHY = lib.mkForce yes;
    # panel-dpi autoloads when the backlight is available.
    DRM_PANEL_SIMPLE = lib.mkForce module;
    DRM_LONTIUM_LT8911EXB = lib.mkForce yes;
    DRM_PANFROST = lib.mkForce yes;
    BACKLIGHT_CLASS_DEVICE = lib.mkForce yes;
  };

  # Probe after the root filesystem can supply the optional Silead firmware.
  dp105fTouchKernelConfig = with lib.kernel; {
    INPUT = lib.mkForce yes;
    INPUT_EVDEV = lib.mkForce yes;
    INPUT_TOUCHSCREEN = lib.mkForce yes;
    TOUCHSCREEN_SILEAD = lib.mkForce module;
    FW_LOADER = lib.mkForce yes;
  };

  # The shared kernel already includes the RK805 I2C MFD and regulators.
  dp105fPowerKernelConfig = with lib.kernel; {
    COMMON_CLK_RK808 = lib.mkForce yes;
    INPUT_MISC = lib.mkForce yes;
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
      # LT8911EXB DSI bridge driver from framarchy.
      name = "lt8911exb-bridge";
      patch = ../nix/patches/kernel-lt8911exb-bridge.patch;
    }
    {
      name = "rk915-mmc-quirks";
      patch = ../nix/patches/kernel-rk915-mmc-quirks.patch;
    }
  ];

  hardware.deviceTree = {
    enable = true;
    dtbSource = pkgs.callPackage ../nix/dtb-dp105f.nix {
      inherit (config.boot.kernelPackages) kernel;
    };
    name = "rockchip/rk3326-dp105f.dtb";
  };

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

  boot.initrd.systemd.repart.device = sd;
  # Check the actual card parent before systemd-repart can write. A different
  # device tree could assign mmcblk0 to the stock eMMC.
  boot.initrd.systemd.services.systemd-repart.preStart = ''
    target=${lib.escapeShellArg config.boot.initrd.systemd.repart.device}
    card=/sys/class/block/${baseNameOf sd}/device
    host=/sys/bus/platform/devices/ff370000.mmc/mmc_host/mmc0
    if [[ "$target" != ${sd} || ! -b "$target" || ! "$card/.." -ef "$host" ]] ||
       ! read -r card_type < "$card/type" || [[ "$card_type" != SD ]]; then
      echo "Refusing to repartition $target: expected an SD card on ff370000.mmc" >&2
      exit 1
    fi
  '';

  fileSystems."/boot" = {
    device = "${sd}p1";
    fsType = "vfat";
  };
  fileSystems."/data".device = lib.mkForce "${sd}p5";

  environment.etc."fw_env.config".text = (import ../nix/dp105f-env.nix { device = sd; }).fwEnvConfig;

  atomixos.rauc = {
    enable = lib.mkDefault true;
    compatible = "pastigio-frame156";
    slots = {
      boot0 = "${sd}p1";
      boot1 = "${sd}p3";
      rootfs0 = "${sd}p2";
      rootfs1 = "${sd}p4";
    };
  };

  # The RK915 on SDIO is the frame's only uplink.
  atomixos.network.wanLinkMatch.Path = "platform-ff380000.mmc";

  atomixos.watchdog.device = "/dev/watchdog-internal";
  atomixos.watchdog.bootloaderStarted = true;

  # Grant the kiosk's video group access to brightness and power controls.
  services.udev.extraRules = ''
    SUBSYSTEM=="watchdog", KERNEL=="watchdog*", KERNELS=="ff1e0000.watchdog", SYMLINK+="watchdog-internal"
    ACTION=="add", SUBSYSTEM=="backlight", KERNEL=="backlight", RUN+="${pkgs.coreutils}/bin/chgrp video /sys/class/backlight/backlight/brightness /sys/class/backlight/backlight/bl_power"
    ACTION=="add", SUBSYSTEM=="backlight", KERNEL=="backlight", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys/class/backlight/backlight/brightness /sys/class/backlight/backlight/bl_power"
  '';

  environment.systemPackages = [
    config.atomixos.ubootEnvTools
    pkgs.i2c-tools
    pkgs.brightnessctl
  ];
}
