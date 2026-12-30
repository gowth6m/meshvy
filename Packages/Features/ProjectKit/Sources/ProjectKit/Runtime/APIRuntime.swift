import Foundation

/// OpenConvoy's own agent loop: call the model, run the tools it asks for, send
/// the results back, and repeat until it answers without a tool call.
public struct APIRuntime: AgentRuntime {
    public var client: LLMClient
    public var maxSteps: Int
    public var maxTokens: Int

    public init(client: LLMClient, maxSteps: Int = 60, maxTokens: Int = 16_000) {
        self.client = client
        self.maxSteps = maxSteps
        self.maxTokens = maxTokens
    }

    public var needsWorkspaceTools: Bool { true }

    public func runTurn(
        _ context: TurnContext,
        tools: @escaping ToolHandler,
        activity: @escaping @Sendable (RuntimeActivity) -> Void
    ) async throws -> TurnResult {
        var added: [LLMMessage] = [.user(context.input)]
        var usage = Usage()

        for _ in 0..<maxSteps {
            try Task.checkCancellation()
            activity(.thinking)
            let response = try await client.complete(LLMRequest(
                model: context.model.model,
                system: context.system,
                messages: context.history + added,
                tools: context.tools,
                maxTokens: maxTokens,
                effort: context.model.effort
            ))
            usage = usage + response.usage
            added.append(response.message)

            let calls = response.message.toolUses
            if calls.isEmpty {
                return TurnResult(newMessages: added, finalText: response.message.text, usage: usage)
            }

            var results: [ContentBlock] = []
            for call in calls {
                try Task.checkCancellation()
                activity(.tool(name: call.name, summary: Self.summary(of: call.input)))
                let output = await tools(call.name, call.input)
                results.append(.toolResult(id: call.id, content: output.text, isError: output.isError))
            }
            added.append(LLMMessage(role: .user, content: results))
        }
        throw RuntimeError.tooManySteps(maxSteps)
    }

    /// A short line for the activity indicator: the first string argument.
    static func summary(of input: JSONValue) -> String {
        guard let object = input.object else { return "" }
        for key in ["path", "command", "pattern", "title", "thread_id", "text"] {
            if let value = object[key]?.string { return String(value.prefix(80)) }
        }
        return ""
    }
}
