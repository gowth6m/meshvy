# 11. Agents over the Agent Client Protocol

Accepted · 2026-12-29

## Context

Each CLI runtime in ADR 9 is a bespoke adapter: its own argv, its own way of
passing an MCP config (a flag, TOML overrides, or a file written into the
folder), and a parser for its own stream of JSON lines, two of which
(Antigravity, Grok Build) are undocumented and read loosely. Every new agent
means another one.

The Agent Client Protocol (agentclientprotocol.com) is a JSON-RPC protocol
over stdio that editors such as Zed use to drive any coding agent. Kiro
(`kiro-cli acp`), OpenCode (`opencode acp`) and many others speak it, and
T3 Code uses it to support "any ACP agent". The ask is the same for Meshvy:
one adapter that runs Kiro, OpenCode and whatever ships next.

## Decision

**One runtime, `ACPRuntime`, for every ACP agent.** Three new `Runtime`
cases share it: `.kiro` and `.opencode` (built in, with their own model specs
`kiro:<model>` and `opencode:<provider>/<model>`), and `.acp` for agents the
person adds in Settings ▸ Models with a command and arguments
(`acp:<agent>` for its default model, `acp:<agent>/<model>`). Custom agents
are kept in user defaults and shared by every project through an
`ACPAgentRegistry`, so an agent added in Settings is usable at once.

**A turn is one short-lived process, like the other CLIs.** Meshvy starts the
agent, sends `initialize` (protocol version 1), opens the session, sets the
model, sends one `session/prompt`, reads `session/update` until the prompt is
answered, then stops the process. Version 1 is what agents ship today; v2 is
in preview and changes the prompt lifecycle, so it waits until agents adopt
it. A few v2 updates (`tool_call_update` creating a call, `agent_message`) are
read anyway since they cost nothing.

- **Sessions:** the thread's saved session id is reopened with
  `session/resume` when the agent offers it, else `session/load` (whose
  replayed history is ignored). If the agent has lost the session, a new one
  is started with the brief rather than failing the thread.
- **The brief** goes in as the session's `systemPrompt` (append mode) when the
  agent advertises `sessionCapabilities.systemPrompt`, and otherwise with the
  first prompt, as Codex and Antigravity get it.
- **Project tools:** the `meshvy mcp` server is passed in `session/new`'s
  `mcpServers` (stdio, which every agent must support). Nothing is written
  into the thread's folder, unlike Antigravity and Grok Build.
- **Model and effort:** the session's config option with category `model`
  (or id `model`) is set with `session/set_config_option`; an agent with no
  such option is sent the older `session/set_model`, and one that has neither
  runs its default. Kiro also gets the model in `session/new`'s
  `_meta.kiro.modelId`, which its docs name. Effort maps to the
  `thought_level` option when there is one, and is skipped otherwise.
- **Permissions:** nobody is watching a thread, so Meshvy answers
  `session/request_permission` itself: the allow-once option, except for
  `execute` tool calls when the project doesn't allow commands, which get the
  reject option. This matches the other CLIs (bypass with commands allowed,
  accept-edits without).
- **Client capabilities:** Meshvy offers no `fs/*` or `terminal/*` methods;
  agents use their own file and shell tools, as the other CLIs do.
- **Errors** are turned into something to act on: an `auth_required` error
  says which command signs in (`kiro-cli login`, `opencode auth login`).

**Model lists come from the agents.** When the app opens, each installed ACP
agent is started once with a throwaway session in a temp folder and its model
option is read into the catalog. Until then (or if it says nothing) the
catalog has one entry per agent for its default model.

## Consequences

- Kiro, OpenCode and any ACP agent run threads with no code per agent; a new
  built-in agent is an `ACPAgent` value and a `Runtime` case.
- The protocol logic is tested on Linux against an in-memory fake agent and a
  small Python agent over real pipes.
- Antigravity and Grok Build also speak ACP and could move onto this runtime,
  dropping two loosely read stream parsers. That is left for a follow-up once
  it has been tried against the real CLIs, which this container can't run.
- Asking agents for their models creates one short session in each at launch.
  If that is unwelcome for an agent, the catalog still works from its default
  entry.
