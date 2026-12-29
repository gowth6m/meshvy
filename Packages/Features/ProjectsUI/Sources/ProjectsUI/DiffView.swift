import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// Which thread's changes to show, and from where the person opened them.
public struct DiffRequest: Identifiable, Hashable {
    public var projectID: String
    public var threadID: String
    public var scope: DiffScope
    /// For `.turn`: the turn log it was opened from. Nil means the newest
    /// turn that changed anything.
    public var turn: String?

    public init(projectID: String, threadID: String, scope: DiffScope, turn: String? = nil) {
        self.projectID = projectID
        self.threadID = threadID
        self.scope = scope
        self.turn = turn
    }

    public var id: String { "\(projectID)/\(threadID)/\(scope.rawValue)/\(turn ?? "")" }
}

/// Comments the person has started but not sent, by thread and scope, so
/// closing the diff by accident loses nothing.
@MainActor
@Observable
final class DiffDrafts {
    static let shared = DiffDrafts()
    var comments: [String: [DiffComment]] = [:]
    var notes: [String: String] = [:]

    static func key(_ request: DiffRequest, scope: DiffScope) -> String {
        "\(request.projectID)/\(request.threadID)/\(scope.rawValue)"
    }
}

/// A thread's changes as a diff, with comments on any line that go back to
/// the thread as one message from the person, as a review does.
struct DiffView: View {
    var title: String
    var request: DiffRequest
    /// Whether the thread has a turn that changed files, for "This turn".
    var hasTurn: Bool
    var load: (DiffScope) async throws -> [FileDiff]
    var send: ([DiffComment], DiffScope, String) -> Void
    var close: () -> Void

    @State private var scope: DiffScope
    @State private var files: [FileDiff] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var collapsed: Set<String> = []
    /// The line the comment box is open under: "path|side|number".
    @State private var composing: String?
    @State private var editing: String?
    @State private var drafts = DiffDrafts.shared

    init(title: String, request: DiffRequest, hasTurn: Bool,
         load: @escaping (DiffScope) async throws -> [FileDiff],
         send: @escaping ([DiffComment], DiffScope, String) -> Void,
         close: @escaping () -> Void) {
        self.title = title
        self.request = request
        self.hasTurn = hasTurn
        self.load = load
        self.send = send
        self.close = close
        _scope = State(initialValue: request.scope == .turn && !hasTurn ? .branch : request.scope)
    }

