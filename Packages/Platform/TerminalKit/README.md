# TerminalKit

**A real shell in a view.**

`TerminalSession` runs the person's login shell on a pseudo-terminal through
SwiftTerm's `LocalProcessTerminalView`, in a folder of the caller's choosing.
`TerminalRegistry` owns the sessions by key, so a shell outlives the SwiftUI
view that shows it: closing a thread's terminal drawer, or switching to
another thread, leaves the shell running until it is stopped.

Colours arrive as a `TerminalStyle` of plain hex values, so this module needs
neither the design system nor any feature.

## Depends on

SwiftTerm. Nothing in the package.

## Files

- `TerminalSession.swift`

## Tests

None; it needs a pseudo-terminal and AppKit. The thread terminal drawer in
`ProjectsUI` is drawn by `OpenConvoy --snapshot --thread ID -openconvoy.snapshotTerminal YES`.
