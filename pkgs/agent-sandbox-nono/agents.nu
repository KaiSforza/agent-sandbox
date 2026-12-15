# Resolve the selected agents once, before preparing directories or launching nono.
export def agent-profile [
    cmd: string           # Executable basename.
    requested: oneof<list<string>, nothing> # null selects executable defaults.
]: nothing -> record {
    let config = $env.XDG_CONFIG_HOME? | default --empty '~/.config'
    let data = $env.XDG_DATA_HOME? | default --empty '~/.local/share'
    let cache = $env.XDG_CACHE_HOME? | default --empty '~/.cache'
    let state = $env.XDG_STATE_HOME? | default --empty '~/.local/state'
    let oc = $config | path join opencode
    let goose = $env.GOOSE_PATH_ROOT? | default ''
    let claude = $env.CLAUDE_CONFIG_DIR? | default ''
    let registry = {
        generic: {}
        claude: {
            dirs: [
                ($claude | default --empty '~/.claude')
                ($state | path join claude locks)
                ($cache | path join claude)
            ]
            files: (if $claude == '' {
                ['~/.claude.json' '~/.claude.json.lock' '~/.claude.lock']
            } else { [] })
            groups: [{name: "claude_code_macos", when: "macos"}]
            domains: [api.anthropic.com platform.claude.com]
            origins: [
                "https://claude.ai" "https://claude.com"
                "https://api.anthropic.com" "https://platform.claude.com"
            ]
        }
        opencode: {
            read: [($config | path join nushell) ($config | path join carapace)]
            dirs: [
                $oc
                ($data | path join opencode)
                ($cache | path join opencode)
                ($state | path join opencode)
            ]
            files: [($oc | path join opencode.json) ($oc | path join opencode.jsonc)]
            origins: ["https://opencode.ai"]
        }
        codex: {
            dirs: [($env.CODEX_HOME? | default --empty '~/.codex')]
            domains: [api.openai.com chatgpt.com]
            origins: ["https://auth.openai.com"]
        }
        gemini: {
            dirs: [($env.GEMINI_CLI_HOME? | default --empty '~' | path join .gemini)]
            domains: [generativelanguage.googleapis.com cloudcode-pa.googleapis.com]
            origins: ["https://accounts.google.com"]
        }
        pi: {dirs: [($env.PI_CODING_AGENT_DIR? | default --empty '~/.pi/agent')]}
        copilot: {
            dirs: [($env.COPILOT_HOME? | default --empty '~/.copilot')]
            domains: [api.github.com api.githubcopilot.com]
            origins: ["https://github.com"]
        }
        qwen: {dirs: ['~/.qwen']}
        goose: {
            dirs: (if $goose == '' {
                [($config | path join goose) ($data | path join goose) ($state | path join goose)]
            } else {
                [config data state] | each {|dir| $goose | path join $dir }
            })
        }
    }

    # Only inference adds the Claude backend. Explicit selections are exact.
    let selected = if $requested != null {
        $requested | each {|name| if $name == 'opencode2' { 'opencode' } else { $name } }
    } else if $cmd in [opencode opencode2] {
        [opencode claude]
    } else if $cmd in $registry {
        [$cmd]
    } else {
        [generic]
    }
    let names = $selected | uniq | default --empty [generic]
    let profiles = $names | each {|name|
        if $name not-in $registry {
            error make {
                msg: $"Unknown sandbox agent: ($name)"
                help: $"Choose from: ($registry | columns | str join ', ')"
            }
        }
        $registry | get $name
    }
    let fields = [dirs files read groups domains origins] | each {|key|
        let values = $profiles | each {|p| $p | get -o $key | default [] } | flatten | uniq
        {key: $key, value: $values}
    } | transpose -r -d
    $fields | insert names $names
        | update read {|p| $p.read | path expand --no-symlink | uniq }
        | update dirs {|p| $p.dirs | path expand --no-symlink | uniq }
        | update files {|p| $p.files | path expand --no-symlink | uniq }
}
