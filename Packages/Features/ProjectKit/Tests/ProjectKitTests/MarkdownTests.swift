import Testing

@testable import ProjectKit

@Suite("Markdown")
struct MarkdownTests {
    @Test("a reply splits into headings, lists, code and paragraphs")
    func blocks() {
        let text = """
        ## Plan
        Two steps:

        - Batch the **price** lookups
          across the basket
        - [x] Profile `GET /cart`
        1. Benchmark

        ```swift
        let a = 1

        print(a)
        ```
        > Keep the old endpoint.

        ---
        | Step | Time |
        |------|-----:|
        | Before | 1.8s |
        """
        #expect(Markdown.blocks(text) == [
            .heading(level: 2, text: "Plan"),
            .paragraph("Two steps:"),
            .listItem(ordinal: nil, depth: 0, text: "Batch the **price** lookups\nacross the basket", checked: nil),
            .listItem(ordinal: nil, depth: 0, text: "Profile `GET /cart`", checked: true),
            .listItem(ordinal: 1, depth: 0, text: "Benchmark", checked: nil),
            .code(language: "swift", code: "let a = 1\n\nprint(a)"),
            .quote("Keep the old endpoint."),
            .rule,
            .table(header: ["Step", "Time"], rows: [["Before", "1.8s"]]),
        ])
    }

    @Test("an unclosed fence runs to the end, and plain text stays one paragraph")
    func edges() {
        #expect(Markdown.blocks("```\nlet a") == [.code(language: nil, code: "let a")])
        #expect(Markdown.blocks("one\ntwo") == [.paragraph("one\ntwo")])
        #expect(Markdown.blocks("#hashtag") == [.paragraph("#hashtag")])
    }

    @Test("previews drop the markup but keep the words")
    func plain() {
        #expect(Markdown.plain("Tests pass, and the PR is open: **#212**. Flag `apple_pay`.")
            == "Tests pass, and the PR is open: #212. Flag apple_pay.")
        #expect(Markdown.plain("See [the docs](https://x.y) and *this*.\n\n- one\n- two") == "See the docs and this. one two")
        #expect(Markdown.plain("snake_case and 2 * 3") == "snake_case and 2 * 3")
    }

    @Test("the turn log counts what a turn did")
    func turnSummary() {
        let steps = [
            TurnStep(name: "Bash", summary: "npm test"),
            TurnStep(name: "run_command", summary: "swift build"),
            TurnStep(name: "Edit", summary: "Cart.swift"),
            TurnStep(name: "read_file", summary: "README.md"),
        ]
        #expect(TurnStep.summary(steps) == "Ran 2 commands, edited 1 file, read 1 file")
        #expect(TurnStep.summary([]) == "Worked")
    }
}