    private var scopes: [DiffScope] { hasTurn ? DiffScope.allCases : [.branch, .uncommitted] }
    private var key: String { DiffDrafts.key(request, scope: scope) }
    private var comments: [DiffComment] { drafts.comments[key] ?? [] }
    private var note: Binding<String> {
        Binding(get: { drafts.notes[key] ?? "" }, set: { drafts.notes[key] = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.hairline)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(Theme.hairline)
            footer
        }
        .frame(minWidth: 860, idealWidth: 1120, minHeight: 560, idealHeight: 760)
        .background(Theme.canvas)
        .tint(Theme.accent)
        .task(id: scope) { await reload() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Changes").font(Theme.ui(14, .semibold)).foregroundStyle(Theme.textPrimary)
                Text(title).font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 12)
            Picker("Show", selection: $scope) {
                ForEach(scopes) { scope in Text(scope.title).tag(scope) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("This turn: what the thread's last turn changed. Branch: its commits since the base branch. Uncommitted: what isn't committed yet.")
            if !loading && failure == nil && !files.isEmpty {
                DiffStatLabel(stat: DiffStat(files))
            }
            Spacer(minLength: 12)
            PanelIconButton(systemName: "arrow.clockwise", help: "Read the changes again") {
                Task { await reload() }
            }
            PanelIconButton(systemName: "xmark", help: "Close") { close() }
        }
        .padding(.horizontal, 16)
        .frame(height: WindowChrome.barHeight)
        .background(Theme.chrome)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if loading {
            ProgressView().controlSize(.small)
        } else if let failure {
            DiffEmpty(icon: "exclamationmark.triangle", title: "Couldn't read the changes", detail: failure)
        } else if files.isEmpty {
            DiffEmpty(icon: "checkmark.circle", title: "No changes", detail: Self.emptyDetail(scope))
        } else {
            ScrollViewReader { proxy in
                HStack(spacing: 0) {
                    FileList(files: files, comments: comments) { file in
                        _ = collapsed.remove(file.id)
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(file.id, anchor: .top) }
                    }
                    .frame(width: 250)
                    Divider().overlay(Theme.hairline)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12, pinnedViews: [.sectionHeaders]) {
                            ForEach(files) { file in
                                fileSection(file).id(file.id)
                            }
                        }
                        .padding(14)
                    }
                    .background(Theme.canvas)
                }
            }
        }
    }

    private func fileSection(_ file: FileDiff) -> some View {
        let isCollapsed = collapsed.contains(file.id)
        return Section {
            if !isCollapsed {
                VStack(alignment: .leading, spacing: 0) {
                    if file.isBinary {
                        Text("Binary file").font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary).padding(10)
                    } else if file.hunks.isEmpty {
                        Text(file.status == .renamed ? "Renamed, no other changes" : "No line changes")
                            .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary).padding(10)
                    }
                    ForEach(Array(file.hunks.enumerated()), id: \.offset) { _, hunk in
                        HunkHeader(hunk: hunk)
                        ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                            lineRow(line, in: file)
                        }
                    }
                }
                .background(Theme.surface)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8))
                .overlay(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8).stroke(Theme.hairline, lineWidth: 0.5))
            }
        } header: {
            FileHeader(file: file, collapsed: isCollapsed, comments: comments.filter { $0.path == file.path }.count) {
                if isCollapsed { _ = collapsed.remove(file.id) } else { _ = collapsed.insert(file.id) }
            }
        }
    }

    @ViewBuilder
    private func lineRow(_ line: DiffLine, in file: FileDiff) -> some View {
        if let anchor = Self.anchor(line) {
            let lineKey = "\(file.path)|\(anchor.side.rawValue)|\(anchor.number)"
            DiffLineRow(line: line, commentable: true) { composing = lineKey; editing = nil }
            ForEach(comments.filter { "\($0.path)|\($0.side.rawValue)|\($0.line)" == lineKey }) { comment in
                if editing == comment.id {
                    CommentComposer(initial: comment.text, save: { text in
                        update(comment.id) { $0.text = text }
                        editing = nil
                    }, cancel: { editing = nil })
                } else {
                    CommentCard(comment: comment, edit: { editing = comment.id; composing = nil },
                                remove: { drafts.comments[key]?.removeAll { $0.id == comment.id } })
                }
            }
            if composing == lineKey {
                CommentComposer(initial: "", save: { text in
                    drafts.comments[key, default: []].append(
                        DiffComment(path: file.path, line: anchor.number, side: anchor.side, code: line.text, text: text))
                    composing = nil
                }, cancel: { composing = nil })
            }
        } else {
            DiffLineRow(line: line, commentable: false) {}
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Image(systemName: "text.bubble").foregroundStyle(Theme.textTertiary).font(Theme.ui(12))
            TextField("Add a note for the thread (optional)", text: note, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.ui(12.5))
                .lineLimit(1...4)
            Spacer(minLength: 8)
            Text(comments.isEmpty ? "Hover a line and press + to comment" : comments.count == 1 ? "1 comment" : "\(comments.count) comments")
                .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                .fixedSize()
            Button {
                send(comments, scope, note.wrappedValue)
                drafts.comments[key] = nil
                drafts.notes[key] = nil
                close()
            } label: {
                Text("Send to thread").font(Theme.ui(12, .medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(comments.isEmpty && note.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .pointingHandCursor()
            .help("Send your comments to the thread as one message (⌘↩)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.chrome)
    }

    // MARK: Helpers

    private func reload() async {
        loading = true
        failure = nil
        composing = nil
        editing = nil
        do {
            let loaded = try await load(scope)
            files = loaded
            // Big files start folded so the rest stays quick to scroll.
            collapsed = Set(loaded.filter { $0.hunks.reduce(0) { $0 + $1.lines.count } > 1_500 }.map(\.id))
        } catch {
            failure = error.localizedDescription
            files = []
        }
        loading = false
    }

    private func update(_ id: String, _ change: (inout DiffComment) -> Void) {
        guard let index = drafts.comments[key]?.firstIndex(where: { $0.id == id }) else { return }
        change(&drafts.comments[key]![index])
    }

    /// Where a comment on this line points: added and context lines by their
    /// new number, removed lines by their old one.
    static func anchor(_ line: DiffLine) -> (side: DiffComment.Side, number: Int)? {
        switch line.kind {
        case .added, .context:
            guard let number = line.newNumber else { return nil }
            return (side: DiffComment.Side.new, number: number)
        case .removed:
            guard let number = line.oldNumber else { return nil }
            return (side: DiffComment.Side.old, number: number)
        case .note: return nil
        }
    }

    static func emptyDetail(_ scope: DiffScope) -> String {
        switch scope {
        case .turn: return "The thread's last turn didn't change any files."
        case .branch: return "The thread's branch has no commits that aren't on its base branch yet."
        case .uncommitted: return "Everything in the thread's folder is committed."
        }
    }
}

// MARK: - Pieces

/// "+48 −6 · 3 files"
struct DiffStatLabel: View {
    var stat: DiffStat
    var showFiles = true

    var body: some View {
        HStack(spacing: 4) {
            Text("+\(stat.additions)").foregroundStyle(Theme.clean)
            Text("−\(stat.deletions)").foregroundStyle(Theme.danger)
            if showFiles {
                Text("· \(stat.files) \(stat.files == 1 ? "file" : "files")").foregroundStyle(Theme.textTertiary)
            }
        }
        .font(Theme.ui(11.5, .medium).monospacedDigit())
        .fixedSize()
    }
}

private struct DiffEmpty: View {
    var icon: String
    var title: String
    var detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(Theme.ui(22)).foregroundStyle(Theme.textTertiary)
            Text(title).font(Theme.ui(13, .semibold)).foregroundStyle(Theme.textPrimary)
            Text(detail).font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .textSelection(.enabled)
        }
        .padding(30)
    }
}

/// Every file, with its change counts, to jump to.
private struct FileList: View {
    var files: [FileDiff]
    var comments: [DiffComment]
    var select: (FileDiff) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(files) { file in
                    FileListRow(file: file, comments: comments.filter { $0.path == file.path }.count) { select(file) }
                }
            }
            .padding(8)
        }
        .background(Theme.chrome.opacity(0.5))
    }
}

