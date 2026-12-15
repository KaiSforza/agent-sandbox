# Wrap an existing stack or build one from mkAgentStack arguments.
{ lib, mkAgentStack, writeNuBin, agent-sandbox-nono }:

{ name
, stack ? null  # Existing package, instead of harness, plugins and other stack options.
, agents ? null # Exact default profiles. Null infers them from the stack adapter.
, ...
}@args:

let
  stackArgs = builtins.removeAttrs args [ "name" "stack" "agents" ];
  unwrapped =
    if stack == null then mkAgentStack (stackArgs // { inherit name; })
    else if stackArgs != { } then
      throw "mkAgentSandbox: pass either stack or mkAgentStack options, not both"
    else stack;
  adapter = unwrapped.agentStack.adapter or null;
  profiles =
    if agents != null then agents
    else if builtins.elem adapter [ "opencode" "opencode2" ] then [ "opencode" "claude" ]
    else if builtins.elem adapter [ "claude" "codex" "pi" ] then [ adapter ]
    else null;
  # An empty string keeps executable detection; an explicit [] selects generic.
  defaults = if profiles == null then "" else builtins.toJSON profiles;
in
assert lib.assertMsg
  (agents == null || (builtins.isList agents && builtins.all builtins.isString agents))
  "mkAgentSandbox: agents must be a list of profile names";
(writeNuBin name ''
  def --wrapped main [...args: string] {
    if ($env.LLM_AGENT_STACK_BIN? | is-empty) and ($env.AGENT_SANDBOX_NONO_AGENTS? | is-empty) {
      $env.AGENT_SANDBOX_NONO_AGENTS = ${builtins.toJSON defaults}
    }
    let stack = $env.LLM_AGENT_STACK_BIN? | default --empty "${lib.getExe unwrapped}"
    exec "${lib.getExe agent-sandbox-nono}" $stack ...$args
  }
'') // {
  inherit unwrapped;
}
