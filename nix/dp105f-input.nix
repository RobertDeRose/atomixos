# The wrapper supplies a local directory outside the Git flake snapshot.
# Copy only the file this derivation uses, never the whole firmware backup.
name:
let
  dir = builtins.getEnv "ATOMIXOS_DP105F_FIRMWARE";
  path = dir + "/" + name;
in
if dir == "" || !builtins.pathExists path then null else builtins.path { inherit path name; }
