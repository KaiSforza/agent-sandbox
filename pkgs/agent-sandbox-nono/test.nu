use std/assert
use std/testing *
use ./test-output.nu [styled print-summary]
use ./agent-sandbox-nono.nu
use ./ip.nu *

const suite = path self
const launcher = $suite | path dirname | path join agent-sandbox-nono.nu

# Give each test a private home, plugin directory and temporary storage.
@before-each
def --env setup [] {
    let root = mktemp -d
    $env.HOME = $root
    $env.CLAUDE_CODE_TMPDIR = $root
    $env.TMPDIR = $root | path join temp
    mkdir $env.TMPDIR
    $env.CLAUDE_CODE_PLUGIN_DIRS = $root
    $env.AGENT_SANDBOX_NONO_DRY_RUN = "1"
    $env.NU_LOG_LEVEL = "ERROR"
    hide-env --ignore-errors AGENT_SANDBOX_NONO_AGENTS CODEX_HOME GEMINI_CLI_HOME
    hide-env --ignore-errors PI_CODING_AGENT_DIR COPILOT_HOME GOOSE_PATH_ROOT CLAUDE_CONFIG_DIR
    hide-env --ignore-errors XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME
    {root: $root}
}

# Remove only the directory created by setup, even after a failed assertion.
@after-each
def teardown []: record -> nothing {
    rm -r $in.root
}

# Exercise the public IP commands independently of the launcher.
@test
def test-ip [] {
    assert equal (parse-ip '192.0.2.1') '192.0.2.1'
    assert equal (parse-ip '127.1') '127.0.0.1'
    assert equal (parse-ip '0x7f000001') '127.0.0.1'
    assert equal (parse-ip '[2001:0DB8:0:0:0:0:0:1]') '2001:db8::1'
    assert equal (parse-ip '::ffff:192.0.2.1') '::ffff:c000:201'
    assert equal (parse-ip '[FE80::1%en0]') 'fe80::1%en0'

    ['::1' '[::1]' '127.255.255.255' '::ffff:127.1.2.3' '::FFFF:7F00:1'] | each {|ip|
        assert (is-loopback $ip) $ip
        assert (is-local-host $ip) $ip
    }
    ['localhost.' 'Dev.LOCALHOST' '0.0.0.0' '::' '[::ffff:0.0.0.0]'] | each {|host|
        assert not (is-loopback $host) $host
        assert (is-local-host $host) $host
    }
    ['192.168.1.1' '2001:db8::1' '::ffff:128.0.0.1' 'fe80::1%eth0'] | each {|ip|
        assert not (is-loopback $ip) $ip
        assert not (is-local-host $ip) $ip
    }
    [
        '' '::::' '1::2::3' '::1]' '[::1' '127.0.0.999' '127.0.0.1:80'
        'example.org' 'localhost.example' 'https://localhost' '127.0.0.1/path'
    ] | each {|host|
        assert error { parse-ip $host }
        assert not (is-local-host $host) $host
    } | ignore
}

# Run the real launcher and parse only the profile printed to stdout.
@category testing
@example "Inspect a preview without launching an agent" {
    dry-run opencode ['--dry-run'] | get meta
}
def dry-run [
    cmd: string              # Agent name used to select the profile.
    flags: list<string> = [] # Sandbox flags before the executable.
]: nothing -> record {
    let result = ^$nu.current-exe -n $launcher ...$flags $cmd | complete
    assert equal $result.exit_code 0 $result.stderr
    $result.stdout | from json
}

