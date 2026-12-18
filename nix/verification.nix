# Slot verification also runs before initial confirmation when onFirstBoot is enabled.
{
  config,
  lib,
  pkgs,
}:
let
  cfg = config.atomixos.verification;
  services = [ "chronyd.service" ] ++ cfg.services;
in
{
  dependencies = services ++ lib.optional (cfg.lanApplyUnit != null) cfg.lanApplyUnit;
  script = pkgs.writeShellScript "os-verification" (builtins.readFile ../scripts/os-verification.sh);
  environment = {
    ATOMIXOS_VERIFY_SERVICES = lib.concatStringsSep " " services;
    ATOMIXOS_REQUIRE_MANAGED_WAN = if cfg.requireManagedWan then "1" else "0";
    ATOMIXOS_LAN_APPLY_UNIT = if cfg.lanApplyUnit == null then "" else cfg.lanApplyUnit;
    ATOMIXOS_WAN_INTERFACE = config.atomixos.network.wanInterface;
    ATOMIXOS_LAN_INTERFACE = config.atomixos.network.lanInterface;
    ATOMIXOS_REQUIRE_WATCHDOG = if config.atomixos.watchdog.bootloaderStarted then "1" else "0";
  };
  path = with pkgs; [
    jq
    systemd
    iproute2
    coreutils
    gnugrep
    shadow
    util-linux
  ];
}
