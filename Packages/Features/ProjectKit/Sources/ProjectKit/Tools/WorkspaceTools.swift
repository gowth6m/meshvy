import Foundation
import ProcessKit

/// File and shell tools for API threads, confined to one folder. CLI runtimes
/// bring their own and never see these.
public struct WorkspaceTools: Sendable {
    public var root: String
    public var allowCommands: Bool
    /// Folders outside the root that may be read but never written, such as
    /// where the person's attachments are kept.
    public var readable: [String]

    public init(root: String, allowCommands: Bool, readable: [String] = []) {
        self.root = (root as NSString).standardizingPath
        self.allowCommands = allowCommands
        self.readable = readable.map { ($0 as NSString).standardizingPath }
    }

    public static let names: Set<String> = ["read_file", "write_file", "edit_file", "list_files", "search", "run_command"]

    public func specs() -> [ToolSpec] {
        var specs = [
            ToolSpec(
                name: "read_file",
                description: "Read a text file in your folder. Lines are numbered. Use offset and limit for long files.",
                inputSchema: Schema.object([
                    "path": Schema.string("Path relative to your folder."),
                    "offset": Schema.integer("First line to read, from 1."),
                    "limit": Schema.integer("Most lines to read. Default 2000."),
                ], required: ["path"])
            ),
            ToolSpec(
                name: "write_file",
                description: "Create or overwrite a file in your folder with the full content given.",
                inputSchema: Schema.object([
                    "path": Schema.string("Path relative to your folder."),
                    "content": Schema.string("The whole file."),
                ], required: ["path", "content"])
            ),
            ToolSpec(
                name: "edit_file",
                description: "Replace exact text in a file. old_text must appear exactly once unless replace_all is true.",
                inputSchema: Schema.object([
                    "path": Schema.string("Path relative to your folder."),
                    "old_text": Schema.string("Text to replace, exactly as in the file."),
                    "new_text": Schema.string("Replacement text."),
                    "replace_all": Schema.boolean("Replace every occurrence."),
                ], required: ["path", "old_text", "new_text"])
            ),
            ToolSpec(
                name: "list_files",
                description: "List files under a folder, skipping .git, node_modules and build output.",
                inputSchema: Schema.object([
                    "path": Schema.string("Folder relative to your folder. Default: your folder."),
                ])
            ),
            ToolSpec(
                name: "search",
                description: "Search file contents with a regular expression. Returns path:line: text.",
                inputSchema: Schema.object([
                    "pattern": Schema.string("Extended regular expression."),
                    "path": Schema.string("Folder or file to search. Default: your folder."),
                ], required: ["pattern"])
            ),
        ]
        if allowCommands {
            specs.append(ToolSpec(
                name: "run_command",
                description: "Run a shell command in your folder with /bin/sh. Use it to build, test, and run git.",
                inputSchema: Schema.object([
                    "command": Schema.string("The command line."),
                    "timeout_seconds": Schema.integer("Default 120, at most 600."),
                ], required: ["command"])
            ))
        }
        return specs
    }

    public func execute(_ name: String, _ input: JSONValue) async -> ToolOutput {
        do {
            switch name {
            case "read_file": return try read(input)
            case "write_file": return try write(input)
            case "edit_file": return try edit(input)
            case "list_files": return try list(input)
            case "search": return try await search(input)
            case "run_command": return try await run(input)
            default: return .error("Unknown tool \(name).")
            }
        } catch let error as ToolInputError {
            return .error(error.message)
        } catch {
            return .error(String(describing: error))
        }
    }

    // MARK: Paths

    /// Resolves a path inside the root, refusing anything that escapes it.
    /// A read may also reach the `readable` folders.
    func resolve(_ path: String?, reading: Bool = false) throws -> String {
        let relative = path?.isEmpty == false ? path! : "."
        let joined = relative.hasPrefix("/") ? relative : (root as NSString).appendingPathComponent(relative)
        let resolved = (joined as NSString).standardizingPath
        let roots = reading ? [root] + readable : [root]
        guard roots.contains(where: { resolved == $0 || resolved.hasPrefix($0 + "/") }) else {
            throw ToolInputError("\(relative) is outside your folder.")
        }
        return resolved
    }

    private func relative(_ path: String) -> String {
        if path == root { return "." }
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }

    // MARK: Tools

    private func read(_ input: JSONValue) throws -> ToolOutput {
        let path = try resolve(try input.required("path"), reading: true)
        guard let data = FileManager.default.contents(atPath: path) else {
            throw ToolInputError("No file at \(relative(path)).")
        }
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        let offset = max(1, input["offset"]?.int ?? 1)
        let limit = max(1, input["limit"]?.int ?? 2000)
        guard offset <= lines.count else { return ToolOutput("(file has \(lines.count) lines)") }
        let slice = lines[(offset - 1)..<min(lines.count, offset - 1 + limit)]
        var out = slice.enumerated().map { "\(offset + $0.offset)\t\($0.element)" }.joined(separator: "\n")
        if offset - 1 + limit < lines.count { out += "\n(\(lines.count - (offset - 1 + limit)) more lines)" }
        return ToolOutput(out)
    }

