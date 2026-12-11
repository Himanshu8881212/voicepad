import Foundation

/// `now`: the date, time, weekday and time zone, and date arithmetic with Calendar, so the model never
/// counts days itself.
enum Now {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func describe(_ d: Date, zone: TimeZone = .current) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone
        f.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        return "\(f.string(from: d)) (\(zone.identifier), UTC\(offset(zone, d)))"
    }

    /// `days_between` a and b, `add` n days to a date, `weekday` of a date; dates as yyyy-MM-dd or "today".
    static func run(op: String, date: String = "today", other: String = "", days: Int = 0, now: Date = Date(),
                    calendar: Calendar = .current) throws -> String {
        let a = try parse(date, now: now, calendar), f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone; f.dateFormat = "EEEE d MMMM yyyy"
        switch op {
        case "now", "": return describe(now, zone: calendar.timeZone)
        case "weekday": return f.string(from: a)
        case "add":
            guard let d = calendar.date(byAdding: .day, value: days, to: a) else { throw Failure(description: "can't add \(days) days") }
            return f.string(from: d)
        case "days_between":
            let b = try parse(other, now: now, calendar)
            let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? 0
            return "\(n) days from \(f.string(from: a)) to \(f.string(from: b))"
        default: throw Failure(description: "unknown operation \(op): use now, weekday, add or days_between")
        }
    }

    static func parse(_ s: String, now: Date, _ calendar: Calendar) throws -> Date {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if t.isEmpty || t == "today" || t == "now" { return now }
        if t == "tomorrow" { return calendar.date(byAdding: .day, value: 1, to: now)! }
        if t == "yesterday" { return calendar.date(byAdding: .day, value: -1, to: now)! }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone
        for format in ["yyyy-MM-dd", "d MMMM yyyy", "MMMM d yyyy", "MMMM d, yyyy", "d MMM yyyy"] {
            f.dateFormat = format
            if let d = f.date(from: s.trimmingCharacters(in: .whitespaces)) { return d }
        }
        throw Failure(description: "can't read the date \"\(s)\": use yyyy-MM-dd")
    }

    private static func offset(_ z: TimeZone, _ d: Date) -> String {
        let m = z.secondsFromGMT(for: d) / 60
        return String(format: "%@%02d:%02d", m < 0 ? "-" : "+", abs(m) / 60, abs(m) % 60)
    }
}
