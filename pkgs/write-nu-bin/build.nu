# Install the Nushell entry point supplied by the Nix derivation.
let bin = $env.out | path join bin
let executable = $bin | path join $env.name
mkdir $bin
$env.launcher | save $executable
^chmod 755 $executable
