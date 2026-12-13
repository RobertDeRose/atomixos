# OS verification service — post-update health check.
# Validates device-local services for the configured role before committing the RAUC slot.
#
# First boot owns initial confirmation and uses just the local kiosk checks
# on frames. Later boots run the full verification service.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.atomixos.rauc;
  kiosk = config.atomixos.kiosk.enable or false;
  wan = config.atomixos.network.wanInterface or "wan";
  kioskServices = [
    "kiosk.service"
    "systemd-networkd.service"
    "systemd-resolved.service"
    "wpa_supplicant-${wan}.service"
  ];
  dependencies = [
    "atomixos-apply-users.service"
    "atomixos-config-recover.service"
    "data.mount"
    "provisioned-firewall-inbound.service"
    "quadlet-sync.service"
    "rauc.service"
  ]
  ++ (if kiosk then kioskServices else [ "lan-gateway-apply.service" ]);
  verificationScript = pkgs.writeShellScript "os-verification" (
    builtins.readFile ../scripts/os-verification.sh
  );
in
{
  systemd.services.first-boot = lib.mkIf (cfg.enable && kiosk) {
    after = kioskServices;
    wants = kioskServices;
    environment = {
      ATOMIXOS_KIOSK_HEALTH_CHECK = "${verificationScript}";
      ATOMIXOS_WAN_INTERFACE = wan;
    };
  };

  # ── os-verification.service ─────────────────────────────────────────────────

  systemd.services.os-verification = lib.mkIf cfg.enable {
    description = "OS update verification - local health check";
    after = dependencies;
    wants = dependencies;
    wantedBy = [ "multi-user.target" ];

    # Skip on first boot — first-boot.service handles slot confirmation.
    # This service only runs on subsequent boots (after OTA updates).
    unitConfig.ConditionPathExists = "/data/.completed_first_boot";
    unitConfig.RequiresMountsFor = [ "/data" ];

    environment = {
      ATOMIXOS_VERIFICATION_ROLE = if kiosk then "kiosk" else "gateway";
      ATOMIXOS_WAN_INTERFACE = wan;
      # A bootloader-started watchdog must be held by systemd before the slot is confirmed.
      ATOMIXOS_REQUIRE_WATCHDOG = if config.atomixos.watchdog.bootloaderStarted then "1" else "0";
    }
    // lib.optionalAttrs (!kiosk) {
      ATOMIXOS_LAN_INTERFACE = config.atomixos.network.lanInterface or "lan";
    };

    path = [
      pkgs.rauc
      pkgs.jq
      pkgs.systemd
      pkgs.iproute2
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.shadow
      pkgs.util-linux
    ];

    serviceConfig = {
      Type = "oneshot";
      ExecStart = verificationScript;
      RemainAfterExit = true;

      TimeoutStartSec = 180; # local service checks + sustained check
    };
  };
}