private struct FileListRow: View {
    var file: FileDiff
    var comments: Int
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                StatusBadge(status: file.status)
                VStack(alignment: .leading, spacing: 1) {
                    Text((file.path as NSString).lastPathComponent)
                        .font(Theme.ui(12, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    let folder = (file.path as NSString).deletingLastPathComponent
                    if !folder.isEmpty {
                        Text(folder).font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary)
                            .lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: 4)
                if comments > 0 {
                    Label("\(comments)", systemImage: "text.bubble.fill")
                        .font(Theme.ui(10, .semibold)).foregroundStyle(Theme.accent)
                        .labelStyle(.titleAndIcon)
                }
                VStack(alignment: .trailing, spacing: 0) {
                    if file.additions > 0 { Text("+\(file.additions)").foregroundStyle(Theme.clean) }
                    if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(Theme.danger) }
                }
                .font(Theme.ui(10, .medium).monospacedDigit())
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { hovering = $0 }
        .help(file.oldPath.map { $0 != file.path ? "\($0) → \(file.path)" : file.path } ?? file.path)
    }
}

/// A, M, D or R, tinted.
private struct StatusBadge: View {
    var status: FileDiff.Status

    var body: some View {
        Text(status.letter)
            .font(Theme.mono(9.5, .bold))
            .foregroundStyle(color)
            .frame(width: Theme.scaled(16), height: Theme.scaled(16))
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.14)))
            .help(status.rawValue.capitalized)
    }

    private var color: Color {
        switch status {
        case .added: return Theme.clean
        case .deleted: return Theme.danger
        case .modified: return Theme.busy
        case .renamed: return Theme.textSecondary
        }
    }
}

