# Builds the DP105F device tree blob from nix/dts/rk3326-dp105f.dts.
# The board DTS includes the in-tree rk3326.dtsi, so it is preprocessed
# against the configured kernel's source tree and compiled with dtc,
# following the cpp+dtc pattern NixOS uses for device tree overlays.
# The output layout matches the kernel dtbs package (rockchip/<name>.dtb)
# so hardware.deviceTree can consume it unchanged.
{
  stdenv,
  lib,
  buildPackages,
  kernel,
}:
stdenv.mkDerivation {
  pname = "dtb-dp105f";
  version = "1.0";

  src = ./dts;

  nativeBuildInputs = [ buildPackages.dtc ];

  buildPhase = ''
    runHook preBuild
    ${buildPackages.stdenv.cc}/bin/cpp -nostdinc \
      -I ${kernel.src}/arch/arm64/boot/dts \
      -I ${kernel.src}/arch/arm64/boot/dts/rockchip \
      -I ${kernel.src}/include \
      -undef -D__DTS__ -x assembler-with-cpp \
      rk3326-dp105f.dts rk3326-dp105f.dts.tmp
    dtc -I dts -O dtb -o rk3326-dp105f.dtb rk3326-dp105f.dts.tmp
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out/rockchip
    cp rk3326-dp105f.dtb $out/rockchip/
    runHook postInstall
  '';

  meta = {
    description = "Device tree blob for the C-Link CL-RK3326-DP105F (Pastigio FRAME156)";
    platforms = lib.platforms.linux;
  };
}
