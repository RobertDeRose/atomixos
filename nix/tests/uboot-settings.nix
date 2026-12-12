# Interpret the requested settings at evaluation time. Compare against the
# generated .config only in the check's build phase.
{ lib, uboot }:
let
  settings = builtins.filter (lib.hasPrefix "CONFIG_") (
    map lib.trim (lib.splitString "\n" uboot.extraConfig)
  );
in
{
  ubootConfig =
    name:
    let
      prefix = "CONFIG_${name}=";
    in
    lib.removePrefix prefix (
      lib.findFirst (lib.hasPrefix prefix) (throw "Missing ${prefix} in ${uboot.name}") settings
    );
  enabledSettings = builtins.filter (line: !(lib.hasSuffix "=n" line)) settings;
}
