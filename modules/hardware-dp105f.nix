# The stock loader on eMMC chain-loads U-Boot from the Android boot partition.
# AtomixOS and both copies of the U-Boot environment live on microSD.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  wan = config.atomixos.network.wanInterface;
  # Keep credentials outside the atomically replaced provisioning tree.
  wifiConfig = "/data/wifi/wpa_supplicant.conf";
  supplicant = "wpa_supplicant-${wan}.service";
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
  atomixos.role = "kiosk";

  # Build the out-of-tree SDIO driver for the selected kernel.
  boot.extraModulePackages = [ (config.boot.kernelPackages.callPackage ../nix/rk915.nix { }) ];
  boot.kernelPatches = [
    {
      name = "dp105f-stripped";
      patch = null;
      structuredExtraConfig =
        kernelConfig.rockchip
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
    card=/sys/class/block/''${target##*/}/device
    host=/sys/bus/platform/devices/ff370000.mmc/mmc_host/mmc0
    if [[ ! -b "$target" || ! "$card/.." -ef "$host" ]] ||
       ! read -r card_type < "$card/type" || [[ "$card_type" != SD ]]; then
      echo "Refusing to repartition $target: expected an SD card on ff370000.mmc" >&2
      exit 1
    fi
  '';

  environment.etc."fw_env.config".text = (import ../nix/uboot-mmc.nix).fwEnvConfig sd;

  atomixos.rauc.compatible = "pastigio-frame156";

  # Restrict FAT credentials even when first boot mounts the card again.
  fileSystems."/boot".options = [ "umask=0077" ];

  atomixos.verification = {
    requireManagedWan = true;
    services = [
      supplicant
      "systemd-networkd.service"
      "systemd-resolved.service"
    ];
  };
  systemd.tmpfiles.rules = [ "z ${wifiConfig} 0640 root wpa_supplicant -" ];
  # Repart may already have created boot B when provisioning is interrupted.
  systemd.services.first-boot.environment.ATOMIXOS_RETRY_BOOT_SEED = "1";
  systemd.services.wifi-seed = import ../nix/boot-seed.nix {
    inherit pkgs;
    target = wifiConfig;
    group = "wpa_supplicant";
    consumer = supplicant;
    required = true;
  };
  networking.wireless = {
    enable = true;
    interfaces = [ wan ];
    dbusControlled = false;
    extraConfig = "p2p_disabled=1";
    extraConfigFiles = [ wifiConfig ];
  };
  systemd.services."wpa_supplicant-${wan}" = {
    unitConfig.ConditionFileNotEmpty = wifiConfig;
    unitConfig.RequiresMountsFor = [ "/data" ];
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };

  # The RK915 on SDIO is the frame's only uplink.
  atomixos.network.wanLinkMatch.Path = "platform-ff380000.mmc";

  atomixos.watchdog.device = "/dev/watchdog-internal";
  atomixos.watchdog.bootloaderStarted = true;

  # Cage only applies the output transform to touch coordinates when the
  # input device is mapped to that output. The Silead GSL3676 reports as
  # "silead_ts"; the device tree already swaps/inverts its axes for the
  # panel mount, and this mapping adds the compositor rotation on top.
  services.udev.extraRules = ''
    SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="silead_ts", ENV{WL_OUTPUT}="${config.atomixos.kiosk.display.output}"
    # Select the SoC watchdog by controller address.
    SUBSYSTEM=="watchdog", KERNEL=="watchdog*", KERNELS=="ff1e0000.watchdog", SYMLINK+="watchdog-internal"
    # Allow the video group to adjust brightness and power.
    ACTION=="add", SUBSYSTEM=="backlight", KERNEL=="backlight", RUN+="${pkgs.coreutils}/bin/chgrp video /sys/class/backlight/backlight/brightness /sys/class/backlight/backlight/bl_power"
    ACTION=="add", SUBSYSTEM=="backlight", KERNEL=="backlight", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys/class/backlight/backlight/brightness /sys/class/backlight/backlight/bl_power"
  '';

  environment.systemPackages = [
    config.atomixos.ubootEnvTools
    pkgs.brightnessctl
  ];
}