    private func write(_ input: JSONValue) throws -> ToolOutput {
        let path = try resolve(try input.required("path"))
        let content: String = try input.required("content")
        try FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: URL(fileURLWithPath: path))
        return ToolOutput("Wrote \(relative(path)).")
    }

    private func edit(_ input: JSONValue) throws -> ToolOutput {
        let path = try resolve(try input.required("path"))
        let old: String = try input.required("old_text")
        let new: String = try input.required("new_text")
        guard let data = FileManager.default.contents(atPath: path) else {
            throw ToolInputError("No file at \(relative(path)).")
        }
        let text = String(decoding: data, as: UTF8.self)
        let count = text.components(separatedBy: old).count - 1
        guard !old.isEmpty, count > 0 else { throw ToolInputError("old_text is not in \(relative(path)).") }
        let all = input["replace_all"]?.bool ?? false
        guard count == 1 || all else {
            throw ToolInputError("old_text appears \(count) times in \(relative(path)). Add context or set replace_all.")
        }
        let updated: String
        if all {
            updated = text.replacingOccurrences(of: old, with: new)
        } else {
            let range = text.range(of: old)!
            updated = text.replacingCharacters(in: range, with: new)
        }
        try Data(updated.utf8).write(to: URL(fileURLWithPath: path))
        return ToolOutput("Edited \(relative(path)) (\(all ? count : 1) change\(all && count > 1 ? "s" : "")).")
    }

    static let skipped: Set<String> = [".git", "node_modules", ".build", "build", "DerivedData", ".venv", "dist"]

    private func list(_ input: JSONValue) throws -> ToolOutput {
        let base = try resolve(input["path"]?.string, reading: true)
        guard let enumerator = FileManager.default.enumerator(atPath: base) else {
            throw ToolInputError("No folder at \(relative(base)).")
        }
        var out: [String] = []
        while let item = enumerator.nextObject() as? String {
            let name = (item as NSString).lastPathComponent
            if Self.skipped.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            out.append(item)
            if out.count >= 1000 {
                out.append("(stopped at 1000 entries; list a subfolder)")
                break
            }
        }
        return ToolOutput(out.sorted().joined(separator: "\n"))
    }

    private func search(_ input: JSONValue) async throws -> ToolOutput {
        let pattern: String = try input.required("pattern")
        let base = try resolve(input["path"]?.string)
        let excludes = Self.skipped.map { "--exclude-dir=\($0)" }
        let root = self.root
        let result = await Shell.runAsync("/usr/bin/env", ["grep", "-rnIE", "--max-count=50"] + excludes + ["-e", pattern, base], cwd: root, timeout: 30)
        if result.status == 1 { return ToolOutput("No matches.") }
        guard result.status == 0 else { return .error(result.stderr.isEmpty ? "grep failed" : result.stderr) }
        let lines = result.lines.map { $0.hasPrefix(root + "/") ? String($0.dropFirst(root.count + 1)) : $0 }
        let shown = lines.prefix(300)
        var out = shown.joined(separator: "\n")
        if lines.count > shown.count { out += "\n(\(lines.count - shown.count) more matches)" }
        return ToolOutput(out)
    }

    private func run(_ input: JSONValue) async throws -> ToolOutput {
        guard allowCommands else { throw ToolInputError("Commands are turned off for this project.") }
        let command: String = try input.required("command")
        let timeout = TimeInterval(min(600, max(1, input["timeout_seconds"]?.int ?? 120)))
        let result = await Shell.runAsync("/bin/sh", ["-c", command], cwd: root, timeout: timeout)
        var out = ""
        if !result.stdout.isEmpty { out += Self.clip(result.stdout) }
        if !result.stderr.isEmpty { out += (out.isEmpty ? "" : "\n") + "stderr:\n" + Self.clip(result.stderr) }
        if result.timedOut { out += "\n(timed out after \(Int(timeout))s)" }
        out += "\n(exit \(result.status))"
        return ToolOutput(out.trimmingCharacters(in: .newlines), isError: !result.ok)
    }

    /// Keeps the start and end of long output, where the useful parts are.
    static func clip(_ text: String, limit: Int = 30_000) -> String {
        guard text.count > limit else { return text }
        let half = limit / 2
        return String(text.prefix(half)) + "\n… (\(text.count - limit) characters cut) …\n" + String(text.suffix(half))
    }
}

struct ToolInputError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension JSONValue {
    /// A required string argument.
    func required(_ key: String) throws -> String {
        guard let value = self[key]?.string else { throw ToolInputError("Missing \(key).") }
        return value
    }
}
