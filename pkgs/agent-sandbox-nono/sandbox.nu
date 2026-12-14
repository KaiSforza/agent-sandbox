# Validation, profile construction and temporary directory setup for nono.
use ./ip.nu is-local-host

export type ListFlag = oneof<string, list<string>>

# Validate the gateway flags and detect local addresses without a DNS lookup.
@example "Recognize a local gateway automatically" {
    normalize-gateway localhost 8080 false
} --result {host: localhost, port: 8080, loopback: true}
export def normalize-gateway [
    host: oneof<string, nothing> # Gateway hostname or IP, if specified.
    port: oneof<int, nothing>    # TCP port for the gateway.
    loopback: bool               # Force local routing for a custom hostname.
    --spans: record = {}         # Original flag locations from the caller.
]: nothing -> record {
    if $host == null and $port == null and not $loopback { return {} }

    let host_span = $spans.host? | default (metadata $host).span
    let port_span = $spans.port? | default (metadata $port).span
    mut labels = []
    if $host == null and $port == null {
        let span = $spans.loopback? | default (metadata $loopback).span
        $labels ++= [{span: $span, text: "requires --gateway-host and --gateway-port"}]
    } else if $host == null {
        $labels ++= [{span: $port_span, text: "missing --gateway-host for this port"}]
    } else if ($host | str trim | is-empty) {
        $labels ++= [{span: $host_span, text: "empty host; supply a hostname or IP address"}]
    } else if $port == null {
        $labels ++= [{span: $host_span, text: "missing --gateway-port for this host"}]
    }
    if $port != null and $port not-in 1..65535 {
        $labels ++= [{span: $port_span, text: $"port ($port) is outside 1 to 65535"}]
    }
    if ($labels | is-not-empty) {
        error make {
            msg: "Invalid model gateway settings"
            labels: $labels
            help: "Example: --gateway-host localhost --gateway-port 8080"
        }
    }
    let host = $host | str trim
    {host: $host, port: $port, loopback: ($loopback or (is-local-host $host))}
}

# Accept native lists, JSON arrays or delimited text. Never split a list element.
@example "Keep punctuation inside JSON paths" {
    parse-list-flag '["/work/a,b","/tmp/c:d"]' --paths
} --result ['/work/a,b' '/tmp/c:d']
@example "Trim whitespace around comma-separated domains" {
    parse-list-flag 'api.example, docs.example'
} --result ['api.example' 'docs.example']
export def parse-list-flag [
    value: ListFlag # A Nushell list or its command-line representation.
    --paths         # Also split on colons and preserve spaces in paths.
    --span: record  # Original flag location from the caller.
]: nothing -> list<string> {
    if ($value | describe) != 'string' { return $value }
    if $value =~ '^\s*[\[{]' {
        let source = $span | default (metadata $value).span
        let example = if $paths { '["/work","/tmp/data"]' } else { '["api.example","docs.example"]' }
        let hint = $"Use comma-separated values or a JSON array: ($example)"
        let items = try { $value | from json --strict } catch {|err|
            let reason = $err.details.inner.0?.labels.0?.text? | default $err.msg
            error make {
                msg: "Invalid JSON in sandbox flag"
                labels: [{span: $source, text: $reason}]
                help: $hint
            }
        }
        if ($items | describe --detailed).type != 'list' {
            error make {
                msg: "Expected a list of strings"
                labels: [{span: $source, text: "received a JSON object instead of an array"}]
                help: $hint
            }
        }
        let bad = $items | enumerate | where {|row| ($row.item | describe) != 'string' }
        if ($bad | is-not-empty) {
            let item = $bad | first
            error make {
                msg: "Expected a list of strings"
                labels: [{span: $source, text: $"item ($item.index + 1) is ($item.item | describe), not a string"}]
                help: $hint
            }
        }
        return $items
    }
    if $paths {
        $value | split row --regex '[,:]' | where $it != ''
    } else {
        $value | split row ',' | str trim | where $it != ''
    }
}

