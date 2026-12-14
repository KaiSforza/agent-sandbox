#!@nushell@/bin/nu

use std/util "path add"
path add ...[
    "@nushell@/bin"
    "@nono@/bin"
    "@coreutils@/bin"
]

def is_local_host [host: string] {
    let h = ($host
    | str lowercase
    | str replace --all --regex '\\[|\\]|%.*$|\\.$' '')
    if $h == "localhost" { return true }
    if ($h | str ends-with ".localhost") { return true }
    if $h =~ "^127(\\.[0-9]+){1,3}$" { return true }
    if $h =~ "^0+(\\.0+){0,3}$" { return true }
    if ($h | str contains ":") {
        if ($h =~ "^[0:]*$") or ($h =~ "^[0:]*:0*1$") { return true }
        if $h =~ "^[0:]*:ffff:(127(\\.[0-9]+){3}|0+(\\.0+){3}|7f[0-9a-f]{2}:[0-9a-f]{1,4}|0+:0+)$" { return true }
    }
    false
}

def "from maybeJson" [
    --list
    --record
]: [
    string -> list
    string -> record
    list -> list
    record -> record
] {
    let data = $in
    try {
        $data
        | from json
    } catch {
        $data
    } | match [$in ($in | describe) $list $record] {
        [$d $t true _] if ($t | str starts-with list) => {$d}
        [$d $t _ true] if ($t | str starts-with record) => {$d}
        [_ _ false false] | [_ _ true true] => {
            error make "Must pick either a record or a list"
        }
        _ => {
            error make "Failed to get the expected type"
        }
    }
}

type strlist = oneof<string list<string>>
type modelGateway = record<host: string port: int loopback: bool>

