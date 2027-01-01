import Foundation
import ProcessKit

/// The tools every coordinator and thread uses to reach the person and each
/// other, whatever model runs it. They mirror the tools Claude has inside a
/// Claude project. API runtimes call them directly; CLI runtimes reach them
/// through `OpenConvoy mcp`.
public enum ProjectTools {
    public enum Role: Sendable {
        case coordinator, thread
        /// A thread another thread started with `delegate`: a thread's tools
        /// less the ones its parent keeps.
        case delegate
    }

    /// Thread tools a delegate doesn't get: the delegating thread owns the
    /// branch and its pull requests, and delegates don't delegate further.
    public static let notForDelegates: Set<String> = [
        "delegate", "message_thread", "open_pull_request", "pull_request_status", "merge_pull_request",
    ]

    public static func specs(for role: Role) -> [ToolSpec] {
        if role == .delegate {
            return specs(for: .thread).filter { !notForDelegates.contains($0.name) }
        }
        var specs: [ToolSpec] = [
            ToolSpec(
                name: "post_message",
                description: "Say something to the person. This is the only way they see you. Lead with the result or the ask.",
                inputSchema: Schema.object([
                    "text": Schema.string("The message, in Markdown."),
                    "update_type": Schema.string(
                        "progress while work goes on; result when it finished or failed; ready when it only waits for the person's go-ahead; needs_you when you can't go on without them.",
                        enum: UpdateType.allCases.map(\.rawValue)),
                ], required: ["text", "update_type"])
            ),
            ToolSpec(
                name: "request_decision",
                description: "Put one multiple-choice question to the person, with 2 to 4 options and one recommended. Use it when a choice changes their goal or can't be undone. Keep working on the recommended option meanwhile unless it can't be undone.",
                inputSchema: Schema.object([
                    "question": Schema.string("The question, about twelve words."),
                    "options": Schema.array("2 to 4 options.", items: Schema.object([
                        "label": Schema.string("Short option name."),
                        "consequence": Schema.string("One sentence on what happens if chosen."),
                    ], required: ["label", "consequence"])),
                    "recommended": Schema.integer("Index of the recommended option, from 0."),
                    "reason": Schema.string("Why you recommend it, one sentence."),
                ], required: ["question", "options", "recommended"])
            ),
            ToolSpec(
                name: "no_reply_needed",
                description: "End a turn that needs no message, such as a note that changes nothing.",
                inputSchema: Schema.object([:])
            ),
            ToolSpec(
                name: "memory_list",
                description: "List the project's memory files.",
                inputSchema: Schema.object([:])
            ),
            ToolSpec(
                name: "memory_read",
                description: "Read a project memory file. The answer ends with the file's version; pass it to memory_write as if_version so an edit made meanwhile by another thread isn't overwritten.",
                inputSchema: Schema.object(["path": Schema.string("File name, such as decisions.md.")], required: ["path"])
            ),
            ToolSpec(
                name: "memory_write",
                description: "Create or replace a project memory file. Save facts a later thread would otherwise have to ask the person again. One file per subject; keep MEMORY.md an index of one-line pointers.",
                inputSchema: Schema.object([
                    "path": Schema.string("File name, such as decisions.md."),
                    "content": Schema.string("The whole file."),
                    "if_version": Schema.string("The version memory_read gave, when you are changing a file you read. Left out, the file is replaced whatever it holds now."),
                ], required: ["path", "content"])
            ),
            ToolSpec(
                name: "list_threads",
                description: "List the project's threads with their id, title, state and model.",
                inputSchema: Schema.object([:])
            ),
            ToolSpec(
                name: "read_issue",
                description: "Read a Linear or Jira issue: its title, status, assignee, labels and description. Works when the person connected the tracker in Settings.",
                inputSchema: Schema.object([
                    "issue": Schema.string("The issue's link or key, such as ENG-123 or https://linear.app/acme/issue/ENG-123."),
                ], required: ["issue"])
            ),
            ToolSpec(
                name: "read_thread",
                description: "Read the latest messages of a thread.",
                inputSchema: Schema.object([
                    "thread_id": Schema.string("The thread's id."),
                    "limit": Schema.integer("How many messages, newest last. Default 20."),
                ], required: ["thread_id"])
            ),
        ]

        switch role {
        case .coordinator:
            specs += [
                ToolSpec(
                    name: "start_thread",
                    description: "Start a thread for one piece of work. It runs in parallel in its own folder and reports back to you.",
                    inputSchema: Schema.object([
                        "title": Schema.string("Three to six words, leading with the verb of the goal, such as Fix Safari export button."),
                        "task": Schema.string("A complete brief: the goal, what you already know, where to look, and what done looks like. The thread sees nothing else of this chat."),
                        "model": Schema.string("Optional model for this thread, as a spec from the allowed list in your brief, such as codex:gpt-6.2-sol. Leave out to use the project default."),
                        "issue": Schema.string("Optional Linear or Jira issue the thread works on, by key or link. OpenConvoy adds the issue's text to the brief and links the thread to it."),
                        "plan_first": Schema.boolean("Start the thread in plan mode: it explores, posts a plan for the person to approve, and changes nothing until they do. Leave out to follow the project setting; set true when the person asks to see a plan first or the change is large or risky."),
                    ], required: ["title", "task"])
                ),
                ToolSpec(
                    name: "list_issues",
                    description: "List open Linear or Jira issues: those assigned to the person, or those matching a query. Says which already have a thread.",
                    inputSchema: Schema.object([
                        "tracker": Schema.string("Only this tracker. Default: every connected one.", enum: IssueSource.allCases.map(\.rawValue)),
                        "query": Schema.string("Words to look for in the title (Linear) or text (Jira). Leave out for the person's own open issues."),
                        "limit": Schema.integer("How many per tracker, at most 50. Default 20."),
                    ])
                ),
                ToolSpec(
                    name: "message_thread",
                    description: "Send a follow-up or answer to a thread. A resolved thread is reopened. To move the thread to another model as well, for example when the person asks for it, give model: a model that can't pick up the old one's context gets OpenConvoy's handoff summary of the thread.",
                    inputSchema: Schema.object([
                        "thread_id": Schema.string("The thread's id."),
                        "text": Schema.string("The message."),
                        "model": Schema.string("Optional: move the thread to this model before it reads the message, as a spec such as claude-code:claude-sonnet-5-6."),
                    ], required: ["thread_id", "text"])
                ),
                ToolSpec(
                    name: "list_projects",
                    description: "List the person's other OpenConvoy projects you can message. Works only when this project's settings let projects message each other.",
                    inputSchema: Schema.object([:])
                ),
                ToolSpec(
                    name: "message_project",
                    description: "Send a note to another project's coordinator, for example to hand over work or ask about something it owns. It arrives there as a relay, never as the person's approval.",
                    inputSchema: Schema.object([
                        "project_id": Schema.string("The project's id, from list_projects."),
                        "text": Schema.string("The message, complete enough to act on without this chat."),
                    ], required: ["project_id", "text"])
                ),
            ] + scheduleSpecs
        case .thread, .delegate:
            specs += [
                ToolSpec(
                    name: "update_checklist",
                    description: "Show your progress as a checklist. Each call replaces it. A short header, a blank line, then one step per line starting with ✓ (done), ✱ (in progress) or ○ (not started).",
                    inputSchema: Schema.object(["text": Schema.string("The whole checklist.")], required: ["text"])
                ),
                ToolSpec(
                    name: "submit_plan",
                    description: "Put your plan in front of the person as a card with Approve and Change. In plan mode this is the only way to start changing things: OpenConvoy turns plan mode off when they approve, and the answer arrives as a new turn. Outside plan mode you may still use it before a large or risky change.",
                    inputSchema: Schema.object([
                        "plan": Schema.string("The plan in Markdown: what you found, the steps you will take, the files you will change, and how you will check it works. Short headings and lists."),
                        "summary": Schema.string("One line for the card's title, such as Add retry to the upload client."),
                    ], required: ["plan"])
                ),
                ToolSpec(
                    name: "rename_thread",
                    description: "Set this thread's title: three to six words, leading with the verb of the goal.",
                    inputSchema: Schema.object(["title": Schema.string("The new title.")], required: ["title"])
                ),
                ToolSpec(
                    name: "resolve_thread",
                    description: "Mark this thread resolved once nothing is left for you or the person to do, or reopen it.",
                    inputSchema: Schema.object(["resolved": Schema.boolean("true resolves, false reopens.")], required: ["resolved"])
                ),
                ToolSpec(
                    name: "open_pull_request",
                    description: "Push your branch and open a pull request for it (a merge request when the repository is on GitLab), once the work is committed and ready for review. OpenConvoy shows it on your thread with its checks. If one is already open for your branch, the push updates it. Never force-pushes.",
                    inputSchema: Schema.object([
                        "title": Schema.string("The pull request's title, such as fix: login works again after a token refresh."),
                        "body": Schema.string("What changed and why, and how it was tested, in Markdown. Follow the repository's PR template if it has one."),
                        "base": Schema.string("Branch to merge into. Default: the repository's default branch."),
                        "draft": Schema.boolean("Open it as a draft."),
                        "repository": Schema.string("When your folder holds several repositories: the one to push, by folder name."),
                    ], required: ["title", "body"])
                ),
                ToolSpec(
                    name: "pull_request_status",
                    description: "Read the state and CI checks of the pull requests you opened again.",
                    inputSchema: Schema.object([:])
                ),
                ToolSpec(
                    name: "merge_pull_request",
                    description: "Ask the person to merge one of your pull requests. OpenConvoy puts a Merge card in front of them and merges only if they pick it; you hear the outcome as a new turn. Use it when they asked you to merge, or once the work is done and checks pass.",
                    inputSchema: Schema.object([
                        "number": Schema.integer("The pull request's number. Optional when you have only one open."),
                        "method": Schema.string("How to merge. Default squash.", enum: MergeMethod.allCases.map(\.rawValue)),
                        "reason": Schema.string("One line for the card, such as the state of the checks."),
                    ])
                ),
                ToolSpec(
                    name: "delegate",
                    description: "Hand a self-contained sub-task to another model, such as a cheaper one for mechanical work or a different lab's for a second opinion. It runs as a delegate thread in your folder, which the person can watch, and reports back to you, not the coordinator: its result arrives as a relay in a later turn. Delegates can't commit for you, open pull requests or delegate further. Avoid editing the files it is changing until it reports.",
                    inputSchema: Schema.object([
                        "task": Schema.string("A complete brief: the goal, the files involved, what to leave alone, and what to report back. The delegate sees nothing else of your thread."),
                        "model": Schema.string("The model to run it on, as a spec from the list in your brief. Leave out to use the project's thread model."),
                        "title": Schema.string("Three to six words, leading with the verb, such as Write tests for the parser."),
                    ], required: ["task"])
                ),
                ToolSpec(
                    name: "message_thread",
                    description: "Send a follow-up or answer to one of your delegates.",
                    inputSchema: Schema.object([
                        "thread_id": Schema.string("The delegate's id."),
                        "text": Schema.string("The message."),
                    ], required: ["thread_id", "text"])
                ),
                ToolSpec(
                    name: "message_coordinator",
                    description: "Message the coordinator, for example to ask for a separate thread. The person does not see it. A delegate's message goes to the thread that delegated to it.",
                    inputSchema: Schema.object(["text": Schema.string("The message.")], required: ["text"])
                ),
            ]
        }
        return specs
    }