# Check invalid inputs and the distinction between local and remote gateways.
@test
def test-options [] {
    [
        ['--options' '{}']
        ['--allowed-domains' '["bad"']
        ['--allow-write' '["/work",42]']
        ['--deny-read' '{"path":"/private"}']
        ['--gateway-host' 'api.example']
        ['--gateway-port' '8080']
        ['--gateway-loopback']
        ['--gateway-host' '' '--gateway-port' '80']
        ['--gateway-host' 'api.example' '--gateway-port' '0']
        ['--gateway-host' 'api.example' '--gateway-port' '65536']
        ['--gateway-host' 'api.example' '--gateway-port' 'invalid']
    ] | each {|flags|
        launch-error $flags | ignore
    }

    let flags = ['--allowed-domains' '' '--gateway-port' '8080' '--gateway-host']
    [
        localhost. '[::1]' 127.0.0.1 '2130706433' '0177.0.0.1'
        '0:0:0:0:0:ffff:127.0.0.2' '[0:0:0:0:0:ffff:0000:0000]'
    ] | each {|host|
        let profile = dry-run llm-stack [...$flags $host]
        assert equal $profile.network.open_port [8080]
        assert ($host not-in $profile.network.allow_domain)
    }
    let malformed = dry-run llm-stack [...$flags '::::']
    assert ("open_port" not-in $malformed.network)
    let remote = dry-run llm-stack [...$flags 'api.example']
    assert equal ($remote.network.allow_domain | where $it == "api.example") ["api.example"]
    assert ("open_port" not-in $remote.network)
    let local = dry-run llm-stack [...$flags 'api.example' '--gateway-loopback']
    assert equal $local.network.open_port [8080]
    assert ("api.example" not-in $local.network.allow_domain)

    let json = dry-run claude [
        '--allowed-domains' '["api.example","docs.example"]'
        '--allow-write' '["/work","/extra"]'
        '--deny-read' '["/private","/other"]'
    ]
    let delimited = dry-run claude [
        '--allowed-domains' 'api.example,docs.example'
        '--allow-write' '/work,/extra'
        '--deny-read' '/private:/other'
    ]
    assert equal $json $delimited
    # Nu caches ~ at startup. Compare the flag-dependent fields even when a
    # runner sets HOME in a before-each hook after the process has started.
    let native = agent-sandbox-nono --allowed-domains [api.example docs.example] --allow-write [/work /extra] --deny-read [/private /other] claude | from json
    assert equal $native.network $json.network
    assert equal $native.filesystem.deny $json.filesystem.deny
    assert equal ($native.filesystem.allow | last 2) ["/work" "/extra"]
    let special = agent-sandbox-nono --allow-write ['/work/a,b:c'] --gateway-host localhost --gateway-port 8080 claude | from json
    assert ('/work/a,b:c' in $special.filesystem.allow)
    assert equal $special.network.open_port [8080]
    let empty = dry-run claude ['--allowed-domains' '[]']
    assert equal $empty.network.allow_domain [api.anthropic.com platform.claude.com]
}

# Inspect rendered CLI errors, including the source location selected by Nushell.
@category testing
@example "Inspect the error for a missing gateway port" {
    launch-error ['--gateway-host' 'localhost']
}
def launch-error [
    flags: list<string> # Invalid launcher options expected to produce a diagnostic.
]: nothing -> string {
    let result = ^$nu.current-exe -n $launcher ...$flags claude | complete
    assert ($result.exit_code != 0) $"accepted ($flags | str join ' ')"
    $result.stderr | ansi strip
}

# Diagnostics should refer to the caller's arguments or files, not helper code.
@test
def test-diagnostics [] {
    let gateway = launch-error ['--gateway-host' '' '--gateway-port' '0']
    assert str contains $gateway '<commandline>'
    assert str contains $gateway 'empty host'
    assert str contains $gateway '1 to 65535'
    assert str contains (launch-error ['--gateway-loopback']) 'requires --gateway-host'

    let malformed = launch-error ['--allowed-domains' '["bad",]']
    assert str contains $malformed '<commandline>'
    assert str contains $malformed 'trailing comma'
    let mixed = launch-error ['--deny-read' '["/private",42]']
    assert str contains $mixed '<commandline>'
    assert str contains $mixed 'item 2'

    let ip = try { parse-ip '::::' } catch {|err| $err.details }
    assert equal $ip.labels.0.location.file $suite
    assert str contains $ip.help 'IPv6'

    let plugin = $env.CLAUDE_CODE_PLUGIN_DIRS | path join broken-plugin
    mkdir $plugin
    '{"mcpServers": }' | save --raw ($plugin | path join .mcp.json)
    let mcp = with-env {CLAUDE_CODE_PLUGIN_DIRS: $plugin} { launch-error [] }
    assert str contains $mcp '.mcp.json:1:'
    assert str contains $mcp 'mcpServers'
    assert not ($mcp | str contains 'agent-sandbox-nono.nu:')
    '{"mcpServers":"bad"}' | save --raw -f ($plugin | path join .mcp.json)
    let shape = with-env {CLAUDE_CODE_PLUGIN_DIRS: $plugin} { launch-error [] }
    assert str contains $shape '.mcp.json:1:3'
    assert str contains $shape 'expected an object'

    let base = $env.CLAUDE_CODE_TMPDIR | path join bad-base
    mkdir $base
    ^ln -s $plugin ($base | path join $"claude-(^id -u | str trim)")
    let tmp = with-env {CLAUDE_CODE_TMPDIR: $base} { launch-error [] }
    assert str contains $tmp 'CLAUDE_CODE_TMPDIR'
    assert str contains $tmp 'symlink'
}

