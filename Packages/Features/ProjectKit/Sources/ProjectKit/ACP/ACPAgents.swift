import Foundation

/// An agent Meshvy can run over the Agent Client Protocol: a command that,
/// once started, speaks ACP's JSON-RPC on stdin and stdout.
///
/// Kiro and OpenCode are built in. Any other ACP agent is added by the person
/// in Settings ▸ Models with its command, and runs as `acp:<id>/<model>`.
public struct ACPAgent: Codable, Hashable, Identifiable, Sendable {
    /// Short and stable: `kiro`, `opencode`, or the id the person gave.
    public var id: String
    public var name: String
    /// A command name looked up on PATH (`opencode`) or an absolute path.
    public var command: String
    /// What starts it in ACP mode, such as `["acp"]`.
    public var arguments: [String]
    /// Extra environment for the agent process.
    public var environment: [String: String]
    /// What signs in to the agent in Terminal, if it has a sign-in command.
    public var signInArguments: [String]?
    /// Where to get it.
    public var installURL: URL?

    public init(
        id: String,
        name: String,
        command: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        signInArguments: [String]? = nil,
        installURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.signInArguments = signInArguments
        self.installURL = installURL
    }

    /// Amazon's Kiro CLI. `kiro-cli acp` (docs: kiro.dev/docs/cli/acp,
    /// checked 2026-12-29). Signs in with `kiro-cli login`.
    public static let kiro = ACPAgent(
        id: "kiro",
        name: "Kiro",
        command: "kiro-cli",
        arguments: ["acp"],
        signInArguments: ["login"],
        installURL: URL(string: "https://kiro.dev/docs/cli/installation/")
    )

    /// OpenCode. `opencode acp` (docs: opencode.ai/docs/cli/acp, checked
    /// 2026-12-29). Signs in to each model provider with `opencode auth login`.
    public static let opencode = ACPAgent(
        id: "opencode",
        name: "OpenCode",
        command: "opencode",
        arguments: ["acp"],
        signInArguments: ["auth", "login"],
        installURL: URL(string: "https://opencode.ai/docs/")
    )

    public static let builtIn: [ACPAgent] = [.kiro, .opencode]

    /// The built-in agent a runtime runs, if it is one.
    public static func builtIn(for runtime: Runtime) -> ACPAgent? {
        switch runtime {
        case .kiro: return .kiro
        case .opencode: return .opencode
        default: return nil
        }
    }

    /// Where the command is on this Mac, if it is installed.
    public func locate() -> String? {
        if command.hasPrefix("/") || command.hasPrefix("~") {
            let path = (command as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: path) ? path : nil
        }
        let home = NSHomeDirectory()
        let extra: [String]
        switch command {
        case "kiro-cli": extra = [home + "/.local/bin/kiro-cli", "/Applications/Kiro CLI.app/Contents/MacOS/kiro-cli"]
        case "opencode": extra = [home + "/.opencode/bin/opencode"]
        default: extra = []
        }
        return ProcessStream.locate(command, extra: extra)
    }

    /// A lowercase id made from a name: `My Agent` → `my-agent`.
    public static func slug(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        let dashed = name.lowercased().map { allowed.contains($0) ? $0 : "-" }
        return String(dashed).split(separator: "-").joined(separator: "-")
    }
}

extension ModelChoice {
    /// For a custom ACP agent (`acp:<agent>/<model>`): the agent's id and the
    /// model to ask it for, nil when it should use its own default.
    public var acpParts: (agent: String, model: String?) {
        guard runtime == .acp else { return ("", ACPRuntime.agentModel(model)) }
        guard let slash = model.firstIndex(of: "/") else { return (model, nil) }
        return (String(model[..<slash]), ACPRuntime.agentModel(String(model[model.index(after: slash)...])))
    }
}

extension ModelChoice {
    /// How model lists group this model: by API provider, by CLI, and by
    /// agent for custom ACP agents.
    public var group: (key: String, title: String) {
        switch runtime {
        case .api: return ("api-\(provider.rawValue)", "\(provider.displayName) API")
        case .acp:
            let agent = acpParts.agent
            return ("acp-\(agent)", "ACP · \(agent)")
        default: return (runtime.rawValue, runtime.displayName)
        }
    }
}

/// The custom ACP agents the person added. Shared by every project's
/// runtimes, so an agent added in Settings is usable straight away.
public final class ACPAgentRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var custom: [ACPAgent]

    public init(_ custom: [ACPAgent] = []) {
        self.custom = custom
    }

    public var agents: [ACPAgent] {
        lock.lock()
        defer { lock.unlock() }
        return custom
    }

    public func set(_ agents: [ACPAgent]) {
        lock.lock()
        custom = agents
        lock.unlock()
    }

    public func agent(_ id: String) -> ACPAgent? {
        agents.first { $0.id == id }
    }
}
