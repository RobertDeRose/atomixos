# Out-of-tree kernel module for the Rockchip RK915 SDIO WiFi chip (a
# Seekwave SV6160), from rei512's forward port of the vendor mac80211
# driver. This is the driver the framarchy project proved on this board
# family; the clean-room sv6160 driver is younger and needs its own
# dw_mmc work, so it is the follow-up candidate, not the first landing.
# The source is pinned by commit and fetched as a tarball; the module
# also needs the MMC quirk patch (nix/patches/kernel-rk915-mmc-quirks.patch,
# applied by the board's kernelPatches) or the SDIO interface wedges
# under load.
{
  stdenv,
  lib,
  fetchurl,
  kernel,
}:
stdenv.mkDerivation {
  pname = "rk915";
  version = "0-unstable-2026-10-01";

  src = fetchurl {
    url = "https://codeload.github.com/rei512/rk915/tar.gz/87e2a4060af3f2508f05d1bff5724dbb381d0ae5";
    hash = "sha256-zLLVNKPAhS9d4Illwxgug9iAyf+At5po14tuqQubwd4=";
  };

  nativeBuildInputs = kernel.moduleBuildDependencies;

  makeFlags = [ "KROOT=${kernel.dev}/lib/modules/${kernel.modDirVersion}/build" ];

  installPhase = ''
    runHook preInstall
    install -D -m 0644 rk915.ko \
      $out/lib/modules/${kernel.modDirVersion}/misc/rk915.ko
    runHook postInstall
  '';

  meta = {
    description = "RK915 (Seekwave SV6160) SDIO WiFi kernel module";
    license = lib.licenses.gpl2Plus;
    platforms = lib.platforms.linux;
  };
}