    /// The coordinator's tools for scheduled tasks.
    static let scheduleSpecs: [ToolSpec] = [
        ToolSpec(
            name: "schedule_task",
            description: "Set up a task that wakes you on a schedule, such as \"every weekday at 9:00, triage new GitHub issues\". Each run arrives as a <scheduled-task> wake with the prompt. Use it when the person asks for something recurring or for later. Runs happen while OpenConvoy is open; a missed run happens once when it next is.",
            inputSchema: Schema.object([
                "title": Schema.string("Three to six words, such as Triage new issues."),
                "prompt": Schema.string("What to do on each run, complete enough to act on with nothing else: what to check, where, and what to report or start."),
                "frequency": Schema.string("How often.", enum: Schedule.Frequency.allCases.map(\.rawValue)),
                "time": Schema.string("24-hour local time, such as 09:00. For hourly, the minute past the hour, such as :15. Default 09:00."),
                "weekday": Schema.string("For weekly: the day, such as monday."),
                "date": Schema.string("For once: local date and time, such as 2026-12-30 09:00."),
            ], required: ["title", "prompt", "frequency"])
        ),
        ToolSpec(
            name: "list_scheduled_tasks",
            description: "List the project's scheduled tasks with their id, schedule, next run and prompt.",
            inputSchema: Schema.object([:])
        ),
        ToolSpec(
            name: "change_scheduled_task",
            description: "Pause, resume or delete a scheduled task. To change what or when it runs, delete it and schedule a new one.",
            inputSchema: Schema.object([
                "task_id": Schema.string("The task's id, from list_scheduled_tasks."),
                "action": Schema.string("What to do.", enum: ["pause", "resume", "delete"]),
            ], required: ["task_id", "action"])
        ),
    ]

