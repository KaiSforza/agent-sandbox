{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    agent-pkgs.url = "github:agent-stacks/agent-pkgs";
    flake-parts.url = "github:hercules-ci/flake-parts";
  };

  outputs = inputs@{ flake-parts, nixpkgs, agent-pkgs, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      perSystem = { system, pkgs, self', inputs', ... }:
        let
          inherit (pkgs) lib;
          agent-pkgs-lib = agent-pkgs.lib.${system};
          writeNuBin = pkgs.callPackage ./pkgs/write-nu-bin { };
          agent-sandbox-nono =
            pkgs.callPackage ./pkgs/agent-sandbox-nono {
              inherit writeNuBin;
              inherit (inputs'.agent-pkgs.packages) nono;
            };
          llm-stack =
            agent-pkgs-lib.mkAgentStack {
              name = "llm-stack";
              harness = inputs'.agent-pkgs.packages.opencode2;
              plugins = with inputs'.agent-pkgs.packages; [
                agent-plugin-caveman
                agent-plugin-superpowers
              ];
            };
          llm-sandbox = writeNuBin "llm-sandbox" ''
            def --wrapped main [...args: string] {
              if ($env.LLM_AGENT_STACK_BIN? | is-empty) {
                $env.AGENT_SANDBOX_NONO_AGENTS = $env.AGENT_SANDBOX_NONO_AGENTS? | default --empty "opencode,claude"
              }
              let stack = $env.LLM_AGENT_STACK_BIN? | default --empty "${lib.getExe llm-stack}"
              exec "${lib.getExe agent-sandbox-nono}" $stack ...$args
            }
          '';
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
