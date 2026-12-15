{ lib, stdenvNoCC, autoPatchelfHook, fetchurl, opencode }:

let
  platform = {
    x86_64-linux = "linux-x64-gnu";
    aarch64-linux = "linux-arm64-gnu";
    aarch64-darwin = "darwin-arm64";
  }.${stdenvNoCC.hostPlatform.system};
  name = "pty-${platform}";
  # Bun allows trailing commas before closing braces and brackets.
  lock = builtins.readFile "${opencode.src}/bun.lock";
  json = lib.concatMapStrings (part: if builtins.isList part then builtins.head part else part)
    (builtins.split ",([[:space:]]*[]}])" lock);
  entry = (builtins.fromJSON json).packages."@opencode/${name}";
  version = lib.removePrefix "@opencode/${name}@" (builtins.head entry);
in
stdenvNoCC.mkDerivation {
  pname = "opencode-pty";
  inherit version;
  src = fetchurl {
    url = "https://registry.npmjs.org/@opencode/${name}/-/${name}-${version}.tgz";
    hash = lib.last entry;
  };
  nativeBuildInputs = lib.optional stdenvNoCC.hostPlatform.isLinux autoPatchelfHook;
  dontStrip = true;
  installPhase = ''
    install -Dm755 bin/opencode-pty $out/bin/opencode-pty
  '';
  meta.mainProgram = "opencode-pty";
}
