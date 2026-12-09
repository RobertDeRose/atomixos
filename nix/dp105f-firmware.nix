# Proprietary firmware blobs for the DP105F, staged from the board owner's
# own stock firmware. The blobs are not committed to git (see
# firmware/dp105f/README.md for the inventory and how each is obtained);
# this package installs them from the local firmware/dp105f/ directory
# and fails with a clear message when a required blob is missing, rather
# than silently building an image with dead hardware.
{ stdenv, lib }:
stdenv.mkDerivation {
  pname = "dp105f-firmware";
  version = "1.0";

  src = ../firmware/dp105f;
  dontUnpack = true;

  installPhase = ''
    runHook preInstall
    missing=0
    for f in gsl3676-frame156.fw rk915_fw.bin rk915_patch.bin; do
      if [ ! -f "$src/$f" ]; then
        echo "error: firmware/dp105f/$f is missing" >&2
        echo "see firmware/dp105f/README.md for how to produce it" >&2
        missing=1
      fi
    done
    [ "$missing" = 0 ] || exit 1

    mkdir -p $out/lib/firmware/silead
    cp $src/gsl3676-frame156.fw $out/lib/firmware/silead/

    # The RK915 driver asks for the WiFi blobs under both the Rockchip
    # and the original Seekwave names.
    cp $src/rk915_fw.bin $out/lib/firmware/rk915_fw.bin
    cp $src/rk915_patch.bin $out/lib/firmware/rk915_patch.bin
    cp $src/rk915_fw.bin $out/lib/firmware/ssv6160-fw.bin
    cp $src/rk915_patch.bin $out/lib/firmware/ssv6160-patch.bin

    runHook postInstall
  '';

  meta = {
    description = "Proprietary firmware blobs for the C-Link CL-RK3326-DP105F";
    platforms = lib.platforms.linux;
  };
}
