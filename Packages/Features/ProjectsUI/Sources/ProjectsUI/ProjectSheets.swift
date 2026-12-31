import AppKit
import DesignSystem
import ProjectKit
import SwiftUI
import UniformTypeIdentifiers

/// Starts a project: a name and icon, what to work on first, and any files or
/// folders it should know about. Models and the rest live in Project settings.
struct NewProjectSheet: View {
    var model: ProjectsModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var icon = ProjectSettings.defaultIcon
    @State private var firstAsk = ""
    @State private var folders: [String] = []
    @State private var files: [String] = []
    @State private var dropping = false
    @State private var pickingRepositories = false
    @FocusState private var nameFocused: Bool

    init(model: ProjectsModel, folders: [String] = [], files: [String] = []) {
        self.model = model
        _folders = State(initialValue: folders)
        _files = State(initialValue: files)
    }

    private var canCreate: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("New project").font(Theme.ui(18, .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark").font(Theme.ui(13, .medium)).foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)
                .help("Close (esc)")
            }
            .padding(.bottom, 18)

            label("Name")
            HStack(spacing: 8) {
                ProjectIconButton(icon: $icon)
                TextField("API performance", text: $name)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(14))
                    .focused($nameFocused)
                    .onSubmit { if canCreate { create() } }
            }
            .padding(.horizontal, 6)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(nameFocused ? Theme.accent : Theme.hairline, lineWidth: nameFocused ? 1.5 : 1))
            .padding(.bottom, 20)

            label("What do you want to work on?", optional: true)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $firstAsk)
                    .font(Theme.ui(13.5))
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 8)
                if firstAsk.isEmpty {
                    Text("Research what customers say about our product")
                        .font(Theme.ui(13.5)).foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 80)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 1))
            .padding(.bottom, 6)
            Text("Sent to the coordinator as the first message, and kept as the project's initial goal.")
                .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                .padding(.bottom, 20)

            context
                .padding(.bottom, 22)

            HStack(spacing: 8) {
                Spacer()
                SecondaryButton(title: "Cancel") { dismiss() }
                    .pointingHandCursor()
                PrimaryButton(title: "Create project", isEnabled: canCreate) { create() }
            }
        }
        .padding(22)
        .frame(width: 520)
        .background(Theme.surfaceSunken)
        .tint(Theme.accent)
        .onAppear { nameFocused = true }
    }

    private func label(_ text: String, optional: Bool = false) -> some View {
        HStack(spacing: 5) {
            Text(text).font(Theme.ui(13, .medium)).foregroundStyle(Theme.textPrimary)
            if optional { Text("(optional)").font(Theme.ui(12)).foregroundStyle(Theme.textTertiary) }
        }
        .padding(.bottom, 8)
    }

    /// Folders become the project's folders; files become context files.
    private var context: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                label("Context", optional: true).padding(.bottom, -8)
                Spacer()
                Menu {
                    Button("Add GitHub Repositories…") { pickingRepositories = true }
                    Divider()
                    Button("Add Folders…") { choose(directories: true) }
                    Button("Add Files…") { choose(directories: false) }
                } label: {
                    Image(systemName: "plus").font(Theme.ui(14, .regular)).foregroundStyle(Theme.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .pointingHandCursor()
                .help("Add GitHub repositories, files or folders")
                .popover(isPresented: $pickingRepositories, arrowEdge: .bottom) {
                    RepositoryPicker(model: model, added: Set(folders.compactMap { GitHubRepositories.fullName(ofFolder: $0) })) { fullName in
                        toggleRepository(fullName, in: &folders, model: model)
                    }
                }
            }

            ForEach(folders, id: \.self) { path in
                let isGitHub = GitHubRepositories.fullName(ofFolder: path) != nil
                contextRow(path, icon: isGitHub || GitRepository.isRepository(path) ? "arrow.triangle.branch" : "folder",
                           note: model.cloneNote(for: path)) {
                    folders.removeAll { $0 == path }
                }
            }
            ForEach(files, id: \.self) { path in
                contextRow(path, icon: "doc.text") { files.removeAll { $0 == path } }
            }

            Button {
                choose(directories: true)
            } label: {
                Text(folders.isEmpty && files.isEmpty ? "Drop in files or folders, or add a GitHub repository with +" : "Drop more, or add with +")
                    .font(Theme.ui(13)).foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 8).fill(dropping ? Theme.fill : Color.clear))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(dropping ? Theme.accent : Theme.hairlineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface.opacity(0.45)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            DroppedPaths.load(providers) { urls in urls.forEach(add) }
            return true
        }
    }

    private func contextRow(_ path: String, icon: String, note: String? = nil, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(Theme.ui(12)).foregroundStyle(Theme.textTertiary).frame(width: 16)
            Text(GitRepository.display(path)).font(Theme.ui(12.5)).foregroundStyle(Theme.textPrimary)
                .lineLimit(1).truncationMode(.middle).help(path)
            if let note {
                Text(note).font(Theme.ui(11)).foregroundStyle(note.hasPrefix("Clone failed") ? Theme.danger : Theme.textTertiary)
                    .lineLimit(1).truncationMode(.tail).help(note)
            }
            Spacer()
            Button(action: remove) {
                Image(systemName: "xmark").font(Theme.ui(11, .medium)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help("Remove")
        }
    }

    private func add(_ url: URL) {
        if DroppedPaths.isDirectory(url) {
            if !folders.contains(url.path) { folders.append(url.path) }
        } else if !files.contains(url.path) {
            files.append(url.path)
        }
    }

    private func choose(directories: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directories
        panel.canChooseFiles = !directories
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(add)
    }

    private func create() {
        let (coordinator, thread) = model.defaultModels()
        let ask = firstAsk.trimmingCharacters(in: .whitespacesAndNewlines)
        let settings = ProjectSettings(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon,
            goal: String(ask.prefix(ProjectSettings.goalLimit)),
            folders: folders,
            contextFiles: files,
            coordinatorModel: coordinator,
            threadModel: thread
        )
        model.createProject(settings, firstMessage: ask)
        dismiss()
    }
}