/// Pinned over a file's lines while it scrolls past.
private struct FileHeader: View {
    var file: FileDiff
    var collapsed: Bool
    var comments: Int
    var toggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(Theme.ui(9, .bold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help(collapsed ? "Show this file" : "Fold this file")
            StatusBadge(status: file.status)
            if let old = file.oldPath, file.status == .renamed, old != file.path {
                Text(old).font(Theme.mono(11.5)).foregroundStyle(Theme.textTertiary).lineLimit(1).truncationMode(.head)
                Image(systemName: "arrow.right").font(Theme.ui(9)).foregroundStyle(Theme.textTertiary)
            }
            Text(file.path).font(Theme.mono(11.5, .medium)).foregroundStyle(Theme.textPrimary)
                .lineLimit(1).truncationMode(.head)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            if comments > 0 {
                Label("\(comments)", systemImage: "text.bubble.fill")
                    .font(Theme.ui(10.5, .semibold)).foregroundStyle(Theme.accent)
            }
            DiffStatLabel(stat: DiffStat(files: 1, additions: file.additions, deletions: file.deletions), showFiles: false)
            CopyButton(text: file.path)
        }
        .padding(.horizontal, 10)
        .frame(height: Theme.scaled(34))
        .background(Theme.surfaceRaised)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: collapsed ? 8 : 0,
                                          bottomTrailingRadius: collapsed ? 8 : 0, topTrailingRadius: 8))
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: collapsed ? 8 : 0,
                                        bottomTrailingRadius: collapsed ? 8 : 0, topTrailingRadius: 8)
            .stroke(Theme.hairline, lineWidth: 0.5))
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: toggle)
    }
}

private struct HunkHeader: View {
    var hunk: DiffHunk

    var body: some View {
        Text(hunk.header)
            .font(Theme.mono(11))
            .foregroundStyle(Theme.textTertiary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Theme.fillSubtle)
    }
}

/// One line: both line numbers, the sign, the code, and on hover a + to
/// comment on it.
private struct DiffLineRow: View {
    var line: DiffLine
    var commentable: Bool
    var comment: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    number(line.oldNumber)
                    number(line.newNumber)
                }
                if commentable && hovering {
                    Button(action: comment) {
                        Image(systemName: "plus")
                            .font(Theme.ui(9.5, .bold))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: Theme.scaled(17), height: Theme.scaled(17))
                            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.accent))
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .help("Comment on this line")
                    .padding(.leading, 4)
                }
            }
            Text(sign)
                .font(Theme.mono(11.5))
                .foregroundStyle(signColor)
                .frame(width: Theme.scaled(16))
            Text(line.text.isEmpty ? " " : line.text)
                .font(line.kind == .note ? Theme.ui(11, .regular).italic() : Theme.mono(11.5))
                .foregroundStyle(line.kind == .note ? Theme.textTertiary : Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.vertical, 1)
        .padding(.trailing, 10)
        .background(background)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .font(Theme.mono(10.5))
            .foregroundStyle(Theme.textTertiary)
            .frame(width: Theme.scaled(40), alignment: .trailing)
            .padding(.trailing, 4)
    }

    private var sign: String {
        switch line.kind {
        case .added: return "+"
        case .removed: return "−"
        case .context, .note: return " "
        }
    }

    private var signColor: Color {
        switch line.kind {
        case .added: return Theme.clean
        case .removed: return Theme.danger
        default: return Theme.textTertiary
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: return Theme.clean.opacity(hovering ? 0.2 : 0.12)
        case .removed: return Theme.danger.opacity(hovering ? 0.16 : 0.09)
        default: return hovering ? Theme.fillSubtle : .clear
        }
    }
}

