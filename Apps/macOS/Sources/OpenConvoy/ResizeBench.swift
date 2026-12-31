import AppKit
import ProjectKit
import ProjectsUI
import QuartzCore

/// Measures how long the window takes to lay out and draw one step of a
/// resize, on the demo project padded with a long chat:
///
///     OpenConvoy --resize-bench 120     (extra messages per chat)
///
/// Four scenarios, each a sweep of small steps the way a drag sends them:
/// the window's width with the threads list beside the chat, the same with a
/// thread open, then dragging the threads divider and the sidebar divider
/// with a thread open. Each step resizes (or sends a mouse-dragged event),
/// then forces layout and display, and is timed. Prints one RESIZEBENCH line
/// per scenario (median, p90, max in ms, and how many steps missed a 60 Hz
/// frame), then exits. Run it under Instruments' Time Profiler to see where
/// the time goes.
@MainActor
enum ResizeBench {
    static func run(messages: Int) {
        let model = AppModel.projects
        model.loadDemo(padded(Demo.projects(), messages: messages), busy: Demo.busy, queued: Demo.queued)
        // A layout that never settles hangs the main thread; say so and stop
        // rather than leave CI waiting.
        DispatchQueue.global().asyncAfter(deadline: .now() + 240) {
            DevTools.fail("resize bench still running after 240s: the main thread is stuck")
        }
        waitForWindow(model, since: CACurrentMediaTime())
    }

