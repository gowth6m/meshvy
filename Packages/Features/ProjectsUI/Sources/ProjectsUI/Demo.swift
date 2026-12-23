import Foundation
import ProjectKit

/// A made-up project with a few threads on different models, for screenshots
/// and the `--snapshot` harness. Nothing here is saved or run.
public enum Demo {
    public static func projects(now: Date = Date()) -> [ProjectState] {
        let opus = ModelChoice(runtime: .claudeCode, provider: .anthropic, model: "claude-opus-5-5")
        let sonnet = ModelChoice(runtime: .claudeCode, provider: .anthropic, model: "claude-sonnet-5-5")
        let gpt = ModelChoice(runtime: .codex, provider: .openai, model: "gpt-6.3-astra")
        let gemini = ModelChoice.api(.google, "gemini-3.1-pro")
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

        var project = ProjectState(
            id: "p-demo",
            settings: ProjectSettings(
                name: "Checkout revamp",
                goal: "Ship the one-page checkout before the January sale",
                folders: ["~/code/shop-web", "~/code/shop-api"],
                coordinatorModel: opus,
                threadModel: sonnet,
                allowedThreadModels: [gpt, gemini]
            )
        )

        let payments = Conversation(
            id: "t-payments",
            title: "Add Apple Pay to checkout",
            model: sonnet,
            createdAt: ago(48),
            messages: [
                ChatMessage(at: ago(47), author: Author(kind: .thread, threadID: "t-payments", model: sonnet),
                            text: "Apple Pay is wired into the payment step behind the `apple_pay` flag. Tests pass, and the PR is open: **#212**.",
                            update: .ready),
            ],
            checklist: "Add Apple Pay to checkout\n\n✓ Read the payment step\n✓ Add the Apple Pay button and session\n✓ Tests for the new flow\n✓ Open the PR",
            folder: "~/.meshvy/projects/p-demo/threads/add-apple-pay-ab12",
            pullRequests: [
                PullRequest(url: "https://github.com/acme/shop-web/pull/212", number: 212,
                            title: "feat: Apple Pay in checkout", branch: "meshvy/add-apple-pay-ab12", base: "main",
                            state: .open, checks: .passing,
                            folder: "~/.meshvy/projects/p-demo/threads/add-apple-pay-ab12", updatedAt: now),
            ]
        )
        let audit = Conversation(
            id: "t-audit",
            title: "Audit checkout accessibility",
            model: gemini,
            createdAt: ago(30),
            messages: [
                ChatMessage(at: ago(12), author: Author(kind: .thread, threadID: "t-audit", model: gemini),
                            kind: .decision,
                            text: "Fix the 9 contrast issues in this thread, or file them?",
                            update: .needsYou,
                            decision: Decision(
                                question: "Fix the 9 contrast issues in this thread, or file them?",
                                options: [
                                    .init(label: "Fix them here", consequence: "Adds a commit to the audit branch."),
                                    .init(label: "File issues", consequence: "Opens 9 issues and leaves the code."),
                                ],
                                recommended: 0
                            )),
            ],
            checklist: "Audit checkout accessibility\n\n✓ Run axe on each step\n✓ Check keyboard order\n✱ Contrast fixes"
        )
        let api = Conversation(
            id: "t-api",
            title: "Speed up the cart API",
            model: gpt,
            createdAt: ago(9),
            messages: [
                ChatMessage(id: "m-api-1", at: ago(9), author: .person,
                            text: "Here's a trace from production. GET /cart takes 1.8s for big baskets.",
                            attachments: ["/Users/you/Desktop/cart-trace.json"]),
                ChatMessage(at: ago(8), author: Author(kind: .thread, threadID: "t-api", model: gpt),
                            text: "The trace shows one price lookup per item, 140 round trips for a big basket. I'm batching them into a single query now.",
                            update: .progress),
                ChatMessage(id: "m-api-queued", at: ago(1), author: .person,
                            text: "Keep the old endpoint working for the mobile app."),
            ],
            checklist: "Speed up the cart API\n\n✓ Profile GET /cart\n✱ Batch the price lookups\n○ Benchmark"
        )
        project.threads = [payments, audit, api]
        project.coordinator.messages = [
            ChatMessage(at: ago(50), author: .person, text: "Can we get Apple Pay into checkout, check the flow for accessibility, and look at why the cart is slow?"),
            ChatMessage(at: ago(49), author: Author(kind: .coordinator, model: opus),
                        text: "On it. I've started three threads: Apple Pay on Sonnet, the accessibility audit on Gemini, and the cart API on GPT since it's a tight profiling job.",
                        update: .progress),
            ChatMessage(at: ago(49), author: .system, kind: .threadStarted, text: "Add Apple Pay to checkout", threadID: "t-payments"),
            ChatMessage(at: ago(49), author: .system, kind: .threadStarted, text: "Audit checkout accessibility", threadID: "t-audit"),
            ChatMessage(at: ago(49), author: .system, kind: .threadStarted, text: "Speed up the cart API", threadID: "t-api"),
            ChatMessage(at: ago(46), author: Author(kind: .coordinator, model: opus),
                        text: "Apple Pay is ready for review in **#212**. The audit has a question for you about the contrast fixes.",
                        update: .ready),
        ]

        var docs = ProjectState(
            id: "p-docs",
            settings: ProjectSettings(name: "Docs site", goal: "Move the docs to the new theme", coordinatorModel: gemini, threadModel: gemini)
        )
        docs.coordinator.messages = [
            ChatMessage(at: ago(300), author: .person, text: "Port the docs to the new theme."),
        ]
        return [project, docs]
    }

    /// Conversations shown as running in the demo.
    public static let busy: [String: Set<String>] = ["p-demo": ["t-api"]]

    /// Messages shown as waiting for the running turn to end.
    public static let queued: [String: [String: Set<String>]] = ["p-demo": ["t-api": ["m-api-queued"]]]
}
