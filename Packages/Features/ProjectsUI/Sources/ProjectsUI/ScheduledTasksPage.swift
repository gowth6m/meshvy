import DesignSystem
import ProjectKit
import SwiftUI

// MARK: - Model

extension ProjectsModel {
    public func addSchedule(_ task: ScheduledTask, in project: ProjectHandle) {
        Task {
            await project.engine.addSchedule(task)
            await project.refresh()
        }
    }

    public func updateSchedule(_ task: ScheduledTask, in project: ProjectHandle) {
        Task {
            await project.engine.updateSchedule(task)
            await project.refresh()
        }
    }

    public func setScheduleEnabled(_ id: String, _ enabled: Bool, in project: ProjectHandle) {
        Task {
            await project.engine.setScheduleEnabled(id, enabled)
            await project.refresh()
        }
    }

    public func deleteSchedule(_ id: String, in project: ProjectHandle) {
        Task {
            await project.engine.deleteSchedule(id)
            await project.refresh()
        }
    }

    /// Runs a task now; the run shows in the project chat.
    public func runScheduleNow(_ id: String, in project: ProjectHandle) {
        Task {
            await project.engine.runScheduleNow(id)
            await project.refresh()
        }
    }
}

// MARK: - Page

/// Project settings ▸ Scheduled: prompts that wake the coordinator at set
/// times. The list, or one task being made or edited.
struct ScheduledTasksPage: View {
    var model: ProjectsModel
    var project: ProjectHandle
    /// The task being edited; a new one has an id not in the list yet.
    @State private var editing: ScheduledTask?

    var body: some View {
        if let editing {
            ScheduleEditor(
                task: editing,
                isNew: !project.state.schedules.contains { $0.id == editing.id },
                save: { task in
                    if project.state.schedules.contains(where: { $0.id == task.id }) {
                        model.updateSchedule(task, in: project)
                    } else {
                        model.addSchedule(task, in: project)
                    }
                    self.editing = nil
                },
                cancel: { self.editing = nil }
            )
        } else {
            list
        }
    }

    private var list: some View {
        Page {
            HStack(alignment: .top) {
                PageHeader(title: "Scheduled",
                           subtitle: "Prompts that wake the coordinator at set times, such as “every weekday at 9, triage new issues”. It answers in the project chat or starts threads, as it would for a message.")
                Spacer(minLength: 16)
                ChipButton(title: "New task", icon: "plus") { editing = Self.blank() }
            }

            let tasks = project.state.schedules
            if tasks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No scheduled tasks yet.")
                        .font(Theme.ui(13)).foregroundStyle(Theme.textSecondary)
                    Text("Make one here, or ask the coordinator in the project chat, for example “every Monday at 9, summarise last week's pull requests”.")
                        .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(tasks) { task in
                        ScheduleRow(
                            task: task,
                            enabled: Binding(
                                get: { task.enabled },
                                set: { model.setScheduleEnabled(task.id, $0, in: project) }
                            ),
                            edit: { editing = task },
                            runNow: { model.runScheduleNow(task.id, in: project) },
                            delete: { model.deleteSchedule(task.id, in: project) }
                        )
                    }
                }
            }

            Divider().overlay(Theme.hairline)
            Text("Tasks run while OpenConvoy is open. A run missed while it was closed or the Mac was asleep happens once, when OpenConvoy next can. Times are this Mac's time zone, \(TimeZone.current.identifier).")
                .font(Theme.ui(11.5)).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func blank() -> ScheduledTask {
        ScheduledTask(title: "", prompt: "", schedule: .weekdays(hour: 9))
    }
}

private struct ScheduleRow: View {
    var task: ScheduledTask
    @Binding var enabled: Bool
    var edit: () -> Void
    var runNow: () -> Void
    var delete: () -> Void
    @State private var confirmDelete = false
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("", isOn: $enabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .pointingHandCursor()
                .help(task.enabled ? "Pause" : "Resume")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(task.title.isEmpty ? "Untitled" : task.title)
                        .font(Theme.ui(13, .medium))
                        .foregroundStyle(task.enabled ? Theme.textPrimary : Theme.textTertiary)
                        .lineLimit(1)
                    if task.origin == .coordinator {
                        Text("Set up by the coordinator")
                            .font(Theme.ui(10.5))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Theme.fill))
                            .help("It runs as the coordinator's own request. Edit it to make it yours.")
                    }
                }
                Text(timing)
                    .font(Theme.ui(12)).foregroundStyle(Theme.textSecondary)
                Text(task.prompt)
                    .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Menu {
                Button("Run now", action: runNow)
                Button("Edit…", action: edit)
                Divider()
                Button("Delete…", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis")
                    .font(Theme.ui(12, .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 26, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointingHandCursor()
            .help("More")
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.fill.opacity(0.5) : .clear))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: edit)
        .confirmationDialog("Delete “\(task.title)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive, action: delete)
        } message: {
            Text("It stops running. Runs it already made stay in the project chat.")
        }
    }

    /// "Every weekday at 9:00 AM · Next tomorrow at 9:00 AM · Last ran 2 hours ago"
    private var timing: String {
        var parts = [task.schedule.summary()]
        if task.enabled, let next = task.nextRunAt {
            parts.append("Next " + Self.when(next))
        } else if !task.enabled {
            parts.append(task.schedule.frequency == .once && task.lastRunAt != nil ? "Done" : "Paused")
        }
        if let last = task.lastRunAt {
            parts.append("Last ran " + UsageFormat.relative(last))
        }
        return parts.joined(separator: " · ")
    }

    static func when(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date).lowercasedFirstIfRelative
    }
}

