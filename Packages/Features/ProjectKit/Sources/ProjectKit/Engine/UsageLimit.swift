import Foundation

/// Recognises a turn that a usage or rate limit stopped, and when it lifts.
public enum UsageLimit {
    /// How long to wait when the error doesn't say.
    public static let fallbackWait: TimeInterval = 15 * 60

    /// When the limit in `error` resets, or nil when the error isn't a limit.
    public static func reset(in error: String, now: Date = Date()) -> Date? {
        let text = error.lowercased()
        let markers = ["usage limit", "rate limit", "rate_limit", "limit reached", "quota", "too many requests",
                       "resource_exhausted"]
        guard markers.contains(where: text.contains) else { return nil }

        // Claude Code: "Claude AI usage limit reached|1767225600".
        if let bar = error.range(of: #"\|\s*(\d{10})"#, options: .regularExpression) {
            let digits = error[bar].filter(\.isNumber)
            if let seconds = TimeInterval(digits) {
                let date = Date(timeIntervalSince1970: seconds)
                if date > now { return date.addingTimeInterval(30) }
            }
        }
        // "try again in 2 hours 5 minutes", "retry after 30 seconds", "resets in 45m".
        if let wait = duration(in: text) { return now.addingTimeInterval(wait + 30) }
        return now.addingTimeInterval(fallbackWait)
    }

    static func duration(in text: String) -> TimeInterval? {
        guard let start = text.range(of: #"(try again|retry|resets?|available again)( after| in)?"#, options: .regularExpression)
        else { return nil }
        let tail = String(text[start.upperBound...].prefix(60))
        let pattern = try! NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*(h(?:ours?|rs?)?|m(?:in(?:ute)?s?)?|s(?:ec(?:ond)?s?)?)\b"#)
        var total: TimeInterval = 0
        var found = false
        for match in pattern.matches(in: tail, range: NSRange(tail.startIndex..., in: tail)) {
            guard let numberRange = Range(match.range(at: 1), in: tail),
                  let unitRange = Range(match.range(at: 2), in: tail),
                  let number = Double(tail[numberRange]) else { continue }
            found = true
            switch tail[unitRange].first {
            case "h": total += number * 3600
            case "m": total += number * 60
            default: total += number
            }
        }
        return found ? total : nil
    }
}