/// A project's icon: an SF Symbol in a soft square.
struct ProjectIcon: View {
    var name: String
    var size: CGFloat = 26
    var tint: Color = Theme.accent

    var body: some View {
        Image(systemName: Self.valid(name))
            .font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.27).fill(tint.opacity(0.14)))
    }

    static func valid(_ name: String) -> String {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? ProjectSettings.defaultIcon : name
    }

    static let choices = [
        "folder", "chevron.left.forwardslash.chevron.right", "terminal", "server.rack", "cloud", "globe",
        "iphone", "desktopcomputer", "cart", "creditcard", "chart.bar", "chart.line.uptrend.xyaxis",
        "doc.text", "book", "graduationcap", "briefcase", "building.2", "person.2",
        "bubble.left.and.bubble.right", "magnifyingglass", "ladybug", "hammer", "wrench.and.screwdriver", "paintbrush",
        "paintpalette", "camera", "music.note", "gamecontroller", "cube", "shippingbox",
        "lock", "key", "bolt", "flame", "leaf", "flask",
        "sparkles", "star", "heart", "flag", "map", "airplane",
    ]
}

/// The icon in a field; click to choose another.
struct ProjectIconButton: View {
    @Binding var icon: String
    @State private var open = false

    var body: some View {
        Button {
            open = true
        } label: {
            ProjectIcon(name: icon, size: 26, tint: Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help("Choose an icon")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 6), count: 6), spacing: 6) {
                ForEach(ProjectIcon.choices, id: \.self) { choice in
                    Button {
                        icon = choice
                        open = false
                    } label: {
                        Image(systemName: choice)
                            .font(Theme.ui(14))
                            .foregroundStyle(choice == icon ? Theme.onAccent : Theme.textSecondary)
                            .frame(width: 32, height: 32)
                            .background(RoundedRectangle(cornerRadius: 7).fill(choice == icon ? Theme.accent : Theme.fillSubtle))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .help(choice)
                }
            }
            .padding(12)
        }
    }
}

struct AddModelButton: View {
    var model: ProjectsModel
    var onSelect: (ModelChoice) -> Void
    @State private var open = false

    var body: some View {
        Button("Add Model…") { open = true }
            .pointingHandCursor()
            .buttonStyle(.link)
            .font(Theme.ui(11.5))
            .popover(isPresented: $open, arrowEdge: .bottom) {
                ModelPicker(model: model, current: nil) { choice in
                    open = false
                    onSelect(choice)
                }
            }
    }
}

/// Items laid out in rows that wrap.
struct FlowRow<Item: Hashable, Content: View>: View {
    var items: [Item]
    @ViewBuilder var content: (Item) -> Content

    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(items, id: \.self) { content($0) }
        }
    }
}

private struct WrapLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 480
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += line + spacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return CGSize(width: min(widest, width), height: subviews.isEmpty ? 0 : y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += line + spacing
                x = bounds.minX
                line = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

