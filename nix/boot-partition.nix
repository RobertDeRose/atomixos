# Build the boot-slot filesystem for the selected board, shared by its
# factory image and RAUC update bundle.
{
  lib,
  stdenvNoCC,
  dosfstools,
  dtc,
  loadLimits ? null,
  ramdiskAddr ? "",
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
  ]
  ++ lib.optional (loadLimits != null) dtc;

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

    ${lib.optionalString (loadLimits != null) ''
      # The DTB owns the reserved range. Read its two-cell address and size.
      reg=$(fdtget -t x ${deviceTree}/${dtbPath} ${loadLimits.reservedNode} reg)
      read -r addrHi addrLo sizeHi sizeLo extra <<< "$reg"
      if [[ $addrHi != 0 || $sizeHi != 0 || -z $addrLo || -z $sizeLo || $sizeLo == 0 || -n $extra ]]; then
        echo "${board}: unexpected reg for ${loadLimits.reservedNode}: '$reg' (expected 0 address 0 size)" >&2
        exit 1
      fi
      reservedStart=$((16#$addrLo))
      reservedEnd=$((reservedStart + 16#$sizeLo))
      # booti may align the kernel up to the next 2 MiB boundary. Include BSS.
      kernelAddr=${loadLimits.kernelAddr}
      alignedAddr=$(((kernelAddr + 0x1fffff) & ~0x1fffff))
      kernelBytes=$(stat -L -c %s ${kernel}/Image)
      runtimeBytes=$(od -An -tu8 -j16 -N8 ${kernel}/Image)
      if (( runtimeBytes <= 0 || kernelBytes > reservedStart - kernelAddr ||
            runtimeBytes > reservedStart - alignedAddr )); then
        echo "${board} kernel has an invalid size or overlaps reserved firmware RAM" >&2
        exit 1
      fi
      initrdAddr=${ramdiskAddr}
      initrdBytes=$(stat -L -c %s ${initrd}/initrd)
      if (( initrdAddr < reservedEnd || initrdAddr + initrdBytes > ${loadLimits.ramLimit} )); then
        echo "${board} initrd exceeds its load range" >&2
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
