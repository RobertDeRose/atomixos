# Build the boot-slot filesystem for the selected board, shared by its
# factory image and RAUC update bundle.
{
  lib,
  stdenvNoCC,
  dosfstools,
  mtools,
  nixosConfig,
  bootScript,
  partitionLayout,
  board ? nixosConfig.atomixos.board,
}:

let
  kernel = nixosConfig.boot.kernelPackages.kernel;
  deviceTree = nixosConfig.hardware.deviceTree.package;
  initrd = nixosConfig.system.build.initialRamdisk;
  dtbPath = nixosConfig.hardware.deviceTree.name;
in
stdenvNoCC.mkDerivation {
  name = "${board}-boot-partition";
  version = "0.1.0";

  nativeBuildInputs = [
    dosfstools
    mtools
  ];

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    # Fail with the cause instead of mcopy's "Disk full" when a kernel or initrd
    # bump outgrows the slot. FAT tables, the root directory, and cluster
    # rounding need some room, so reserve 4 MiB of the partition for them.
    capacity=$((${toString partitionLayout.boot.sizeMiB} * 1024 * 1024))
    reserve=$((4 * 1024 * 1024))
    payload=0
    for file in ${kernel}/Image ${initrd}/initrd ${deviceTree}/${dtbPath} ${bootScript}/boot.scr; do
      payload=$((payload + $(stat -L -c %s "$file")))
    done
    if [ $((payload + reserve)) -gt "$capacity" ]; then
      echo "boot partition overflow: payload $((payload / 1048576)) MiB + $((reserve / 1048576)) MiB FAT reserve exceeds the ${toString partitionLayout.boot.sizeMiB} MiB boot slot" >&2
      ls -lL ${kernel}/Image ${initrd}/initrd ${deviceTree}/${dtbPath} ${bootScript}/boot.scr >&2
      echo "Trim the kernel or initrd, or grow boot.sizeMiB in nix/partition-layout.nix." >&2
      exit 1
    fi

    ${lib.optionalString (board == "dp105f") ''
      # PX30 loads Image at 0x02080000. Allow for booti moving it up to
      # the next 2 MiB boundary and for BSS in the arm64 Image header.
      kernelBytes=$(stat -L -c %s ${kernel}/Image)
      runtimeBytes=$(od -An -tu8 -j16 -N8 ${kernel}/Image)
      if (( runtimeBytes <= 0 || 0x02080000 + kernelBytes > 0x08400000 ||
            0x02200000 + runtimeBytes > 0x08400000 )); then
        echo "DP105F kernel has an invalid size or overlaps reserved firmware RAM" >&2
        exit 1
      fi
      # Place the entire initrd above secure RAM and within the first 256 MiB.
      initrdAddr=${bootScript.ramdiskAddr}
      initrdBytes=$(stat -L -c %s ${initrd}/initrd)
      if (( initrdAddr < 0x0a200000 || initrdAddr + initrdBytes > 0x10000000 )); then
        echo "DP105F initrd exceeds its load range" >&2
        exit 1
      fi
    ''}

    mkdir -p "$out"
    dd if=/dev/zero of="$out/boot.vfat" bs=1M count=${toString partitionLayout.boot.sizeMiB} status=none
    mkfs.vfat -n BOOT "$out/boot.vfat"
    mmd -i "$out/boot.vfat" ::dtbs
    mmd -i "$out/boot.vfat" ::dtbs/${dirOf dtbPath}
    mcopy -i "$out/boot.vfat" ${kernel}/Image ::Image
    mcopy -i "$out/boot.vfat" ${initrd}/initrd ::initrd
    mcopy -i "$out/boot.vfat" ${deviceTree}/${dtbPath} ::dtbs/${dtbPath}
    mcopy -i "$out/boot.vfat" ${bootScript}/boot.scr ::boot.scr
    free=$(mdir -i "$out/boot.vfat" :: | awk '/bytes free/ { gsub(/[^0-9]/, ""); print }')
    echo "boot.vfat: $((free / 1048576)) MiB free of ${toString partitionLayout.boot.sizeMiB} MiB"
  '';

  passthru = { inherit partitionLayout; };
}
