# Kiosk session for the DP105F frame: the board exists to show a
# dashboard, so on top of the gateway system it runs a cage + Chromium
# session on the panel. The Nixstasis client from the base system is
# the remote-access path; this module is only the local display.
#
# The kiosk user is in the video group (the backlight is writable by
# that group, see hardware-dp105f.nix) and the input group (touch).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atomixos.kiosk;
in
{
  options.atomixos.kiosk = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Run the dashboard kiosk session on the frame's panel.";
    };
    url = lib.mkOption {
      type = lib.types.str;
      default = "http://10.0.0.207:8099/";
      description = ''
        Page the kiosk displays. The default is the frame dashboard
        served on the home network; point it at any dashboard URL.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    hardware.graphics.enable = true;

    users.users.kiosk = {
      isNormalUser = true;
      description = "Kiosk session";
      extraGroups = [
        "video"
        "input"
      ];
    };

    systemd.services.kiosk = {
      description = "Dashboard kiosk (cage + Chromium)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "systemd-user-sessions.service"
      ];
      serviceConfig = {
        User = "kiosk";
        Group = "kiosk";
        PAMName = "login";
        TTYPath = "/dev/tty7";
        TTYReset = true;
        TTYVHangup = true;
        TTYVTDisallocate = true;
        StandardInput = "tty";
        StandardOutput = "journal";
        StandardError = "journal";
        UtmpIdentifier = "tty7";
        UtmpMode = "user";
        Restart = "always";
        RestartSec = "5s";
        ExecStart = lib.concatStringsSep " " [
          "${lib.getExe pkgs.cage} -s --"
          (lib.getExe pkgs.chromium)
          "--kiosk"
          "--no-first-run"
          "--noerrdialogs"
          "--disable-infobars"
          "--disable-session-crashed-bubble"
          "--start-fullscreen"
          cfg.url
        ];
      };
    };
  };
}