private extension String {
    /// "Tomorrow at 9:00" reads better mid-line as "tomorrow at 9:00".
    var lowercasedFirstIfRelative: String {
        for word in ["Today", "Tomorrow", "Yesterday"] where hasPrefix(word) {
            return word.lowercased() + dropFirst(word.count)
        }
        return self
    }
}

// MARK: - Editor

private struct ScheduleEditor: View {
    @State var task: ScheduledTask
    var isNew: Bool
    var save: (ScheduledTask) -> Void
    var cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Page {
                HStack(spacing: 8) {
                    Button(action: cancel) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").font(Theme.ui(11, .semibold))
                            Text("Scheduled").font(Theme.ui(12.5))
                        }
                        .foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    Text("/").foregroundStyle(Theme.textTertiary)
                    Text(isNew ? "New task" : (task.title.isEmpty ? "Untitled" : task.title))
                        .font(Theme.ui(12.5)).foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }

                FormField(label: "Name") {
                    TextField("Triage new issues", text: $task.title).boxedField()
                }

                VStack(alignment: .leading, spacing: 6) {
                    GroupTitle(title: "What the coordinator does each time",
                               detail: "Write it as you would a message: what to check, where, and what to report or start. It sees nothing else.")
                    LimitedTextEditor(
                        placeholder: "Look at GitHub issues opened since the last run. Label each one, start a thread for anything that is a quick fix, and post a short summary.",
                        text: $task.prompt, limit: ScheduledTask.promptLimit, height: 120)
                }

                VStack(alignment: .leading, spacing: 10) {
                    GroupTitle(title: "When")
                    Picker("", selection: frequency) {
                        ForEach(Schedule.Frequency.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 420)

                    HStack(spacing: 10) { whenControls }
                        .font(Theme.ui(12.5))

                    Text(preview)
                        .font(Theme.ui(12)).foregroundStyle(Theme.textTertiary)
                }

                ToggleRow(title: "On", detail: "Paused tasks keep their settings but don't run.", isOn: $task.enabled)
            }

            HStack(spacing: 8) {
                Spacer()
                SecondaryButton(title: "Cancel", action: cancel)
                PrimaryButton(title: isNew ? "Add task" : "Save", isEnabled: canSave) { save(cleaned) }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
        }
    }

    @ViewBuilder private var whenControls: some View {
        switch task.schedule.frequency {
        case .once:
            Text("On").foregroundStyle(Theme.textSecondary)
            DatePicker("", selection: onceDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
                .fixedSize()
        case .hourly:
            Text("At").foregroundStyle(Theme.textSecondary)
            Picker("", selection: $task.schedule.minute) {
                ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { Text(String(format: ":%02d", $0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Text("past every hour").foregroundStyle(Theme.textSecondary)
        case .daily, .weekdays:
            Text("At").foregroundStyle(Theme.textSecondary)
            timePicker
        case .weekly:
            Text("Every").foregroundStyle(Theme.textSecondary)
            Picker("", selection: $task.schedule.weekday) {
                // Monday first, Sunday last.
                ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { Text(Schedule.weekdayName($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Text("at").foregroundStyle(Theme.textSecondary)
            timePicker
        }
    }

    private var timePicker: some View {
        DatePicker("", selection: time, displayedComponents: .hourAndMinute)
            .labelsHidden()
            .fixedSize()
    }

    /// Switching frequency keeps the time; a one-off starts tomorrow at it.
    private var frequency: Binding<Schedule.Frequency> {
        Binding(
            get: { task.schedule.frequency },
            set: { value in
                task.schedule.frequency = value
                if value == .once, (task.schedule.date ?? .distantPast) <= Date() {
                    let calendar = Calendar.current
                    let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                    task.schedule.date = calendar.date(bySettingHour: task.schedule.hour, minute: task.schedule.minute, second: 0, of: tomorrow)
                }
            }
        )
    }

    private var time: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: task.schedule.hour, minute: task.schedule.minute, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                task.schedule.hour = parts.hour ?? 9
                task.schedule.minute = parts.minute ?? 0
            }
        )
    }

    private var onceDate: Binding<Date> {
        Binding(
            get: { task.schedule.date ?? Date().addingTimeInterval(3600) },
            set: { task.schedule.date = $0 }
        )
    }

    private var preview: String {
        guard task.enabled else { return "Paused: it won't run until you turn it on." }
        guard let next = task.schedule.next(after: Date()) else { return "That time has passed." }
        return "Next run " + ScheduleRow.when(next) + "."
    }

    private var cleaned: ScheduledTask {
        var task = task
        task.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        task.prompt = task.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if task.title.isEmpty {
            task.title = String(task.prompt.split(whereSeparator: \.isNewline).first?.prefix(40) ?? "Scheduled task")
        }
        return task
    }

    private var canSave: Bool {
        let prompt = task.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, prompt.count <= ScheduledTask.promptLimit else { return false }
        if task.schedule.frequency == .once { return (task.schedule.date ?? .distantPast) > Date() || !task.enabled }
        return true
    }
}
