# Local dashboard session and initial seed import for the DP105F frame.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atomixos.kiosk;
  dashboard = "/data/kiosk/dashboard.url";

  browser = pkgs.writeShellScript "kiosk-chromium" ''
    exec ${pkgs.python3Minimal}/bin/python3 ${../scripts/kiosk-launcher.py} \
      ${cfg.display.rotation} ${cfg.display.output} ${lib.getExe pkgs.wlr-randr} \
      ${lib.getExe pkgs.chromium} ${dashboard}
  '';
in
{
  options.atomixos.kiosk = {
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
      type = lib.types.strMatching "[A-Za-z0-9_.-]+";
      # The launcher can discover an output, but udev needs the exact name before Cage starts.
      default = "DSI-1";
      description = ''
        Wayland output name of the frame panel. Used to prefer an output
        when applying the rotation and to map the touch device to the
        panel so Cage transforms touch coordinates with the display.
      '';
    };
  };

  config = lib.mkIf (config.atomixos.role == "kiosk") {
    atomixos.verification = {
      onFirstBoot = true;
      services = [ "kiosk.service" ];
    };
    hardware.graphics.enable = true;
    fonts.fontconfig.enable = lib.mkForce true;
    fonts.packages = [ pkgs.dejavu_fonts ];

    # Also expose the compositor output list for panel diagnostics.
    environment.systemPackages = [ pkgs.wlr-randr ];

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

    systemd.tmpfiles.rules = [
      "z ${dashboard} 0640 root kiosk -"
    ];
    systemd.services.kiosk-seed = import ../nix/boot-seed.nix {
      inherit pkgs;
      target = dashboard;
      group = "kiosk";
      consumer = "kiosk.service";
      required = false;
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
