import AppKit
import DesignSystem
import ProjectKit
import SwiftUI

/// The fields a project is made of, shared by the new-project and settings sheets.
struct ProjectForm: View {
    var model: ProjectsModel
    @Binding var settings: ProjectSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            FormField(label: "Name") {
                TextField("Payments revamp", text: $settings.name).boxedField()
            }
            FormField(label: "Goal", hint: "One line the coordinator works toward.") {
                TextField("Ship the new checkout by Friday", text: $settings.goal).boxedField()
            }
            FormField(label: "Folders", hint: "Usually repository checkouts. Each thread gets its own git worktree of them.") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(settings.folders.enumerated()), id: \.offset) { index, folder in
                        HStack {
                            Image(systemName: "folder").foregroundStyle(Theme.textTertiary)
                            Text(folder).font(Theme.mono(11)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button {
                                settings.folders.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .pointingHandCursor()
                            .buttonStyle(.borderless)
                        }
                    }
                    Button("Add Folder…") { addFolders() }
                        .pointingHandCursor()
                        .buttonStyle(.link)
                        .font(Theme.ui(11.5))
                }
            }
            FormField(label: "Coordinator model", hint: "Talks to you, plans, and starts threads.") {
                ModelMenu(model: model, current: settings.coordinatorModel) { settings.coordinatorModel = $0 }
            }
            FormField(label: "Thread model", hint: "What a new thread runs on unless you or the task ask for another.") {
                ModelMenu(model: model, current: settings.threadModel) { settings.threadModel = $0 }
            }
            FormField(label: "Other models threads may use", hint: "The coordinator may pick one of these for a thread when the task suits it, such as a cheap model for a quick lookup.") {
                VStack(alignment: .leading, spacing: 6) {
                    FlowRow(items: settings.allowedThreadModels) { choice in
                        HStack(spacing: 2) {
                            ModelBadge(model: choice)
                            Button {
                                settings.allowedThreadModels.removeAll { $0 == choice }
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textTertiary)
                            }
                            .pointingHandCursor()
                            .buttonStyle(.plain)
                        }
                    }
                    AddModelButton(model: model) { choice in
                        if !settings.allowedThreadModels.contains(choice) { settings.allowedThreadModels.append(choice) }
                    }
                }
            }
            FormField(label: "Instructions", hint: "Standing rules every coordinator and thread turn is given.") {
                TextEditor(text: $settings.instructions)
                    .font(Theme.ui(12))
                    .scrollContentBackground(.hidden)
                    .frame(height: 90)
                    .boxedField()
            }
            HStack(spacing: 18) {
                Stepper("Up to \(settings.maxRunningThreads) threads at once", value: $settings.maxRunningThreads, in: 1...16)
                    .font(Theme.ui(12))
                Toggle("API threads may run commands", isOn: $settings.allowCommands)
                    .pointingHandCursor()
                    .toggleStyle(.checkbox)
                    .font(Theme.ui(12))
            }
        }
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !settings.folders.contains(url.path) {
            settings.folders.append(url.path)
        }
    }
}

private struct AddModelButton: View {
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

/// Starts a project.
struct NewProjectSheet: View {
    var model: ProjectsModel
    @Environment(\.dismiss) private var dismiss
    @State private var settings: ProjectSettings

    init(model: ProjectsModel) {
        self.model = model
        let (coordinator, thread) = model.defaultModels()
        _settings = State(initialValue: ProjectSettings(name: "", coordinatorModel: coordinator, threadModel: thread))
    }

    var body: some View {
        SheetFrame(
            title: "New project",
            subtitle: "A coordinator you talk to, and threads it starts for each piece of work. Each can run on a different model."
        ) {
            ProjectForm(model: model, settings: $settings)
        } footer: {
            Spacer()
            SecondaryButton(title: "Cancel") { dismiss() }
            PrimaryButton(title: "Create Project", isEnabled: !settings.name.trimmingCharacters(in: .whitespaces).isEmpty) {
                model.createProject(settings)
                dismiss()
            }
        }
    }
}

/// Changes a project's settings, or deletes it.
struct ProjectSettingsSheet: View {
    var model: ProjectsModel
    var project: ProjectHandle
    @Environment(\.dismiss) private var dismiss
    @State private var settings: ProjectSettings
    @State private var confirmDelete = false

    init(model: ProjectsModel, project: ProjectHandle) {
        self.model = model
        self.project = project
        _settings = State(initialValue: project.state.settings)
    }

    var body: some View {
        SheetFrame(title: "Project settings", subtitle: project.name) {
            ProjectForm(model: model, settings: $settings)
        } footer: {
            Button("Delete Project…", role: .destructive) { confirmDelete = true }
                .pointingHandCursor()
                .buttonStyle(.link)
                .foregroundStyle(Theme.danger)
            Spacer()
            SecondaryButton(title: "Cancel") { dismiss() }
            PrimaryButton(title: "Save", isEnabled: !settings.name.trimmingCharacters(in: .whitespaces).isEmpty) {
                model.update(settings, in: project)
                dismiss()
            }
        }
        .confirmationDialog("Delete \(project.name)?", isPresented: $confirmDelete) {
            Button("Delete Project", role: .destructive) {
                model.deleteProject(project.id)
                dismiss()
            }
        } message: {
            Text("Its chats and memory are removed. Your folders and the threads' worktrees are left alone.")
        }
    }
}