# Agent sandbox command
#
# This runs an agent (such as claude or opencode) inside of a nono sandbox with
# permissions that can be defined more easily on the command line.
#
# Each of the arguments takes a string or a nushell type, where the string is a
# json list, or for `modelGateway`, a json record.
def main [
    --allowedDomains: strlist # List of allowed domains
    --allowWrite: strlist # List of paths to allow writes
    --denyRead: strlist # List of paths to deny reads
    --modelGateway: oneof<string, modelGateway> # A model gateway sepcification
    cmd, # Command to run
    ...args # And args to pass to the command
] {
    let opts = {
        allowedDomains: ($allowedDomains | from maybeJson --list)
        allowWrite: ($allowWrite | from maybeJson --list)
        denyRead: ($denyRead | from maybeJson --list)
        modelGateway: ($modelGateway | from maybeJson --record)
    }

    let opts = if ($opts | describe | str starts-with "record") { $opts } else { {} }
    let allowed = ["allowedDomains" "allowWrite" "denyRead" "modelGateway"]
    let unknown_list = $opts | columns | where {|c| $c not-in $allowed }

    let plugin_dirs = $env.CLAUDE_CODE_PLUGIN_DIRS? | default "" | split row ":"
    let mcp_hosts = $plugin_dirs
    | each { |d|
        let f = $d | path join ".mcp.json"
        if ($f | path exists) {
            let doc = try { open $f } catch { null }
            if $doc == null {
                error make {
                    msg: $"cannot read MCP servers in ($f)"
                }
            }
            let mcp = $doc | get mcpServers? | default {}
            let urls = $mcp
            | values
            | each {|s| $s | get url? | default "" }
            | where {|u| $u != "" }
            $urls | each {|u| try { $u | url parse | get host } catch { "" } } | where {|h| $h != "" }
        } else { [] }
    }
    | flatten

    let profile_kind = match ($cmd | path basename) {
        "opencode" | "opencode2" | "llm-stack" => "opencode"
        _ => "claude"
    }

    let tmp_base: path = $env.CLAUDE_CODE_TMPDIR? | default "/tmp"
    let uid: int = ^id -u | str trim | into int
    let tmp = $"($tmp_base)/claude-($uid)"
    mkdir $tmp
    let is_dir = ($tmp | path type) == "dir"
    let is_symlink = ($tmp | path type) == "symlink"
    let meta = ls -Dl $tmp | first
    let owned = ($meta.user == $env.USER)
    if (not $is_dir) or $is_symlink or (not $owned) {
        error make {
            msg: $"not a folder of yours; remove it, or set CLAUDE_CODE_TMPDIR to a folder you own"
            labels: [{text: $tmp span: (metadata $tmp).span}]
        }
    }
    ^chmod 700 $tmp

    glob $"($tmp)/agent-sandbox-nono.*" | where {|f| ($f | path type) == "file" } | each {|f| rm --force $f }

    let profile = mktemp -p $tmp agent-sandbox-nono.XXXXXX

    let has_allowed_write = $opts.allowWrite? != null
    let has_deny_read = $opts.denyRead? != null
    let has_allowed_domains = $opts.allowedDomains? != null

    let data_dirs = match $profile_kind {
        opencode => [
            "$HOME/.config/opencode"
            "$HOME/.local/share/opencode"
            "$HOME/.cache/opencode"
            "$HOME/.local/state/opencode"
        ]
        _ => [
            "$HOME/.claude"
            "$HOME/.local/state/claude/locks"
            "$HOME/.cache/claude"
        ]
    }
    let base_filesystem = {
        allow: ( $data_dirs
        | append $tmp
        | append [ { path: "$HOME/Library/Keychains", when: "macos" } ]
        | append (if $has_allowed_write { $opts.allowWrite } else { [] }) )
        read: ["/nix/store"]
        allow_file: (
            match $profile_kind {
                opencode => [
                    "$HOME/.config/opencode/opencode.json"
                    "$HOME/.config/opencode/opencode.jsonc"
                ]
                _ => [
                    "$HOME/.claude.json"
                    "$HOME/.claude.json.lock"
                    "$HOME/.claude.lock"
                ]
            }
        )
        bypass_protection: [
            {path: "$HOME/Library/Keychains", when: "macos"}
        ]
    }
    let filesystem = if $has_deny_read {
        $base_filesystem | insert deny $opts.denyRead
    } else {
        $base_filesystem
    }

    let base_network = {block: false}
    let extra = if ($mg | is-not-empty) and (not ($opts.modelGateway.loopback? | default false)) {
        [
            ($opts.modelGateway.host? | default "")
        ]
    } else {
        []
    }
    let domains = if $has_allowed_domains {
        ["api.anthropic.com" "platform.claude.com"]
        | append $mcp_hosts
        | append ($opts | get allowedDomains? | default [])
        | append $extra
        | uniq
    } else {
        []
    }
    let network = if $has_allowed_domains {
        $base_network | insert allow_domain $domains
    } else {
        $base_network
    }
    let network = if ($mg | is-not-empty) and (($opts.modelGateway.loopback? | default false) == true) {
        $network | insert open_port [
            ($opts.modelGateway.port? | default 0)
        ]
    } else {
        $network
    }

    let base_groups = [
        {name: "user_caches_macos", when: "macos"}
        "node_runtime"
        "rust_runtime"
        "python_runtime"
        {name: "vscode_macos", when: "macos"}
        "nix_runtime"
        "git_config"
        "unlink_protection"
    ]
    let groups = (match $profile_kind {
            "opencode" => $base_groups
            _ => ( $base_groups ++ [ { name: "claude_code_macos", when: "macos" } ] )
    })
    let open_origins = match $profile_kind {
        opencode => ["https://opencode.ai"]
        _ => [
            "https://claude.ai"
            "https://claude.com"
            "https://api.anthropic.com"
            "https://platform.claude.com"
        ]
    }

    let profile_record = {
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

    $profile_record | to json | save -f $profile

    if ($mg | is-not-empty) and (($opts.modelGateway.loopback? | default false) == true) {
        let port = $opts.modelGateway.port? | default 0
        print -e $"agent-sandbox-nono: loopback port ($port) is open for the model gateway"
    }

    let name = $cmd | path basename

    let os_name = $nu.os-info.name
    let launch = [
        "nono"
        "run"
        "-s"
        "--no-diagnostics"
        "--allow-cwd"
        "--profile" $profile
        "--"
    ] ++ [$cmd] ++ $args

    if ($env.AGENT_SANDBOX_NONO_DRY_RUN? | default "") != "" {
        open --raw $profile | print
        print -e $"would run: ($launch | str join ' ')"
        exit 0
    }

    let mkdir_dirs = match $profile_kind {
        opencode => [
            ($env.HOME | path join ".config" "opencode")
            ($env.HOME | path join ".local" "share" "opencode")
            ($env.HOME | path join ".cache" "opencode")
            ($env.HOME | path join ".local" "state" "opencode")
        ]
        _ => [
            ($env.HOME | path join ".claude")
            ($env.HOME | path join ".cache" "claude")
            ($env.HOME | path join ".local" "state" "claude" "locks")
        ]
    }
    mkdir ...$mkdir_dirs

    print -e $"agent-sandbox-nono: running ($name) inside nono"
    if $os_name == "linux" or (($env.TMPDIR? | default "") == "") {
        with-env { TMPDIR: $tmp } { run-external ...$launch }
    } else {
        run-external ...$launch
    }
}
