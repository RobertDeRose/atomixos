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
  # Cage launches this script as its only client, so the Wayland display is
  # already available: apply the compositor transform here, before Chromium
  # starts, and Chromium comes up at the rotated size. The panel itself stays
  # at its native 1920x1080 landscape timings.
  browser = pkgs.writeScript "kiosk-chromium" ''
    #!${pkgs.python3Minimal}/bin/python3
    import os
    import re
    import subprocess
    import sys
    import time
    from pathlib import Path
    from urllib.parse import urlsplit

    rotation = "${cfg.display.rotation}"
    preferred_output = "${cfg.display.output}"
    wlr_randr = "${lib.getExe pkgs.wlr-randr}"


    def apply_rotation():
        """Rotate the panel output through wlr-output-management.

        The output name is discovered from wlr-randr rather than assumed:
        the configured name wins when present, otherwise the sole/first
        output is used (the frame has one panel). Failure never blocks the
        dashboard; it launches unrotated and the journal says why.
        """
        last_error = "no outputs reported"
        for _ in range(20):
            try:
                listing = subprocess.run(
                    [wlr_randr], capture_output=True, text=True, timeout=5
                )
                outputs = re.findall(r'^(\S+)\s+"', listing.stdout, re.M)
                if outputs:
                    output = (
                        preferred_output if preferred_output in outputs else outputs[0]
                    )
                    result = subprocess.run(
                        [wlr_randr, "--output", output, "--transform", rotation],
                        capture_output=True,
                        text=True,
                        timeout=5,
                    )
                    if result.returncode == 0:
                        print(
                            "kiosk: output " + output + " transform " + rotation,
                            file=sys.stderr,
                        )
                        return
                    last_error = result.stderr.strip() or "wlr-randr failed"
                elif listing.stderr.strip():
                    last_error = listing.stderr.strip()
            except (OSError, subprocess.TimeoutExpired) as error:
                last_error = str(error)
            time.sleep(0.25)
        print(
            "kiosk: could not apply transform " + rotation + ": " + last_error,
            file=sys.stderr,
        )


    apply_rotation()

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
  options.atomixos.kiosk = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Run WiFi association and the dashboard kiosk session on the frame.";
    };

    display.rotation = lib.mkOption {
      type = lib.types.enum [
        "normal"
        "90"
        "180"
        "270"
      ];
      # The frame mounts on its portrait hook; 90 and 270 are the two
      # portrait directions. Which one is upright depends on which way the
      # hook turns the panel, so flipping is this one option.
      default = "90";
      description = ''
        Compositor transform applied to the panel output before Chromium
        starts. The panel keeps its native 1920x1080 landscape timings;
        "90" and "270" present a 1080x1920 portrait dashboard. Set to
        "normal" for a landscape mount.
      '';
    };

    display.output = lib.mkOption {
      type = lib.types.str;
      # The LT8911EXB bridge sits behind the DSI host, so the connector is
      # expected to enumerate as DSI-1. The launcher discovers the actual
      # output at runtime and only prefers this name; the touch mapping
      # below needs it exactly, so correct it if the journal shows another
      # output name.
      default = "DSI-1";
      description = ''
        Wayland output name of the frame panel. Used to prefer an output
        when applying the rotation and to map the touch device to the
        panel so Cage transforms touch coordinates with the display.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    hardware.graphics.enable = true;
    fonts.fontconfig.enable = lib.mkForce true;
    fonts.packages = [ pkgs.dejavu_fonts ];

    # The launcher applies the display transform with wlr-randr; keep it in
    # the closure and available for inspecting outputs on the frame.
    environment.systemPackages = [ pkgs.wlr-randr ];

    # Cage only applies the output transform to touch coordinates when the
    # input device is mapped to that output. The Silead GSL3676 reports as
    # "silead_ts"; the device tree already swaps/inverts its axes for the
    # panel mount, and this mapping adds the compositor rotation on top.
    services.udev.extraRules = ''
      SUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="silead_ts", ENV{WL_OUTPUT}="${cfg.display.output}"
    '';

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
