# Settings shared by the Rockchip boards.
# Board modules import this and add their kernel, device tree, storage paths,
# and U-Boot environment location.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  disk = config.boot.initrd.systemd.repart.device;
  ubootEnvTools = config.atomixos.ubootEnvTools;

  serialRootDebug = config.atomixos.serialRootDebug;
  serialRootLocked = serialRootDebug.requirePassword && serialRootDebug.passwordHash == null;

  # What `_RUT_OH_=1` opens for this boot: a root autologin, a root password
  # login on the normal getty, or nothing when a required password is missing.
  serialRootDebugAction =
    if serialRootLocked then
      ''
        echo "serial-root-debug: ignoring _RUT_OH_=1: this build requires a root password but has none" >&2
      ''
    else if serialRootDebug.requirePassword then
      ''
        # /etc/shadow is rebuilt from the locked configuration on every boot,
        # so the password works for this boot only.
        usermod --password ${lib.escapeShellArg serialRootDebug.passwordHash} root
        echo "serial-root-debug: root password login enabled on ttyS2 for this boot"
      ''
    else
      ''
        systemctl stop serial-getty@ttyS2.service
        systemctl start serial-root-debug@ttyS2.service
      '';

  # Request U-Boot USB mass storage recovery on the next boot (START_UMS PREBOOT).
  bootToUms = pkgs.writeShellScriptBin "boot_to_ums" ''
    set -euo pipefail

    echo "Setting START_UMS=1 in the U-Boot environment"
    ${ubootEnvTools}/bin/fw_setenv START_UMS 1

    echo "Rebooting so U-Boot enters USB mass storage mode"
    exec ${pkgs.systemd}/bin/systemctl reboot
  '';
in
{
  # U-Boot handles booting — no bootloader managed by NixOS
  boot.loader.grub.enable = false;
  boot.loader.generic-extlinux-compatible.enable = false;

  boot.kernelPackages = pkgs.linuxPackagesFor (
    pkgs.linux_latest.override {
      enableCommonConfig = false;
      autoModules = false;
      ignoreConfigErrors = true;
    }
  );

  # Linux attaches both slots and persistent data to the disk guarded by repart.
  fileSystems."/boot" = {
    device = "${disk}p1";
    fsType = "vfat";
  };
  fileSystems."/data".device = lib.mkForce "${disk}p5";
  atomixos.rauc = {
    enable = lib.mkDefault true;
    slots = {
      boot0 = "${disk}p1";
      rootfs0 = "${disk}p2";
      boot1 = "${disk}p3";
      rootfs1 = "${disk}p4";
    };
  };

  # Keep both stage-1 and stage-2 aware of the filesystems we provision in the
  # initrd so the required mkfs/fsck helpers are available to systemd-repart.
  boot.supportedFilesystems = [
    "vfat"
    "f2fs"
  ];
  boot.initrd.supportedFilesystems = [
    "vfat"
    "f2fs"
  ];

  # /boot is boot slot A, which RAUC overwrites when B is running, and RAUC
  # refuses to install to a mounted slot. Never mount it at runtime: first-boot
  # mounts it read-only only to read the provisioning seed.
  # No automount either: every service started with ProtectSystem= triggers
  # it, and the hourly logrotate run kept slot A mounted for minutes at a time.
  fileSystems."/boot".options = [ "noauto" ];

  # The gap before the first partition holds bootloader data or redundant
  # environment copies. systemd-repart's default discard pass trims
  # that gap, which destroys the bootloader and breaks subsequent reboots.
  boot.initrd.systemd.repart.discard = false;

  # Realtek RTL8153 USB NIC revisions request rtl_nic patch blobs. Install only
  # those instead of all of linux-firmware (~700 MB).
  hardware.firmware = [ (pkgs.callPackage ../nix/rtl815x-firmware.nix { }) ];

  environment.systemPackages = [ bootToUms ];

  # Login prompt on the debug serial console (UART2, ttyS2 @ 1.5 Mbaud).
  systemd.services."serial-getty@ttyS2" = {
    enable = true;
    wantedBy = [ "getty.target" ];
    serviceConfig.Restart = "always";
  };

  # ── Physical serial root recovery (break-glass) ───────────────────────────
  # Root is locked and there is no built-in operator account. With serial
  # access, set `_RUT_OH_=1` (fw_setenv in Linux, or `setenv _RUT_OH_ 1;
  # saveenv` at the U-Boot prompt): the next boot replaces the ttyS2 getty with
  # a root autologin and clears the flag, so it lasts for one boot. When the
  # build requires a root password, root can log in on the normal ttyS2 getty
  # with it for that boot instead.
  atomixos.serialRootDebug.enable = true;

  systemd.services."serial-root-debug@" = lib.mkIf config.atomixos.serialRootDebug.enable {
    description = "Serial root debug autologin on %I";
    after = [ "systemd-user-sessions.service" ];
    serviceConfig = {
      Type = "idle";
      ExecStart = "${pkgs.util-linux}/sbin/agetty --autologin root --keep-baud 1500000,115200,57600,38400 -8 -L %I vt220";
      Restart = "always";
      RestartSec = "0";
      TTYPath = "/dev/%I";
      TTYReset = true;
      TTYVHangup = true;
      IgnoreSIGPIPE = false;
      SendSIGHUP = true;
    };
  };

  systemd.services.serial-root-debug-gate = lib.mkIf config.atomixos.serialRootDebug.enable {
    description = "Enable serial root debug when _RUT_OH_=1";
    after = [
      "data.mount"
      "serial-getty@ttyS2.service"
    ];
    wants = [ "data.mount" ];
    wantedBy = [ "multi-user.target" ];
    unitConfig.RequiresMountsFor = [ "/data" ];
    path = [
      pkgs.coreutils
      pkgs.shadow
      pkgs.systemd
      ubootEnvTools
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      set -euo pipefail

      env_value="$(fw_printenv -n _RUT_OH_ 2>/dev/null || true)"
      if [ "$env_value" != "1" ]; then
        exit 0
      fi

      ${serialRootDebugAction}
      fw_setenv _RUT_OH_
    '';
  };

  # boot-storage-debug probes ROCK64's SPI NOR and mmcblk1; keep it off on
  # normal images.
  systemd.services.boot-storage-debug.wantedBy = lib.mkForce [ ];
}
