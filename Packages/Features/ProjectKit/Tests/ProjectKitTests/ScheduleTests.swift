import Foundation
import Testing

@testable import ProjectKit

/// A clock the test moves by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(_ now: Date) { _now = now }
    var now: Date {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }
}

@Suite("Scheduled tasks")
struct ScheduleTests {
    static let london: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    static func date(_ text: String) -> Date {
        ProjectEngine.parseDate(text, calendar: london)!
    }

    static let claude = ModelChoice.api(.anthropic, "claude-opus-5-5")

    // MARK: - Schedule

    @Test("each frequency finds its next run in local time")
    func nextRuns() {
        let monday = Self.date("2026-12-28 10:30")  // a Monday
        let cal = Self.london
        #expect(Schedule.daily(hour: 9).next(after: monday, calendar: cal) == Self.date("2026-12-29 09:00"))
        #expect(Schedule.daily(hour: 11).next(after: monday, calendar: cal) == Self.date("2026-12-28 11:00"))
        #expect(Schedule.hourly(minute: 15).next(after: monday, calendar: cal) == Self.date("2026-12-28 11:15"))
        #expect(Schedule.weekly(weekday: 2, hour: 9).next(after: monday, calendar: cal) == Self.date("2027-01-04 09:00"))
        #expect(Schedule.weekly(weekday: 6, hour: 17).next(after: monday, calendar: cal) == Self.date("2027-01-01 17:00"))

        let friday = Self.date("2027-01-01 10:00")
        #expect(Schedule.weekdays(hour: 9).next(after: friday, calendar: cal) == Self.date("2027-01-04 09:00"))
        #expect(Schedule.weekdays(hour: 11).next(after: friday, calendar: cal) == Self.date("2027-01-01 11:00"))

        let later = Self.date("2027-01-02 08:00")
        #expect(Schedule.once(later).next(after: monday, calendar: cal) == later)
        #expect(Schedule.once(monday).next(after: later, calendar: cal) == nil)
    }

    @Test("schedules read back from JSON, and old projects load with none")
    func coding() throws {
        let task = ScheduledTask(title: "Triage", prompt: "Look at new issues.", schedule: .weekdays(hour: 9, minute: 5), origin: .coordinator)
        let decoded = try JSONDecoder().decode(ScheduledTask.self, from: JSONEncoder().encode(task))
        #expect(decoded == task)

        let state = ProjectState(settings: ProjectSettings(name: "Shop", coordinatorModel: Self.claude, threadModel: Self.claude))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        object["schedules"] = nil
        let old = try JSONDecoder().decode(ProjectState.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.schedules.isEmpty)
    }

    @Test("tool input: times, weekdays and dates")
    func parsing() throws {
        #expect(try ProjectEngine.parseTime("09:00", hourly: false) == (9, 0))
        #expect(try ProjectEngine.parseTime("17:45", hourly: false) == (17, 45))
        #expect(try ProjectEngine.parseTime(":15", hourly: true) == (0, 15))
        #expect(throws: ToolInputError.self) { try ProjectEngine.parseTime("25:00", hourly: false) }
        #expect(ProjectEngine.parseWeekday("Monday") == 2)
        #expect(ProjectEngine.parseWeekday("fri") == 6)
        #expect(ProjectEngine.parseWeekday("x") == nil)
        #expect(ProjectEngine.parseDate("2026-12-30T09:00:00Z", calendar: Self.london) != nil)
    }

    // MARK: - Engine

    func makeEngine(_ client: ScriptedClient, clock: TestClock) async -> ProjectEngine {
        let folder = temporaryFolder()
        let settings = ProjectSettings(name: "Shop", folders: [folder], coordinatorModel: Self.claude, threadModel: Self.claude)
        let engine = ProjectEngine(
            state: ProjectState(settings: settings),
            runtimes: ScriptedRuntimes(clients: [Self.claude.spec: client]),
            memory: MemoryStore(folder: folder + "/.memory"),
            clock: { clock.now }
        )
        await engine.setCalendar(Self.london)
        return engine
    }

    @Test("the coordinator schedules a task from the person's ask, and each run wakes it with the prompt")
    func coordinatorSchedules() async throws {
        let clock = TestClock(Self.date("2026-12-28 15:00"))
        let client = ScriptedClient { request in
            if request.lastWake.contains("from=\"person\"") && !request.afterTool {
                return call("schedule_task", [
                    "title": "Triage new issues", "prompt": "Triage GitHub issues opened since the last run.",
                    "frequency": "weekdays", "time": "09:00",
                ])
            }
            if request.lastResults.first?.hasPrefix("Scheduled") == true {
                return call("post_message", ["text": "Set up: weekdays at 9.", "update_type": "result"])
            }
            if request.lastWake.contains("<scheduled-task") && !request.afterTool {
                return call("post_message", ["text": "Triage new issues: 2 new, both labelled.", "update_type": "result"])
            }
            return .assistant("")
        }
        let engine = await makeEngine(client, clock: clock)
        await engine.personSays("Triage new issues every weekday morning")
        await engine.waitUntilIdle()

        let task = try #require(await engine.state.schedules.first)
        #expect(task.origin == .coordinator)
        #expect(task.schedule == .weekdays(hour: 9))
        #expect(task.nextRunAt == Self.date("2026-12-29 09:00"))
        #expect(client.requests.first?.system.contains("# Scheduled tasks") == true)

        // Not due yet.
        #expect(await engine.runDueSchedules().isEmpty)

        clock.now = Self.date("2026-12-29 09:00:20")
        #expect(await engine.runDueSchedules() == [task.id])
        await engine.waitUntilIdle()

        let wake = try #require(client.requests.last { $0.lastWake.contains("<scheduled-task") }?.lastWake)
        #expect(wake.contains("title=\"Triage new issues\""))
        #expect(wake.contains("trust=\"relay\""))
        #expect(wake.contains("Triage GitHub issues opened since the last run."))
        #expect(!wake.contains("while OpenConvoy was closed"))

        let state = await engine.state
        #expect(state.coordinator.messages.last?.text == "Triage new issues: 2 new, both labelled.")
        #expect(state.coordinator.messages.contains { $0.kind == .relay && $0.text == "Scheduled task \"Triage new issues\" ran." })
        #expect(state.schedules.first?.lastRunAt == clock.now)
        #expect(state.schedules.first?.nextRunAt == Self.date("2026-12-30 09:00"))
    }

