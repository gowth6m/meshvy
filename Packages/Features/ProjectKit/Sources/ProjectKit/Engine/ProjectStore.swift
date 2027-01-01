import Foundation

/// Saves one project as a small `project.json` plus one file for each
/// conversation under `conversations/`, so a save writes only the
/// conversations that changed rather than every thread's whole history.
///
///     Projects/<id>/project.json             settings, schedules, waiting turns, thread order
///     Projects/<id>/conversations/<id>.json  one conversation: messages, transcript, …
///
/// Every file is written atomically, and the copy it replaces is kept beside
/// it as `<name>.bak`. A file that can't be read is loaded from its `.bak`
/// instead. A project saved by OpenConvoy 2.1 and earlier, as one
/// `project.json` with every conversation in it, still loads and is split
/// at its next save.
public struct ProjectStore: Sendable {
    public var url: URL
    private let written = WrittenConversations()

    public init(url: URL) {
        self.url = url
    }

    var folder: URL { url.deletingLastPathComponent() }
    var conversationsFolder: URL { folder.appendingPathComponent("conversations", isDirectory: true) }

    func conversationURL(_ id: String) -> URL {
        conversationsFolder.appendingPathComponent("\(id).json")
    }

    /// The layout of `project.json` since conversations moved to files of
    /// their own.
    static let layout = 2

    /// What `project.json` holds: the project without its conversations'
    /// contents, and the conversations' ids, coordinator first.
    struct Head: Codable {
        var layout: Int
        var project: ProjectState
        var conversations: [String]
    }

    public func save(_ state: ProjectState) throws {
        try FileManager.default.createDirectory(at: conversationsFolder, withIntermediateDirectories: true)
        let conversations = [state.coordinator] + state.threads
        // Conversations first, then the head that lists them: a crash in
        // between leaves the old head, whose files are all still there.
        for conversation in conversations where !written.matches(conversation) {
            try Self.write(try Self.encoder.encode(conversation), to: conversationURL(conversation.id))
            written.remember(conversation)
        }
        var project = state
        project.threads = []
        project.coordinator = Conversation(id: state.coordinator.id, title: state.coordinator.title,
                                           model: state.coordinator.model, createdAt: state.coordinator.createdAt)
        let head = Head(layout: Self.layout, project: project, conversations: conversations.map(\.id))
        try Self.write(try Self.encoder.encode(head), to: url)
        removeConversations(except: Set(conversations.map(\.id)))
    }

    public func load() throws -> ProjectState {
        let data = try Self.read(url)
        if let head = try? JSONDecoder().decode(Head.self, from: data), head.layout >= Self.layout {
            var state = head.project
            var loaded: [Conversation] = []
            for id in head.conversations {
                let conversation = try JSONDecoder().decode(Conversation.self, from: try Self.read(conversationURL(id)))
                loaded.append(conversation)
                written.remember(conversation)
            }
            guard let coordinator = loaded.first(where: \.isCoordinator) else {
                throw ProjectStoreError.missing("the project chat")
            }
            state.coordinator = coordinator
            state.threads = loaded.filter { !$0.isCoordinator }
            return state
        }
        // OpenConvoy 2.1 and earlier: everything in project.json.
        return try JSONDecoder().decode(ProjectState.self, from: data)
    }

    // MARK: - Files

    /// Dates stay in the default form, seconds as a double: ISO 8601 drops
    /// the fractions that order two messages sent in the same second.
    static var encoder: JSONEncoder { JSONEncoder() }

    /// Keeps the file being replaced as `.bak`, then writes the new one
    /// atomically.
    static func write(_ data: Data, to url: URL) throws {
        let files = FileManager.default
        if files.fileExists(atPath: url.path) {
            let backup = backupURL(url)
            try? files.removeItem(at: backup)
            try? files.copyItem(at: url, to: backup)
        }
        try data.write(to: url, options: .atomic)
    }

    /// The file, or its `.bak` when the file is missing or isn't valid JSON.
    static func read(_ url: URL) throws -> Data {
        if let data = FileManager.default.contents(atPath: url.path), isJSON(data) { return data }
        if let data = FileManager.default.contents(atPath: backupURL(url).path), isJSON(data) { return data }
        if FileManager.default.fileExists(atPath: url.path) { throw ProjectStoreError.damaged(url.lastPathComponent) }
        throw ProjectStoreError.missing(url.lastPathComponent)
    }

    static func isJSON(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    static func backupURL(_ url: URL) -> URL {
        url.appendingPathExtension("bak")
    }

    /// Deletes the files of conversations the project no longer has.
    private func removeConversations(except kept: Set<String>) {
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: conversationsFolder.path)) ?? []
        for name in names {
            let id = name.hasSuffix(".json.bak") ? String(name.dropLast(".json.bak".count))
                : name.hasSuffix(".json") ? String(name.dropLast(".json".count)) : nil
            guard let id, !kept.contains(id) else { continue }
            try? files.removeItem(at: conversationsFolder.appendingPathComponent(name))
            written.forget(id)
        }
    }
}

public enum ProjectStoreError: Error, CustomStringConvertible {
    case damaged(String)
    case missing(String)

    public var description: String {
        switch self {
        case .damaged(let name): return "\(name) and its backup can't be read."
        case .missing(let name): return "\(name) is missing."
        }
    }
}

/// Each conversation as it was last written, so an unchanged one isn't
/// written again.
final class WrittenConversations: @unchecked Sendable {
    private let lock = NSLock()
    private var conversations: [String: Conversation] = [:]

    func matches(_ conversation: Conversation) -> Bool {
        lock.withLock { conversations[conversation.id] == conversation }
    }

    func remember(_ conversation: Conversation) {
        lock.withLock { conversations[conversation.id] = conversation }
    }

    func forget(_ id: String) {
        lock.withLock { conversations[id] = nil }
    }
}
