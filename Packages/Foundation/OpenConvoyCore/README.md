# OpenConvoyCore

**Pure values with no dependencies of their own.**

Human-readable formatting (`Format`), the timestamp format, and the
lenient-decoding helper every persisted value uses, so a file written by an
older or newer OpenConvoy still opens.

Nothing here knows about projects, models or SwiftUI. If a type needs any of
those, it belongs one tier up.

## Depends on

Nothing — it is the bottom of the graph.

## Files

- `Decoding.swift`
- `Format.swift`
- `Timestamps.swift`

## Tests

`swift test --filter OpenConvoyCoreTests`. Runs on Linux too.
