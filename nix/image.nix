# Assemble the factory GPT, boot A, root A and optional Rockchip loaders.
# GPT and slot A are shared. A null imageBootloader leaves raw loader offsets unused
# for boards that start from firmware on a different device.
{
  stdenv,
  util-linux,
  imageBootloader,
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
    name = "build-image-script";
    src = ../scripts/build-image.sh;
    dontUnpack = true;
    dontBuild = true;
    installPhase = ''
      substitute $src $out \
        --replace-fail "@squashfs@" "${squashfsImage}" \
        --replace-fail "@bootPartition@" "${bootPartition}" \
        --replace-fail "@imageBootloader@" "${if imageBootloader == null then "" else imageBootloader}" \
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
