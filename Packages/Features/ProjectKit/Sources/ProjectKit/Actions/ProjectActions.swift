import Foundation

/// One button on a thread: a shell command run in the thread's folder.
public struct ProjectAction: Codable, Hashable, Sendable, Identifiable {
    /// What the button says, such as "Test".
    public var name: String
    public var command: String
    /// An SF Symbol. Defaults by name: Test, Lint, Run, Build, Format.
    public var icon: String?
    /// The folder it runs in: the repository's own folder inside a thread's.
    /// Filled in when the file is read, never written to it.
    public var folder: String?
    /// Which repository it came from, when a thread holds several.
    public var repository: String?

    public var id: String { (repository.map { $0 + "/" } ?? "") + name }

    /// "Test", or "api: Test" when a thread holds several repositories.
    public var title: String { repository.map { "\($0): \(name)" } ?? name }

    public init(name: String, command: String, icon: String? = nil, folder: String? = nil, repository: String? = nil) {
        self.name = name
        self.command = command
        self.icon = icon
        self.folder = folder
        self.repository = repository
    }

    private enum CodingKeys: String, CodingKey { case name, command, icon }

    /// The icon to show: the file's, or one that fits the name.
    public var symbol: String {
        if let icon, !icon.isEmpty { return icon }
        switch name.lowercased() {
        case "test", "tests": return "checkmark.diamond"
        case "lint", "check": return "wand.and.stars"
        case "run", "dev", "start", "serve": return "play"
        case "build": return "hammer"
        case "format", "fmt": return "text.alignleft"
        case "setup": return "shippingbox"
        default: return "terminal"
        }
    }

    /// Whether it is likely to keep running until stopped, like a dev server.
    /// Such runs get no timeout.
    public var isLongRunning: Bool {
        ["run", "dev", "start", "serve", "watch"].contains(name.lowercased())
    }
}

/// A project's `openconvoy.json` (`meshvy.json` before the rename): the commands that set up a new worktree, and
/// the buttons each thread shows.
///
/// ```json
/// {
///   "setup": ["npm ci", "cp \"$OPENCONVOY_REPOSITORY/.env\" .env"],
///   "test": "npm test",
///   "lint": "npm run lint",
///   "run": "npm run dev",
///   "actions": [{ "name": "Storybook", "command": "npm run storybook", "icon": "book" }]
/// }
/// ```
///
/// `setup` may be one string or a list. `test`, `lint`, `build` and `run`
/// are shorthands for actions of those names, listed first.
public struct ProjectActions: Hashable, Sendable {
    public static let fileName = "openconvoy.json"
    /// The name from before the app was called OpenConvoy, still read when a
    /// folder has no openconvoy.json.
    public static let legacyFileName = "meshvy.json"

    /// The folder's actions file: openconvoy.json, or a meshvy.json left from
    /// before the rename. openconvoy.json when it has neither, for a new one.
    public static func path(in folder: String) -> String {
        let current = (folder as NSString).appendingPathComponent(fileName)
        let legacy = (folder as NSString).appendingPathComponent(legacyFileName)
        if !FileManager.default.fileExists(atPath: current), FileManager.default.fileExists(atPath: legacy) {
            return legacy
        }
        return current
    }

    public var setup: [String]
    public var actions: [ProjectAction]

    public init(setup: [String] = [], actions: [ProjectAction] = []) {
        self.setup = setup
        self.actions = actions
    }

    public var isEmpty: Bool { setup.isEmpty && actions.isEmpty }

    /// The shorthand keys, in the order their buttons appear.
    static let shorthands: [(key: String, name: String)] = [
        ("test", "Test"), ("lint", "Lint"), ("build", "Build"), ("run", "Run"),
    ]

