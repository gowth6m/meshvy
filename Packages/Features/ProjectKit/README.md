# ProjectKit

**A project: one coordinator and its threads, each on any model.**

The engine behind OpenConvoy's projects, modelled on Claude Code's projects. The person talks to a **coordinator**; it hands each piece of work to a **thread**; threads report back. Every coordinator and thread runs on a `ModelChoice`: a runtime (a vendor CLI, or OpenConvoy's own agent loop over an API) and a model from any provider. See [ADR 9](../../../Docs/Architecture/0009-projects-on-any-model.md).

No UI, no AppKit, no keychain: the app supplies credentials, folders and CLI runtimes through protocols, so the whole engine is tested on Linux.

## Depends on

- `OpenConvoyCore`
- `ProcessKit`

## Files

- `Values/`: `JSONValue`, `ModelChoice` (runtime, provider, model, effort, and its `spec` text form), and the saved project: `ProjectSettings`, `Conversation`, `ChatMessage`, `Decision`, `ThreadState`.
- `Catalog/ModelCatalog.swift`: every model OpenConvoy can run, merged from OpenRouter, OpenAI, Anthropic, Gemini and a local server, plus what each CLI offers.
- `LLM/`: one neutral message format and a client per API (Anthropic Messages, Chat Completions for OpenAI/OpenRouter/local, Gemini).
- `Runtime/`: the `AgentRuntime` protocol and `APIRuntime`, the agent loop.
- `Tools/`: the project tools every model gets (`ProjectTools`), project memory (`MemoryStore`), and file and shell tools for API threads (`WorkspaceTools`).
- `Engine/`: `ProjectEngine` (wakes, turns, tool handling, persistence), `Wake`, and the coordinator and thread briefs.

## Tests

`ProjectKitTests`: spec parsing, lenient decoding, each catalog parser, each client's wire format both ways, the workspace tools, and the engine end to end with scripted models (a Claude coordinator starting a DeepSeek thread that reports back; decisions; failures; memory; saving).
