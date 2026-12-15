# Agent Sandbox

Run coding agents under [nono][nono] with read/write access to the current
directory. The [Nix flake][flake] bundles OpenCode 2 with Caveman and Superpowers.
You can also sandbox any agent on your `PATH`.

## Quick Start

Requires Nix with flakes enabled on Linux (x86-64 or ARM64) or Apple Silicon macOS.
From the repository root:

```nu
nix run . -- --dry-run       # Preview the sandbox without starting OpenCode
nix run .                    # Start OpenCode
nix develop -c llm-sandbox   # Include Nushell and DDGS search MCP servers
```

**The dev shell replaces `opencode.jsonc` in the current directory** with a
symlink to its generated configuration. Save any existing file first.

To work elsewhere, run `nix run /path/to/agent-sandbox` from the project you
want the agent to edit.

## Run Another Agent

The launcher provides nono. Supply the agent on `PATH` or by absolute path.
The first `--` ends Nix options; a second `--` before the executable passes
the remaining flags to the agent.

```nu
nix run '.#agent-sandbox-nono' -- --dry-run codex
nix run '.#agent-sandbox-nono' -- -- codex --version
nix shell '.#agent-sandbox-nono'   # Put the launcher on PATH for examples below
```

## Choose Profiles

All profiles include the working directory, private temporary storage, read
access to the Nix store and common runtime rules. `generic` adds no agent
home directories. The launcher selects profiles by executable name:

| Executable                             | Default profiles       |
|----------------------------------------|------------------------|
| `opencode`, `opencode2`                | `opencode,claude`      |
| `claude`, `codex`, `gemini`, `copilot` | Same as the executable |
| `goose`, `pi`, `qwen`                  | Same as the executable |
| Anything else                          | `generic`              |

Combine profiles for programs that run locally. OpenCode includes Claude
because it can [run Claude Code][claude-agent]. Calling a remote model API
alone doesn't require that CLI's files.

**Precedence:** `--agents` overrides `AGENT_SANDBOX_NONO_AGENTS`, which
overrides detection. Explicit lists replace defaults. Duplicate names merge;
unknown profile names are errors.

```nu
agent-sandbox-nono --agents opencode opencode2       # OpenCode alone
agent-sandbox-nono --dry-run --agents goose,codex goose
$env.AGENT_SANDBOX_NONO_AGENTS = "goose,codex"       # Nushell session default
```

In `pkgs.mkShell`, set `AGENT_SANDBOX_NONO_AGENTS = "goose,codex";`.
The `llm-sandbox` wrapper defaults to `opencode,claude` for `llm-stack`.
Set `LLM_AGENT_STACK_BIN` to use another executable and its detected profiles.

## Build a Sandbox in Nix

With this flake as an input named `agent-sandbox`, use `mkAgentSandbox` inside
`perSystem` to build a sandboxed stack:

```nix
packages.review = inputs'.agent-sandbox.legacyPackages.mkAgentSandbox {
  name = "review";
  harness = inputs'.agent-pkgs.packages.opencode2;
  agents = [ "opencode" ]; # Optional: override the harness defaults.
};
```

The helper forwards `harness`, `plugins` and other stack options to `mkAgentStack`.
To wrap an existing package instead, pass `stack = myStack;` alongside `name`.
Both `llm-stack` and `llm-sandbox` wrap the same underlying stack, available as
`llm-stack.unwrapped`.

## Inspect and Adjust Permissions

`--dry-run` writes profile JSON to stdout and the proposed command to stderr.
Set `AGENT_SANDBOX_NONO_DRY_RUN=1` to preview every launch or `NU_LOG_LEVEL=ERROR`
to suppress launcher notices and warnings.

```nu
agent-sandbox-nono --dry-run claude | from json | get filesystem
agent-sandbox-nono --dry-run --allowed-domains '[]' opencode2 | from json | get network
```

**Files.** Grant extra writable paths with `--allow-write` and exclude private
paths with `--deny-read`. Pass each list option once, as comma-separated text
or a JSON array. Paths also accept colon separators. Use JSON for paths
containing commas or colons.

```nu
agent-sandbox-nono --allow-write '["/tmp/a,b","/tmp/data"]' --deny-read ./private codex
```

**Network.** Omit `--allowed-domains` to skip domain filtering. Use `'[]'`
for defaults or list extra domains for login and model requests. Defaults
include profile domains, remote gateways and, for Claude, MCP hosts from
`.mcp.json` files in the colon-separated `CLAUDE_CODE_PLUGIN_DIRS` list.

```nu
agent-sandbox-nono --allowed-domains 'api.example.org,docs.example.org' opencode2
agent-sandbox-nono --gateway-host localhost --gateway-port 8080 opencode2
```

Supply the gateway host and port together. Local gateways open the specified
port. Add `--gateway-loopback` for a custom loopback hostname. Configure the
agent itself to use the gateway.

## OpenCode Terminal

The bundled stack defaults `OPENCODE_PTY_BIN` to the standalone `opencode-pty`
package. Set it to another executable to override it. For an external OpenCode:

```nu
let pty = nix build '.#opencode-pty' --no-link --print-out-paths | str trim
$env.OPENCODE_PTY_BIN = $pty | path join bin opencode-pty
agent-sandbox-nono opencode2
```

The stack uses OpenCode from nixpkgs. Nix reads the daemon version and SHA-512
hash from that release's `bun.lock` and patches the executable on Linux.

## Tests

Run `nu -n pkgs/agent-sandbox-nono/test.nu` from the repository root.
Each `@test` runs in a fresh Nushell process with a temporary home and a
stand-in for nono. The suite reports each result and a summary, then exits
with status 1 on failure. Set `NO_COLOR=1` for plain text.

[claude-agent]: https://opencode.ai/docs/claude-agent
[flake]: ./flake.nix
[nono]: https://nono.sh/
