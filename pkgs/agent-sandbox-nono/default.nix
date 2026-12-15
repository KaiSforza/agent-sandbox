{ lib, writeNuBin, nushell, coreutils, nono, ... }:
let
  # Nushell resolves relative imports from the script path it was given.
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./agent-sandbox-nono.nu
      ./agents.nu
      ./sandbox.nu
      ./ip.nu
    ];
  };
in
writeNuBin "agent-sandbox-nono" ''
  use std/util "path add"
  path add ${nushell}/bin ${nono}/bin ${coreutils}/bin
  source ${src}/agent-sandbox-nono.nu
''
