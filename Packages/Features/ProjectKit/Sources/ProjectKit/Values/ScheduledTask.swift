import Foundation
import OpenConvoyCore

/// When a scheduled task runs, in the Mac's local time.
public struct Schedule: Codable, Hashable, Sendable {
    public enum Frequency: String, Codable, Hashable, Sendable, CaseIterable {
        /// Once, at `date`.
        case once
        /// Every hour, at `minute` past.
        case hourly
        /// Every day at `hour`:`minute`.
        case daily
        /// Monday to Friday at `hour`:`minute`.
        case weekdays
        /// Once a week, on `weekday`, at `hour`:`minute`.
        case weekly

        public var title: String {
            switch self {
            case .once: return "Once"
            case .hourly: return "Hourly"
            case .daily: return "Daily"
            case .weekdays: return "Weekdays"
            case .weekly: return "Weekly"
            }
        }
    }

    public var frequency: Frequency
    public var hour: Int
    public var minute: Int
    /// For `.weekly`: 1 is Sunday, 7 is Saturday, as `Calendar` counts.
    public var weekday: Int
    /// For `.once`: when it runs.
    public var date: Date?

    public init(frequency: Frequency, hour: Int = 9, minute: Int = 0, weekday: Int = 2, date: Date? = nil) {
        self.frequency = frequency
        self.hour = min(max(0, hour), 23)
        self.minute = min(max(0, minute), 59)
        self.weekday = min(max(1, weekday), 7)
        self.date = date
    }

    public static func once(_ date: Date) -> Schedule { Schedule(frequency: .once, date: date) }
    public static func hourly(minute: Int = 0) -> Schedule { Schedule(frequency: .hourly, minute: minute) }
    public static func daily(hour: Int, minute: Int = 0) -> Schedule { Schedule(frequency: .daily, hour: hour, minute: minute) }
    public static func weekdays(hour: Int, minute: Int = 0) -> Schedule { Schedule(frequency: .weekdays, hour: hour, minute: minute) }
    public static func weekly(weekday: Int, hour: Int, minute: Int = 0) -> Schedule {
        Schedule(frequency: .weekly, hour: hour, minute: minute, weekday: weekday)
    }

    /// The first time strictly after `date` that this schedule fires, or nil
    /// for a one-off whose time has passed.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        switch frequency {
        case .once:
            guard let when = self.date, when > date else { return nil }
            return when
        case .hourly:
            return calendar.nextDate(after: date, matching: DateComponents(minute: minute, second: 0),
                                     matchingPolicy: .nextTime)
        case .daily:
            return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                     matchingPolicy: .nextTime)
        case .weekly:
            return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: weekday),
                                     matchingPolicy: .nextTime)
        case .weekdays:
            var cursor = date
            for _ in 0..<8 {
                guard let next = calendar.nextDate(after: cursor, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                                   matchingPolicy: .nextTime) else { return nil }
                let day = calendar.component(.weekday, from: next)
                if day != 1 && day != 7 { return next }
                cursor = next
            }
            return nil
        }
    }

    /// "Every weekday at 9:00 AM", for lists and the coordinator's brief.
    public func summary(locale: Locale = .current, calendar: Calendar = .current) -> String {
        let time = Self.time(hour: hour, minute: minute, locale: locale, calendar: calendar)
        switch frequency {
        case .once:
            guard let date else { return "Once" }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return "Once, \(formatter.string(from: date))"
        case .hourly:
            return minute == 0 ? "Every hour, on the hour" : "Every hour at :\(String(format: "%02d", minute))"
        case .daily:
            return "Every day at \(time)"
        case .weekdays:
            return "Every weekday at \(time)"
        case .weekly:
            return "Every \(Self.weekdayName(weekday, locale: locale)) at \(time)"
        }
    }

    static func time(hour: Int, minute: Int, locale: Locale, calendar: Calendar) -> String {
        var calendar = calendar
        calendar.locale = locale
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: hour, minute: minute)) ?? Date()
        return formatter.string(from: date)
    }

    public static func weekdayName(_ weekday: Int, locale: Locale = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let names = calendar.weekdaySymbols
        return names[(min(max(1, weekday), 7) - 1) % names.count]
    }

    private enum CodingKeys: String, CodingKey { case frequency, hour, minute, weekday, date }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            frequency: c.value(.frequency, or: .daily),
            hour: c.value(.hour, or: 9),
            minute: c.value(.minute, or: 0),
            weekday: c.value(.weekday, or: 2),
            date: c.optional(Date.self, .date)
        )
    }
}

/// A prompt the coordinator is woken with on a schedule, such as "triage new
/// issues every morning". The coordinator decides what to do with it, like
/// any other wake: answer in the project chat, or start threads.
public struct ScheduledTask: Codable, Hashable, Identifiable, Sendable {
    /// Who set the task up. Only a task the person made or changed themselves
    /// carries their authority when it runs.
    public enum Origin: String, Codable, Hashable, Sendable {
        case person
        case coordinator
    }

    public var id: String
    public var title: String
    /// What the coordinator is asked to do each time.
    public var prompt: String
    public var schedule: Schedule
    public var enabled: Bool
    public var origin: Origin
    public var createdAt: Date
    public var lastRunAt: Date?
    /// When it runs next. Nil when it is paused or a one-off has run.
    public var nextRunAt: Date?

    public static let promptLimit = 8_000

    public init(
        id: String = Identifier.make("s"),
        title: String,
        prompt: String,
        schedule: Schedule,
        enabled: Bool = true,
        origin: Origin = .person,
        createdAt: Date = Date(),
        lastRunAt: Date? = nil,
        nextRunAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.schedule = schedule
        self.enabled = enabled
        self.origin = origin
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
        self.nextRunAt = nextRunAt
    }

    /// One line for the coordinator: id, title, when, and state.
    public var line: String {
        var out = "\(id) \"\(title)\": \(schedule.summary())"
        if !enabled { out += " (paused)" }
        if let nextRunAt, enabled { out += ", next \(ISO8601DateFormatter().string(from: nextRunAt))" }
        return out
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, prompt, schedule, enabled, origin, createdAt, lastRunAt, nextRunAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, or: Identifier.make("s"))
        title = c.value(.title, or: "Scheduled task")
        prompt = c.value(.prompt, or: "")
        schedule = c.value(.schedule, or: .daily(hour: 9))
        enabled = c.value(.enabled, or: true)
        origin = c.value(.origin, or: .person)
        createdAt = c.value(.createdAt, or: Date(timeIntervalSince1970: 0))
        lastRunAt = c.optional(Date.self, .lastRunAt)
        nextRunAt = c.optional(Date.self, .nextRunAt)
    }
}