/// A comment the person left, under its line, until they send it.
private struct CommentCard: View {
    var comment: DiffComment
    var edit: () -> Void
    var remove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "person.crop.circle.fill").font(Theme.ui(15)).foregroundStyle(Theme.textTertiary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("You").font(Theme.ui(11.5, .semibold)).foregroundStyle(Theme.textPrimary)
                    Text("Not sent yet").font(Theme.ui(10.5)).foregroundStyle(Theme.textTertiary)
                }
                Text(comment.text).font(Theme.ui(12.5)).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            PanelIconButton(systemName: "pencil", help: "Edit comment", action: edit)
            PanelIconButton(systemName: "trash", help: "Delete comment", action: remove)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.canvas))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.accent.opacity(0.35), lineWidth: 1))
        .padding(.vertical, 6)
        .padding(.leading, Theme.scaled(104))
        .padding(.trailing, 12)
    }
}

/// The box a comment is written in, under the line it is about.
private struct CommentComposer: View {
    var initial: String
    var save: (String) -> Void
    var cancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextField("Leave a comment for the thread…", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.ui(12.5))
                .lineLimit(2...8)
                .focused($focused)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.canvas))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.hairlineStrong, lineWidth: 0.5))
                .onSubmit(commit)
            HStack(spacing: 8) {
                Button("Cancel", action: cancel)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                    .pointingHandCursor()
                    .help("Discard this comment (Esc)")
                Button(initial.isEmpty ? "Comment" : "Save", action: commit)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(trimmed.isEmpty)
                    .pointingHandCursor()
                    .help("Keep this comment to send with the others (↩)")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surfaceRaised))
        .padding(.vertical, 6)
        .padding(.leading, Theme.scaled(104))
        .padding(.trailing, 12)
        .onAppear {
            text = initial
            focused = true
        }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func commit() {
        guard !trimmed.isEmpty else { return }
        save(trimmed)
    }
}

// MARK: - Presenting

/// The diff sheet for the model's open request, wired to its thread.
struct DiffSheet: View {
    var model: ProjectsModel
    var request: DiffRequest

    var body: some View {
        if let project = model.projects.first(where: { $0.id == request.projectID }),
           let thread = project.conversation(request.threadID) {
            DiffView(
                title: thread.title,
                request: request,
                hasTurn: thread.messages.contains { $0.changes != nil },
                load: { scope in
                    try await project.engine.diff(scope, in: request.threadID, turn: scope == .turn ? request.turn : nil)
                },
                send: { comments, scope, note in
                    Task {
                        await project.engine.personComments(comments, scope: scope, note: note, in: request.threadID)
                        await project.refresh()
                    }
                },
                close: { model.diff = nil }
            )
            .closesOnOutsideClick { model.diff = nil }
        }
    }
}

extension ProjectsModel {
    /// Opens a thread's changes: the newest changed turn when it has one,
    /// else its branch.
    func showChanges(of threadID: String, in project: ProjectHandle, scope: DiffScope? = nil, turn: String? = nil) {
        let hasTurn = project.conversation(threadID)?.messages.contains { $0.changes != nil } ?? false
        diff = DiffRequest(projectID: project.id, threadID: threadID, scope: scope ?? (hasTurn ? .turn : .branch), turn: turn)
    }
}

extension ProjectWindows {
    /// The diff of the demo's Apple Pay thread, with a comment left, for the
    /// `--snapshot-diff` harness.
    @MainActor
    public static func diff(model: ProjectsModel) -> some View {
        let request = DiffRequest(projectID: "p-demo", threadID: "t-payments", scope: .turn)
        let key = DiffDrafts.key(request, scope: .turn)
        let files = UnifiedDiff.parse(Demo.turnDiff)
        if DiffDrafts.shared.comments[key] == nil, let file = files.first {
            DiffDrafts.shared.comments[key] = [
                DiffComment(path: file.path, line: 9, side: .new, code: "    ? [\"apple_pay\", \"card\"]",
                            text: "Put card first: most people still pay by card, and it should be the default."),
            ]
        }
        return DiffView(title: "Add Apple Pay to checkout", request: request, hasTurn: true,
                        load: { _ in files }, send: { _, _, _ in }, close: {})
            .frame(width: 1180, height: 780)
    }
}
