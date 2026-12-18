# Verify the microSD boot contract without requiring a stock firmware dump.
{
  pkgs,
  self,
  ...
}:
let
  inherit (pkgs) lib;
  dp105f = self.nixosConfigurations.dp105f.config;
  uboot = self.packages.${pkgs.stdenv.hostPlatform.system}.dp105f.uboot;
  inherit
    (import ./uboot-settings.nix {
      inherit lib uboot;
      board = dp105f;
    })
    ubootConfig
    fwEnvLines
    checkSettings
    ;
  # The PX30 watchdog counts 100,000 ticks per millisecond at 100 MHz.
  watchdogTicks = (lib.toInt (ubootConfig "WATCHDOG_TIMEOUT_MSECS")) * 100000;
  kernel = dp105f.boot.kernelPackages.kernel;
  rk915 = lib.findFirst (
    m: (m.pname or "") == "rk915"
  ) (throw "Missing RK915 module") dp105f.boot.extraModulePackages;
  kiosk = dp105f.systemd.services.kiosk.serviceConfig;
  verifiedUnits = lib.splitString " " dp105f.systemd.services.os-verification.environment.ATOMIXOS_VERIFY_SERVICES;
  seedFor =
    unit: consumer:
    let
      consumers = [
        consumer
        "first-boot.service"
      ];
    in
    unit.unitConfig.ConditionPathExists == "!/data/.completed_first_boot"
    && builtins.length unit.requiredBy == builtins.length consumers
    && lib.all (name: builtins.elem name unit.before && builtins.elem name unit.requiredBy) consumers;
in
assert
  fwEnvLines == [
    "/dev/mmcblk0 0x3F8000 0x8000"
    "/dev/mmcblk0 0x3F0000 0x8000"
  ];
assert lib.hasInfix "ums 0 mmc 1;" (ubootConfig "PREBOOT");
assert builtins.elem "noauto" dp105f.fileSystems."/boot".options;
assert
  dp105f.atomixos.rauc.slots == {
    boot0 = "/dev/mmcblk0p1";
    rootfs0 = "/dev/mmcblk0p2";
    boot1 = "/dev/mmcblk0p3";
    rootfs1 = "/dev/mmcblk0p4";
  };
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
# A failed slot resets so the RAUC try counter can fall back; only the
# SD card is scanned, and only by the RAUC bootmeth.
assert lib.hasSuffix "; reset\"" (ubootConfig "BOOTCOMMAND");
assert lib.hasInfix "setenv boot_targets mmc1;" (ubootConfig "BOOTCOMMAND");
assert lib.hasInfix "bootmeth order rauc;" (ubootConfig "BOOTCOMMAND");
# Round up to the last DesignWare step (2^31 ticks) without overflowing.
assert watchdogTicks > 1073741824 && watchdogTicks <= 2147483648;
assert lib.hasInfix "ff1e0000.watchdog" dp105f.services.udev.extraRules;
assert lib.hasInfix "backlight" dp105f.services.udev.extraRules;
assert builtins.any (p: (p.pname or "") == "brightnessctl") dp105f.environment.systemPackages;
assert seedFor dp105f.systemd.services.wifi-seed "wpa_supplicant-wan.service";
assert seedFor dp105f.systemd.services.kiosk-seed "kiosk.service";
assert dp105f.systemd.services.first-boot.environment.ATOMIXOS_RETRY_BOOT_SEED == "1";
assert dp105f.systemd.services.first-boot.environment.ATOMIXOS_WAN_INTERFACE == "wan";
assert
  dp105f.systemd.services.first-boot.environment.ATOMIXOS_FIRST_BOOT_VERIFY
  == toString dp105f.systemd.services.os-verification.serviceConfig.ExecStart;
assert dp105f.atomixos.role == "kiosk";
assert !dp105f.services.dnsmasq.enable;
assert !(dp105f.systemd.services ? dnsmasq);
assert !(dp105f.environment.etc ? "atomixos/dnsmasq-hosts");
assert !(dp105f.environment.etc ? "dnsmasq.d/atomixos-lan.conf");
assert lib.hasInfix "port 0" dp105f.services.chrony.extraConfig;
assert dp105f.systemd.services.first-boot.environment.ATOMIXOS_REQUIRE_WATCHDOG == "1";
assert
  dp105f.systemd.services.first-boot.environment.ATOMIXOS_VERIFY_SERVICES
  == dp105f.systemd.services.os-verification.environment.ATOMIXOS_VERIFY_SERVICES;
