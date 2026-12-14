#!/usr/bin/env nu

use ./sandbox.nu *

# Run an agent under nono with read/write access to the working directory.
#
# Specify each list flag once, as comma-separated text or a JSON array of strings.
# Path flags also accept colon-separated text. Use arrays for paths containing
# commas or colons. Import with `use ./agent-sandbox-nono.nu` for native lists.
#
# Omit --allowed-domains to skip domain filtering. An empty list or empty string
# allows built-in domains, MCP hosts and any remote gateway.
# Supply --gateway-host and --gateway-port together. Local gateways open only
# their port. Use -- before the executable to forward its own flags.
#
# Set AGENT_SANDBOX_NONO_DRY_RUN=1 to print the profile without launching.
# CLAUDE_CODE_TMPDIR sets the temporary base directory (default: /tmp).
# CLAUDE_CODE_PLUGIN_DIRS lists colon-separated plugin directories.
# EDITOR and VISUAL get sandbox defaults for Helix, Vim, Neovim and Kakoune.
@example "Launch Claude Code in the current directory" {
    agent-sandbox-nono claude
}
@example "Preview the OpenCode profile with only the default and plugin domains" {
    agent-sandbox-nono --dry-run --allowed-domains '' llm-stack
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
    --allowed-domains: ListFlag   # Extra domains. Use [] for defaults only.
    --allow-write: ListFlag = []  # Additional writable paths.
    --deny-read: ListFlag = []    # Paths to deny.
    --gateway-host: string        # Model gateway hostname or IP address.
    --gateway-port: int           # Model gateway TCP port (1-65535).
    --gateway-loopback            # Treat a custom gateway hostname as local.
    cmd: string                   # Executable. opencode, opencode2 and llm-stack use OpenCode settings.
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
    let network = build-network $domains (get-mcp-hosts) $gateway
    let name = $cmd | path basename
    let kind = match $name {
        "opencode" | "opencode2" | "llm-stack" => "opencode"
        _ => "claude"
    }

    let tmp = prepare-tmpdir
    let dirs = data-dirs $kind
    let filesystem = build-filesystem $dirs $tmp $kind $writable $denied
    let json = build-profile $kind $filesystem $network | to json

    if $gateway.loopback? == true {
        print -e $"agent-sandbox-nono: loopback port ($gateway.port) is open for the model gateway"
    }

    # Other launches may still need their profiles in the same directory.
    let profile = mktemp -p $tmp agent-sandbox-nono.XXXXXX
    try {
        let launch = [
            "nono" "run" "-s" "--no-diagnostics" "--allow-cwd"
            "--profile" $profile "--" $cmd ...$args
        ]
        if $dry_run or ($env.AGENT_SANDBOX_NONO_DRY_RUN? | default "") != "" {
            print -e $"would run: ($launch | str join ' ')"
            $json
        } else {
            $json | save -f $profile
            mkdir ...$dirs
            if $nu.os-info.name == "linux" or ($env.TMPDIR? | default "") == "" {
                $env.TMPDIR = $tmp
            }
            if $env.EDITOR? != null {
                $env.EDITOR = sandbox-editor $env.EDITOR $tmp
            }
            if $env.VISUAL? != null {
                $env.VISUAL = sandbox-editor $env.VISUAL $tmp
            }
            print -e $"agent-sandbox-nono: running ($name) inside nono"
            run-external ...$launch
        }
    } finally {
        rm -f $profile
    }
}
