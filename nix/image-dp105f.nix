# Build the DP105F microSD image: the shared AtomixOS GPT layout (boot
# slot A + rootfs slot A; slot B and /data are created by initrd repart
# on first boot) but with no bootloader written. The first 16 MiB stay
# zero so the Rockchip BootROM keeps booting the stock eMMC chain,
# which chain-loads the mainline U-Boot from the stock boot partition
# (nix/chainload-dp105f.nix); the `uboot` argument mkBoardPackages
# passes is therefore deliberately unused here.
{
  stdenv,
  util-linux,
  buildConfiguration,
  board ? nixosConfig.atomixos.board,
  nixosConfig,
  squashfsImage,
  bootPartition,
  partitionLayout,
}:

let
  nixosVersion = nixosConfig.system.nixos.version;
  nixosSeries =
    let
      match = builtins.match "([0-9]+\\.[0-9]+).*" nixosVersion;
    in
    if match == null then nixosVersion else builtins.elemAt match 0;
  imageName = "atomixos-${board}-${nixosSeries}${buildConfiguration.artifactSuffix}.img";

  buildScript = stdenv.mkDerivation {
    name = "build-image-dp105f-script";
    src = ../scripts/build-image-dp105f.sh;
    dontUnpack = true;
    dontBuild = true;
    installPhase = ''
      substitute $src $out \
        --replace-fail "@squashfs@" "${squashfsImage}" \
        --replace-fail "@bootPartition@" "${bootPartition}" \
        --replace-fail "@imageName@" "${imageName}" \
        --replace-fail "@bootStartMiB@" "${toString partitionLayout.boot.startMiB}" \
        --replace-fail "@bootSizeMiB@" "${toString partitionLayout.boot.sizeMiB}" \
        --replace-fail "@bootTypeGuid@" "${partitionLayout.boot.typeGuid}" \
        --replace-fail "@bootLabelA@" "${partitionLayout.boot.labels.a}" \
        --replace-fail "@rootfsStartMiB@" "${toString partitionLayout.rootfs.startMiB}" \
        --replace-fail "@rootfsSizeMiB@" "${toString partitionLayout.rootfs.sizeMiB}" \
        --replace-fail "@rootfsTypeGuid@" "${partitionLayout.rootfs.typeGuid}" \
        --replace-fail "@rootfsLabelA@" "${partitionLayout.rootfs.labels.a}" \
        --replace-fail "@bootLabelB@" "${partitionLayout.boot.labels.b}" \
        --replace-fail "@rootfsLabelB@" "${partitionLayout.rootfs.labels.b}" \
        --replace-fail "@gptTailSlackMiB@" "${toString partitionLayout.gptTailSlackMiB}"
      chmod +x $out
    '';
  };
in
stdenv.mkDerivation {
  name = "${board}-image";
  version = "0.1.0";

  nativeBuildInputs = [
    util-linux # sfdisk
  ];

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    bash ${buildScript}
    install -m 0444 ${buildConfiguration.tomlFile} "$out/build.toml"
    install -m 0444 ${buildConfiguration.metadataFile} "$out/build-metadata.json"
  '';

  passthru = {
    artifactName = imageName;
    inherit buildConfiguration;
  };
}
