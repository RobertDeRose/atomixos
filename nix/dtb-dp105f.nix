# Unpack the kernel tarball for its matching Rockchip DTS includes and bindings.
{
  stdenv,
  lib,
  buildPackages,
  kernel,
}:
stdenv.mkDerivation {
  pname = "dtb-dp105f";
  version = "1.0";

  src = kernel.src;
  dontConfigure = true;

  nativeBuildInputs = [ buildPackages.dtc ];

  buildPhase = ''
    runHook preBuild
    "$CC" -E -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
      -I arch/arm64/boot/dts/rockchip -I include \
      ${./dts/rk3326-dp105f.dts} -o rk3326-dp105f.dts.tmp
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