# Reuse the JSON parser's byte offsets against the plugin file, not this script.
@example "List the configured MCP server names" {
    read-mcp-servers /path/to/plugin/.mcp.json | columns
}
def read-mcp-servers [
    file: path # Plugin .mcp.json file.
]: nothing -> record {
    let raw = open --raw $file
    let source = {name: $file, text: $raw}
    let doc = try { $raw | from json } catch {|err|
        let label = $err.details.inner.0?.labels.0?
        error make {
            msg: "Invalid MCP configuration"
            src: $source
            labels: [($label | default {text: $err.msg, span: {start: 0, end: 0}})]
            help: "Fix the JSON in the plugin's .mcp.json file."
        }
    }
    if ($doc | describe --detailed).type != 'record' {
        error make {
            msg: "Invalid MCP configuration"
            src: $source
            labels: [{span: {start: 0, end: 0}, text: "expected a JSON object"}]
            help: 'Use an object such as {"mcpServers": {}}.'
        }
    }
    let servers = $doc.mcpServers? | default {}
    if ($servers | describe --detailed).type != 'record' {
        let start = $raw | str index-of --utf-8-bytes 'mcpServers'
        let span = if $start < 0 { {start: 0, end: 0} } else { {start: $start, end: ($start + 10)} }
        error make {
            msg: "Invalid mcpServers configuration"
            src: $source
            labels: [{span: $span, text: "expected an object keyed by server name"}]
            help: 'Example: {"mcpServers": {"docs": {"url": "https://docs.example/mcp"}}}'
        }
    }
    $servers
}

# Collect URL hosts from plugin .mcp.json files, skipping servers without URLs.
@example "List distinct hosts from one plugin" {
    CLAUDE_CODE_PLUGIN_DIRS=/path/to/plugin get-mcp-hosts | uniq
}
export def get-mcp-hosts []: nothing -> list<string> {
    $env.CLAUDE_CODE_PLUGIN_DIRS? | default "" | split row ":"
    | each {|dir| $dir | path join ".mcp.json" }
    | where {|file| $file | path exists }
    | reduce --fold [] {|file, servers|
        $servers ++ (read-mcp-servers $file | values)
    }
    | each {|server| try { $server.url? | url parse | get host } }
    | where {|host| $host | is-not-empty }
}

# Keep editor writes out of the home directory without changing the agent's XDG paths.
@example "Redirect Helix logging while keeping its arguments" {
    sandbox-editor 'hx -v' /tmp/claude-1000
} --result 'hx --log /dev/null -v'
export def sandbox-editor [
    editor: string # Command from EDITOR or VISUAL.
    tmp: path      # Writable sandbox directory for Neovim state and cache.
]: nothing -> string {
    let exe = $editor | split row ' ' | first
    if $exe == '' { return $editor }
    let args = $editor | str substring ($exe | str length)..
    match ($exe | path basename) {
        'hx' | 'helix' if $args !~ '\s--log(=|\s|$)' => $"($exe) --log /dev/null($args)"
        'vim' => {
            let info = if $args =~ '\s-i' { '' } else { ' -i NONE' }
            $"($exe) -n($info)($args)"
        }
        # OpenCode splits editor commands on spaces, including variable values.
        'nvim' if $tmp !~ '\s' => $"env XDG_STATE_HOME=($tmp) XDG_CACHE_HOME=($tmp) ($editor)"
        'nvim' => $"env NVIM_LOG_FILE=/dev/null ($exe) -n -i NONE($args)"
        # Kakoune falls back to TMPDIR when XDG_RUNTIME_DIR is unset.
        'kak' => $"env -u XDG_RUNTIME_DIR ($editor)"
        _ => $editor
    }
}

# Expand once so mkdir and nono use the same paths without resolving symlinks.
@example "List the directories needed by Claude Code" {
    data-dirs claude
}
export def data-dirs [
    kind: string # claude or opencode
]: nothing -> list<string> {
    mut dirs = [
        '~/.claude'
        '~/.local/state/claude/locks'
        '~/.cache/claude'
    ]
    if $kind == "opencode" {
        $dirs ++= [
            '~/.config/opencode'
            '~/.local/share/opencode'
            '~/.cache/opencode'
            '~/.local/state/opencode'
        ]
    }
    $dirs | path expand --no-symlink
}

