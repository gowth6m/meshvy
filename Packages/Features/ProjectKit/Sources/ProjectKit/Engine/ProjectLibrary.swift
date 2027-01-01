import Foundation

/// Every project on this Mac: one folder each under Application Support,
/// holding `project.json` and its memory.
public struct ProjectLibrary: Sendable {
    public var directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Application Support/OpenConvoy/Projects`
    public static var standard: ProjectLibrary {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return ProjectLibrary(directory: base.appendingPathComponent("OpenConvoy/Projects", isDirectory: true))
    }

    public func folder(_ id: String) -> URL { directory.appendingPathComponent(id, isDirectory: true) }
    public func store(_ id: String) -> ProjectStore { ProjectStore(url: folder(id).appendingPathComponent("project.json")) }
    public func memory(_ id: String) -> MemoryStore { MemoryStore(folder: folder(id).appendingPathComponent("memory").path) }
    /// Where files the person attaches are kept, one folder per message.
    public func attachments(_ id: String) -> String { folder(id).appendingPathComponent("attachments").path }

    /// Every project that loads, oldest first. One that doesn't is skipped
    /// rather than taking the rest with it.
    public func load() -> [ProjectState] { loadReporting().projects }

    /// A project folder whose files couldn't be read. Its files are left as
    /// they are, and it isn't opened, so nothing overwrites them.
    public struct LoadProblem: Hashable, Sendable {
        public var id: String
        public var folder: String
        public var reason: String
    }

    /// Every project that loads, oldest first, and the folders that didn't.
    public func loadReporting() -> (projects: [ProjectState], problems: [LoadProblem]) {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var projects: [ProjectState] = []
        var problems: [LoadProblem] = []
        for id in ids where !id.hasPrefix(".") {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder(id).path, isDirectory: &isFolder), isFolder.boolValue else { continue }
            do {
                projects.append(try store(id).load())
            } catch {
                problems.append(LoadProblem(id: id, folder: folder(id).path, reason: String(describing: error)))
            }
        }
        return (projects.sorted { $0.coordinator.createdAt < $1.coordinator.createdAt }, problems.sorted { $0.id < $1.id })
    }

    public func save(_ state: ProjectState) throws {
        try store(state.id).save(state)
    }

    /// Removes the project's saved state and memory. Branches and worktrees
    /// its threads made are left alone: they may hold unpushed work.
    public func delete(_ id: String) throws {
        try FileManager.default.removeItem(at: folder(id))
    }

    // MARK: - From workspaces

    private var migrationMarker: URL { directory.appendingPathComponent(".migrated-workspaces") }

    /// Turns the workspaces of OpenConvoy 0.13 and earlier into projects, once.
    ///
    /// A workspace was a set of repositories with a worktree of each; a
    /// project keeps the repositories themselves as its folders, and threads
    /// cut their own worktrees from them. The old worktrees under ~/.openconvoy
    /// are left where they are, since they may hold work.
    public func migrateWorkspaces(from file: URL, coordinator: ModelChoice, thread: ModelChoice) -> [ProjectState] {
        guard !FileManager.default.fileExists(atPath: migrationMarker.path) else { return [] }
        defer {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = FileManager.default.createFile(atPath: migrationMarker.path, contents: Data())
        }
        guard let data = FileManager.default.contents(atPath: file.path), let json = JSONValue.parse(data) else { return [] }

        var migrated: [ProjectState] = []
        for workspace in json["workspaces"]?.array ?? [] {
            guard workspace["archivedAt"] == nil || workspace["archivedAt"] == .null else { continue }
            let repos = workspace["repos"]?.array ?? []
            var folders = repos.compactMap { $0["originPath"]?.string }
                .filter { FileManager.default.fileExists(atPath: $0) }
            if folders.isEmpty, let root = workspace["root"]?.string, FileManager.default.fileExists(atPath: root) {
                folders = [root]
            }
            let name = workspace["name"]?.string ?? "Workspace"
            var state = ProjectState(settings: ProjectSettings(
                name: name,
                instructions: workspace["notes"]?.string ?? "",
                folders: folders,
                coordinatorModel: coordinator,
                threadModel: thread
            ))
            state.coordinator.messages.append(ChatMessage(
                author: .system,
                text: "Moved over from the workspace \"\(name)\". Its repositories are this project's folders; threads now get their own worktrees."
            ))
            if (try? save(state)) != nil { migrated.append(state) }
        }
        return migrated
    }
}
