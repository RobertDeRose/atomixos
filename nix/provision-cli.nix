# Provisioning CLI shared by first-boot and os-verification.
{ pkgs }:
pkgs.python3Packages.buildPythonApplication {
  pname = "atomixos-provision";
  version = "0.1.0";
  pyproject = true;

  src = ../scripts/atomixos_provision;

  build-system = [ pkgs.python3Packages.hatchling ];
  dependencies = [
    pkgs.python3Packages.click
    pkgs.python3Packages.jsonschema
    pkgs.python3Packages.litestar
    pkgs.python3Packages.uvicorn
  ];

  postInstall = ''
    mkdir -p "$out/share/atomixos"
    install -m0644 ${../scripts/atomixos_provision/assets/atomixos.png} "$out/share/atomixos/atomixos.png"
    install -m0644 ${../scripts/atomixos_provision/assets/config_dropzone.png} "$out/share/atomixos/config_dropzone.png"
    install -m0644 ${../schemas/config.schema.json} "$out/share/atomixos/config.schema.json"
    install -m0644 ${../defaults/lan.json} "$out/share/atomixos/lan-defaults.json"
  '';

  # Tests require NixOS VM environment
  doCheck = false;
}
