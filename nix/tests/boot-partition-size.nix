# boot-partition.nix fails with a size breakdown, not mtools' "Disk full", when
# the kernel, initrd, DTB, and boot.scr outgrow the boot slot.
{
  pkgs,
  ...
}:
let
  stub =
    name: script:
    pkgs.runCommand name { } ''
      mkdir -p $out
      ${script}
    '';
  nixosConfig = {
    atomixos.board = "test";
    boot.kernelPackages.kernel = stub "stub-kernel" "truncate -s 3M $out/Image";
    system.build.initialRamdisk = stub "stub-initrd" "truncate -s 2M $out/initrd";
    hardware.deviceTree = {
      name = "rockchip/test.dtb";
      package = stub "stub-dtbs" "mkdir -p $out/rockchip && echo dtb >$out/rockchip/test.dtb";
    };
  };
  bootPartition =
    sizeMiB:
    pkgs.callPackage ../boot-partition.nix {
      inherit nixosConfig;
      bootScript = stub "stub-boot-script" "echo scr >$out/boot.scr";
      partitionLayout.boot.sizeMiB = sizeMiB;
    };
  # 5 MiB of payload plus the 4 MiB FAT reserve does not fit in 8 MiB.
  overflow = pkgs.testers.testBuildFailure (bootPartition 8);
  fits = bootPartition 16;
  # Encode a little-endian runtime size of 112 MiB at offset 16. The file
  # itself still fits on FAT, but would extend into the firmware reservation.
  frameWithReg =
    reg: kernel: ramdiskAddr:
    pkgs.callPackage ../boot-partition.nix {
      inherit ramdiskAddr;
      loadLimits = {
        kernelAddr = "0x02080000";
        reservedNode = "/reserved-memory/memory@8000000";
        ramLimit = "0x10000000";
      };
      nixosConfig = nixosConfig // {
        boot.kernelPackages = { inherit kernel; };
        hardware.deviceTree = nixosConfig.hardware.deviceTree // {
          package = stub "stub-dtb" ''
            mkdir -p "$out/rockchip"
            ${pkgs.dtc}/bin/dtc -I dts -O dtb -o "$out/rockchip/test.dtb" <<'DTS'
            /dts-v1/;
            / { reserved-memory { #address-cells = <2>; #size-cells = <2>;
              memory@8000000 { reg = <${reg}>; };
            }; };
            DTS
          '';
        };
      };
      bootScript = stub "stub-boot-script" "echo scr >$out/boot.scr";
      partitionLayout.boot.sizeMiB = 16;
    };
  image =
    byte:
    stub "arm64-image" ''
      truncate -s 3M "$out/Image"
      printf "\${byte}" | dd of="$out/Image" bs=1 seek=19 conv=notrunc
    '';
  frame = frameWithReg "0 0x08000000 0 0x02000000";
  badReg = pkgs.testers.testBuildFailure (
    frameWithReg "0x08000000 0x02000000" (image "001") "0x0a800000"
  );
  validFrame = frame (image "001") "0x0a800000";
  reservedOverlap = pkgs.testers.testBuildFailure (frame (image "001") "0x09000000");
  kernelOverlap = pkgs.testers.testBuildFailure (frame (image "007") "0x0a800000");
  initrdOverlap = pkgs.testers.testBuildFailure (frame (image "001") "0x0ff00000");
in
pkgs.runCommand "boot-partition-size-check" { } ''
  grep -F 'boot partition overflow: payload 5 MiB + 4 MiB FAT reserve exceeds the 8 MiB boot slot' ${overflow}/testBuildFailure.log
  grep -F 'grow boot.sizeMiB in nix/partition-layout.nix' ${overflow}/testBuildFailure.log
  grep -F 'unexpected reg for /reserved-memory/memory@8000000' ${badReg}/testBuildFailure.log
  grep -F 'overlaps reserved firmware RAM' ${kernelOverlap}/testBuildFailure.log
  grep -F 'initrd exceeds its load range' ${initrdOverlap}/testBuildFailure.log
  grep -F 'initrd exceeds its load range' ${reservedOverlap}/testBuildFailure.log
  test -s ${validFrame}/boot.vfat
  test -s ${fits}/boot.vfat
  touch $out
''
