# 12. Meshvy is renamed OpenConvoy

## Context

Meshvy lost search results to a similarly named product, so it was renamed
OpenConvoy after 1.7.

## Decision

A clean break: every name changes, including the ones a person never sees.
That covers the bundle id (`dev.gowtham.openconvoy`), the executable, the
GitHub repository (`gowth6m/openconvoy`, which the updater reads), keychain
service names, user-defaults keys, Swift modules (`OpenConvoyCore`), sockets,
checkpoint refs (`refs/openconvoy/`), branches, the MCP server, the actions
file and environment variables.

Nothing reads the old names. Meshvy 1.7 and earlier won't install an update
with another bundle id, so people reinstall, and the README says how to move
the old projects folder by hand. This keeps the code free of compatibility
paths, at the cost of a manual step for the few existing installs.
