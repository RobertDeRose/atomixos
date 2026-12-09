# C-Link CL-RK3326-DP105F V1.3 (Rockchip RK3326), the board in the Pastigio
# FRAME156 photo frame. Unlike the other boards, the boot chain is not ours:
# the stock Rockchip loader, TF-A and U-Boot stay on the eMMC untouched, and a
# mainline U-Boot packaged as an Android boot image in the stock `boot`
# partition chain-loads from them (see nix/uboot-dp105f.nix and
# nix/chainload-dp105f.nix). The AtomixOS layout itself lives on a microSD
# card: under the mainline kernel's aliases (mmc0 = SD, mmc1 = SDIO,
# mmc2 = eMMC) that is /dev/mmcblk0, with the same A/B slot numbering as the
# CM3. Running the rootfs from the eMMC is a later step; the stock system on
# the eMMC must stay recoverable until then.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # microSD card. The shared storage module defaults to the first partition
  # of this device for /data and repart.
  sd = "/dev/mmcblk0";
in
{
  imports = [ ./hardware-rockchip.nix ];

  atomixos.board = "dp105f";

  hardware.deviceTree = {
    enable = true;
    # The board DTS is maintained in this repo (nix/dts) and compiled
    # against the configured kernel's tree; it is not in mainline.
    package = pkgs.callPackage ../nix/dtb-dp105f.nix {
      inherit (config.boot.kernelPackages) kernel;
    };
    name = "rockchip/rk3326-dp105f.dtb";
  };

  # The kernel loads the root squashfs and overlays from the microSD card.
  boot.initrd.availableKernelModules = lib.mkForce [
    "mmc_block"
    "dw_mmc"
    "dw_mmc_rockchip"
    "squashfs"
    "f2fs"
    "overlay"
    "dm_mod"
  ];

  storage.fileSystems = {
    "/boot" = {
      device = "${sd}p1";
      fsType = "vfat";
      options = [ "nofail" ];
    };
    "/data".device = lib.mkForce "${sd}p5";
  };
  storage.repart.device = sd;

  # The chain-loaded U-Boot keeps its environment in a file on the SD boot
  # slot (FAT), not in raw eMMC sectors: the stock GPT stays untouched, and
  # the environment travels with the slot it boots. fw_setenv from Linux
  # writes the copy on the currently mounted /boot, which is slot A in the
  # stock layout; see docs/src/dp105f.md for the limitation that implies.
  atomixos.fwEnvConfig = "/boot/uboot.env 0x0000 0x20000";

  rauc = {
    enable = lib.mkDefault true;
    compatible = "pastigio-frame156";
    slots = {
      boot0.device = "${sd}p1";
      boot1.device = "${sd}p3";
      rootfs0.device = "${sd}p2";
      rootfs1.device = "${sd}p4";
    };
  };

  # The RK915 WiFi is on the SDIO controller; it is the frame's only uplink.
  atomixos.wanLinkMatch.Path = "platform-ff380000.mmc";

  # The SoC DesignWare watchdog (ff1a0000), like the other Rockchip boards.
  # The chain-loaded U-Boot starts it before the kernel (see
  # nix/uboot-dp105f.nix), so the os-verification contract holds.
  atomixos.watchdog.device = "/dev/watchdog-internal";
  atomixos.watchdog.bootloaderStarted = true;
  services.udev.extraRules = ''
    SUBSYSTEM=="watchdog", KERNEL=="watchdog*", KERNELS=="ff1a0000.watchdog", SYMLINK+="watchdog-internal"
  '';

  # fw_printenv/fw_setenv for the FAT environment file (config.atomixos
  # .ubootEnvTools, from this board's U-Boot package), plus i2c-tools for
  # bring-up debugging (touch controller, PMIC and sensors share I2C1).
  environment.systemPackages = [
    config.atomixos.ubootEnvTools
    pkgs.i2c-tools
  ];
}