# Check agent-specific defaults, filesystem overrides and MCP host deduplication.
@test
def test-profiles [] {
    let config = $env.HOME | path join .config opencode
    let cache = $env.HOME | path join .cache
    let target = $env.HOME | path join cache-target
    mkdir $target
    ^ln -s $target $cache
    let claude = dry-run claude
    assert ("allow_domain" not-in $claude.network)
    assert ("deny" not-in $claude.filesystem)
    assert ($config not-in $claude.filesystem.allow)
    assert (($cache | path join claude) in $claude.filesystem.allow)
    assert (($env.HOME | path join .claude.json) in $claude.filesystem.allow_file)
    let keychains = {path: ($env.HOME | path join Library Keychains), when: "macos"}
    assert ($keychains in $claude.filesystem.allow)
    assert equal $claude.filesystem.bypass_protection [$keychains]
    assert ("https://opencode.ai" not-in $claude.open_urls.allow_origins)
    assert ({name: "claude_code_macos", when: "macos"} in $claude.groups.include)

    {mcpServers: {
        docs: {url: "https://docs.example/mcp"}
        other: {url: "https://docs.example/other"}
        local: {command: "nu"}
    }} | save ($env.CLAUDE_CODE_PLUGIN_DIRS | path join .mcp.json)
    let flags = [
        '--allowed-domains' 'docs.example, api.example,files.example'
        '--allow-write' '/work:/extra output'
        '--deny-read' '/private:/other private'
    ]
    [opencode opencode2] | each {|cmd|
        let profile = dry-run $cmd $flags
        assert equal $profile.network.allow_domain [
            api.anthropic.com platform.claude.com docs.example api.example files.example
        ]
        assert equal $profile.filesystem.deny ["/private" "/other private"]
        assert ("/work" in $profile.filesystem.allow)
        assert ("/extra output" in $profile.filesystem.allow)
        assert ($config in $profile.filesystem.allow)
        [nushell carapace] | each {|dir|
            let path = $env.HOME | path join .config $dir
            assert ($path in $profile.filesystem.read)
            assert ($path not-in $profile.filesystem.allow)
            assert ($path not-in $claude.filesystem.read)
        } | ignore
        assert (($config | path join opencode.jsonc) in $profile.filesystem.allow_file)
        assert ("https://opencode.ai" in $profile.open_urls.allow_origins)
        assert (($env.HOME | path join .claude) in $profile.filesystem.allow)
        assert ({name: "claude_code_macos", when: "macos"} in $profile.groups.include)
    } | ignore
}

# Check profile detection, composition and CLI precedence over environment defaults.
@test
def test-agents [] {
    let generic = dry-run unknown
    assert equal (dry-run llm-stack) $generic
    assert equal $generic.filesystem.allow_file []
    assert equal $generic.open_urls.allow_origins []
    let devices = if $nu.os-info.name == "linux" { ["/dev/ptmx"] } else { [] }
    assert equal ($generic.filesystem.allow | skip 1) $devices
    assert equal ($generic.filesystem.allow.0 | path dirname) $env.TMPDIR
    let home = $env.HOME
    [
        [cmd dir];
        [codex .codex]
        [gemini .gemini]
        [pi .pi/agent]
        [copilot .copilot]
        [qwen .qwen]
        [goose .local/share/goose]
    ] | each {|row|
        let fs = (dry-run $row.cmd).filesystem
        assert (($home | path join $row.dir) in $fs.allow) $row.cmd
        assert (($home | path join .claude) not-in $fs.allow)
    } | ignore

    let combined = dry-run /bin/opencode2
    let single = dry-run opencode ['--agents' opencode]
    assert (($home | path join .claude) not-in $single.filesystem.allow)
    assert equal (dry-run opencode ['--agents' generic]) $generic
    assert equal (dry-run wrapper ['--agents' 'opencode,claude,opencode']) $combined
    assert str contains (launch-error ['--agents' 'claude,typo']) 'typo'
    $env.AGENT_SANDBOX_NONO_AGENTS = '["opencode","claude"]'
    assert equal (dry-run wrapper) $combined
    assert equal (dry-run wrapper ['--agents' opencode]) $single
    $env.AGENT_SANDBOX_NONO_AGENTS = 'goose,codex'
    $env.CODEX_HOME = $home | path join custom-codex
    let fs = (dry-run claude).filesystem
    assert ($env.CODEX_HOME in $fs.allow)
    assert (($home | path join .config goose) in $fs.allow)
    assert (($home | path join .claude) not-in $fs.allow)
}

