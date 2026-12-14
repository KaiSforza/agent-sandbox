{ lib, buildPackages, nushell }:
name: text:
builtins.derivation {
  inherit name;
  system = buildPackages.nushell.system;
  builder = lib.getExe buildPackages.nushell;
  args = [ "--no-config-file" ./build.nu ];
  PATH = lib.makeBinPath [ buildPackages.coreutils ];
  launcher = ''
    #!${lib.getExe nushell} -n
    ${text}
  '';
} // {
  meta.mainProgram = name;
}