    /// The window can take a while to show on a slow runner: look every
    /// quarter second, for up to 30 seconds.
    private static func waitForWindow(_ model: ProjectsModel, since: CFTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            MainActor.assumeIsolated {
                let windows = NSApp.windows
                if let window = windows.first(where: { $0.isVisible && $0.contentView != nil }) {
                    print(String(format: "RESIZEBENCH window shown after %.1fs", CACurrentMediaTime() - since))
                    RunLoop.current.run(until: Date().addingTimeInterval(1))
                    start(model, window: window)
                } else if CACurrentMediaTime() - since > 30 {
                    let list = windows.map { "\(type(of: $0)) visible=\($0.isVisible) frame=\($0.frame)" }
                    DevTools.fail("no window to resize; windows: \(list)")
                } else {
                    waitForWindow(model, since: since)
                }
            }
        }
    }

    private static func start(_ model: ProjectsModel, window: NSWindow) {
        let height: CGFloat = 900
        window.setFrame(NSRect(x: 40, y: 40, width: 1440, height: height), display: true)
        settle()

        // Widths a resize drag passes through: in and out again, 6pt apart.
        // `-openconvoy.benchStride 24` takes bigger, fewer steps, for a
        // quicker run under the profiler.
        let gap = CGFloat(UserDefaults.standard.double(forKey: "openconvoy.benchStride")).nonZero ?? 6
        let widths: [CGFloat] = Array(stride(from: 1440, through: 1000, by: -gap)) + Array(stride(from: 1000, through: 1440, by: gap))

        model.openThreadID = nil
        settle()
        report("window, threads list", sweep(widths) { width in
            window.setFrame(NSRect(x: 40, y: 40, width: width, height: height), display: true)
        }, window: window)

        model.openThreadID = "t-payments"
        settle()
        report("window, thread open", sweep(widths) { width in
            window.setFrame(NSRect(x: 40, y: 40, width: width, height: height), display: true)
        }, window: window)

        window.setFrame(NSRect(x: 40, y: 40, width: 1440, height: height), display: true)
        settle()
        let threadsWidth = CGFloat(UserDefaults.standard.double(forKey: "openconvoy.threadsWidth")).nonZero ?? 420
        let threadsDivider = window.frame.width - threadsWidth - 0.5
        report("threads divider drag", drag(in: window, fromX: threadsDivider, offsets: offsets(span: 260, gap: gap * 2 / 3)), window: window)

        settle()
        let sidebarWidth = CGFloat(UserDefaults.standard.double(forKey: "openconvoy.sidebarWidth")).nonZero ?? 248
        report("sidebar divider drag", drag(in: window, fromX: sidebarWidth + 0.5, offsets: offsets(span: 180, gap: gap * 2 / 3).map { -$0 }),
               window: window)

        print("RESIZEBENCH OK")
        exit(0)
    }

    /// Lets queued updates (observation, animations) run.
    private static func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    }

    /// Times each step: the change, then layout and display done now rather
    /// than at the next run loop turn, so the whole cost lands in the step.
    private static func sweep<T>(_ values: [T], step: (T) -> Void) -> [Double] {
        values.map { value in
            let start = CACurrentMediaTime()
            step(value)
            flush()
            return (CACurrentMediaTime() - start) * 1000
        }
    }

    private static func flush() {
        for window in NSApp.windows where window.isVisible {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        CATransaction.flush()
        // SwiftUI defers some of its graph updates to the run loop.
        RunLoop.current.run(mode: .default, before: Date())
    }

    /// Offsets a divider drag goes through: out by `span` points and back.
    private static func offsets(span: CGFloat, gap: CGFloat) -> [CGFloat] {
        Array(stride(from: 0, through: -span, by: -gap)) + Array(stride(from: -span, through: 0, by: gap))
    }

    /// Presses on a divider at `fromX` (window points from the left), drags
    /// through `offsets`, and lets go, as a person would.
    private static func drag(in window: NSWindow, fromX x: CGFloat, offsets: [CGFloat]) -> [Double] {
        let y = window.contentLayoutRect.midY
        func send(_ type: NSEvent.EventType, _ dx: CGFloat) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x + dx, y: y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ) else { return }
            window.sendEvent(event)
        }
        send(.mouseMoved, 0)
        send(.leftMouseDown, 0)
        flush()
        let times = sweep(offsets) { send(.leftMouseDragged, $0) }
        send(.leftMouseUp, offsets.last ?? 0)
        flush()
        return times
    }

    private static func report(_ name: String, _ times: [Double], window: NSWindow) {
        guard !times.isEmpty else { return }
        let sorted = times.sorted()
        func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * q))] }
        let slow = times.filter { $0 > 1000.0 / 60 }.count
        print(String(format: "RESIZEBENCH %@: steps=%d median=%.1fms p90=%.1fms max=%.1fms over16ms=%d total=%.0fms",
                     name, times.count, at(0.5), at(0.9), sorted.last ?? 0, slow, times.reduce(0, +)))
        fflush(stdout)
    }

    /// The demo chats are short; a real one runs to dozens of turns. Each
    /// conversation gets `messages` more, in the mix a working thread has.
    private static func padded(_ states: [ProjectState], messages: Int) -> [ProjectState] {
        guard messages > 0 else { return states }
        return states.map { state in
            var state = state
            for id in [Conversation.coordinatorID] + state.threads.map(\.id) {
                guard let conversation = state.conversation(id) else { continue }
                let agent = Author(kind: id == Conversation.coordinatorID ? .coordinator : .thread,
                                   threadID: id == Conversation.coordinatorID ? nil : id,
                                   model: conversation.model)
                let start = Date().addingTimeInterval(-Double(messages) * 60)
                let extra = (0..<messages).map { index in
                    ChatMessage(at: start.addingTimeInterval(Double(index) * 30),
                                author: index % 3 == 0 ? .person : agent,
                                text: index % 3 == 0 ? personText(index) : agentText(index))
                }
                state.update(id) { $0.messages = extra + $0.messages }
            }
            return state
        }
    }

    private static func personText(_ index: Int) -> String {
        "Can you look at step \(index)? The **checkout** test fails on CI but passes locally, and the log mentions `PaymentStep`."
    }

    private static func agentText(_ index: Int) -> String {
        """
        ## Step \(index)

        I traced the failure to the merchant session call. It times out on CI because the sandbox host is not \
        reachable from the runner, so the test now stubs it. Locally it passed because your network can reach it.

        - Stubbed `createMerchantSession` in `checkout.test.ts`
        - Added a 5s timeout with a clear error in `session.ts`
        - Kept the real call behind `APPLE_PAY_LIVE=1` for a manual check

        ```ts
        export async function createMerchantSession(url: string): Promise<Session> {
          const response = await fetch(url, { method: "POST", signal: AbortSignal.timeout(5_000) })
          if (!response.ok) throw new Error(`merchant session failed: ${response.status}`)
          return response.json()
        }
        ```

        | Check | Before | After |
        |---|---|---|
        | checkout tests | 13/14 | 14/14 |
        | CI time | 6m 10s | 5m 52s |
        """
    }
}

private extension CGFloat {
    var nonZero: CGFloat? { self == 0 ? nil : self }
}
