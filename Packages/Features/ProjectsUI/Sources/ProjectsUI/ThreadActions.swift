import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// The buttons from the project's openconvoy.json under a thread's header: Test,
/// Lint, Run and the rest, each run in the thread's own worktree, with the
/// output of the one picked below them. While a new worktree is being set
/// up, it shows that instead.
struct ThreadActionsBar: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var threadID: String

    @State private var actions: [ProjectAction] = []
    @State private var runs: [ActionRun] = []
    @State private var settingUp = false
    /// The action whose output shows. Nil hides the output.
    @State private var shown: String?

    private var runner: ActionRunner { project.engine.actionRunner }
    /// The demo project draws made-up runs, for screenshots.
    private var isDemo: Bool { project.id == "p-demo" }

    init(model: ProjectsModel, project: ProjectHandle, threadID: String) {
        self.model = model
        self.project = project
        self.threadID = threadID
        if project.id == "p-demo", let demo = Demo.actionRuns(thread: threadID) {
            _actions = State(initialValue: demo.actions)
            _runs = State(initialValue: demo.runs)
            _shown = State(initialValue: demo.runs.first?.action.id)
        }
    }

    var body: some View {
        Group {
            if !actions.isEmpty || settingUp || !runs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            if settingUp { setupChip }
                            ForEach(actions) { action in
                                ActionChip(action: action, run: latest(action), selected: shown == action.id,
                                           start: { start(action) }, stop: { stop(action) }, show: { toggle(action) })
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    if let shownID = shown, let run = runs.first(where: { $0.action.id == shownID }) {
                        ActionOutput(run: run,
                                     send: { send(run) },
                                     close: { shown = nil })
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }
        }
        .task(id: threadID) { await watch() }
    }

    private var setupChip: some View {
        let run = runs.first { $0.action.name == "Setup" && $0.isRunning }
        return Button {
            shown = run?.action.id
        } label: {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Setting up worktree…").font(Theme.ui(11.5, .medium))
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(Theme.fill))
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help(run.map { "Running \($0.action.command)" } ?? "Running the setup commands from openconvoy.json")
    }

    private func latest(_ action: ProjectAction) -> ActionRun? {
        runs.first { $0.action.id == action.id }
    }

    private func start(_ action: ProjectAction) {
        shown = action.id
        guard !isDemo else { return }
        Task {
            _ = await project.engine.runAction(action, in: threadID)
            refresh()
        }
    }

    private func stop(_ action: ProjectAction) {
        guard let run = latest(action), run.isRunning else { return }
        Task {
            await project.engine.stopAction(run.id)
            refresh()
        }
    }

    private func toggle(_ action: ProjectAction) {
        shown = shown == action.id ? nil : action.id
    }

    /// Hands the output to the thread as the person's message, so the agent
    /// can fix what failed.
    private func send(_ run: ActionRun) {
        let text = """
        I ran \(run.action.title) (`\(run.action.command)`): \(run.summary.lowercased()). The end of its output:
        ```
        \(run.tail(lines: 80))
        ```
        """
        model.send(text, in: project, to: threadID)
    }

    private func refresh() {
        runs = runner.latest(in: threadID)
        settingUp = runner.isSettingUp(threadID)
    }

    /// Reads openconvoy.json now and then, so an edit to it shows without
    /// reopening the thread, and the runs often while one is going.
    private func watch() async {
        if isDemo { return }
        shown = nil
        var tick = 0
        while !Task.isCancelled {
            if tick % 10 == 0 {
                let found = await project.engine.actions(in: threadID)
                if found != actions { actions = found }
            }
            let latestRuns = runner.latest(in: threadID)
            if latestRuns != runs { runs = latestRuns }
            let isSettingUp = runner.isSettingUp(threadID)
            if isSettingUp != settingUp { settingUp = isSettingUp }
            if shown == nil, let running = runs.first(where: { $0.isRunning && $0.action.name == "Setup" }) {
                shown = running.action.id
            }
            tick += 1
            let busy = settingUp || runs.contains(where: \.isRunning)
            try? await Task.sleep(nanoseconds: busy ? 400_000_000 : 1_500_000_000)
        }
    }
}

/// One action: press to run it; while it runs, a spinner and Stop; after,
/// a dot for how it went. The chevron shows its output.
private struct ActionChip: View {
    var action: ProjectAction
    var run: ActionRun?
    var selected: Bool
    var start: () -> Void
    var stop: () -> Void
    var show: () -> Void
    @State private var hovering = false

    private var running: Bool { run?.isRunning ?? false }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: running ? stop : start) {
                HStack(spacing: 5) {
                    if running {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: action.symbol).font(Theme.ui(10.5, .semibold))
                    }
                    Text(action.title).font(Theme.ui(11.5, .medium)).lineLimit(1)
                    if running {
                        Image(systemName: "stop.fill").font(Theme.ui(8.5)).foregroundStyle(Theme.textTertiary)
                    } else if let run {
                        Circle().fill(Self.color(run)).frame(width: 6, height: 6)
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, run == nil ? 9 : 5)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help(running ? "Stop \(action.title)" : "Run \(action.command)")

            if run != nil {
                Button(action: show) {
                    Image(systemName: selected ? "chevron.up" : "chevron.down")
                        .font(Theme.ui(8.5, .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 18, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help(selected ? "Hide output" : "Show output")
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .background(Capsule().fill(selected || hovering ? Theme.fillStrong : Theme.fill))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(run?.summary ?? action.title)
    }

    static func color(_ run: ActionRun) -> Color {
        if run.isRunning { return Theme.busy }
        if run.stopped { return Theme.ended }
        return run.succeeded ? Theme.clean : Theme.danger
    }
}

/// The output of one run, following its end while it runs.
private struct ActionOutput: View {
    var run: ActionRun
    var send: () -> Void
    var close: () -> Void

    var body: some View {
        Panel(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Circle().fill(ActionChip.color(run)).frame(width: 6, height: 6)
                    Text(run.summary).font(Theme.ui(11.5, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text(run.action.command).font(Theme.mono(10.5)).foregroundStyle(Theme.textTertiary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    if !run.isRunning && !run.succeeded && !run.stopped {
                        Button("Send to Thread", action: send)
                            .controlSize(.small)
                            .pointingHandCursor()
                            .help("Send the end of this output to the thread, so it can fix what failed")
                    }
                    PanelIconButton(systemName: "doc.on.doc", help: "Copy output") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(run.output, forType: .string)
                    }
                    PanelIconButton(systemName: "xmark", help: "Hide output", action: close)
                }
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(height: 32)
                Divider().overlay(Theme.hairline)
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(run.output.isEmpty ? (run.isRunning ? "Waiting for output…" : "No output.") : run.output)
                            .font(Theme.mono(11))
                            .foregroundStyle(run.output.isEmpty ? Theme.textTertiary : Theme.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(height: 170)
                    .background(Theme.surfaceSunken)
                    .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                    .onChange(of: run.output.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                    .onChange(of: run.id) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        }
    }
}
