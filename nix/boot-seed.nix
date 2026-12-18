# Import one boot A file before its consumer and initial slot confirmation.
{
  pkgs,
  target,
  group,
  consumer,
  required,
}:
let
  consumers = [
    consumer
    "first-boot.service"
  ];
  args = pkgs.lib.escapeShellArgs [
    target
    group
    (if required then "required" else "optional")
  ];
in
{
  description = "Import initial ${baseNameOf target} from boot A";
  before = consumers;
  requiredBy = consumers;
  unitConfig = {
    ConditionPathExists = "!/data/.completed_first_boot";
    RequiresMountsFor = [ "/data" ];
  };
  path = [
    pkgs.coreutils
    pkgs.util-linux
  ];
  serviceConfig = {
    Type = "oneshot";
    RemainAfterExit = true;
    PrivateMounts = true;
  };
  script = ''
    exec ${pkgs.bash}/bin/bash ${../scripts/import-boot-seed.sh} ${args}
  '';
}
