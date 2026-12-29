import Foundation

/// What one turn of a coordinator or thread is given.
public struct TurnContext: Sendable {
    /// The brief: role, project instructions, memory, rules.
    public var system: String
    /// What the model has seen before this turn (API runtime only).
    public var history: [LLMMessage]
    /// The wake, rendered as the turn's user message.
    public var input: String
    public var tools: [ToolSpec]
    public var model: ModelChoice
    /// A CLI runtime's session to resume.
    public var sessionID: String?
    /// Where the turn works.
    public var folder: String?
    /// The conversation, so a CLI's project tools reach the right one.
    public var conversationID: String
    public var allowCommands: Bool

    public init(
        system: String,
        history: [LLMMessage],
        input: String,
        tools: [ToolSpec],
        model: ModelChoice,
        sessionID: String? = nil,
        folder: String? = nil,
        conversationID: String = Conversation.coordinatorID,
        allowCommands: Bool = true
    ) {
        self.system = system
        self.history = history
        self.input = input
        self.tools = tools
        self.model = model
        self.sessionID = sessionID
        self.folder = folder
        self.conversationID = conversationID
        self.allowCommands = allowCommands
    }

    public var isCoordinator: Bool { conversationID == Conversation.coordinatorID }
}

/// The answer to a tool call.
public struct ToolOutput: Hashable, Sendable {
    public var text: String
    public var isError: Bool

    public init(_ text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    public static func error(_ text: String) -> ToolOutput { ToolOutput(text, isError: true) }
}

/// Runs a tool the model called. Provided by the engine.
public typealias ToolHandler = @Sendable (_ name: String, _ input: JSONValue) async -> ToolOutput

/// Something a runtime reports while a turn runs, for the live activity line.
public enum RuntimeActivity: Hashable, Sendable {
    case thinking
    case tool(name: String, summary: String)
}

public struct TurnResult: Sendable {
    /// Messages to add to the conversation's history (API runtime).
    public var newMessages: [LLMMessage]
    /// The model's last words, when it ended the turn with plain text.
    public var finalText: String
    public var usage: Usage
    /// A CLI runtime's session id, to resume next turn.
    public var sessionID: String?

    public init(newMessages: [LLMMessage] = [], finalText: String = "", usage: Usage = Usage(), sessionID: String? = nil) {
        self.newMessages = newMessages
        self.finalText = finalText
        self.usage = usage
        self.sessionID = sessionID
    }
}

/// One way to run a model for a turn.
public protocol AgentRuntime: Sendable {
    /// Whether Meshvy must supply file and shell tools. A CLI brings its own.
    var needsWorkspaceTools: Bool { get }

    func runTurn(
        _ context: TurnContext,
        tools: @escaping ToolHandler,
        activity: @escaping @Sendable (RuntimeActivity) -> Void
    ) async throws -> TurnResult
}

/// Makes the runtime for a model choice.
public protocol RuntimeFactory: Sendable {
    func runtime(for choice: ModelChoice) throws -> AgentRuntime
}

public enum RuntimeError: Error, Equatable, CustomStringConvertible {
    case notAvailable(String)
    case tooManySteps(Int)

    public var description: String {
        switch self {
        case .notAvailable(let why): return why
        case .tooManySteps(let steps): return "Stopped after \(steps) tool steps in one turn."
        }
    }
}

/// The runtimes Meshvy ships: the API runtime for every provider, the
/// vendor CLIs, and ACP agents.
public struct StandardRuntimes: RuntimeFactory {
    public var credentials: CredentialSource
    public var transport: HTTPTransport
    /// CLI runtimes, keyed by runtime, supplied by the app.
    public var cli: [Runtime: AgentRuntime]
    /// When set, a CLI installed after the project opened (say, from
    /// Settings ▸ Accounts) is found on first use.
    public var mcp: MCPLaunch?
    /// The ACP agents the person added, run as `acp:<id>/<model>`.
    public var acpAgents: ACPAgentRegistry

    public init(
        credentials: CredentialSource,
        transport: HTTPTransport = URLSessionTransport(),
        cli: [Runtime: AgentRuntime] = [:],
        mcp: MCPLaunch? = nil,
        acpAgents: ACPAgentRegistry = ACPAgentRegistry()
    ) {
        self.credentials = credentials
        self.transport = transport
        self.cli = cli
        self.mcp = mcp
        self.acpAgents = acpAgents
    }

    public func runtime(for choice: ModelChoice) throws -> AgentRuntime {
        if choice.runtime == .acp {
            let id = choice.acpParts.agent
            guard let agent = acpAgents.agent(id) else {
                throw RuntimeError.notAvailable("There is no ACP agent \"\(id)\". Add it in Settings ▸ Models.")
            }
            guard let path = agent.locate() else {
                throw RuntimeError.notAvailable("\(agent.name)'s command \(agent.command) was not found on this Mac.")
            }
            guard let mcp else {
                throw RuntimeError.notAvailable("\(agent.name) needs the project tools, which are not running.")
            }
            return ACPRuntime(agent: agent, executable: path, mcp: mcp)
        }
        guard choice.runtime == .api else {
            guard let runtime = cli[choice.runtime] ?? mcp.flatMap({ CLIRuntimes.installed(mcp: $0)[choice.runtime] }) else {
                throw RuntimeError.notAvailable("\(choice.runtime.displayName) is not set up on this Mac yet.")
            }
            return runtime
        }
        return APIRuntime(client: try client(for: choice.provider))
    }

    public func client(for provider: Provider) throws -> LLMClient {
        let key = credentials.apiKey(for: provider)
        switch provider {
        case .local:
            return OpenAICompatibleClient(apiKey: key, baseURL: credentials.localServerURL, flavor: .local, transport: transport)
        case .anthropic:
            guard let key else { throw LLMError.missingKey(provider) }
            return AnthropicClient(apiKey: key, transport: transport)
        case .openai:
            guard let key else { throw LLMError.missingKey(provider) }
            return OpenAICompatibleClient.openAI(apiKey: key, transport: transport)
        case .openrouter:
            guard let key else { throw LLMError.missingKey(provider) }
            return OpenAICompatibleClient.openRouter(apiKey: key, transport: transport)
        case .google:
            guard let key else { throw LLMError.missingKey(provider) }
            return GeminiClient(apiKey: key, transport: transport)
        case .xai:
            guard let key else { throw LLMError.missingKey(provider) }
            return OpenAICompatibleClient.xAI(apiKey: key, transport: transport)
        }
    }
}

/// A running turn, for the live line under the chat: since when, and how
/// many tools it has used so far.
public struct TurnProgress: Hashable, Sendable {
    public var started: Date
    public var steps: Int

    public init(started: Date, steps: Int) {
        self.started = started
        self.steps = steps
    }
}
