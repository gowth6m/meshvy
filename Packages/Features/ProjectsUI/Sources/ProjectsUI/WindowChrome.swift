import AppKit
import DesignSystem
import SwiftUI

// MARK: - Window

/// Lets the window's content run to the top edge, under the traffic lights,
/// with no title bar strip above it, and moves the traffic lights down so
/// they sit centred on the 52-point sidebar logo row and project header.
///
/// There is no toolbar on purpose: a toolbar draws its own material over
/// the top of the content, which hid the project header.
struct WindowChrome: NSViewRepresentable {
    /// Headers that run under the title bar are this tall.
    static let barHeight: CGFloat = 52
    /// Room the traffic lights take at the window's leading edge.
    static let trafficLights: CGFloat = 78
    /// The leading margin in full screen, where there are no traffic lights.
    static let fullScreenInset: CGFloat = 14

    func makeNSView(context: Context) -> NSView { ChromeView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ChromeView)?.placeTrafficLights()
    }

    final class ChromeView: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.toolbar = nil
            // AppKit puts the buttons back whenever it lays out the title
            // bar, so they are moved again after each of those.
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.placeTrafficLights() }
                }
            }
            placeTrafficLights()
            DispatchQueue.main.async { [weak self] in self?.placeTrafficLights() }
        }

        override func layout() {
            super.layout()
            placeTrafficLights()
        }

        func placeTrafficLights() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let titlebar = close.superview, let container = titlebar.superview else { return }
            let height = WindowChrome.barHeight
            var frame = container.frame
            if frame.height != height {
                frame.size.height = height
                frame.origin.y = window.frame.height - height
                container.frame = frame
            }
            let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for (index, type) in buttons.enumerated() {
                guard let button = window.standardWindowButton(type) else { continue }
                let origin = NSPoint(x: 20 + CGFloat(index) * 20, y: ((height - button.frame.height) / 2).rounded())
                if button.frame.origin != origin { button.setFrameOrigin(origin) }
            }
        }
    }
}

/// Behind a header that runs under the title bar: dragging moves the window
/// and a double-click zooms it, as the title bar would.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                window.performZoom(nil)
            } else {
                window.performDrag(with: event)
            }
        }
    }
}

private struct TrafficLightsInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = WindowChrome.trafficLights
}

private struct TitlebarInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// Room left for the traffic lights at the window's leading edge: none
    /// to speak of in full screen, where macOS hides them.
    var trafficLightsInset: CGFloat {
        get { self[TrafficLightsInsetKey.self] }
        set { self[TrafficLightsInsetKey.self] = newValue }
    }

    /// How far a header under the title bar keeps its content from the
    /// leading edge: room for the traffic lights and the show-sidebar button
    /// when the sidebar is closed, otherwise nothing.
    var titlebarInset: CGFloat {
        get { self[TitlebarInsetKey.self] }
        set { self[TitlebarInsetKey.self] = newValue }
    }
}

/// The sidebar button: closes the sidebar from its logo row, or opens it
/// again from beside the traffic lights.
struct SidebarToggle: View {
    var open: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left")
                .font(Theme.ui(14, .regular))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle())
        .pointingHandCursor()
        .help(AppShortcut.toggleSidebar.help(open ? "Close sidebar" : "Open sidebar"))
        .accessibilityLabel(open ? "Close sidebar" : "Open sidebar")
    }
}

/// The controls beside the traffic lights, as in the Claude and Codex apps:
/// the sidebar button, then Back and Forward. With the sidebar open the
/// arrows sit at its trailing edge; with it closed they follow the button.
struct TitlebarControls: View {
    var model: ProjectsModel
    var sidebarOpen: Bool
    var toggleSidebar: () -> Void

    /// How wide the controls are when the sidebar is closed.
    static let closedWidth: CGFloat = 28 * 3 + 4 * 2 + 12

    var body: some View {
        HStack(spacing: 4) {
            SidebarToggle(open: sidebarOpen, action: toggleSidebar)
            if sidebarOpen { Spacer(minLength: 4) } else { Spacer().frame(width: 8) }
            TitlebarIconButton(systemName: "chevron.left", help: AppShortcut.goBack.help("Back"), enabled: model.canGoBack) { model.goBack() }
            TitlebarIconButton(systemName: "chevron.right", help: AppShortcut.goForward.help("Forward"), enabled: model.canGoForward) { model.goForward() }
        }
    }
}

/// A small square button in the title bar, dimmed when it can't be used.
struct TitlebarIconButton: View {
    var systemName: String
    var help: String
    var enabled = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(enabled ? Theme.textSecondary : Theme.textTertiary.opacity(0.6))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle())
        .disabled(!enabled)
        .pointingHandCursor()
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A borderless button that shows a soft fill on hover and press.
struct HoverButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, cornerRadius: cornerRadius)
    }

    private struct HoverBody: View {
        var configuration: Configuration
        var cornerRadius: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(configuration.isPressed ? Theme.fillStrong : hovering ? Theme.fill : Color.clear))
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Resizable columns

/// The line between two columns. Dragging it resizes the column on the
/// side it `grows` toward; the cursor shows it can be dragged.
struct ColumnDivider: View {
    /// The column's width now, already clamped to `range`.
    var width: CGFloat
    var range: ClosedRange<CGFloat>
    /// `.trailing` for a column left of the line (dragging right widens it),
    /// `.leading` for a column right of it.
    var grows: HorizontalEdge
    /// Each step of a drag, in whole points. Keep it in view state: writing
    /// user defaults on every step redraws every view that reads the key.
    var onChange: (CGFloat) -> Void
    /// The width the drag ended on, to save.
    var onEnd: (CGFloat) -> Void = { _ in }

    @State private var start: CGFloat?
    @State private var last: CGFloat?
    @State private var cursorPushed = false
    @State private var hovering = false

    var body: some View {
        let active = hovering || start != nil
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .overlay {
                // Hovered or dragged, the line thickens in the accent colour
                // so it reads as something to grab.
                Capsule()
                    .fill(Theme.accent.opacity(start != nil ? 0.9 : 0.6))
                    .frame(width: 3)
                    .opacity(active ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: active)
                    .allowsHitTesting(false)
            }
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        hovering = inside
                        if inside { pushCursor() } else if start == nil { popCursor() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let from = start ?? width
                                start = from
                                let delta = grows == .trailing ? value.translation.width : -value.translation.width
                                // Whole points: a fractional width re-lays out
                                // every line of text for no visible change.
                                let next = min(max((from + delta).rounded(), range.lowerBound), range.upperBound)
                                guard next != last else { return }
                                last = next
                                onChange(next)
                            }
                            .onEnded { _ in
                                if let last { onEnd(last) }
                                last = nil
                                start = nil
                                if !hovering { popCursor() }
                            }
                    )
            }
            .onDisappear { popCursor() }
    }

    private func pushCursor() {
        guard !cursorPushed else { return }
        NSCursor.resizeLeftRight.push()
        cursorPushed = true
    }

    private func popCursor() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }
}
