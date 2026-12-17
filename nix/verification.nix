# Both boot paths run the same checks. The caller owns slot confirmation.
{
  config,
  lib,
  pkgs,
}:
let
  role = config.atomixos.role;
  services = config.atomixos.verification.services;
in
{
  dependencies = [
    "chronyd.service"
  ]
  ++ services
  ++ lib.optional (role == "gateway") "lan-gateway-apply.service";
  script = pkgs.writeShellScript "os-verification" (builtins.readFile ../scripts/os-verification.sh);
  environment = {
    ATOMIXOS_VERIFICATION_ROLE = role;
    ATOMIXOS_VERIFY_SERVICES = lib.concatStringsSep " " services;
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
