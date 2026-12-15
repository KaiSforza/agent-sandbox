{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    agent-pkgs.url = "github:agent-stacks/agent-pkgs";
    flake-parts.url = "github:hercules-ci/flake-parts";
  };

  outputs = inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      # flake-parts does not project system-specific libraries by default.
      perInput = system: input: {
        lib = input.lib.${system} or { };
      };

      perSystem = { pkgs, inputs', ... }:
        let
          inherit (pkgs) lib;
          writeNuBin = pkgs.callPackage ./pkgs/write-nu-bin { };
          agent-sandbox-nono =
            pkgs.callPackage ./pkgs/agent-sandbox-nono {
              inherit writeNuBin;
              inherit (inputs'.agent-pkgs.packages) nono;
            };
          mkAgentSandbox = pkgs.callPackage ./lib/mk-agent-sandbox.nix {
            inherit (inputs'.agent-pkgs.lib) mkAgentStack;
            inherit writeNuBin agent-sandbox-nono;
          };
          # Interactive terminals read SHELL independently of the project config.
          terminalShell = writeNuBin "nu" ''
            def --wrapped main [...args: string] {
              let history = $env.PWD | path join .agent-stacks history
              mkdir $history
              # Keep history untracked even in projects without our .gitignore.
              let ignore = $history | path join .gitignore
              if not ($ignore | path exists) { '*' | save $ignore }

              # --config-home also moves startup files. Keep the user's originals.
              mut startup = []
              if ($args | is-empty) {
                if ($nu.env-path | path exists) { $startup ++= ['--env-config' $nu.env-path] }
                if ($nu.config-path | path exists) { $startup ++= ['--config' $nu.config-path] }
              }
              exec "${lib.getExe pkgs.nushell}" --config-home $history ...$startup ...$args
            }
          '';
          # OpenCode 2.5.1 extracts an unpatched PTY daemon at runtime on Linux.
          opencode2 = inputs'.agent-pkgs.packages.opencode2.overrideAttrs (old:
            let
              arch = if pkgs.stdenv.hostPlatform.isAarch64 then "arm64" else "x64";
              name = "pty-linux-${arch}-gnu";
              pty = pkgs.fetchurl {
                url = "https://registry.npmjs.org/@opencode/${name}/-/${name}-0.6.0.tgz";
                hash = {
                  x64 = "sha512-OdeuIfAzBM78DNTBoqcwoDanmlokHg+/wPIIB38QbvTms1mNlbUZhILBOw7ra9EwUfSOy6jfcUlrBFLMKj1aOA==";
                  arm64 = "sha512-XMLczimkpuY1fYxn1UmybhbRt7bvDL33qY3NcJq0xE3mNhFTT75SEneduG+3i56+WmIa2QXLrbvubvOWk/u9CQ==";
                }.${arch};
              };
              linux = pkgs.stdenv.hostPlatform.isLinux;
            in {
              # Install before the package's auto-formatelf hook runs.
              postInstall = (old.postInstall or "") + lib.optionalString linux ''
                mkdir -p $out/libexec
                tar -xzf ${pty} -C $out/libexec --strip-components=2 package/bin/opencode-pty
                chmod +x $out/libexec/opencode-pty
              '';
              postFixup = (old.postFixup or "") + ''
                wrapProgram $out/bin/opencode2 \
                  --set SHELL ${lib.getExe terminalShell} \
                  ${lib.optionalString linux "--set-default OPENCODE_PTY_BIN $out/libexec/opencode-pty"}
              '';
            });
          llm-stack = mkAgentSandbox {
            name = "llm-stack";
            harness = opencode2;
            plugins = with inputs'.agent-pkgs.packages; [
              agent-plugin-caveman
              agent-plugin-superpowers
            ];
          };
          llm-sandbox = mkAgentSandbox {
            name = "llm-sandbox";
            stack = llm-stack.unwrapped;
          };
          mcpServers =
            let
              # Requires an added optional dependency
              ddgs = pkgs.python3Packages.ddgs.overrideAttrs (f: p: {
                passthru = p.passthru // {
                  dependencies = (p.passthru.dependencies or [ ]) ++ p.passthru.optional-dependencies.mcp;
                };
              });
            in
            pkgs.writeTextFile {
              name = ".mcp.json";
              text = builtins.toJSON {
                  "$schema" = "https://opencode.ai/config.json";
                  shell = lib.getExe terminalShell;
                  mcp.servers = {
                  nushell = {
                    type = "local";
                    command = [ (lib.getExe pkgs.nushell) "--mcp" ];
                  };
                  ddgs = {
                    type = "local";
                    command = [ (lib.getExe ddgs) "mcp" ];
                  };
                };
              };
            };
        in
        {
          legacyPackages.mkAgentSandbox = mkAgentSandbox;
          packages = {
            default = llm-sandbox;
            inherit
              llm-sandbox
              llm-stack
              agent-sandbox-nono;
          };
          devShells = {
            default = pkgs.mkShell {
              name = "agent-shell";
              buildInputs = [
                llm-sandbox
              ];
              shellHook = ''
                ln -sf ${mcpServers} opencode.jsonc
              '';
            };
          };
        };
    };
}