# Combine agent paths and platform exceptions with user-supplied access rules.
@example "Inspect writable paths with an additional output directory" {
    build-filesystem (data-dirs claude) /tmp/claude-1000 claude ["/work/output"] [] | get allow
}
export def build-filesystem [
    dirs: list<string> # Writable directories returned by data-dirs.
    tmp: path          # Private directory shared by this user's launches.
    kind: string       # Selects additional configuration files for OpenCode.
    allow_write: list<string> # Extra writable paths.
    deny_read: list<string>   # Paths excluded from read access.
]: nothing -> record {
    let keychains = {path: ('~/Library/Keychains' | path expand --no-symlink), when: "macos"}
    mut files = ['~/.claude.json' '~/.claude.json.lock' '~/.claude.lock']
    if $kind == "opencode" {
        $files ++= [
            '~/.config/opencode/opencode.json'
            '~/.config/opencode/opencode.jsonc'
        ]
    }
    let fs = {
        allow: ($dirs ++ [$tmp $keychains] ++ $allow_write)
        read: ["/nix/store"]
        allow_file: ($files | path expand --no-symlink)
        bypass_protection: [$keychains]
    }
    if ($deny_read | is-empty) { $fs } else { $fs | insert deny $deny_read }
}

# Add remote gateways to the domain list and local gateways to open_port.
@example "Open a local port without enabling domain filtering" {
    build-network null [] (normalize-gateway localhost 8080 false)
} --result {block: false, open_port: [8080]}
@example "Include a plugin host alongside the built-in domains" {
    build-network [] ["docs.example.org"] {} | get allow_domain
} --result ["api.anthropic.com" "platform.claude.com" "docs.example.org"]
export def build-network [
    allowed_domains: oneof<list<string>, nothing> # Extra domains, or null to omit the list.
    hosts: list<string> # MCP hosts to include when filtering domains.
    gateway: record     # Normalized gateway or {}.
]: nothing -> record {
    mut network = {block: false}
    # An explicit empty list still enables the built-in domain allowlist.
    if $allowed_domains != null {
        let defaults = ["api.anthropic.com" "platform.claude.com"]
        let extra = if $gateway.loopback? == false { [$gateway.host] } else { [] }
        $network.allow_domain = ($defaults ++ $hosts ++ $allowed_domains ++ $extra | uniq)
    }
    if $gateway.loopback? == true {
        $network.open_port = [$gateway.port]
    }
    $network
}

# Assemble the nono profile without writing it to disk.
@example "Inspect the browser origins allowed for OpenCode" {
    build-profile opencode {} {block: false} | get open_urls.allow_origins
}
export def build-profile [
    kind: string       # Selects runtime groups and URL origins.
    filesystem: record # File access rules from build-filesystem.
    network: record    # Domain and port rules from build-network.
]: nothing -> record {
    mut groups = [
        {name: "user_caches_macos", when: "macos"}
        "node_runtime"
        "rust_runtime"
        "python_runtime"
        {name: "vscode_macos", when: "macos"}
        "nix_runtime"
        "git_config"
        "unlink_protection"
    ]
    mut open_origins = [
        "https://claude.ai"
        "https://claude.com"
        "https://api.anthropic.com"
        "https://platform.claude.com"
    ]
    if $kind == "opencode" {
        $open_origins ++= ["https://opencode.ai"]
    } else {
        $groups ++= [{name: "claude_code_macos", when: "macos"}]
    }

    {
        meta: {
            name: "agent-stacks-claude"
            description: "Claude Code under agent-stacks"
        }
        extends: "default"
        groups: {include: $groups}
        security: {signal_mode: "isolated", capability_elevation: false}
        filesystem: $filesystem
        network: $network
        workdir: {access: "readwrite"}
        open_urls: {allow_origins: $open_origins, allow_localhost: true}
        allow_launch_services: true
    }
}

# Create or reuse the user's private claude-<uid> directory with mode 0700.
@example "Prepare the agent directory under a custom temporary base" {
    CLAUDE_CODE_TMPDIR=/tmp/agents prepare-tmpdir
}
export def prepare-tmpdir []: nothing -> string {
    let base = $env.CLAUDE_CODE_TMPDIR? | default "/tmp"
    let tmp = $base | path join $"claude-(^id -u | str trim)"
    mkdir $tmp
    # path type reports symlinks separately, even when they point at directories.
    let kind = $tmp | path type
    if $kind != "dir" or (ls -Dl $tmp | first).user != $env.USER {
        let reason = if $kind != "dir" { $"expected a directory, found a ($kind)" } else {
            $"directory is not owned by ($env.USER)"
        }
        error make {
            msg: "Cannot use the sandbox temporary directory"
            src: {name: "CLAUDE_CODE_TMPDIR (resolved path)", text: $tmp}
            labels: [{text: $reason, span: {start: 0, end: ($tmp | into binary | bytes length)}}]
            help: "Set CLAUDE_CODE_TMPDIR to a directory you own."
        }
    }
    ^chmod 700 $tmp
    $tmp
}
