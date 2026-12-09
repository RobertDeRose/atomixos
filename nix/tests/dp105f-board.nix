# DP105F hardware output wiring: the chain-load U-Boot contract (FAT
# environment on the SD boot slot, RAUC over mmc1, no PMIC drivers),
# fw_env.config agreement, kernel patch roster, adjustable-backlight
# wiring, the device tree roster, and the kiosk session.
{
  pkgs,
  self,
  ...
}:
let
  inherit (pkgs) lib;
  dp105f = self.nixosConfigurations.dp105f.config;
  ubootConfigLines = map lib.trim (lib.splitString "\n" dp105f.atomixos.ubootEnvTools.extraConfig);
  ubootConfig =
    name:
    lib.removePrefix "CONFIG_${name}=" (
      lib.findFirst (
        line: lib.hasPrefix "CONFIG_${name}=" line
      ) (throw "uboot-dp105f extraConfig lacks CONFIG_${name}") ubootConfigLines
    );
  fwEnvConfig = dp105f.environment.etc."fw_env.config".text;
  fwEnvLines = builtins.filter (line: line != "") (map lib.trim (lib.splitString "\n" fwEnvConfig));
  uboot = self.packages.${pkgs.stdenv.hostPlatform.system}.dp105f.uboot;
  # Settings the resolved .config must carry verbatim (=n may also be absent).
  enabledSettings = builtins.filter (
    line: lib.hasPrefix "CONFIG_" line && !(lib.hasSuffix "=n" line)
  ) ubootConfigLines;
  ubootConfigText = builtins.readFile "${uboot}/u-boot.config";
  dts = builtins.readFile (self + "/nix/dts/rk3326-dp105f.dts");
in
# The environment is a single FAT file on the SD boot slot, and its size
# matches the U-Boot build.
assert fwEnvLines == [ "/boot/uboot.env 0x0000 0x20000" ];
assert ubootConfig "ENV_SIZE" == "0x20000";
assert ubootConfig "ENV_IS_IN_FAT" == "y";
assert ubootConfig "ENV_FAT_DEVICE_AND_PART" == "\"1:1\"";
assert ubootConfig "ENV_FAT_FILE" == "\"uboot.env\"";
assert dp105f.hardware.deviceTree.name == "rockchip/rk3326-dp105f.dtb";
assert dp105f.atomixos.rauc.compatible == "pastigio-frame156";
assert dp105f.boot.initrd.systemd.repart.device == "/dev/mmcblk0";
assert dp105f.atomixos.board == "dp105f";
# The SDIO WiFi is the uplink and is renamed wan by its platform path.
assert
  dp105f.systemd.network.links."10-wan".matchConfig == {
    Path = "platform-ff380000.mmc";
  };
assert dp105f.systemd.network.links."10-wan".linkConfig.Name == "wan";
# Chain-load contract: packaged as a kernel image, embedded DTB, and no
# PMIC/regulator drivers (stock firmware owns the RK805 rails).
assert ubootConfig "LINUX_KERNEL_IMAGE_HEADER" == "y";
assert ubootConfig "POSITION_INDEPENDENT" == "y";
assert ubootConfig "OF_EMBED" == "y";
assert ubootConfig "DM_PMIC" == "n";
assert ubootConfig "REGULATOR_RK8XX" == "n";
# PREBOOT and boot.cmd run `ums` for START_UMS recovery on every board.
assert ubootConfig "CMD_USB_MASS_STORAGE" == "y";
assert ubootConfig "USB_GADGET_DWC2_OTG" == "y";
assert ubootConfig "FAT_WRITE" == "y";
# A failed slot resets so the RAUC try counter can fall back; only the
# SD card is scanned, and only by the RAUC bootmeth.
assert lib.hasSuffix "; reset\"" (ubootConfig "BOOTCOMMAND");
assert lib.hasInfix "setenv boot_targets mmc1;" (ubootConfig "BOOTCOMMAND");
assert lib.hasInfix "bootmeth order rauc;" (ubootConfig "BOOTCOMMAND");
assert ubootConfig "BOOTMETH_RAUC_PARTITIONS" == "\"1,2 3,4\"";
# The watchdog starts in the chain-loaded U-Boot.
assert ubootConfig "WATCHDOG_AUTOSTART" == "y";
# The resolved U-Boot .config carries every enabled extraConfig setting.
assert builtins.all (
  line: lib.hasInfix "\n${line}\n" ("\n" + ubootConfigText + "\n")
) enabledSettings;
# Kernel patch roster: the bridge driver and the RK915 MMC quirks, plus
# the out-of-tree WiFi module.
assert builtins.elem "lt8911exb-bridge" (map (p: p.name) dp105f.boot.kernelPatches);
assert builtins.elem "rk915-mmc-quirks" (map (p: p.name) dp105f.boot.kernelPatches);
assert builtins.length dp105f.boot.extraModulePackages == 1;
# Brightness is adjustable: stock level table and default in the tree,
# sysfs writable by the video group, brightnessctl in the image.
assert lib.hasInfix "brightness-levels" dts;
assert lib.hasInfix "default-brightness-level = <200>" dts;
assert lib.hasInfix "backlight" dp105f.services.udev.extraRules;
assert builtins.any (p: (p.pname or "") == "brightnessctl") dp105f.environment.systemPackages;
# Device tree roster: bridge, accelerometer, and the ALS node kept for
# the sensor that has no mainline driver yet.
assert lib.hasInfix "lontium,lt8911exb" dts;
assert lib.hasInfix "mcube,mc3230" dts;
assert lib.hasInfix "sensortek,stk3410" dts;
# Kiosk session on the panel, in the video group for the backlight.
assert dp105f.systemd.services.kiosk.serviceConfig.User == "kiosk";
assert builtins.elem "video" dp105f.users.users.kiosk.extraGroups;
assert lib.hasInfix "chromium" dp105f.systemd.services.kiosk.serviceConfig.ExecStart;
true
