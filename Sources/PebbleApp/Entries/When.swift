import Foundation

/// A day without a time, for all-day events and reminders.
struct Day: Equatable, Sendable {
    var year: Int
    var month: Int
    var day: Int

    init(year: Int, month: Int, day: Int) {
        (self.year, self.month, self.day) = (year, month, day)
    }

    init(_ date: Date, in calendar: Calendar = .local) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    var components: DateComponents { DateComponents(year: year, month: month, day: day) }

    /// The first moment of the day.
    func start(in calendar: Calendar = .local) -> Date {
        calendar.startOfDay(for: calendar.date(from: components)!)
    }
}

/// A moment or a whole day, written as in docs/PROTOCOL.md of pebble-macos.
enum When: Equatable, Sendable {
    case time(Date)
    case day(Day)

    init?(_ text: String, in calendar: Calendar = .local) {
        // Not \d: it takes digits of other scripts too, and `Int` does not.
        if text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil {
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            let day = Day(year: parts[0], month: parts[1], day: parts[2])
            // 31 February would silently become March.
            guard let date = calendar.date(from: day.components), Day(date, in: calendar) == day else { return nil }
            self = .day(day)
            return
        }
        let format = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [
            .withInternetDateTime, [.withInternetDateTime, .withFractionalSeconds],
        ] {
            format.formatOptions = options
            if let date = format.date(from: text) {
                // Entries are kept to the second, and `expect` has to match them.
                self = .time(Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)))
                return
            }
        }
        return nil
    }

    func text(in zone: TimeZone = .current) -> String {
        switch self {
        case .time(let date):
            let format = ISO8601DateFormatter()
            format.timeZone = zone
            return format.string(from: date)
        case .day(let day):
            return String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
        }
    }

    var isDay: Bool { if case .day = self { true } else { false } }

    func date(in calendar: Calendar = .local) -> Date {
        switch self {
        case .time(let date): date
        case .day(let day): day.start(in: calendar)
        }
    }
}

extension Calendar {
    /// The protocol's dates are Gregorian, whatever calendar the Mac shows.
    static var local: Calendar { Calendar(identifier: .gregorian) }
}
