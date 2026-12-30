import Foundation
import ProcessKit

/// openconvoy.json in the engine: setup for each new worktree before its first
/// turn, and the action buttons the person presses on a thread.
extension ProjectEngine {
    /// The actions files in a thread's folder.
    public func actionSources(in id: String) -> [ProjectActions.Source] {
        guard let folder = state.conversation(id)?.folder else { return [] }
        return ProjectActions.sources(in: folder)
    }

    /// The buttons a thread shows, from every actions file in its folder.
    public func actions(in id: String) -> [ProjectAction] {
        actionSources(in: id).flatMap { $0.actions?.actions ?? [] }
    }

    /// Runs one of the thread's actions. A note in the thread says how it
    /// ended, so the person (and the agent, when they send it on) can see it.
    @discardableResult
    public func runAction(_ action: ProjectAction, in id: String) async -> ActionRun? {
        guard let thread = state.conversation(id), let folder = action.folder ?? thread.folder else { return nil }
        let environment = await Self.actionEnvironment(thread: thread, folder: folder)
        let run = actionRunner.start(action, in: id, folder: folder, environment: environment) { [weak self] run in
            Task { await self?.actionFinished(run) }
        }
        changed(id)
        return run
    }

    public func stopAction(_ runID: String) {
        guard let run = actionRunner.run(runID) else { return }
        actionRunner.stop(runID)
        changed(run.threadID)
    }

    private func actionFinished(_ run: ActionRun) {
        // A dev server the person stopped needs no note.
        if !(run.stopped && run.action.isLongRunning) {
            note(run.summary + ".", in: run.threadID)
        }
        changed(run.threadID)
    }

    /// Runs the setup commands of a thread's new worktree, then lets its
    /// first turn start. A failed setup doesn't stop the thread: the thread
    /// is told what failed, so it can fix it or work around it.
    ///
    /// Only folders OpenConvoy made for the thread are set up. A thread working
    /// in one of the project's own folders shares it, already set up.
    func setUpWorktree(_ id: String) {
        guard let folder = state.conversation(id)?.folder, !state.settings.folders.contains(folder) else { return }
        let sources = ProjectActions.sources(in: folder)
        let steps: [(ProjectAction, String)] = sources.flatMap { source -> [(ProjectAction, String)] in
            (source.actions?.setup ?? []).map { command in
                (ProjectAction(name: "Setup", command: command, folder: source.folder, repository: source.repository), source.folder)
            }
        }
        let errors = sources.compactMap { source in source.error.map { (source.repository.map { "\($0)/" } ?? "") + $0 } }
        if !errors.isEmpty {
            note("Couldn't read \(ProjectActions.fileName): " + errors.joined(separator: " "), in: id)
        }
        guard !steps.isEmpty, let thread = state.conversation(id) else { return }

        actionRunner.setSettingUp(id, true)
        changed(id)
        Task {
            var failure: ActionRun?
            let started = Date()
            for (action, folder) in steps {
                let environment = await Self.actionEnvironment(thread: thread, folder: folder)
                let run = await actionRunner.runToEnd(action, in: id, folder: folder, environment: environment)
                if !run.succeeded { failure = run; break }
            }
            setupFinished(id, failure: failure, took: Date().timeIntervalSince(started), count: steps.count)
        }
    }

    private func setupFinished(_ id: String, failure: ActionRun?, took: TimeInterval, count: Int) {
        actionRunner.setSettingUp(id, false)
        if let failure {
            let where_ = failure.action.repository.map { " in \($0)" } ?? ""
            note("Setup failed\(where_): `\(failure.action.command)` \(failure.status.map { "exited with \($0)" } ?? "didn't finish"). The thread starts anyway.", in: id)
            deliver(Wake(
                kind: .relay,
                text: """
                [setup] OpenConvoy ran the setup commands from \(ProjectActions.fileName) in your folder\(where_), and `\(failure.action.command)` failed. \
                Fix it or work around it before relying on the folder. Its last output:
                ```
                \(failure.tail())
                ```
                """,
                from: .system
            ), to: id)
        } else {
            note("Setup ran \(count == 1 ? "1 command" : "\(count) commands") in \(ActionRun.duration(took)).", in: id)
        }
        changed(id)
        startIfPossible(id)
    }

    /// What an action's commands can use: the thread's folder, and the
    /// repository it was cut from, to copy untracked files such as `.env`.
    static func actionEnvironment(thread: Conversation, folder: String) async -> [String: String] {
        var environment = [
            "OPENCONVOY_THREAD_ID": thread.id,
            "OPENCONVOY_THREAD_TITLE": thread.title,
            "OPENCONVOY_WORKTREE": folder,
        ]
        if let repository = await repository(of: folder) { environment["OPENCONVOY_REPOSITORY"] = repository }
        // The MESHVY_ names from before the rename, for setup scripts that
        // still use them.
        for (key, value) in environment {
            environment["MESHVY_" + key.dropFirst("OPENCONVOY_".count)] = value
        }
        return environment
    }

    /// The main checkout a worktree belongs to.
    static func repository(of worktree: String) async -> String? {
        let result = await Shell.runAsync(Shell.gitPath, ["-C", worktree, "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd: nil, timeout: 10)
        guard result.ok else { return nil }
        let common = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard common.hasSuffix("/.git") else { return nil }
        return String(common.dropLast("/.git".count))
    }
}
