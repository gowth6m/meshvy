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
                icon: "cart",
                goal: "Ship the one-page checkout before the January sale",
                instructions: "Branch from main and open a pull request for every change. Keep the old checkout working behind `one_page_checkout` until the sale ends. Ask before touching payment provider settings.",
                folders: ["~/code/shop-web", "~/code/shop-api"],
                contextFiles: ["~/Documents/checkout-spec.pdf"],
                coordinatorModel: opus,
                threadModel: sonnet,
                allowedThreadModels: [gpt, gemini]
            )
        )

        let paymentSteps: [TurnStep] = [
            TurnStep(name: "Read", summary: "src/checkout/PaymentStep.tsx"),
            TurnStep(name: "Edit", summary: "src/checkout/PaymentStep.tsx"),
            TurnStep(name: "Write", summary: "src/api/apple-pay/session.ts"),
            TurnStep(name: "Bash", summary: "npm test -- checkout"),
            TurnStep(name: "Bash", summary: "gh pr create --fill"),
        ]
        let apiSteps: [TurnStep] = [
            TurnStep(name: "shell", summary: "jq '.spans | length' cart-trace.json"),
            TurnStep(name: "read_file", summary: "api/cart/prices.go"),
            TurnStep(name: "shell", summary: "go test ./api/cart/..."),
        ]
        let payments = Conversation(
            id: "t-payments",
            title: "Add Apple Pay to checkout",
            model: sonnet.with(effort: .high),
            createdAt: ago(48),
            messages: [
                ChatMessage(at: ago(48), author: .system, kind: .compacted,
                            text: "Goal: Apple Pay in checkout behind the `apple_pay` flag. Read the payment step; next, the button and a merchant session route."),
                ChatMessage(at: ago(48), author: .system, kind: .turnLog, text: TurnStep.summary(paymentSteps),
                            steps: paymentSteps,
                            duration: 1_154,
                            changes: TurnChanges(repositories: [], stat: DiffStat(UnifiedDiff.parse(turnDiff)))),
                ChatMessage(at: ago(47), author: Author(kind: .thread, threadID: "t-payments", model: sonnet),
                            text: """
                            Apple Pay is wired into the payment step behind the `apple_pay` flag.

                            **What changed**
                            - The payment step shows the Apple Pay button when the device supports it
                            - A new `/api/apple-pay/session` route validates the merchant
                            - 14 new tests, all passing

                            To try it locally:
                            ```bash
                            APPLE_PAY=1 npm run dev
                            ```
                            The PR is open: **#212**.
                            """,
                            update: .ready),
                // PR Watch woke the thread for a review on GitHub.
                ChatMessage(at: ago(22), author: .system,
                            text: "PR Watch: Changes requested on #212 by sam-lee."),
                ChatMessage(at: ago(20), author: Author(kind: .thread, threadID: "t-payments", model: sonnet),
                            text: "sam-lee asked for the merchant check to time out after 5 seconds and for a test of a declined card. Both are in and pushed to **#212**, and checks are green again.",
                            update: .ready),
            ],
            checklist: "Add Apple Pay to checkout\n\n✓ Read the payment step\n✓ Add the Apple Pay button and session\n✓ Tests for the new flow\n✓ Open the PR",
            folder: "~/.openconvoy/projects/p-demo/threads/add-apple-pay-ab12",
            usage: Usage(inputTokens: 48_200, outputTokens: 182_400, cacheWriteTokens: 1_310_000, cacheReadTokens: 38_900_000),
            pullRequests: [
                PullRequest(url: "https://github.com/acme/shop-web/pull/212", number: 212,
                            title: "feat: Apple Pay in checkout", branch: "openconvoy/add-apple-pay-ab12", base: "main",
                            state: .open, checks: .passing,
                            folder: "~/.openconvoy/projects/p-demo/threads/add-apple-pay-ab12", updatedAt: now,
                            additions: 1_240, deletions: 312),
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
            checklist: "Audit checkout accessibility\n\n✓ Run axe on each step\n✓ Check keyboard order\n✱ Contrast fixes\n○ Re-run axe and write up what changed for the PR",
            usage: Usage(inputTokens: 92_000, outputTokens: 61_000, cacheReadTokens: 4_400_000)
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
                ChatMessage(at: ago(9), author: .system, kind: .turnLog, text: TurnStep.summary(apiSteps),
                            steps: apiSteps,
                            duration: 47),
                ChatMessage(at: ago(8), author: Author(kind: .thread, threadID: "t-api", model: gpt),
                            text: "The trace shows one price lookup per item, 140 round trips for a big basket. I'm batching them into a single query now.",
                            update: .progress),
                ChatMessage(at: ago(7), author: Author(kind: .thread, threadID: "t-api", model: gpt),
                            kind: .threadStarted, text: "Benchmark the batched query", threadID: "t-api-bench"),
                ChatMessage(at: ago(3), author: Author(kind: .thread, threadID: "t-api-bench", model: gemini),
                            kind: .relay,
                            text: "Benchmarked GET /cart with 140 items: 1.82s before, 0.21s with the batched query. Left bench/cart.swift uncommitted for you.",
                            threadID: "t-api-bench"),
                // Auto-accept edits: the batching edit went ahead, the
                // benchmark waits for the person's OK.
                ChatMessage(at: ago(2), author: Author(kind: .thread, threadID: "t-api", model: gpt),
                            kind: .decision, text: "Allow this command?",
                            decision: ToolApproval(tool: "run_command", kind: .command,
                                                   summary: "npm run bench -- --route /cart --items 140")
                                .decision(mode: .acceptEdits)),
                ChatMessage(id: "m-api-queued", at: ago(1), author: .person,
                            text: "Keep the old endpoint working for the mobile app."),
            ],
            checklist: "Speed up the cart API\n\n✓ Profile GET /cart\n✱ Batch the price lookups\n○ Benchmark",
            usage: Usage(inputTokens: 31_000, outputTokens: 88_000, cacheReadTokens: 12_600_000),
            issue: IssueLink(source: .linear, key: "SHOP-142", title: "Cart API is slow for big baskets",
                             url: "https://linear.app/acme/issue/SHOP-142/cart-api-is-slow-for-big-baskets")
        )
        let coupons = Conversation(
            id: "t-coupons",
            title: "Fix coupon rounding",
            model: sonnet,
            createdAt: ago(60 * 26),
            messages: [
                ChatMessage(id: "m-coupons-1", at: ago(60 * 26), author: .person,
                            text: "A 10% coupon on three items comes out a cent off. Find out why."),
                ChatMessage(at: ago(60 * 26), author: Author(kind: .thread, threadID: "t-coupons", model: sonnet),
                            text: "The discount is rounded once for the whole order, so lines don't add up to the total.",
                            update: .progress),
                ChatMessage(id: "m-coupons-2", at: ago(60 * 25 + 40), author: .person,
                            text: "Round each line instead, and open a PR."),
                ChatMessage(at: ago(60 * 25), author: Author(kind: .thread, threadID: "t-coupons", model: sonnet),
                            text: "Merged **#205**: coupons now round per line, not per order.", update: .result),
            ],
            resolvedAt: ago(60 * 25),
            usage: Usage(inputTokens: 12_000, outputTokens: 40_500, cacheWriteTokens: 820_000, cacheReadTokens: 9_100_000),
            pullRequests: [
                PullRequest(url: "https://github.com/acme/shop-api/pull/205", number: 205, title: "fix: round coupons per line",
                            branch: "openconvoy/fix-coupon-rounding-x7k2", base: "main", state: .merged, checks: .passing,
                            folder: "~/.openconvoy/projects/p-demo/threads/fix-coupon-rounding-x7k2", updatedAt: ago(60 * 25),
                            additions: 86, deletions: 41),
            ],
            // Both turns kept a snapshot of the worktree, so editing either
            // message can also put the files back.
            checkpoints: [1, 2].map { turn in
                TurnCheckpoint(turn: turn, at: ago(60 * 26), messageIDs: ["m-coupons-\(turn)"], snapshots: [
                    FileSnapshot(repository: "~/.openconvoy/projects/p-demo/threads/fix-coupon-rounding-x7k2",
                                 ref: "refs/openconvoy/checkpoints/t-coupons/\(turn)", commit: "0000000", head: nil),
                ])
            }
        )
        let sessionsPlan = """
            Sessions live in the API's memory today, so a deploy signs everyone out and the two API instances don't share carts.

            **Steps**
            1. Add a `SessionStore` protocol with the current in-memory store behind it.
            2. Add `RedisSessionStore` using the `REDIS_URL` the app already reads for rate limits.
            3. Switch to Redis behind `redis_sessions`, off by default.
            4. Tests for expiry and for a session read from the other instance.

            **Files:** `src/session/store.ts`, `src/session/redis.ts`, `src/app.ts`, `test/session.test.ts`

            **Check:** run the API twice locally against one Redis and keep a cart across both.
            """
        let sessions = Conversation(
            id: "t-sessions",
            title: "Move sessions to Redis",
            model: opus,
            createdAt: ago(20),
            messages: [
                ChatMessage(at: ago(20), author: .person, text: "Move API sessions to Redis so deploys stop signing people out. Show me the plan first."),
                ChatMessage(at: ago(16), author: Author(kind: .thread, threadID: "t-sessions", model: opus),
                            kind: .decision, text: "Move API sessions to Redis behind a flag", update: .needsYou,
                            decision: Decision(
                                question: "Move API sessions to Redis behind a flag",
                                options: [
                                    .init(label: "Approve", consequence: "Ends plan mode, and the thread starts the work as planned."),
                                    .init(label: "Change", consequence: "The thread keeps planning. Tell it what to change in the message box."),
                                ],
                                recommended: 0,
                                plan: sessionsPlan
                            )),
            ],
            usage: Usage(inputTokens: 9_000, outputTokens: 7_400, cacheReadTokens: 1_200_000),
            planning: true
        )
        
        // A delegate: the cart thread handed its benchmark to Gemini.
        let bench = Conversation(
            id: "t-api-bench",
            title: "Benchmark the batched query",
            model: gemini,
            createdAt: ago(7),
            messages: [
                ChatMessage(at: ago(5), author: .system, kind: .modelSwitch,
                            text: "Switched from \(sonnet.label) to \(gemini.label). It starts from a summary of this thread.",
                            detail: """
                            You are taking over the thread "Benchmark the batched query" from \(sonnet.label). Its context did not carry over to \(gemini.label), so OpenConvoy wrote down what happened so far. Carry on from where it left off.

                            ## The task, from the thread "Speed up the cart API"
                            Benchmark GET /cart with 10, 40 and 140 items, before and after the batched price query.

                            ## Folder
                            ~/.openconvoy/projects/p-demo/threads/speed-up-cart-api-k2m9

                            ## The conversation so far
                            [you (\(sonnet.label))] Wrote bench/cart.swift; 10 and 40 items done.
                            [error] Usage limit reached. Resets at 6:00 PM.
                            """),
                ChatMessage(at: ago(3), author: Author(kind: .thread, threadID: "t-api-bench", model: gemini),
                            text: "Benchmarked GET /cart with 140 items: 1.82s before, 0.21s with the batched query. Left bench/cart.swift uncommitted for you.",
                            update: .result),
            ],
            usage: Usage(inputTokens: 18_000, outputTokens: 6_200),
            task: "Benchmark GET /cart with 10, 40 and 140 items, before and after the batched price query.",
            parentID: "t-api"
        )
        project.threads = [payments, audit, sessions, api, bench, coupons]
        project.coordinator.usage = Usage(inputTokens: 22_000, outputTokens: 51_000, cacheWriteTokens: 640_000, cacheReadTokens: 17_800_000)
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

        let calendar = Calendar.current
        func next(_ schedule: Schedule) -> Date? { schedule.next(after: now, calendar: calendar) }
        project.schedules = [
            ScheduledTask(id: "s-triage", title: "Triage new issues",
                          prompt: "Look at GitHub issues opened on shop-web and shop-api since the last run. Label each one, start a thread for anything that is a quick fix, and post a short summary.",
                          schedule: .weekdays(hour: 9), createdAt: ago(60 * 24 * 6), lastRunAt: ago(60 * 5),
                          nextRunAt: next(.weekdays(hour: 9))),
            ScheduledTask(id: "s-report", title: "Weekly checkout report",
                          prompt: "Summarise the week's merged pull requests and open threads for the checkout revamp, with anything at risk for the January sale.",
                          schedule: .weekly(weekday: 6, hour: 16), origin: .coordinator, createdAt: ago(60 * 24 * 3),
                          nextRunAt: next(.weekly(weekday: 6, hour: 16))),
            ScheduledTask(id: "s-flag", title: "Remove the old checkout flag",
                          prompt: "Start a thread to remove the one_page_checkout flag and the old checkout code, now the sale is over.",
                          schedule: .once(calendar.date(byAdding: .day, value: 30, to: now) ?? now), enabled: false,
                          createdAt: ago(60 * 24)),
        ]

        var docs = ProjectState(
            id: "p-docs",
            settings: ProjectSettings(name: "Docs site", icon: "book", goal: "Move the docs to the new theme", coordinatorModel: gemini, threadModel: gemini)
        )
        docs.coordinator.messages = [
            ChatMessage(at: ago(300), author: .person, text: "Port the docs to the new theme."),
        ]
        return [project, docs]
    }

    /// What the Apple Pay thread's turn changed, for the diff snapshot.
    public static let turnDiff = #"""
    diff --git a/src/checkout/PaymentStep.tsx b/src/checkout/PaymentStep.tsx
    index 3f2a1c0..8b9d4e2 100644
    --- a/src/checkout/PaymentStep.tsx
    +++ b/src/checkout/PaymentStep.tsx
    @@ -1,9 +1,12 @@
     import { useCart } from "../cart/useCart"
     import { CardForm } from "./CardForm"
    +import { ApplePayButton, supportsApplePay } from "./ApplePayButton"
     import { Step } from "./Step"
     
     export function PaymentStep() {
       const cart = useCart()
    -  const methods = ["card"]
    +  const methods = supportsApplePay()
    +    ? ["apple_pay", "card"]
    +    : ["card"]
       return (
         <Step title="Payment">
    @@ -18,6 +21,9 @@ export function PaymentStep() {
           {methods.includes("card") && (
             <CardForm total={cart.total} onPaid={cart.complete} />
           )}
    +      {methods.includes("apple_pay") && (
    +        <ApplePayButton total={cart.total} onPaid={cart.complete} />
    +      )}
         </Step>
       )
     }
    diff --git a/src/api/apple-pay/session.ts b/src/api/apple-pay/session.ts
    new file mode 100644
    index 0000000..1b2c3d4
    --- /dev/null
    +++ b/src/api/apple-pay/session.ts
    @@ -0,0 +1,14 @@
    +import { stripe } from "../stripe"
    +
    +// Apple asks the merchant to prove who it is before the sheet opens.
    +export async function POST(request: Request) {
    +  const { validationURL } = await request.json()
    +  if (!validationURL?.startsWith("https://apple-pay-gateway")) {
    +    return new Response("Bad validation URL", { status: 400 })
    +  }
    +  const session = await stripe.applePay.createSession({
    +    validationURL,
    +    domain: process.env.SHOP_DOMAIN!,
    +  })
    +  return Response.json(session)
    +}
    diff --git a/src/checkout/flags.ts b/src/checkout/flags.ts
    index 77aa001..9e0c2b1 100644
    --- a/src/checkout/flags.ts
    +++ b/src/checkout/flags.ts
    @@ -2,3 +2,4 @@ export const flags = {
       one_page_checkout: true,
    -  saved_cards: false
    +  saved_cards: false,
    +  apple_pay: process.env.APPLE_PAY === "1",
     }
    """#

    /// Memory files for the demo project's settings window.
    /// The person's GitHub repositories, for the repository picker.
    static func repositories(now: Date = Date()) -> [GitHubRepository] {
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        return [
            GitHubRepository(fullName: "acme/shop-web", description: "Storefront: Next.js app, checkout and account pages",
                             isPrivate: true, pushedAt: ago(0.4)),
            GitHubRepository(fullName: "acme/shop-api", description: "Orders, payments and inventory services in Go",
                             isPrivate: true, pushedAt: ago(2)),
            GitHubRepository(fullName: "acme/design-tokens", description: "Colours, type and spacing shared by every app",
                             pushedAt: ago(26)),
            GitHubRepository(fullName: "you/dotfiles", description: "zsh, git and editor config", pushedAt: ago(80)),
            GitHubRepository(fullName: "acme/mobile", description: "iOS and Android apps", isPrivate: true, pushedAt: ago(130)),
            GitHubRepository(fullName: "you/swift-format", description: "Fork with our house style", isFork: true,
                             pushedAt: ago(400)),
            GitHubRepository(fullName: "acme/legacy-admin", description: "Old Rails admin, read-only", isPrivate: true,
                             isArchived: true, pushedAt: ago(4000)),
        ]
    }

    public static func writeMemory(to store: MemoryStore) {
        let files = [
            "MEMORY.md": "- Checkout flags and rollout: checkout-rollout.md\n- Payment providers and test cards: payments.md\n- How releases are cut: releases.md",
            "checkout-rollout.md": "---\nname: checkout-rollout\ndescription: Feature flags for the one-page checkout and who flips them\n---\nThe new checkout ships behind `one_page_checkout`.",
            "payments.md": "---\nname: payments\ndescription: Which payment providers are live, sandbox keys, and test cards\n---\nStripe for cards, Apple Pay through Stripe.",
            "releases.md": "---\nname: releases\ndescription: How a release of shop-web is cut and rolled back\n---\nTag from main; the deploy runs on the tag.",
        ]
        for (name, text) in files { try? store.write(name, text) }
    }

    /// Conversations shown as running in the demo.
    public static let busy: [String: Set<String>] = ["p-demo": ["t-api"]]

    /// Messages shown as waiting for the running turn to end.
    public static let queued: [String: [String: Set<String>]] = ["p-demo": ["t-api": ["m-api-queued"]]]

    // MARK: - openconvoy.json

    /// The demo project's openconvoy.json, for Project settings > Environment.
    public static func actionsFile(for folder: String) -> ProjectActions? {
        switch folder {
        case "~/code/shop-web":
            return ProjectActions(setup: ["pnpm install", "cp \"$OPENCONVOY_REPOSITORY/.env\" .env"], actions: [
                ProjectAction(name: "Test", command: "pnpm test"),
                ProjectAction(name: "Lint", command: "pnpm lint"),
                ProjectAction(name: "Run", command: "pnpm dev"),
                ProjectAction(name: "Storybook", command: "pnpm storybook", icon: "book"),
            ])
        default:
            return nil
        }
    }

    /// The Apple Pay thread's buttons: Test failed, Lint passed, the dev
    /// server is running.
    public static func actionRuns(thread: String, now: Date = Date()) -> (actions: [ProjectAction], runs: [ActionRun])? {
        guard thread == "t-payments" else { return nil }
        let folder = "~/.openconvoy/projects/p-demo/threads/add-apple-pay-ab12"
        let actions = (actionsFile(for: "~/code/shop-web")?.actions ?? []).map { action -> ProjectAction in
            var action = action
            action.folder = folder
            return action
        }
        func run(_ name: String, minutes: Double, took: Double?, status: Int32?, output: String) -> ActionRun? {
            guard let action = actions.first(where: { $0.name == name }) else { return nil }
            let start = now.addingTimeInterval(-minutes * 60)
            var run = ActionRun(id: "demo-\(name)", threadID: thread, action: action, startedAt: start)
            run.endedAt = took.map { start.addingTimeInterval($0) }
            run.status = status
            run.output = output
            return run
        }
        let runs = [
            run("Test", minutes: 2, took: 14, status: 1, output: """
            > shop-web@4.2.0 test
            > vitest run

             ✓ src/checkout/CartSummary.test.tsx (6 tests) 41ms
             ✓ src/checkout/ShippingStep.test.tsx (9 tests) 77ms
             ❯ src/checkout/PaymentStep.test.tsx (14 tests | 1 failed) 112ms
               × shows Apple Pay only on supported devices
                 → expected "Apple Pay" not to be in the document

             Test Files  1 failed | 2 passed (3)
                  Tests  1 failed | 28 passed (29)
               Duration  2.31s

            """),
            run("Lint", minutes: 3, took: 6, status: 0, output: "> eslint .\n\n✔ No problems found.\n"),
            run("Run", minutes: 9, took: nil, status: nil, output: """
            > shop-web@4.2.0 dev
            > vite

              VITE v7.1.2  ready in 412 ms

              ➜  Local:   http://localhost:5173/
              ➜  Network: use --host to expose

            """),
        ].compactMap { $0 }
        return (actions, runs)
    }
}
