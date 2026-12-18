{
  pkgs,
  ...
}:
let
  inherit (builtins.fromTOML (builtins.readFile ../../mise.toml)) tasks;
  # Exercise the actual image builder with small slots and recognizable loaders.
  payload = pkgs.runCommand "image-fixtures" { } ''
    mkdir -p "$out"
    printf RK33 >"$out/idbloader.img"
    printf FIT2 >"$out/u-boot.itb"
    printf boot >"$out/boot.vfat"
    printf root >"$out/rootfs.squashfs"
  '';
  imageFor =
    board: imageBootloader:
    let
      image = pkgs.callPackage ../image.nix {
        inherit board imageBootloader;
        bootPartition = payload;
        squashfsImage = payload;
        partitionLayout = pkgs.lib.recursiveUpdate (import ../partition-layout.nix) {
          boot.sizeMiB = 1;
          rootfs = {
            startMiB = 17;
            sizeMiB = 1;
          };
        };
        nixosConfig.system.nixos.version = "26.05";
        buildConfiguration = {
          artifactSuffix = "";
          tomlFile = ../../build.toml;
          metadataFile = pkgs.writeText "metadata.json" "{}";
        };
      };
    in
    "${image}/${image.artifactName}";
in
pkgs.runCommand "build-config-workflow-check"
  {
    BUILD_ARTIFACTS = pkgs.writeShellScript "build-artifacts" ''
      set -euo pipefail
      usage_board=rock64
      ${tasks."build:squashfs".run}
      ${tasks."build:rauc-bundle".run}
      ${tasks."build:boot-script".run}
      export usage_lima=true usage_vm=frame-builder
      ${tasks."build:chainload".run}
    '';
    nativeBuildInputs = [
      pkgs.bash
      pkgs.coreutils
      pkgs.gnugrep
    ];
  }
  ''
    export TEST_REPO="$TMPDIR/repository with spaces"
    mkdir -p "$TEST_REPO/scripts" "$TEST_REPO/.mise"
    cp ${../../mise.toml} "$TEST_REPO/mise.toml"
    cp -R ${../../.mise/tasks} "$TEST_REPO/.mise/tasks"
    cp ${../../scripts/nix-with-build-config.sh} "$TEST_REPO/scripts/nix-with-build-config.sh"
    cp ${../../scripts/boards.txt} "$TEST_REPO/scripts/boards.txt"
    cp ${../../scripts/boards.sh} "$TEST_REPO/scripts/boards.sh"
    cp ${../../scripts/build.sh} "$TEST_REPO/scripts/build.sh"
    cp ${../../scripts/build-artifact.sh} "$TEST_REPO/scripts/build-artifact.sh"
    chmod +x "$TEST_REPO/scripts/"*.sh
    patchShebangs "$TEST_REPO/scripts"

    ${pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
      gateway=${imageFor "cm3" payload}
      frame=${imageFor "dp105f" null}
      for image in "$gateway" "$frame"; do
        cmp -n 4 -i $((16 << 20)):0 "$image" ${payload}/boot.vfat
        cmp -n 4 -i $((17 << 20)):0 "$image" ${payload}/rootfs.squashfs
      done
      cmp -n 4 -i $((64 * 512)):0 "$gateway" ${payload}/idbloader.img
      cmp -n 4 -i $((16384 * 512)):0 "$gateway" ${payload}/u-boot.itb
      cmp -n 4 -i $((64 * 512)):0 "$frame" /dev/zero
      cmp -n 4 -i $((16384 * 512)):0 "$frame" /dev/zero
    ''}
    export FLASH_TEST=${./flash-task.sh}
    ${pkgs.bash}/bin/bash ${./build-config-workflow.sh}
    mkdir -p "$out"
  ''
