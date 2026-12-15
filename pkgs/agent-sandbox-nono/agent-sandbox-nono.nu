#!/usr/bin/env nu

use std/log
use ./sandbox.nu *
use ./agents.nu agent-profile

# Run an agent under nono with read/write access to the working directory.
#
# Specify each list flag once, as comma-separated text or a JSON array of strings.
# Path flags also accept colon-separated text. Use arrays for paths containing
# commas or colons. Import with `use ./agent-sandbox-nono.nu` for native lists.
#
# --agents overrides AGENT_SANDBOX_NONO_AGENTS and executable detection.
# OpenCode includes Claude by default. Unknown executables use generic.
# Omit --allowed-domains to skip domain filtering. An empty list or empty string
# allows built-in domains, MCP hosts and any remote gateway.
# Supply --gateway-host and --gateway-port together. Local gateways open only
# their port. Use -- before the executable to forward its own flags.
#
# Set AGENT_SANDBOX_NONO_DRY_RUN=1 to print the profile without launching.
# Set NU_LOG_LEVEL=ERROR to suppress launcher notices on stderr.
# Claude uses CLAUDE_CODE_TMPDIR, other profiles use TMPDIR (default: /tmp).
# CLAUDE_CODE_PLUGIN_DIRS lists colon-separated plugin directories.
# EDITOR and VISUAL get sandbox defaults for Helix, Vim, Neovim and Kakoune.
@example "Launch Claude Code in the current directory" {
    agent-sandbox-nono claude
}
@example "Preview the OpenCode profile with only the default and plugin domains" {
    agent-sandbox-nono --dry-run --allowed-domains '' opencode
}
@example "Allow a wrapper to run Goose with Codex" {
    agent-sandbox-nono --agents goose,codex my-wrapper
}
@example "Allow two domains and forward the agent's version flag" {
    agent-sandbox-nono --allowed-domains 'docs.example.org,api.example.org' -- opencode --version
}
@example "Allow two output directories while denying a private path" {
    agent-sandbox-nono --allow-write '["/work/a,b","/tmp/data"]' --deny-read /work/private opencode
}
@example "Pass native lists after importing the module" {
    agent-sandbox-nono --allowed-domains [docs.example.org] --allow-write [/work /tmp/data] opencode
}
@example "Use a local model gateway and forward a prompt to OpenCode" {
    agent-sandbox-nono --gateway-host localhost --gateway-port 8080 opencode run "Summarize this project"
}
export def main [
    --dry-run                     # Print the profile and command without launching.
    --agents: ListFlag            # Exact profiles: generic, claude, opencode, codex, gemini, pi, copilot, qwen, goose.
    --allowed-domains: ListFlag   # Extra domains. Use [] for defaults only.
    --allow-write: ListFlag = []  # Additional writable paths.
    --deny-read: ListFlag = []    # Paths to deny.
    --gateway-host: string        # Model gateway hostname or IP address.
    --gateway-port: int           # Model gateway TCP port (1-65535).
    --gateway-loopback            # Treat a custom gateway hostname as local.
    cmd: string                   # Executable to run.
    ...args: string               # Arguments passed to the executable in order.
] {
    # Capture flag spans here: forwarding values replaces their spans with the call site.
    let gateway = normalize-gateway $gateway_host $gateway_port $gateway_loopback --spans {
        host: (metadata $gateway_host).span
        port: (metadata $gateway_port).span
        loopback: (metadata $gateway_loopback).span
    }
    let domains = if $allowed_domains != null {
        parse-list-flag $allowed_domains --span (metadata $allowed_domains).span
    }
    let writable = parse-list-flag $allow_write --paths --span (metadata $allow_write).span
    let denied = parse-list-flag $deny_read --paths --span (metadata $deny_read).span
    let name = $cmd | path basename
    let requested = if $agents != null {
        parse-list-flag $agents --span (metadata $agents).span
    } else if ($env.AGENT_SANDBOX_NONO_AGENTS? | is-not-empty) {
        parse-list-flag $env.AGENT_SANDBOX_NONO_AGENTS
    }
    let agent = agent-profile $name $requested
    let claude = 'claude' in $agent.names
    let hosts = if $claude { get-mcp-hosts } else { [] }
    let network = build-network $domains ($agent.domains ++ $hosts) $gateway
    let tmp = prepare-tmpdir --claude=$claude
    let filesystem = build-filesystem $agent $tmp $writable $denied
    let json = build-profile $agent $filesystem $network | to json

    if $gateway.loopback? == true {
        log warning $"agent-sandbox-nono: loopback port ($gateway.port) is open for the model gateway"
    }

    # Other launches may still need their profiles in the same directory.
    let profile = mktemp -p $tmp agent-sandbox-nono.XXXXXX
    try {
        let launch = [
            "nono" "run" "-s" "--no-diagnostics" "--allow-cwd"
            "--profile" $profile "--" $cmd ...$args
        ]
        if $dry_run or ($env.AGENT_SANDBOX_NONO_DRY_RUN? | default "") != "" {
            log info $"would run: ($launch | str join ' ')"
            $json
        } else {
            $json | save -f $profile
            if ($agent.dirs | is-not-empty) { mkdir ...$agent.dirs }
            if not $claude or $nu.os-info.name == "linux" or ($env.TMPDIR? | default "") == "" {
                $env.TMPDIR = $tmp
            }
            if $env.EDITOR? != null {
                $env.EDITOR = sandbox-editor $env.EDITOR $tmp
            }
            if $env.VISUAL? != null {
                $env.VISUAL = sandbox-editor $env.VISUAL $tmp
            }
            log info $"agent-sandbox-nono: running ($name) inside nono"
            run-external ...$launch
        }
    } finally {
        rm -f $profile
    }
}
