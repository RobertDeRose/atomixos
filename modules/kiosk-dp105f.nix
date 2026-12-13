# Local dashboard session and WiFi association for the DP105F frame.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atomixos.kiosk;
  wan = config.atomixos.network.wanInterface;
  wifiConfig = "/data/kiosk/wpa_supplicant.conf";
  dashboard = "/data/kiosk/dashboard.url";
  seedConsumers = [
    "first-boot.service"
    "kiosk.service"
    "wpa_supplicant-${wan}.service"
  ];

  # Keep the URL out of systemd's specifier and environment expansion.
  browser = pkgs.writeScript "kiosk-chromium" ''
    #!${pkgs.python3Minimal}/bin/python3
    import os
    from pathlib import Path
    from urllib.parse import urlsplit

    url = "about:blank"
    try:
        candidate = Path("${dashboard}").read_text(encoding="utf-8").removesuffix("\n")
        parts = urlsplit(candidate)
        if (
            parts.scheme in ("http", "https")
            and parts.hostname
            and parts.port != 0
            and candidate.isprintable()
            and not any(char.isspace() for char in candidate)
        ):
            url = candidate
    except (OSError, ValueError):
        # A missing file, malformed address or invalid port leaves the kiosk blank.
        pass

    chromium = "${lib.getExe pkgs.chromium}"
    os.execv(chromium, [
        chromium, "--ozone-platform=wayland", "--kiosk", "--no-first-run",
        "--noerrdialogs", "--disable-infobars", "--disable-session-crashed-bubble",
        "--start-fullscreen", url,
    ])
  '';
in
{
  options.atomixos.kiosk.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Run WiFi association and the dashboard kiosk session on the frame.";
  };

  config = lib.mkIf cfg.enable {
    hardware.graphics.enable = true;
    fonts.fontconfig.enable = lib.mkForce true;
    fonts.packages = [ pkgs.dejavu_fonts ];

    users.groups.kiosk = { };
    users.users.kiosk = {
      isNormalUser = true;
      group = "kiosk";
      description = "Kiosk session";
      extraGroups = [
        "video"
        "input"
        "render"
      ];
    };

    # Keep the seed separate from the atomically replaced /data/config tree.
    # Restrict the FAT files even during first-boot's later config.toml mount.
    fileSystems."/boot".options = [ "umask=0077" ];
    systemd.tmpfiles.rules = [
      "z ${wifiConfig} 0640 root wpa_supplicant -"
      "z ${dashboard} 0640 root kiosk -"
    ];
    # Repart may already have created boot B when provisioning is interrupted.
    # Retry both sets of FAT seeds until first-boot records success on /data.
    systemd.services.first-boot.environment.ATOMIXOS_RETRY_BOOT_SEED = "1";
    systemd.services.kiosk-seed = {
      description = "Import initial dashboard and WiFi settings";
      before = seedConsumers;
      requiredBy = seedConsumers;
      unitConfig = {
        ConditionPathExists = "!/data/.completed_first_boot";
        RequiresMountsFor = [ "/data" ];
      };
      path = [
        pkgs.coreutils
        pkgs.util-linux
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        PrivateMounts = true;
      };
      script = ''
        set -euo pipefail
        install -d -m 0711 /data/kiosk
        mount -o ro /boot
        import_seed() {
          local target=$1 group=$2 source
          source="/boot/''${target##*/}"
          if [[ ! -s "$target" && -f "$source" && -s "$source" ]]; then
            install -m 0640 -g "$group" "$source" "$target.new"
            mv -f "$target.new" "$target"
          fi
        }
        import_seed ${wifiConfig} wpa_supplicant
        import_seed ${dashboard} kiosk
        umount /boot
        if [[ ! -s ${wifiConfig} ]]; then
          echo "Provide a nonempty wpa_supplicant.conf on the first FAT partition." >&2
          exit 1
        fi
        sync -f /data/kiosk
      '';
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

    systemd.services.kiosk = {
      description = "Dashboard kiosk (Cage + Chromium)";
      wantedBy = [ "multi-user.target" ];
      wants = [
        "network-online.target"
        "systemd-logind.service"
      ];
      after = [
        "getty@tty1.service"
        "network-online.target"
        "systemd-logind.service"
        "systemd-user-sessions.service"
      ];
      conflicts = [ "getty@tty1.service" ];
      unitConfig.RequiresMountsFor = [ "/data" ];
      environment.WLR_LIBINPUT_NO_DEVICES = "1";
      serviceConfig = {
        Type = "exec";
        User = "kiosk";
        PAMName = "login";
        TTYPath = "/dev/tty1";
        TTYReset = true;
        TTYVHangup = true;
        TTYVTDisallocate = true;
        StandardInput = "tty-fail";
        StandardOutput = "journal";
        StandardError = "journal";
        UtmpIdentifier = "tty1";
        UtmpMode = "user";
        Restart = "always";
        RestartSec = "5s";
        ExecStart = "${lib.getExe pkgs.cage} -s -- ${browser}";
      };
    };
  };
}
