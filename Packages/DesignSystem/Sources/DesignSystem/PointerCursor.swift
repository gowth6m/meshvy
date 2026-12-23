import AppKit
import SwiftUI

// MARK: - Pointing-hand cursor
//
// Anything the user can press shows the pointing-hand cursor while hovered,
// the way links and buttons do on the web. SwiftUI's own controls keep the
// arrow, so every clickable view in the app opts in with `.pointingHandCursor()`.
// A disabled control keeps the arrow, since pressing it does nothing.

private struct PointingHandCursor: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var pushed = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(isEnabled ? .link : nil)
        } else {
            content
                .onHover { inside in
                    if inside, isEnabled { push() } else { pop() }
                }
                .onChange(of: isEnabled) { _, enabled in
                    if !enabled { pop() }
                }
                .onDisappear { pop() }
        }
    }

    // macOS 14 has no pointer style modifier, so the cursor is pushed on the
    // shared stack and popped exactly once when the pointer leaves.
    private func push() {
        guard !pushed else { return }
        NSCursor.pointingHand.push()
        pushed = true
    }

    private func pop() {
        guard pushed else { return }
        NSCursor.pop()
        pushed = false
    }
}

extension View {
    /// Shows the pointing-hand cursor while this view is hovered and enabled.
    public func pointingHandCursor() -> some View { modifier(PointingHandCursor()) }
}
