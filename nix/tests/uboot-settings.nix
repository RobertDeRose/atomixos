# Interpret the requested settings at evaluation time. Compare against the
# generated .config only in the check's build phase.
{
  lib,
  uboot,
  board,
}:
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
  fwEnvLines = lib.filter (line: line != "") (
    map lib.trim (lib.splitString "\n" board.environment.etc."fw_env.config".text)
  );

  # Kconfig can silently ignore a requested setting or re-enable a disabled one.
  checkSettings = ''
    while IFS= read -r setting; do
      case "$setting" in
        *=n)
          if grep -Eq "^''${setting%=n}=[ym]$" ${uboot}/u-boot.config; then
            echo "Unexpected U-Boot setting: $setting" >&2
            exit 1
          fi
          ;;
        *)
          grep -qxF -- "$setting" ${uboot}/u-boot.config || {
            echo "Missing U-Boot setting: $setting" >&2
            exit 1
          }
          ;;
      esac
    done <<'SETTINGS'
    ${lib.concatStringsSep "\n" settings}
    SETTINGS
  '';
}