# Simulate a concurrent profile and use a stand-in for nono to check exit status.
@test
def test-cleanup [] {
    let root = $env.HOME
    let tmp = $root | path join $"claude-(^id -u | str trim)"
    mkdir $tmp
    let sibling = $tmp | path join agent-sandbox-nono.other
    "other launch" | save $sibling
    let preview = dry-run opencode
    assert ($sibling | path exists) "dry run removed another profile"
    assert equal (ls -a $tmp | get name) [$sibling]

    let stub = $root | path join nono
    $"#!($nu.current-exe) -n\n" + '
def --wrapped main [...args] {
    let profile = $args | get (($args | enumerate | where item == "--profile").0.index + 1)
    let doc = open --raw $profile | from json
    print ([$doc.extends ($args | last) $env.EDITOR $env.VISUAL] | to json -r)
    exit ($env.TEST_STATUS | into int)
}
' | save $stub
    ^chmod 700 $stub
    $env.PATH = $env.PATH | prepend $root
    $env.AGENT_SANDBOX_NONO_DRY_RUN = ""
    assert equal (dry-run opencode ['--dry-run']) $preview
    [
        [status editor visual expected_editor expected_visual];
        [0 "/bin/hx -v" "vim -R" "/bin/hx --log /dev/null -v" "vim -n -i NONE -R"]
        [23 nvim kak $"env XDG_STATE_HOME=($tmp) XDG_CACHE_HOME=($tmp) nvim" "env -u XDG_RUNTIME_DIR kak"]
        [0 "hx --log /custom" "code --wait" "hx --log /custom" "code --wait"]
    ] | each {|case|
        $env.TEST_STATUS = $case.status | into string
        $env.EDITOR = $case.editor
        $env.VISUAL = $case.visual
        let result = ^$nu.current-exe -n $launcher opencode "two words" | complete
        assert equal $result.exit_code $case.status $result.stderr
        assert equal ($result.stdout | from json) [
            "default" "two words" $case.expected_editor $case.expected_visual
        ]
        assert equal (open --raw $sibling) "other launch"
        assert equal (ls -a $tmp | get name) [$sibling]
        assert (($root | path join .config opencode | path type) == "dir")
    } | ignore
}

# Run launcher regression tests in a disposable directory without a live agent.
@example "Run from the repository root" {
    nu -n pkgs/agent-sandbox-nono/test.nu
}
def main []: nothing -> nothing {
    cd ($suite | path dirname)
    # std/testing ships the attributes, but not Nushell's repository runner.
    let tests = scope commands | where {|cmd| 'test' in $cmd.attributes.name } | get name
    if ($tests | is-empty) { error make {msg: "No tests discovered"} }
    let failures = $tests | each {|name|
        let context = setup
        try {
            # Start Nu with the isolated HOME so native and CLI paths agree.
            let result = ^$nu.current-exe -n -c $"source test.nu\n($name)" | complete
            if $result.exit_code == 0 {
                print $"(styled green_bold PASS)  ($name)"
            } else {
                print $"(styled red_bold FAIL)  ($name)"
                print -en $result.stderr
                $name
            }
        } finally {
            $context | teardown
        }
    }
    let failed = $failures | length
    print-summary ($tests | length) $failed
    if $failed > 0 { exit 1 }
}
