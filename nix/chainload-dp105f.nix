# The chain-load boot image for the DP105F's stock `boot` partition:
# the mainline U-Boot package wrapped as an Android boot image with the
# stock resource image carried over (see nix/build-chainload-img.py).
# Writing it to the stock boot partition is the only eMMC write the
# port ever makes, and the stock image it replaces is restorable from
# the same backup this package takes as input.
#
# stockBootImage is the stock boot partition image from the board
# owner's firmware backup, staged at firmware/dp105f/boot.img (not in
# git; see firmware/dp105f/README.md).
{
  stdenv,
  python3,
  uboot,
  stockBootImage,
}:
if stockBootImage == null then
  throw "Place the stock boot.img in firmware/dp105f and run mise run build:chainload."
else
  stdenv.mkDerivation {
    name = "dp105f-chainload";
    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;

    nativeBuildInputs = [ python3 ];

    installPhase = ''
      runHook preInstall
      mkdir -p $out
      python3 ${./build-chainload-img.py} \
        ${uboot}/u-boot.bin ${stockBootImage} $out/frame156-chainload.img
      runHook postInstall
    '';
  }
