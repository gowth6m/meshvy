import AppKit
import SwiftUI

// MARK: - Close a sheet by clicking outside it
//
// A SwiftUI `.sheet` on macOS is an AppKit sheet: the window behind it stops
// taking clicks and beeps instead. Popovers already close when you click
// away, so sheets do the same here: a click anywhere in the window behind
// the sheet closes it, as Escape does.
//
// The click is caught with a local event monitor while the sheet is on
// screen. It only acts when the click lands in the sheet's own parent
// window, when nothing is stacked on the sheet (a confirmation dialog), and
// when no app-modal panel (an Open panel) is running.

extension View {
    /// Closes this sheet when the person clicks the window behind it, or
    /// presses Escape. `close` runs instead of the sheet's `dismiss` when given,
    /// for sheets that tidy up as they close.
    public func closesOnOutsideClick(_ close: (() -> Void)? = nil) -> some View {
        modifier(OutsideClickCloser(close: close))
    }
}

private struct OutsideClickCloser: ViewModifier {
    var close: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var monitor = OutsideClickMonitor()

    func body(content: Content) -> some View {
        content
            .background(SheetWindowReader { monitor.sheet = $0 })
            .onAppear {
                monitor.start { [close, dismiss] in
                    if let close { close() } else { dismiss() }
                }
            }
            .onDisappear { monitor.stop() }
            .onExitCommand {
                if let close { close() } else { dismiss() }
            }
    }
}

@MainActor
private final class OutsideClickMonitor {
    weak var sheet: NSWindow?
    private var action: (() -> Void)?
    private var token: Any?

    func start(_ action: @escaping () -> Void) {
        self.action = action
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            // Only the window's number crosses into the main actor: the
            // event itself is not Sendable.
            let windowNumber = event.windowNumber
            let closed = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.shouldClose(forWindowNumber: windowNumber) else { return false }
                self.action?()
                return true
            }
            // The window behind would only beep at this click.
            return closed ? nil : event
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
        action = nil
    }

    private func shouldClose(forWindowNumber number: Int) -> Bool {
        guard let sheet, sheet.isVisible, let parent = sheet.sheetParent else { return false }
        guard number == parent.windowNumber else { return false }
        guard sheet.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        return true
    }
}

/// Reports the window this view is in: for sheet content, the sheet's window.
private struct SheetWindowReader: NSViewRepresentable {
    var found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.found = found
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        nsView.found = found
    }

    final class ReaderView: NSView {
        var found: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            found?(window)
        }
    }
}
