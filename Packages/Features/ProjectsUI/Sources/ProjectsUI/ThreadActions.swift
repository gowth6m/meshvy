import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// The actions from the project's openconvoy.json (Test, Lint, Run and the
/// rest), as one Run menu in a thread's header. Each runs in the thread's own
/// worktree; the output of the one picked shows in a popover under the
/// button, so it never takes room from the chat. While a new worktree is
/// being set up, the button says so.
struct ThreadActionsBar: View {
    var model: ProjectsModel
    var project: ProjectHandle
    var threadID: String

    @State private var actions: [ProjectAction] = []
    @State private var runs: [ActionRun] = []
    @State private var settingUp = false
    /// The action whose output shows. Nil hides the output.
    @State private var shown: String?
    @State private var hovering = false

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
        }
    }

    var body: some View {
        Group {
            if !actions.isEmpty || settingUp || !runs.isEmpty {
                Menu {
                    ForEach(actions) { action in
                        if latest(action)?.isRunning == true {
                            Button("Stop \(action.title)", systemImage: "stop.fill") { stop(action) }
                        } else {
                            Button(action.title, systemImage: action.symbol) { start(action) }
                        }
                    }
                    if !runs.isEmpty {
                        Section("Output") {
                            ForEach(runs) { run in
                                Button(run.summary) { shown = run.action.id }
                            }
                        }
                    }
                } label: {
                    label
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .pointingHandCursor()
                .onHover { hovering = $0 }
                .help(settingUp ? "Setting up the worktree from openconvoy.json" : "Run a command from openconvoy.json in this thread's folder")
                .popover(isPresented: Binding(get: { shownRun != nil }, set: { if !$0 { shown = nil } }),
                         arrowEdge: .bottom) {
                    if let run = shownRun {
                        ActionOutput(run: run, send: { send(run) }, close: { shown = nil })
                            .frame(width: 560)
                            .padding(8)
                    }
                }
            }
        }
        .task(id: threadID) { await watch() }
    }

    private var shownRun: ActionRun? {
        shown.flatMap { id in runs.first { $0.action.id == id } }
    }

    /// "Run" with how the newest run went: a spinner while one runs, a
    /// coloured dot after.
    private var label: some View {
        let running = settingUp || runs.contains(where: \.isRunning)
        return HStack(spacing: 5) {
            if running {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "play").font(Theme.ui(11, .semibold))
            }
            Text(settingUp ? "Setting up…" : "Run").font(Theme.ui(12, .medium))
            if !running, let last = runs.max(by: { $0.startedAt < $1.startedAt }) {
                Circle().fill(ActionChip.color(last)).frame(width: 6, height: 6)
            }
            Image(systemName: "chevron.down").font(Theme.ui(8, .bold)).foregroundStyle(Theme.textTertiary)
        }
        .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : Color.clear))
        .contentShape(Rectangle())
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
            tick += 1
            let busy = settingUp || runs.contains(where: \.isRunning)
            try? await Task.sleep(nanoseconds: busy ? 400_000_000 : 1_500_000_000)
        }
    }
}

/// How a run went, as a colour.
enum ActionChip {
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
                    .frame(height: 260)
                    .background(Theme.surfaceSunken)
                    .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                    .onChange(of: run.output.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                    .onChange(of: run.id) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                }
            }
        }
    }
}
