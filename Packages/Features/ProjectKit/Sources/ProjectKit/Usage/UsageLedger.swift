import Foundation

/// One subscription limit window as a lab's CLI last reported it, such as
/// Claude's five-hour and weekly windows or Codex's primary and secondary.
public struct LimitWindow: Codable, Hashable, Sendable {
    /// The lab's own name for the window: `five_hour`, `seven_day`,
    /// `seven_day_opus`, `primary`...
    public var kind: String
    /// How much of the window is used, 0 to 1, when the CLI says.
    public var utilization: Double?
    public var resetsAt: Date?
    /// `allowed`, `allowed_warning` or `rejected`, when the CLI says.
    public var status: String?

    public init(kind: String, utilization: Double? = nil, resetsAt: Date? = nil, status: String? = nil) {
        self.kind = kind
        self.utilization = utilization
        self.resetsAt = resetsAt
        self.status = status
    }

    public var isRejected: Bool { status == "rejected" }

    /// "5-hour", "Weekly", "Weekly (Opus)".
    public var label: String {
        switch kind {
        case "five_hour": return "5-hour"
        case "seven_day": return "Weekly"
        case "seven_day_opus": return "Weekly (Opus)"
        case "seven_day_sonnet": return "Weekly (Sonnet)"
        case "overage": return "Extra usage"
        case "primary": return "Short window"
        case "secondary": return "Weekly"
        default:
            return kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Claude Code's `rate_limit_event`:
    /// `{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning",
    /// "resetsAt":1767225600000,"rateLimitType":"five_hour","utilization":0.82}}`.
    /// `resetsAt` is in milliseconds; seconds are accepted too.
    public static func claude(_ info: JSONValue?) -> LimitWindow? {
        guard let info, let kind = info["rateLimitType"]?.string ?? info["rate_limit_type"]?.string else { return nil }
        let reset = (info["resetsAt"] ?? info["resets_at"])?.double.map(epoch)
        return LimitWindow(kind: kind, utilization: info["utilization"]?.double.map(clamp),
                           resetsAt: reset, status: info["status"]?.string)
    }

    /// Codex's rate limit snapshot, where one appears in its events:
    /// `{"primary":{"used_percent":42,"window_minutes":300,"resets_at":1767225600},"secondary":{...}}`.
    public static func codex(_ snapshot: JSONValue?, now: Date = Date()) -> [LimitWindow] {
        guard let snapshot else { return [] }
        return ["primary", "secondary"].compactMap { slot in
            guard let window = snapshot[slot], window.object != nil else { return nil }
            let minutes = (window["window_minutes"] ?? window["window_duration_mins"] ?? window["windowDurationMins"])?.int
            let kind: String
            switch minutes {
            case 300?: kind = "five_hour"
            case 10080?: kind = "seven_day"
            default: kind = slot
            }
            var reset = (window["resets_at"] ?? window["resetsAt"])?.double.map(epoch)
            if reset == nil, let seconds = window["resets_in_seconds"]?.double { reset = now.addingTimeInterval(seconds) }
            let used = (window["used_percent"] ?? window["usedPercent"])?.double.map { clamp($0 / 100) }
            return LimitWindow(kind: kind, utilization: used, resetsAt: reset)
        }
    }

    private static func epoch(_ value: Double) -> Date {
        Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }

    private static func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }
}

/// One line of the usage ledger: a turn's tokens, a limit report, or a
/// turn stopped by a limit.
public struct UsageEntry: Codable, Hashable, Sendable {
    public var at: Date
    public var project: String
    public var conversation: String
    /// The model's spec, as `ModelChoice.spec` writes it, with its runtime.
    public var model: String
    public var usage: Usage?
    /// Limit windows the CLI reported during the turn.
    public var limits: [LimitWindow]?
    /// The turn stopped at a limit that lifts at this time.
    public var limitedUntil: Date?

    public init(at: Date, project: String, conversation: String, model: ModelChoice,
                usage: Usage? = nil, limits: [LimitWindow]? = nil, limitedUntil: Date? = nil) {
        self.at = at
        self.project = project
        self.conversation = conversation
        self.model = model.spec
        self.usage = usage
        self.limits = limits
        self.limitedUntil = limitedUntil
    }

    public var choice: ModelChoice? { ModelChoice(spec: model) }
}

/// Every project's turns, in one file, so usage and limits can be pooled
/// across projects per lab and over time. One JSON object per line under
/// `~/Library/Application Support/OpenConvoy/Usage/usage.jsonl`.
public final class UsageLedger: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    /// Lines older than this are dropped when the file is compacted.
    public static let keep: TimeInterval = 90 * 86_400
    private static let compactAt = 4_000_000

    public init(url: URL) {
        self.url = url
    }

    /// `~/Library/Application Support/OpenConvoy/Usage/usage.jsonl`, beside the
    /// Projects folder rather than in it, which holds only projects. Every
    /// caller gets the same ledger for a file, so appends never interleave.
    public static func beside(_ library: ProjectLibrary) -> UsageLedger {
        let url = library.directory.deletingLastPathComponent()
            .appendingPathComponent("Usage", isDirectory: true)
            .appendingPathComponent("usage.jsonl")
        registryLock.lock()
        defer { registryLock.unlock() }
        if let open = registry[url] { return open }
        let ledger = UsageLedger(url: url)
        registry[url] = ledger
        return ledger
    }

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [URL: UsageLedger] = [:]

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public func append(_ entry: UsageEntry) {
        guard var line = try? Self.encoder.encode(entry) else { return }
        line.append(0x0A)
        lock.lock()
        defer { lock.unlock() }
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            let size = handle.offsetInFile
            try? handle.close()
            if size > Self.compactAt { compactLocked(now: entry.at) }
        } else {
            manager.createFile(atPath: url.path, contents: line)
        }
    }

    /// Entries at or after `since`, oldest first. Lines that don't parse are
    /// skipped.
    public func entries(since: Date? = nil) -> [UsageEntry] {
        lock.lock()
        defer { lock.unlock() }
        return readLocked().filter { since == nil || $0.at >= since! }
    }

    private func readLocked() -> [UsageEntry] {
        guard let data = FileManager.default.contents(atPath: url.path) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? Self.decoder.decode(UsageEntry.self, from: Data($0)) }
    }

    private func compactLocked(now: Date) {
        let kept = readLocked().filter { now.timeIntervalSince($0.at) < Self.keep }
        var data = Data()
        for entry in kept {
            guard let line = try? Self.encoder.encode(entry) else { continue }
            data.append(line)
            data.append(0x0A)
        }
        try? data.write(to: url, options: .atomic)
    }
}
