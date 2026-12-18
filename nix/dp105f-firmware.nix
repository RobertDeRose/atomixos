# RK915 is the only uplink. Touch remains optional during panel bring-up.
{ lib, runCommand }:
let
  input = import ./dp105f-input.nix;
  firmware = input "rk915_fw.bin";
  patch = input "rk915_patch.bin";
  touch = input "gsl3676-frame156.fw";
in
runCommand "dp105f-firmware"
  {
    meta.platforms = lib.platforms.linux;
  }
  (
    if firmware == null || patch == null then
      ''
        echo "Missing RK915 firmware. See firmware/dp105f/README.md and use mise run build --board dp105f." >&2
        exit 1
      ''
    else
      ''
        dest=$out/lib/firmware
        install -Dm644 ${firmware} "$dest/rockchip/rk915_fw.bin"
        install -Dm644 ${patch} "$dest/rockchip/rk915_patch.bin"
      ''
      + lib.optionalString (touch != null) ''
        install -Dm644 ${touch} "$dest/silead/gsl3676-frame156.fw"
      ''
  )
