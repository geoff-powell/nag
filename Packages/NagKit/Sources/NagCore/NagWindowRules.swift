import Foundation

extension NagWindow {
    public var durationMinutes: Int {
        (endMinute - startMinute + 1440) % 1440
    }

    public var isValid: Bool {
        (0..<1440).contains(startMinute) && (0..<1440).contains(endMinute) && durationMinutes > 0
            && !weekdays.isEmpty && Self.intervalRange.contains(intervalMinutes)
    }

    /// Reminders in one window: one at the start, then one every interval up to and including the end.
    public var remindersPerDay: Int {
        guard isValid else { return 0 }
        return durationMinutes / intervalMinutes + 1
    }

    /// Minutes after midnight of the last reminder in a window.
    public var lastReminderMinute: Int {
        guard isValid else { return startMinute }
        return (startMinute + (durationMinutes / intervalMinutes) * intervalMinutes) % 1440
    }

    /// The window that starts on `day`'s date, if `day` is one of the chosen weekdays. Its end is included.
    func instance(startingOn day: Date, calendar: Calendar) -> DateInterval? {
        let day = calendar.startOfDay(for: day)
        guard weekdays.contains(calendar.component(.weekday, from: day)),
              let start = calendar.date(bySettingHour: startMinute / 60, minute: startMinute % 60, second: 0, of: day)
        else { return nil }
        // Build the end from local wall-clock time so DST nights end at the chosen time.
        let endDay = endMinute < startMinute ? calendar.date(byAdding: .day, value: 1, to: day) : day
        guard let endDay,
              let end = calendar.date(bySettingHour: endMinute / 60, minute: endMinute % 60, second: 0, of: endDay),
              end > start
        else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// The window `date` falls in, end included. A window that runs past midnight belongs to the day it
    /// starts on, as with lock schedules.
    public func instance(containing date: Date, calendar: Calendar) -> DateInterval? {
        guard isValid else { return nil }
        let today = calendar.startOfDay(for: date)
        for offset in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let instance = instance(startingOn: day, calendar: calendar) else { continue }
            if instance.start <= date, date <= instance.end { return instance }
        }
        return nil
    }

    /// Windows that end at or after `from` and start at or before `through`, earliest first.
    public func instances(from: Date, through: Date, calendar: Calendar) -> [DateInterval] {
        guard isValid, from <= through else { return [] }
        var result: [DateInterval] = []
        guard var day = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: from)) else { return [] }
        for _ in 0..<400 {
            if let instance = instance(startingOn: day, calendar: calendar) {
                if instance.start > through { break }
                if instance.end >= from { result.append(instance) }
            } else if day > through {
                break
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    /// The start of the first window that starts strictly after `date`.
    public func nextStart(after date: Date, calendar: Calendar) -> Date? {
        guard isValid else { return nil }
        var day = calendar.startOfDay(for: date)
        for _ in 0..<9 {
            if let instance = instance(startingOn: day, calendar: calendar), instance.start > date { return instance.start }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = next
        }
        return nil
    }

    /// "Every weekday, 9:30 AM–5:00 PM, every 30 minutes. 16 reminders a day, last one at 5:00 PM."
    public func summary(calendar: Calendar = .current) -> String {
        guard isValid else {
            if weekdays.isEmpty { return "Choose at least one day." }
            return "The window needs to end at a different time than it starts."
        }
        let days: String = switch weekdays {
        case Set(1...7): "Every day"
        case [2, 3, 4, 5, 6]: "Every weekday"
        case [1, 7]: "Every weekend day"
        default: NagFormat.weekdays(weekdays, calendar: calendar)
        }
        let start = NagFormat.timeOfDay(startMinute, calendar: calendar)
        let end = NagFormat.timeOfDay(endMinute, calendar: calendar)
        let every: String = switch intervalMinutes {
        case 60: "every hour"
        case let m where m % 60 == 0: "every \(m / 60) hours"
        case let m where m < 60: "every \(m) minutes"
        default: "every \(NagFormat.minutes(intervalMinutes))"
        }
        let count = remindersPerDay
        let reminders = count == 1 ? "1 reminder a day" : "\(count) reminders a day"
        let last = NagFormat.timeOfDay(lastReminderMinute, calendar: calendar)
        let nextDay = startMinute + durationMinutes >= 1440 ? " the next day" : ""
        return "\(days), \(start)–\(end)\(nextDay), \(every). \(reminders), last one at \(last)."
    }

    /// "9:30 AM–5:00 PM every 30 min, Weekdays".
    public var label: String {
        "\(NagFormat.timeOfDay(startMinute))–\(NagFormat.timeOfDay(endMinute)) every \(NagFormat.minutes(intervalMinutes)), \(NagFormat.weekdays(weekdays))"
    }
}

extension NagTask {
    /// The window this nag reminds in, if its schedule uses one.
    public var activeWindow: NagWindow? {
        guard repeatRule == .custom, let window, window.isValid else { return nil }
        return window
    }

    /// Switches the nag to remind inside `window`, or back to set times. Keeps `times` holding the window
    /// start, so builds that don't know about windows still nag once a day.
    public mutating func setWindow(_ window: NagWindow?) {
        self.window = window
        guard let window else { return }
        repeatRule = .custom
        times = [NagTime(id: times.first?.id ?? UUID(), minute: window.startMinute, weekdays: window.weekdays)]
    }

    /// Always true for nags without a window.
    public func isInWindow(at now: Date, calendar: Calendar) -> Bool {
        guard let window = activeWindow else { return true }
        return window.instance(containing: now, calendar: calendar) != nil
    }
}