assert builtins.all (unit: builtins.elem unit verifiedUnits) [
  "chronyd.service"
  "kiosk.service"
  "wpa_supplicant-wan.service"
  "systemd-networkd.service"
  "systemd-resolved.service"
];
assert lib.hasInfix
  ''ATTRS{name}=="silead_ts", ENV{WL_OUTPUT}="${dp105f.atomixos.kiosk.display.output}"''
  dp105f.services.udev.extraRules;
assert kiosk.User == "kiosk";
assert dp105f.users.groups ? kiosk;
assert dp105f.users.users.kiosk.group == "kiosk";
assert builtins.elem "video" dp105f.users.users.kiosk.extraGroups;
assert dp105f.networking.wireless.enable;
assert dp105f.networking.wireless.interfaces == [ "wan" ];
assert dp105f.atomixos.verification.onFirstBoot;
assert dp105f.systemd.services.first-boot.environment.ATOMIXOS_REQUIRE_MANAGED_WAN == "1";
assert dp105f.systemd.services.os-verification.environment.ATOMIXOS_LAN_APPLY_UNIT == "";
assert dp105f.systemd.services.lan-gateway-apply.environment.ATOMIXOS_LAN_SERVE_CLIENTS == "0";
assert builtins.elem "/data/wifi/wpa_supplicant.conf" dp105f.networking.wireless.extraConfigFiles;

pkgs.runCommand "test-dp105f-board"
  {
    nativeBuildInputs = [ pkgs.dtc ];
  }
  ''
    ${checkSettings}

    # The embedded U-Boot tree and the Linux DTB use opposite SD numbering.
    ubootDtb=${uboot}/u-boot.dtb
    linuxDtb=${dp105f.hardware.deviceTree.package}/${dp105f.hardware.deviceTree.name}
    test "$(fdtget "$ubootDtb" /aliases mmc1)" = /mmc@ff370000
    test "$(fdtget "$ubootDtb" /mmc@ff390000 status)" = disabled
    test "$(fdtget "$linuxDtb" /aliases mmc0)" = /mmc@ff370000
    test "$(fdtget "$linuxDtb" /aliases mmc1)" = /mmc@ff380000
    test "$(fdtget "$linuxDtb" /aliases mmc2)" = /mmc@ff390000
    for dtb in "$ubootDtb" "$linuxDtb"; do
      test "$(fdtget "$dtb" /watchdog@ff1e0000 status)" = okay
      test "$(fdtget "$dtb" /serial@ff160000 status)" = okay
    done
    powerSequence=$(fdtget "$linuxDtb" /mmc@ff380000 mmc-pwrseq)
    phandle=$(fdtget "$linuxDtb" /sdio-pwrseq phandle)
    test -n "$powerSequence"
    test "$powerSequence" = "$phandle"
    test "$(fdtget "$linuxDtb" /backlight default-brightness-level)" = 200
    test "$(fdtget "$linuxDtb" /i2c@ff190000/bridge@29 compatible)" = lontium,lt8911exb
    fdtget "$linuxDtb" /i2c@ff190000/touchscreen@40 touchscreen-swapped-x-y

    config=${kernel.dev}/lib/modules/${kernel.modDirVersion}/build/.config
    if grep -Eq '^CONFIG_(IIO|MC3230)=[ym]$' "$config"; then
      echo "Unexpected accelerometer support" >&2
      exit 1
    fi
    for symbol in WLAN RESET_GPIO PWRSEQ_SIMPLE INPUT_TOUCHSCREEN INPUT_EVDEV \
                  ROCKCHIP_DW_MIPI_DSI PHY_ROCKCHIP_INNO_DSIDPHY DRM_LONTIUM_LT8911EXB DW_WATCHDOG USB_DWC2_HOST; do
      grep -qx "CONFIG_$symbol=y" "$config" || { echo "Missing $symbol" >&2; exit 1; }
    done
    for symbol in CFG80211 MAC80211 RFKILL DRM_PANEL_SIMPLE TOUCHSCREEN_SILEAD; do
      grep -qx "CONFIG_$symbol=m" "$config" || { echo "Missing $symbol module" >&2; exit 1; }
    done
    test -s ${rk915}/lib/modules/${kernel.modDirVersion}/misc/rk915.ko
    touch "$out"
  ''
