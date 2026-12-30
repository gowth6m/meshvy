import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

// The message box's extras, after T3 Code: slash commands (/fork, /compact,
// /stash, /effort), a reasoning effort picker beside the model picker, and a
// prompt stash for messages put aside to send later.

// MARK: - Fitting the row

/// How much room the message box's bottom row has. The controls in the row
/// drop their words as it narrows, so a narrow thread column never pushes
/// the chat past its edges.
enum ComposerDensity: Int, Comparable {
    /// Every control with its label.
    case regular
    /// Effort and permission show only their icon; the model drops "API".
    case compact
    /// The model shows only its lab's dot too.
    case tight

    static func < (a: ComposerDensity, b: ComposerDensity) -> Bool { a.rawValue < b.rawValue }
}

extension EnvironmentValues {
    @Entry var composerDensity: ComposerDensity = .regular
}

// MARK: - Prompt stash

/// A message put aside from the box, to come back to.
struct StashedPrompt: Codable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var text: String
    var attachments: [String] = []
    var at: Date = Date()

    /// Its first line, for the menu.
    var title: String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return attachments.isEmpty ? "Empty" : attachments.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        }
        return trimmed.count > 60 ? String(trimmed.prefix(60)) + "…" : trimmed
    }
}

/// Every stashed message, newest first, shared by every chat and kept
/// across launches.
@MainActor
@Observable
final class PromptStash {
    static let shared = PromptStash()
    static let key = "openconvoy.promptStash"
    static let limit = 30

    private(set) var items: [StashedPrompt]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([StashedPrompt].self, from: $0) } ?? []
    }

    func add(_ text: String, attachments: [String] = []) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        items.removeAll { $0.text == text && $0.attachments == attachments }
        items.insert(StashedPrompt(text: text, attachments: attachments), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    /// Takes one out of the stash, to put back in the box.
    func take(_ id: String) -> StashedPrompt? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items.remove(at: index)
        save()
        return item
    }

    func clear() {
        items = []
        save()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(items), forKey: Self.key)
    }
}

/// The stash button in the box's bottom row: stashes what is written, or
/// lists what was stashed to put one back.
struct StashMenu: View {
    var canStash: Bool
    var stash: () -> Void
    var restore: (StashedPrompt) -> Void
    @State private var hovering = false

    var body: some View {
        let items = PromptStash.shared.items
        Menu {
            Button("Stash This Message", systemImage: "tray.and.arrow.down", action: stash)
                .disabled(!canStash)
            if !items.isEmpty {
                Section("Stashed") {
                    ForEach(items) { item in
                        Button {
                            if let taken = PromptStash.shared.take(item.id) { restore(taken) }
                        } label: {
                            Text(item.title)
                            Text(item.at.formatted(.relative(presentation: .named)))
                        }
                    }
                }
                Divider()
                Button("Clear Stash", role: .destructive) { PromptStash.shared.clear() }
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: items.isEmpty ? "tray" : "tray.full")
                    .font(Theme.ui(13, .medium))
                    .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : Color.clear))
                if !items.isEmpty {
                    Text("\(items.count)")
                        .font(Theme.ui(8, .bold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 3.5)
                        .frame(minWidth: 13, minHeight: 13)
                        .background(Capsule().fill(Theme.accent))
                        .offset(x: 1, y: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help(items.isEmpty ? "Stash: put this message aside to send later (/stash)" : "Stash: \(items.count) put aside")
    }
}

// MARK: - Effort

/// How hard the model thinks, beside the model picker. Shown only for models
/// OpenConvoy can pass an effort to.
struct EffortMenu: View {
    var current: ModelChoice
    var onSelect: (Effort?) -> Void
    @Environment(\.composerDensity) private var density
    @State private var hovering = false

    var body: some View {
        Menu {
            Picker("Effort", selection: Binding(get: { current.effort }, set: { onSelect($0) })) {
                Text("Default").tag(Effort?.none)
                Divider()
                ForEach(Effort.allCases, id: \.self) { effort in
                    Text(effort.title).tag(Effort?.some(effort))
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: Self.icon(current.effort))
                    .font(Theme.ui(11, .medium))
                if density == .regular {
                    Text(current.effort?.title ?? "Effort")
                        .font(Theme.ui(12, .medium))
                    Image(systemName: "chevron.down").font(Theme.ui(8, .bold)).foregroundStyle(Theme.textTertiary)
                }
            }
            .foregroundStyle(current.effort == nil ? Theme.textTertiary : Theme.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.fill : Color.clear))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help("Reasoning effort: \(current.effort?.title ?? "the model's default"). Higher thinks longer and uses more of your limits.")
    }

    static func icon(_ effort: Effort?) -> String {
        switch effort {
        case nil: return "gauge.with.dots.needle.33percent"
        case .low: return "gauge.with.dots.needle.0percent"
        case .medium: return "gauge.with.dots.needle.50percent"
        case .high: return "gauge.with.dots.needle.67percent"
        case .max: return "gauge.with.dots.needle.100percent"
        }
    }
}

// MARK: - Slash commands

/// The commands that match what is typed, over the box while the draft is a
/// slash and one word. Return picks the first, as does a click.
struct SlashCommandMenu: View {
    var commands: [ComposerCommand]
    var pick: (ComposerCommand) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(commands.enumerated()), id: \.element) { index, command in
                Button { pick(command) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: command.systemImage)
                            .font(Theme.ui(11.5, .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: Theme.scaled(16))
                        Text(command.usage).font(Theme.mono(11.5)).foregroundStyle(Theme.textPrimary)
                        Text(command.summary).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if index == 0 {
                            Text("↩").font(Theme.ui(10.5, .medium)).foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverFillStyle())
                .pointingHandCursor()
            }
        }
        .padding(5)
        .glassSurface(cornerRadius: 12)
        .padding(.horizontal, 18)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Compacted

/// Where the person compacted the conversation, folded to one line and
/// opened to the summary the model carried on from.
struct CompactedRow: View {
    var message: ChatMessage
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    HStack(spacing: 5) {
                        Image(systemName: "rectangle.compress.vertical").font(Theme.ui(10.5))
                        Text("Conversation compacted").font(Theme.ui(11, .medium))
                        Image(systemName: "chevron.right")
                            .font(Theme.ui(8, .bold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help(expanded ? "Hide the summary" : "Show the summary the model continues from")
            if expanded {
                MarkdownText(text: message.text)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.fillSubtle))
                    .transition(.opacity)
            }
        }
    }
}

// MARK: - Model

extension ProjectsModel {
    /// The person's `/fork`: copies the thread into a new one and opens it.
    func fork(_ thread: String, message: String?, in project: ProjectHandle) {
        Task {
            do {
                let id = try await project.engine.fork(thread, message: message)
                await project.refresh()
                panelTab = .threads
                openThreadID = id
            } catch {
                lastError = "Could not fork the thread: \(error.localizedDescription)"
            }
        }
    }

    /// The person's `/compact`.
    func compact(_ conversation: String, in project: ProjectHandle) {
        Task {
            do {
                try await project.engine.compact(conversation)
            } catch {
                lastError = "Could not compact: \(error.localizedDescription)"
            }
            await project.refresh()
        }
    }
}
