# 11. Switching models mid-thread, and delegates

Accepted · 2026-12-29

## Context

Any model can run any thread (ADR 9), and the model picker in a thread's
message box could already change it. But a switch across runtimes or
providers quietly dropped what the old model knew: a Codex session can't
resume a Claude Code one, and the API transcript of one provider's tool calls
was kept and replayed to another provider, which can fail on provider-only
data such as Gemini's thought signatures. The coordinator's model, changed in
settings, kept the old CLI's session id outright. And a thread had no way to
hand part of its work to a cheaper or different model; only the coordinator
could start threads.

## Decision

**A switch says whether context carries over.** `Handoff.losesContext` is
true when the runtime or provider changes. Within one runtime and provider
the session or transcript is kept and the new model simply carries on. Across
them, `ProjectEngine.setModel` drops the session id and transcript and marks
the conversation with `handoffFrom`, the model that had the context. Both
cases leave a `.modelSwitch` note in the chat. The coordinator goes through
the same path from `update(settings:)`.

**The handoff is written from OpenConvoy's own record, at the next turn.** It is
built when the next turn starts, not at the switch, so it includes a turn
that was still running on the old model (whose result is then not written
back into the dropped context). It holds the thread's task (now kept on
`Conversation.task`), its checklist, pull requests and folder, and the
newest chat entries that fit a 12,000-character budget, turn logs included.
It goes in as a `<handoff>` wake ahead of whatever woke the turn, and its
text is saved under the switch note so the person can read what was handed
over. Writing it from the record rather than asking the old model means it
works when the old model is the reason for the switch (a usage limit, an
outage, a missing sign-in) and costs no tokens.

**The coordinator can switch a thread too**, with an optional `model` on
`message_thread`, for "move that thread to Opus".

**`delegate` is a thread tool that starts a delegate thread.** A delegate is
an ordinary thread with `parentID` set: the person can open, watch and write
to it. It works in its parent's folder, gets a delegate brief and the
`.delegate` tool set (no `delegate`, `message_thread` or pull request tools),
and reports to its parent instead of the coordinator: its results and
failures wake the parent with a relay, which also shows in the parent's chat,
and its `message_coordinator` reaches the parent. The parent can follow up
with `message_thread`, limited to its own delegates. A thread can have three
delegates working at once, and delegates can't delegate.

Delegates are asynchronous, like the rest of OpenConvoy: the parent's turn goes
on or ends, and the result arrives as a new turn. A tool call that blocked
until the sub-task finished would hold a CLI's MCP request open for minutes
and keep the parent's turn running while nothing happens.

## Consequences

- Switching providers loses the exact transcript, by design; the handoff is
  a summary. A future version could ask the old model for its own summary
  when it is still reachable.
- A delegate and its parent share a working tree. The briefs tell the
  delegate to leave its changes uncommitted and the parent not to touch the
  files the delegate is changing; nothing enforces it.
- Old saves load unchanged: `task`, `parentID` and `handoffFrom` are
  optional, and `ChatMessage.detail` too.