    @Test("runs missed while OpenConvoy was closed run once, and say so")
    func missedRuns() async throws {
        let clock = TestClock(Self.date("2026-12-28 08:00"))
        let client = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("no_reply_needed", [:])
        }
        let engine = await makeEngine(client, clock: clock)
        await engine.addSchedule(ScheduledTask(title: "Standup", prompt: "Summarise yesterday.", schedule: .daily(hour: 9)))

        clock.now = Self.date("2026-12-31 12:00")
        let ran = await engine.runDueSchedules()
        #expect(ran.count == 1)
        await engine.waitUntilIdle()
        #expect(client.requests.filter { !$0.afterTool }.count == 1)
        let wake = try #require(client.requests.first?.lastWake)
        #expect(wake.contains("trust=\"principal\""))
        #expect(wake.contains("was due at 2026-12-28 09:00 (Europe/London) while OpenConvoy was closed"))
        #expect(await engine.state.schedules.first?.nextRunAt == Self.date("2027-01-01 09:00"))
    }

    @Test("paused, one-off and archived tasks")
    func pauseOnceArchive() async throws {
        let clock = TestClock(Self.date("2026-12-28 08:00"))
        let client = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("no_reply_needed", [:])
        }
        let engine = await makeEngine(client, clock: clock)
        let daily = await engine.addSchedule(ScheduledTask(title: "Daily", prompt: "Daily.", schedule: .daily(hour: 9)))
        let once = await engine.addSchedule(ScheduledTask(title: "Once", prompt: "Once.", schedule: .once(Self.date("2026-12-28 10:00"))))

        await engine.setScheduleEnabled(daily.id, false)
        #expect(await engine.state.schedules.first?.nextRunAt == nil)

        clock.now = Self.date("2026-12-28 10:01")
        #expect(await engine.runDueSchedules() == [once.id])
        await engine.waitUntilIdle()
        let spent = try #require(await engine.state.schedules.first { $0.id == once.id })
        #expect(!spent.enabled)
        #expect(spent.nextRunAt == nil)

        // Archived: the run is skipped, not saved up.
        await engine.setScheduleEnabled(daily.id, true)
        await engine.setArchived(true)
        clock.now = Self.date("2026-12-29 09:05")
        #expect(await engine.runDueSchedules().isEmpty)
        #expect(await engine.state.schedules.first?.nextRunAt == Self.date("2026-12-30 09:00"))
        #expect(client.requests.filter { !$0.afterTool }.count == 1)
    }

    @Test("the person edits a coordinator's task, which then carries their authority; Run now leaves the schedule alone")
    func personEdits() async throws {
        let clock = TestClock(Self.date("2026-12-28 08:00"))
        let client = ScriptedClient { request in
            request.afterTool ? .assistant("") : call("no_reply_needed", [:])
        }
        let engine = await makeEngine(client, clock: clock)
        let output = await engine.handleTool("schedule_task", [
            "title": "Weekly report", "prompt": "Write the weekly report.", "frequency": "weekly", "weekday": "friday", "time": "16:00",
        ], from: Conversation.coordinatorID)
        #expect(!output.isError)
        var task = try #require(await engine.state.schedules.first)
        #expect(task.schedule == .weekly(weekday: 6, hour: 16))

        task.prompt = "Write the weekly report and post it."
        await engine.updateSchedule(task)
        let edited = try #require(await engine.state.schedules.first)
        #expect(edited.origin == .person)

        await engine.runScheduleNow(task.id)
        await engine.waitUntilIdle()
        #expect(client.requests.first?.lastWake.contains("trust=\"principal\"") == true)
        #expect(await engine.state.schedules.first?.nextRunAt == Self.date("2027-01-01 16:00"))

        let list = await engine.handleTool("list_scheduled_tasks", [:], from: Conversation.coordinatorID)
        #expect(list.text.contains("Weekly report"))
        let deleted = await engine.handleTool("change_scheduled_task", ["task_id": .string(task.id), "action": "delete"], from: Conversation.coordinatorID)
        #expect(deleted.text == "Deleted.")
        #expect(await engine.state.schedules.isEmpty)
    }

    @Test("threads don't get the schedule tools, and bad input is refused")
    func refusals() async {
        let clock = TestClock(Self.date("2026-12-28 08:00"))
        let engine = await makeEngine(ScriptedClient { _ in .assistant("") }, clock: clock)
        let past = await engine.handleTool("schedule_task", ["title": "x", "prompt": "y", "frequency": "once", "date": "2026-12-27 09:00"],
                                           from: Conversation.coordinatorID)
        #expect(past.isError)
        let weekly = await engine.handleTool("schedule_task", ["title": "x", "prompt": "y", "frequency": "weekly"], from: Conversation.coordinatorID)
        #expect(weekly.isError)
        #expect(!ProjectTools.specs(for: .thread).contains { $0.name == "schedule_task" })
        #expect(ProjectTools.specs(for: .coordinator).contains { $0.name == "schedule_task" })
    }
}
