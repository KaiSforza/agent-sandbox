use std/assert
use ./agent-sandbox-nono.nu
overlay use ./ip.nu

const launcher = path self | path dirname | path join agent-sandbox-nono.nu

# Exercise the public overlay commands independently of the launcher.
def test-ip []: nothing -> nothing {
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
def dry-run [
    cmd: string              # Agent name used to select the profile.
    flags: list<string> = [] # Sandbox flags before the executable.
]: nothing -> record {
    let result = ^$nu.current-exe -n $launcher ...$flags $cmd | complete
    assert equal $result.exit_code 0 $result.stderr
    $result.stdout | from json
}

# Check invalid inputs and the distinction between local and remote gateways.
def test-options []: nothing -> nothing {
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
    let native = agent-sandbox-nono --allowed-domains [api.example docs.example] --allow-write [/work /extra] --deny-read [/private /other] claude
    assert equal ($native | from json) $json
    let special = agent-sandbox-nono --allow-write ['/work/a,b:c'] --gateway-host localhost --gateway-port 8080 claude | from json
    assert ('/work/a,b:c' in $special.filesystem.allow)
    assert equal $special.network.open_port [8080]
    let empty = dry-run claude ['--allowed-domains' '[]']
    assert equal $empty.network.allow_domain [api.anthropic.com platform.claude.com]
}

# Inspect rendered CLI errors, including the source location selected by Nushell.
def launch-error [flags: list<string>]: nothing -> string {
    let result = ^$nu.current-exe -n $launcher ...$flags claude | complete
    assert ($result.exit_code != 0) $"accepted ($flags | str join ' ')"
    $result.stderr | ansi strip
}

# Diagnostics should refer to the caller's arguments or files, not helper code.
def test-diagnostics []: nothing -> nothing {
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
    assert str contains $ip.labels.0.location.file 'test.nu'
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
def test-profiles []: nothing -> nothing {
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
    [opencode opencode2 llm-stack] | each {|cmd|
        let profile = dry-run $cmd $flags
        assert equal $profile.network.allow_domain [
            api.anthropic.com platform.claude.com docs.example api.example files.example
        ]
        assert equal $profile.filesystem.deny ["/private" "/other private"]
        assert ("/work" in $profile.filesystem.allow)
        assert ("/extra output" in $profile.filesystem.allow)
        assert ($config in $profile.filesystem.allow)
        assert (($config | path join opencode.jsonc) in $profile.filesystem.allow_file)
        assert ("https://opencode.ai" in $profile.open_urls.allow_origins)
        assert ({name: "claude_code_macos", when: "macos"} not-in $profile.groups.include)
    } | ignore
}

# Simulate a concurrent profile and use a stand-in for nono to check exit status.
def test-cleanup [
    root: path # Isolated home and temporary directory for the test process.
]: nothing -> nothing {
    let tmp = $root | path join $"claude-(^id -u | str trim)"
    mkdir $tmp
    let sibling = $tmp | path join agent-sandbox-nono.other
    "other launch" | save $sibling
    let preview = dry-run llm-stack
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
    assert equal (dry-run llm-stack ['--dry-run']) $preview
    [
        [status editor visual expected_editor expected_visual];
        [0 "/bin/hx -v" "vim -R" "/bin/hx --log /dev/null -v" "vim -n -i NONE -R"]
        [23 nvim kak $"env XDG_STATE_HOME=($tmp) XDG_CACHE_HOME=($tmp) nvim" "env -u XDG_RUNTIME_DIR kak"]
        [0 "hx --log /custom" "code --wait" "hx --log /custom" "code --wait"]
    ] | each {|case|
        $env.TEST_STATUS = $case.status | into string
        $env.EDITOR = $case.editor
        $env.VISUAL = $case.visual
        let result = ^$nu.current-exe -n $launcher llm-stack "two words" | complete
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
    test-ip
    let root = mktemp -d
    try {
        $env.CLAUDE_CODE_TMPDIR = $root
        $env.CLAUDE_CODE_PLUGIN_DIRS = $root
        $env.AGENT_SANDBOX_NONO_DRY_RUN = "1"
        test-diagnostics
        test-options
        # Child processes pick up this home for ~ expansion at startup.
        $env.HOME = $root
        test-profiles
        test-cleanup $root
        print "Sandbox launcher tests passed"
    } finally {
        rm -r $root
    }
}