    /// Reads an `openconvoy.json`. Throws with a message the person can act on.
    public static func parse(_ data: Data) throws -> ProjectActions {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ToolInputError("\(fileName) isn't valid JSON.")
        }
        guard let root = object as? [String: Any] else {
            throw ToolInputError("\(fileName) must hold one JSON object.")
        }
        var result = ProjectActions()
        switch root["setup"] {
        case let line as String: result.setup = [line]
        case let lines as [Any]:
            result.setup = try lines.map {
                guard let line = $0 as? String else { throw ToolInputError("\(fileName): setup must be a string or a list of strings.") }
                return line
            }
        case nil: break
        default: throw ToolInputError("\(fileName): setup must be a string or a list of strings.")
        }
        result.setup = result.setup.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        for (key, name) in shorthands {
            guard let value = root[key] else { continue }
            guard let command = value as? String else { throw ToolInputError("\(fileName): \(key) must be a command string.") }
            if !command.trimmingCharacters(in: .whitespaces).isEmpty {
                result.actions.append(ProjectAction(name: name, command: command))
            }
        }
        if let list = root["actions"] {
            guard let entries = list as? [[String: Any]] else {
                throw ToolInputError("\(fileName): actions must be a list of objects with a name and a command.")
            }
            for entry in entries {
                guard let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
                      let command = entry["command"] as? String, !command.trimmingCharacters(in: .whitespaces).isEmpty else {
                    throw ToolInputError("\(fileName): each action needs a name and a command.")
                }
                // A later entry of the same name replaces a shorthand.
                result.actions.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                result.actions.append(ProjectAction(name: name, command: command, icon: entry["icon"] as? String))
            }
        }
        return result
    }

    /// The actions file of one folder, with each action pointed at it.
    /// Nil when the folder has none.
    public static func load(in folder: String, repository: String? = nil) throws -> ProjectActions? {
        let path = path(in: folder)
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        var actions = try parse(data)
        actions.actions = actions.actions.map {
            var action = $0
            action.folder = folder
            action.repository = repository
            return action
        }
        return actions
    }

    /// Every actions file a thread's folder holds: its own, or, for a thread
    /// with several repositories, each repository's.
    public static func sources(in folder: String) -> [Source] {
        if let single = Source(folder: folder, repository: nil) { return [single] }
        let files = FileManager.default
        let names = ((try? files.contentsOfDirectory(atPath: folder)) ?? []).sorted()
        return names.compactMap { name in
            let path = (folder as NSString).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard !name.hasPrefix("."), files.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return Source(folder: path, repository: name)
        }
    }

    /// One folder's actions file, or the error that kept it from being read.
    public struct Source: Hashable, Sendable {
        public var folder: String
        public var repository: String?
        public var result: Swift.Result<ProjectActions, ActionsFileError>

        init?(folder: String, repository: String?) {
            self.folder = folder
            self.repository = repository
            do {
                guard let actions = try ProjectActions.load(in: folder, repository: repository) else { return nil }
                result = .success(actions)
            } catch {
                result = .failure(ActionsFileError(message: ProjectEngine.message(error)))
            }
        }

        public var actions: ProjectActions? { try? result.get() }
        public var error: String? {
            if case let .failure(error) = result { return error.message }
            return nil
        }
    }

    /// A starter file for a folder, guessed from what it holds, for the
    /// person to edit. Empty keys are left out.
    public static func suggested(for folder: String) -> String {
        let files = FileManager.default
        func has(_ name: String) -> Bool { files.fileExists(atPath: (folder as NSString).appendingPathComponent(name)) }

        var setup: [String] = []
        var shorthand: [(String, String)] = []
        if has("package.json") {
            let manager = has("pnpm-lock.yaml") ? "pnpm" : has("yarn.lock") ? "yarn" : has("bun.lockb") || has("bun.lock") ? "bun" : "npm"
            setup.append(manager == "npm" ? (has("package-lock.json") ? "npm ci" : "npm install") : "\(manager) install")
            let scripts = (try? JSONSerialization.jsonObject(with: files.contents(atPath: (folder as NSString).appendingPathComponent("package.json")) ?? Data()))
                .flatMap { ($0 as? [String: Any])?["scripts"] as? [String: Any] } ?? [:]
            let run = manager == "npm" ? "npm run" : manager
            if scripts["test"] != nil { shorthand.append(("test", manager == "npm" ? "npm test" : "\(manager) test")) }
            if scripts["lint"] != nil { shorthand.append(("lint", "\(run) lint")) }
            if scripts["build"] != nil { shorthand.append(("build", "\(run) build")) }
            if scripts["dev"] != nil { shorthand.append(("run", "\(run) dev")) }
            else if scripts["start"] != nil { shorthand.append(("run", manager == "npm" ? "npm start" : "\(manager) start")) }
        } else if has("Package.swift") {
            setup.append("swift package resolve")
            shorthand += [("test", "swift test"), ("build", "swift build"), ("run", "swift run")]
        } else if has("Cargo.toml") {
            shorthand += [("test", "cargo test"), ("lint", "cargo clippy"), ("build", "cargo build"), ("run", "cargo run")]
        } else if has("go.mod") {
            setup.append("go mod download")
            shorthand += [("test", "go test ./..."), ("lint", "go vet ./..."), ("build", "go build ./...")]
        } else if has("pyproject.toml") {
            setup.append(has("uv.lock") ? "uv sync" : "python3 -m pip install -e .")
            shorthand += [("test", has("uv.lock") ? "uv run pytest" : "pytest")]
        } else if has("Makefile") {
            shorthand += [("test", "make test"), ("build", "make")]
        }
        if has(".env") { setup.append("cp \"$OPENCONVOY_REPOSITORY/.env\" .env") }

        var lines: [String] = []
        func quoted(_ text: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data()
            let array = String(decoding: data, as: UTF8.self)
            return String(array.dropFirst().dropLast())
        }
        if !setup.isEmpty { lines.append("  \"setup\": [" + setup.map(quoted).joined(separator: ", ") + "]") }
        for (key, command) in shorthand { lines.append("  \"\(key)\": \(quoted(command))") }
        if lines.isEmpty { lines = ["  \"setup\": []", "  \"test\": \"\""] }
        return "{\n" + lines.joined(separator: ",\n") + "\n}\n"
    }
}

public struct ActionsFileError: Error, Hashable, Sendable {
    public var message: String
}
