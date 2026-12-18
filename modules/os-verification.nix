# Slot verification after initial provisioning.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.atomixos.rauc;
  verification = import ../nix/verification.nix { inherit config lib pkgs; };
  dependencies = [
    "atomixos-apply-users.service"
    "atomixos-config-recover.service"
    "data.mount"
    "provisioned-firewall-inbound.service"
    "quadlet-sync.service"
    "rauc.service"
  ]
  ++ verification.dependencies;
in
{
  options.atomixos.verification = {
    services = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional systemd units that must stay active during slot verification.";
    };
    onFirstBoot = lib.mkEnableOption "sustained slot verification during initial provisioning";
    requireManagedWan = lib.mkEnableOption "verification that networkd manages the uplink";
    lanApplyUnit = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "When set, check this unit and the configured LAN address at each sample.";
    };
  };
  config.systemd.services.os-verification = lib.mkIf cfg.enable {
    description = "OS update verification - local health check";
    after = dependencies;
    wants = dependencies;
    wantedBy = [ "multi-user.target" ];

    # Skip on first boot — first-boot.service handles slot confirmation.
    # This service only runs on subsequent boots (after OTA updates).
    unitConfig.ConditionPathExists = "/data/.completed_first_boot";
    unitConfig.RequiresMountsFor = [ "/data" ];

    inherit (verification) environment;
    path = verification.path ++ [
      pkgs.rauc
      (import ../nix/provision-cli.nix { inherit pkgs; })
    ];

    serviceConfig = {
      Type = "oneshot";
      ExecStart = verification.script;
      RemainAfterExit = true;

      TimeoutStartSec = 180; # local service checks + sustained check
    };
  };
}
