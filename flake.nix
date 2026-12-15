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
          opencode-pty = pkgs.callPackage ./pkgs/opencode-pty { };
          # Select mkAgentStack's v2 adapter for nixpkgs' `opencode` executable.
          wrappedOpenCode = writeNuBin "opencode2" ''
            def --wrapped main [...args: string] {
              $env.SHELL = "${lib.getExe terminalShell}"
              $env.OPENCODE_PTY_BIN = $env.OPENCODE_PTY_BIN? | default --empty "${lib.getExe opencode-pty}"
              exec "${lib.getExe pkgs.opencode}" ...$args
            }
          '';
          llm-stack = mkAgentSandbox {
            name = "llm-stack";
            harness = wrappedOpenCode;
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
              opencode-pty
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