    /// Tools that end the turn's obligation to answer the person.
    static let replies: Set<String> = ["post_message", "request_decision", "no_reply_needed"]
}

/// The project's memory: Markdown files in one folder, with `MEMORY.md` as
/// the index every turn is shown.
public struct MemoryStore: Sendable {
    public var folder: String

    public init(folder: String) {
        self.folder = folder
    }

    public static let index = "MEMORY.md"

    func url(_ name: String) throws -> URL {
        let clean = (name as NSString).lastPathComponent
        guard !clean.isEmpty, clean != ".", clean != "..", clean == name else {
            throw ToolInputError("Memory files are plain names, such as decisions.md.")
        }
        return URL(fileURLWithPath: folder).appendingPathComponent(clean)
    }

    public func list() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    public func read(_ name: String) throws -> String {
        guard let data = FileManager.default.contents(atPath: try url(name).path) else {
            throw ToolInputError("No memory file \(name).")
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Writes a file whole. Atomic, so a crash or a reader at the same time
    /// never sees half a file. With `ifVersion`, refuses when the file
    /// changed since it was read, so one thread can't silently overwrite
    /// another's edit.
    public func write(_ name: String, _ content: String, ifVersion: String? = nil) throws {
        let url = try url(name)
        guard content.utf8.count <= 16_384 else { throw ToolInputError("Keep a memory file under 16 KB.") }
        if let ifVersion {
            let current = FileManager.default.contents(atPath: url.path).map { String(decoding: $0, as: UTF8.self) }
            let now = current.map { Self.version(of: $0) } ?? Self.noFile
            if now != ifVersion {
                throw ToolInputError(current.map {
                    "\(name) changed since you read it (version \(now) now). Merge your change into this and write it again with if_version \(now):\n\n\($0)"
                } ?? "\(name) was deleted since you read it. Write it again without if_version to create it.")
            }
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url, options: .atomic)
    }

    /// A short fingerprint of a file's text, for `write(_:_:ifVersion:)`.
    /// FNV-1a: stable across launches and platforms, unlike `hashValue`.
    public static func version(of text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(String(hash, radix: 16).suffix(12))
    }

    /// The version of a file that doesn't exist, so a thread can create a
    /// file only if no other thread did first.
    public static let noFile = "none"

    /// Records the folder as it is now in its own git history, so any
    /// earlier version of a memory file can be got back and who changed
    /// what is kept. Does nothing where git isn't installed; a failure
    /// never stops the write it follows.
    public func recordHistory(_ message: String) async {
        // One at a time across the app: two git commands in one folder at
        // once trip over its index lock.
        let folder = folder
        await MemoryHistoryLine.shared.run { await Self.commit(folder: folder, message: message) }
    }

    private static func commit(folder: String, message: String) async {
        let git = Shell.gitPath
        guard FileManager.default.isExecutableFile(atPath: git),
              FileManager.default.fileExists(atPath: folder) else { return }
        if !FileManager.default.fileExists(atPath: (folder as NSString).appendingPathComponent(".git")) {
            guard await Shell.runAsync(git, ["init", "-q"], cwd: folder, timeout: 15).ok else { return }
        }
        _ = await Shell.runAsync(git, ["add", "-A"], cwd: folder, timeout: 15)
        _ = await Shell.runAsync(git, [
            "-c", "user.name=OpenConvoy", "-c", "user.email=memory@openconvoy.invalid", "-c", "commit.gpgsign=false",
            "commit", "-q", "--no-verify", "-m", message,
        ], cwd: folder, timeout: 15)
    }

    /// The index, if there is one.
    public var indexText: String? { try? read(Self.index) }

    public func delete(_ name: String) throws {
        try FileManager.default.removeItem(at: try url(name))
    }

    /// One memory file as the settings list shows it.
    public struct Entry: Hashable, Sendable, Identifiable {
        public var name: String
        /// Its front matter's description, else its first line of text.
        public var summary: String
        public var modified: Date?
        public var bytes: Int
        public var id: String { name }
    }

    /// Every file with its summary, the index first.
    public func entries() -> [Entry] {
        list().map { name in
            let path = (try? url(name).path) ?? ""
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let text = (try? read(name)) ?? ""
            return Entry(
                name: name,
                summary: Self.summary(of: text),
                modified: attributes?[.modificationDate] as? Date,
                bytes: (attributes?[.size] as? NSNumber)?.intValue ?? text.utf8.count
            )
        }
        .sorted { ($0.name == Self.index ? 0 : 1, $0.name) < ($1.name == Self.index ? 0 : 1, $1.name) }
    }

    /// The `description:` of YAML front matter, else the first line that
    /// isn't front matter or blank.
    public static func summary(of text: String) -> String {
        var lines = text.components(separatedBy: .newlines)[...]
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            lines = lines.dropFirst()
            while let line = lines.first, line.trimmingCharacters(in: .whitespaces) != "---" {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("description:") {
                    return String(trimmed.dropFirst("description:".count)).trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                }
                lines = lines.dropFirst()
            }
            lines = lines.dropFirst()
        }
        return lines.lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .map { String($0.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces) } ?? ""
    }
}

/// Runs memory history commits one after another, in the order asked.
actor MemoryHistoryLine {
    static let shared = MemoryHistoryLine()
    private var last: Task<Void, Never>?

    func run(_ work: @escaping @Sendable () async -> Void) async {
        let previous = last
        let next = Task {
            await previous?.value
            await work()
        }
        last = next
        await next.value
    }
}
