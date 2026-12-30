import Foundation

/// Scheduled tasks: prompts that wake the coordinator at set times, such as
/// "every weekday at 9, triage new issues". A run is one more wake for the
/// coordinator, so it answers in the project chat or starts threads exactly
/// as it would for a message.
///
/// Runs happen only while OpenConvoy is open. A run that came due while it was
/// closed or the Mac slept runs once when the scheduler next looks, however
/// many times it was missed.
extension ProjectEngine {
    /// How long the scheduler sleeps at most between looks, so a changed
    /// clock or a Mac waking from sleep is noticed soon.
    static let schedulerTick: TimeInterval = 60
    /// A run this late is told it was missed.
    static let lateAfter: TimeInterval = 120

    // MARK: - Running

    /// Starts watching the schedules. Anything already due runs now. The app
    /// calls it once a project is open; tests drive `runDueSchedules`.
    public func startScheduler() {
        scheduler?.cancel()
        runDueSchedules()
        scheduler = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.secondsUntilNextLook() else { return }
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.runDueSchedules()
            }
        }
    }

    /// Reads schedules in another calendar or time zone; for tests.
    func setCalendar(_ calendar: Calendar) {
        scheduleCalendar = calendar
    }

    public func stopScheduler() {
        scheduler?.cancel()
        scheduler = nil
    }

    private func secondsUntilNextLook() -> TimeInterval {
        let now = clock()
        let soonest = state.schedules.compactMap { $0.enabled ? $0.nextRunAt : nil }.min()
        guard let soonest else { return Self.schedulerTick }
        return min(Self.schedulerTick, max(1, soonest.timeIntervalSince(now)))
    }

    /// Runs every task that is due and works out when each runs next.
    /// Returns the ids that ran.
    @discardableResult
    func runDueSchedules() -> [String] {
        let now = clock()
        var ran: [String] = []
        var dirty = false
        for index in state.schedules.indices {
            let task = state.schedules[index]
            guard task.enabled else { continue }
            guard let due = task.nextRunAt else {
                // Made or loaded without a next run: work it out.
                dirty = true
                state.schedules[index].nextRunAt = task.schedule.next(after: now, calendar: scheduleCalendar)
                if state.schedules[index].nextRunAt == nil && task.schedule.frequency == .once {
                    state.schedules[index].enabled = false
                }
                continue
            }
            guard due <= now else { continue }
            dirty = true
            if !state.isArchived {
                fire(task, late: now.timeIntervalSince(due) > Self.lateAfter ? due : nil)
                ran.append(task.id)
            }
            state.schedules[index].lastRunAt = state.isArchived ? task.lastRunAt : now
            state.schedules[index].nextRunAt = task.schedule.next(after: now, calendar: scheduleCalendar)
            if task.schedule.frequency == .once {
                state.schedules[index].enabled = false
                state.schedules[index].nextRunAt = nil
            }
        }
        if dirty {
            save()
            changed(Conversation.coordinatorID)
        }
        return ran
    }

    /// Wakes the coordinator with the task. A run still waiting from last
    /// time isn't queued twice.
    private func fire(_ task: ScheduledTask, late due: Date?) {
        let coordinator = Conversation.coordinatorID
        let waiting = pending[coordinator]?.contains { $0.kind == .scheduled && $0.fromTitle == task.title } ?? false
        guard !waiting else { return }
        let now = clock()
        state.update(coordinator) {
            $0.messages.append(ChatMessage(at: now, author: .system, kind: .relay, text: "Scheduled task \"\(task.title)\" ran."))
            $0.resolvedAt = nil
        }
        changed(coordinator)
        var text = task.prompt
        if let due {
            text += "\n\n(This run was due at \(Self.localTime(due, calendar: scheduleCalendar)) while OpenConvoy was closed or the Mac was asleep, so it runs now instead.)"
        }
        let origin = Author(kind: task.origin == .person ? .person : .coordinator)
        deliver(Wake(kind: .scheduled, at: now, text: text, from: origin, fromTitle: task.title), to: coordinator)
    }

    // MARK: - The person, from Project settings

    /// Adds a task the person made. Returns it with its next run filled in.
    @discardableResult
    public func addSchedule(_ task: ScheduledTask) -> ScheduledTask {
        var task = task
        task.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        task.nextRunAt = task.enabled ? task.schedule.next(after: clock(), calendar: scheduleCalendar) : nil
        state.schedules.append(task)
        save()
        changed(Conversation.coordinatorID)
        return task
    }

    /// The person edits a task. It then carries their authority, whoever made it.
    public func updateSchedule(_ task: ScheduledTask) {
        guard let index = state.schedules.firstIndex(where: { $0.id == task.id }) else { return }
        var task = task
        task.origin = .person
        task.nextRunAt = task.enabled ? task.schedule.next(after: clock(), calendar: scheduleCalendar) : nil
        state.schedules[index] = task
        save()
        changed(Conversation.coordinatorID)
    }

    public func setScheduleEnabled(_ id: String, _ enabled: Bool) {
        guard let index = state.schedules.firstIndex(where: { $0.id == id }) else { return }
        state.schedules[index].enabled = enabled
        state.schedules[index].nextRunAt = enabled
            ? state.schedules[index].schedule.next(after: clock(), calendar: scheduleCalendar) : nil
        save()
        changed(Conversation.coordinatorID)
    }

    public func deleteSchedule(_ id: String) {
        state.schedules.removeAll { $0.id == id }
        save()
        changed(Conversation.coordinatorID)
    }

    /// Runs a task now, outside its schedule. Its next run stays as it was.
    public func runScheduleNow(_ id: String) {
        guard let index = state.schedules.firstIndex(where: { $0.id == id }), !state.isArchived else { return }
        fire(state.schedules[index], late: nil)
        state.schedules[index].lastRunAt = clock()
        save()
        changed(Conversation.coordinatorID)
    }

    // MARK: - The coordinator's tools

    /// Handles the coordinator's schedule tools; nil for any other tool.
    func scheduleTool(_ name: String, _ input: JSONValue) throws -> ToolOutput? {
        switch name {
        case "schedule_task":
            let title: String = try input.required("title")
            let prompt: String = try input.required("prompt")
            guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolInputError("Say what the task should do in prompt.") }
            guard prompt.count <= ScheduledTask.promptLimit else { throw ToolInputError("Keep prompt under \(ScheduledTask.promptLimit) characters.") }
            let schedule = try Self.schedule(from: input, now: clock(), calendar: scheduleCalendar)
            let task = addSchedule(ScheduledTask(title: title, prompt: prompt, schedule: schedule, origin: .coordinator, createdAt: clock()))
            let next = task.nextRunAt.map { Self.localTime($0, calendar: scheduleCalendar) } ?? "never"
            note("Scheduled \"\(task.title)\": \(schedule.summary(calendar: scheduleCalendar)). Change or pause it in Project settings > Scheduled.", in: Conversation.coordinatorID)
            return ToolOutput("Scheduled \(task.id) \"\(task.title)\": \(schedule.summary(calendar: scheduleCalendar)). First run \(next). Tell the person it is set up.")

        case "list_scheduled_tasks":
            guard !state.schedules.isEmpty else { return ToolOutput("No scheduled tasks.") }
            return ToolOutput(state.schedules.map { task in
                task.line + "\n  " + task.prompt.replacingOccurrences(of: "\n", with: "\n  ")
            }.joined(separator: "\n"))

        case "change_scheduled_task":
            let id: String = try input.required("task_id")
            let action: String = try input.required("action")
            guard let task = state.schedules.first(where: { $0.id == id || $0.title == id }) else {
                throw ToolInputError("No scheduled task \(id). Call list_scheduled_tasks.")
            }
            switch action {
            case "pause":
                setScheduleEnabled(task.id, false)
                note("Paused the scheduled task \"\(task.title)\".", in: Conversation.coordinatorID)
                return ToolOutput("Paused.")
            case "resume":
                guard task.schedule.frequency != .once || (task.schedule.date ?? .distantPast) > clock() else {
                    throw ToolInputError("That one-off task's time has passed. Schedule a new one.")
                }
                setScheduleEnabled(task.id, true)
                note("Resumed the scheduled task \"\(task.title)\".", in: Conversation.coordinatorID)
                return ToolOutput("Resumed.")
            case "delete":
                deleteSchedule(task.id)
                note("Deleted the scheduled task \"\(task.title)\".", in: Conversation.coordinatorID)
                return ToolOutput("Deleted.")
            default:
                throw ToolInputError("action is pause, resume or delete.")
            }

        default:
            return nil
        }
    }

    /// Reads frequency, time, weekday and date from a tool call.
    static func schedule(from input: JSONValue, now: Date, calendar: Calendar) throws -> Schedule {
        let raw: String = try input.required("frequency")
        guard let frequency = Schedule.Frequency(rawValue: raw.lowercased()) else {
            throw ToolInputError("frequency is one of \(Schedule.Frequency.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        if frequency == .once {
            guard let text = input["date"]?.string, let date = parseDate(text, calendar: calendar) else {
                throw ToolInputError("A one-off task needs date, local time, such as 2026-12-30 09:00.")
            }
            guard date > now else { throw ToolInputError("That time has passed. It is \(localTime(now, calendar: calendar)) now.") }
            return .once(date)
        }
        let (hour, minute) = try parseTime(input["time"]?.string ?? "09:00", hourly: frequency == .hourly)
        switch frequency {
        case .hourly: return .hourly(minute: minute)
        case .daily: return .daily(hour: hour, minute: minute)
        case .weekdays: return .weekdays(hour: hour, minute: minute)
        case .weekly:
            guard let name = input["weekday"]?.string, let weekday = parseWeekday(name) else {
                throw ToolInputError("A weekly task needs weekday, such as monday.")
            }
            return .weekly(weekday: weekday, hour: hour, minute: minute)
        case .once: return .once(now)  // handled above
        }
    }

    /// "09:00", "9:30", "17:05"; for hourly, ":15" or "15" also mean 15 past.
    static func parseTime(_ text: String, hourly: Bool) throws -> (Int, Int) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        if hourly, parts.count == 1, let minute = parts[0], (0...59).contains(minute) { return (0, minute) }
        if hourly, parts.count == 2, parts[0] == nil, let minute = parts[1], (0...59).contains(minute) { return (0, minute) }
        guard parts.count == 2, let hour = parts[0], let minute = parts[1], (0...23).contains(hour), (0...59).contains(minute) else {
            throw ToolInputError("time is 24-hour local time, such as 09:00 or 17:30.")
        }
        return (hour, minute)
    }

    static func parseWeekday(_ text: String) -> Int? {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        guard lower.count >= 3 else { return nil }
        return names.firstIndex { $0.hasPrefix(lower) }.map { $0 + 1 }
    }

    /// ISO 8601 with a zone, or "yyyy-MM-dd HH:mm" in local time.
    static func parseDate(_ text: String, calendar: Calendar) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: trimmed) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }

    /// "2026-12-30 09:00 (Europe/London)", for the coordinator.
    static func localTime(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(formatter.string(from: date)) (\(calendar.timeZone.identifier))"
    }
}
