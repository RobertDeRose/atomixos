# rei512's mac80211 port for the RK915 (Seekwave SV6160) requires the
# SDIO quirks in kernel-rk915-mmc-quirks.patch under load.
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
    name = "rk915.tar.gz";
    url = "https://codeload.github.com/rei512/rk915/tar.gz/87e2a4060af3f2508f05d1bff5724dbb381d0ae5";
    hash = "sha256-zLLVNKPAhS9d4Illwxgug9iAyf+At5po14tuqQubwd4=";
  };

  # Linux 7.0 declares mac_pton in linux/hex.h.
  postPatch = ''
    substituteInPlace src/umac_if.c \
      --replace-fail '#include <linux/firmware.h>' $'#include <linux/firmware.h>\n#include <linux/hex.h>'
  '';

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
