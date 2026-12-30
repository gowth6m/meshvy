# DesignSystem

**The shared visual vocabulary.**

`Theme` (the Night Owl palette, type, metrics), `BrandMark`, and the sheet
primitives (`SheetFrame`, `FormField`, `PrimaryButton`, `SecondaryButton`,
`boxedField()`).

Depends on no feature and no state, so anything here can be previewed without
booting the app.

## Depends on

Nothing in the package.

## Files

- `BrandMark.swift`
- `Sheets.swift`
- `Glass.swift`: Liquid Glass on macOS 26, frosted materials before it
- `PointerCursor.swift`
- `Theme.swift`

## Tests

None; `OpenConvoy --snapshot` draws every piece of it in the real window.
