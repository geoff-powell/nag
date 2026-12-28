import Foundation

public enum NagUndo {
    public static let window: TimeInterval = 10 * 60
    public static let toastDuration: TimeInterval = 5
}

extension RepeatRule {
    func includes(weekday: Int, anchorWeekday: Int) -> Bool {
        switch self {
        case .never, .custom, .everyNDays, .monthly: false
        case .daily: true
        case .weekdays: (2...6).contains(weekday)
        case .weekly: weekday == anchorWeekday
        }
    }

    /// The first occurrence strictly after `date`, at `anchor`'s time of day (and weekday, for weekly).
    /// `.custom` occurrences come from the nag's times instead; see `NagTask.occurrence(after:calendar:)`.
    public func occurrence(after date: Date, anchor: Date, calendar: Calendar) -> Date? {
        guard self != .never, self != .custom, self != .everyNDays, self != .monthly else { return nil }
        let hour = calendar.component(.hour, from: anchor)
        let minute = calendar.component(.minute, from: anchor)
        let anchorWeekday = calendar.component(.weekday, from: anchor)
        var day = calendar.startOfDay(for: date)
        for _ in 0..<15 {
            if includes(weekday: calendar.component(.weekday, from: day), anchorWeekday: anchorWeekday),
               let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
               candidate > date {
                return candidate
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = next
        }
        return nil
    }

    func everyNDaysOccurrence(after date: Date, anchor: Date, every: Int, calendar: Calendar) -> Date? {
        guard every >= 1 else { return nil }
        let anchorDay = calendar.startOfDay(for: anchor)
        let dateDay = calendar.startOfDay(for: date)
        let difference = calendar.dateComponents([.day], from: anchorDay, to: dateDay).day ?? 0
        var offset = difference > 0 ? ((difference + every - 1) / every) * every : 0
        let hour = calendar.component(.hour, from: anchor)
        let minute = calendar.component(.minute, from: anchor)

        func candidate(_ offset: Int) -> Date? {
            calendar.date(byAdding: .day, value: offset, to: anchorDay)
                .flatMap { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: $0) }
        }
        guard let first = candidate(offset) else { return nil }
        if first > date { return first }
        offset += every
        return candidate(offset)
    }

    func monthlyOccurrence(after date: Date, anchor: Date, monthDay: Int, calendar: Calendar) -> Date? {
        guard (1...31).contains(monthDay) else { return nil }
        let anchorParts = calendar.dateComponents([.era, .year, .month], from: anchor)
        guard let anchorMonth = calendar.date(from: anchorParts) else { return nil }
        let hour = calendar.component(.hour, from: anchor)
        let minute = calendar.component(.minute, from: anchor)
        for offset in 0...24 {
            guard let month = calendar.date(byAdding: .month, value: offset, to: anchorMonth),
                  let days = calendar.range(of: .day, in: .month, for: month)?.count else { continue }
            var parts = calendar.dateComponents([.era, .year, .month], from: month)
            parts.day = min(monthDay, days)
            parts.hour = hour
            parts.minute = minute
            parts.second = 0
            if let candidate = calendar.date(from: parts), candidate > date { return candidate }
        }
        return nil
    }
}

extension NagTime {
    public var isValid: Bool { !weekdays.isEmpty && (0..<1440).contains(minute) }

    /// The first time strictly after `date` on one of `weekdays`.
    public func occurrence(after date: Date, calendar: Calendar) -> Date? {
        guard isValid else { return nil }
        var day = calendar.startOfDay(for: date)
        for _ in 0..<9 {
            if weekdays.contains(calendar.component(.weekday, from: day)),
               let candidate = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day),
               candidate > date {
                return candidate
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = next
        }
        return nil
    }
}

extension Calendar {
    /// Midnight at the end of `date`'s day.
    public func endOfDay(for date: Date) -> Date {
        let start = startOfDay(for: date)
        return self.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }
}

extension NagTask {
    public var isRepeating: Bool { repeatRule != .never }

    /// A fresh copy with the same settings and schedule, but none of this nag's progress. The copy keeps
    /// the source and link but not the external ID, so the source can't update it.
    public func duplicate(now: Date) -> NagTask {
        NagTask(
            title: "\(title) copy",
            notes: notes,
            startAt: startAt,
            repeatRule: repeatRule,
            repeatEvery: repeatEvery,
            monthDay: monthDay,
            times: times.map { NagTime(minute: $0.minute, weekdays: $0.weekdays) },
            style: style,
            proof: proof,
            source: source,
            link: link,
            steps: steps.map { RoutineStep(title: $0.title, estimateMinutes: $0.estimateMinutes) },
            placeTrigger: placeTrigger,
            window: window,
            now: now
        )
    }

    /// A custom-schedule nag needs at least one time, and every time needs at least one day.
    public var hasValidSchedule: Bool {
        switch repeatRule {
        case .custom: window.map(\.isValid) ?? (!times.isEmpty && times.allSatisfy(\.isValid))
        case .everyNDays: repeatEvery >= 1
        case .monthly: (1...31).contains(monthDay)
        default: true
        }
    }

    /// The next occurrence strictly after `date`.
    public func occurrence(after date: Date, calendar: Calendar) -> Date? {
        switch repeatRule {
        case .custom:
            activeWindow.map { $0.nextStart(after: date, calendar: calendar) }
                ?? times.compactMap { $0.occurrence(after: date, calendar: calendar) }.min()
        case .everyNDays:
            repeatRule.everyNDaysOccurrence(after: date, anchor: startAt, every: repeatEvery, calendar: calendar)
        case .monthly:
            repeatRule.monthlyOccurrence(after: date, anchor: startAt, monthDay: monthDay, calendar: calendar)
        default:
            repeatRule.occurrence(after: date, anchor: startAt, calendar: calendar)
        }
    }

    /// Custom-schedule nags take their start from their times. When the schedule is new or has
    /// changed since `previous`, moves `startAt` to the next scheduled time after `now`.
    public mutating func alignStartToSchedule(previous: NagTask?, now: Date, calendar: Calendar) {
        guard repeatRule == .custom, hasValidSchedule else { return }
        if let previous, previous.repeatRule == .custom, previous.times == times, previous.window == window { return }
        // A new window that's already open starts nagging now rather than at the next one.
        if let current = activeWindow?.instance(containing: now, calendar: calendar)?.start {
            if current != startAt {
                startAt = current
                startedAt = nil
            }
            return
        }
        if let next = occurrence(after: now, calendar: calendar), next != startAt {
            startAt = next
            startedAt = nil
        }
    }

    /// A one-off nag that's done. Repeating nags are never finished; they move on to the next occurrence.
    public var isFinished: Bool { !isRepeating && completedAt != nil }

    /// When nagging starts, or resumes after a snooze, for the current occurrence.
    public var nagStart: Date? {
        guard !isArchived, !isFinished else { return nil }
        let base = max(startAt, snoozedUntil ?? .distantPast)
        if let workEnd = workingUntil(), workEnd > base { return workEnd }
        return base
    }

    /// The current occurrence has started and isn't done. Snoozed nags are still outstanding.
    public func isOutstanding(at now: Date) -> Bool {
        !isArchived && !isFinished && startAt <= now
    }

    /// How far ahead a nag can start and still count as coming up. Anything later is in the future.
    public static let futureHorizon: TimeInterval = 24 * 60 * 60

    /// The current occurrence starts more than `futureHorizon` from now.
    public func isFuture(at now: Date) -> Bool {
        !isArchived && !isFinished && startAt.timeIntervalSince(now) > Self.futureHorizon
    }

    /// Nag notifications should be going off right now.
    public func isNagging(at now: Date) -> Bool {
        guard let nagStart else { return false }
        return nagStart <= now
    }

    public func isSnoozed(at now: Date) -> Bool {
        guard isOutstanding(at: now), let snoozedUntil else { return false }
        return snoozedUntil > now
    }

    public func isStarted(at now: Date) -> Bool {
        guard !isArchived, !isFinished, let startedAt else { return false }
        return startedAt >= startAt
    }

    public func workingUntil() -> Date? {
        guard let startedAt, startedAt >= startAt else { return nil }
        return startedAt.addingTimeInterval(workSeconds)
    }

    public func isWorking(at now: Date) -> Bool {
        guard isStarted(at: now), let workingUntil = workingUntil() else { return false }
        return now < workingUntil
    }

    public mutating func start(at now: Date) {
        guard isOutstanding(at: now), !isStarted(at: now) else { return }
        startedAt = now
        updatedAt = now
    }

    /// Counts toward an unlock. One-off nags must be done; repeating nags must have nothing left today.
    public func isSatisfied(at now: Date, calendar: Calendar) -> Bool {
        if isRepeating { return startAt >= calendar.endOfDay(for: now) }
        // A repeating place nag waiting for its next visit has nothing left to do.
        return completedAt != nil || (repeatsAtPlace && isAwaitingPlace)
    }

    /// This nag was marked done on `now`'s calendar day.
    public func wasCompleted(on now: Date, calendar: Calendar) -> Bool {
        lastCompletedAt.map { calendar.isDate($0, inSameDayAs: now) } == true
    }

    /// Completed today, and the next time window is still ahead. The list shows a yellow recurring
    /// arrow for this, rather than a finished check.
    public func isDoneTodayAwaitingNextWindow(at now: Date, calendar: Calendar) -> Bool {
        activeWindow != nil
            && !isArchived
            && wasCompleted(on: now, calendar: calendar)
            && !isOutstanding(at: now)
            && startAt > now
    }

    /// The leading check looks finished: a one-off that's done, or a repeating nag completed today
    /// that isn't waiting for its next time window, or a repeating place nag done and waiting for the
    /// next visit. Newly created nags with nothing due today stay open.
    public func showsFinishedCheck(at now: Date, calendar: Calendar) -> Bool {
        isFinished
            || (repeatsAtPlace && isAwaitingPlace && lastCompletedAt != nil)
            || (wasCompleted(on: now, calendar: calendar) && isSatisfied(at: now, calendar: calendar)
                && !isDoneTodayAwaitingNextWindow(at: now, calendar: calendar))
    }

    /// How the nag list's leading control should look, ignoring a required key scan.
    public func checkMark(at now: Date, calendar: Calendar) -> NagCheckMark {
        if isArchived { return .archived }
        if isDoneTodayAwaitingNextWindow(at: now, calendar: calendar) { return .doneTodayNextWindow }
        if showsFinishedCheck(at: now, calendar: calendar) { return .finished }
        return .open
    }

    /// Done is available: one-off nags until finished, repeating nags for today's or an overdue occurrence.
    public func canComplete(at now: Date, calendar: Calendar) -> Bool {
        guard !isArchived else { return false }
        if isRepeating { return startAt < calendar.endOfDay(for: now) }
        return completedAt == nil && !(repeatsAtPlace && isAwaitingPlace)
    }

    public var snoozesLeft: Int? {
        style.maxSnoozes.map { max(0, $0 - snoozeCount) }
    }

    public func canSnooze(at now: Date) -> Bool {
        isOutstanding(at: now) && (snoozesLeft ?? 1) > 0
    }

    /// Marks the current occurrence done. `keyScanned` says the nag's key was scanned to prove it, which
    /// only the app can check; it's kept for the completion history.
    public mutating func complete(at now: Date, calendar: Calendar, keyScanned: Bool = false) {
        guard !isArchived else { return }
        let undo = CompletionUndo(
            startAt: startAt,
            snoozedUntil: snoozedUntil,
            snoozeCount: snoozeCount,
            lastCompletedAt: lastCompletedAt,
            completedAt: completedAt,
            startedAt: startedAt,
            completedAtMoment: now,
            keyScanned: keyScanned
        )
        lastCompletedAt = now
        snoozedUntil = nil
        snoozeCount = 0
        startedAt = nil
        updatedAt = now
        if isRepeating {
            // Finishing early completes the upcoming occurrence; finishing late skips any missed ones.
            let base = max(now, startAt)
            startAt = occurrence(after: base, calendar: calendar)
                ?? base.addingTimeInterval(86_400)
        } else if repeatsAtPlace {
            // Waits for the next arrival (or departure) instead of finishing.
            waitForPlace()
        } else {
            completedAt = now
        }
        completionUndo = undo
    }

    public func canUndoCompletion(at now: Date) -> Bool {
        guard !isArchived, let completionUndo else { return false }
        let elapsed = now.timeIntervalSince(completionUndo.completedAtMoment)
        return elapsed > -60 && elapsed < NagUndo.window
    }

    @discardableResult
    public mutating func undoCompletion(at now: Date) -> Bool {
        guard let undo = completionUndo, canUndoCompletion(at: now) else { return false }
        startAt = undo.startAt
        snoozedUntil = undo.snoozedUntil
        snoozeCount = undo.snoozeCount
        lastCompletedAt = undo.lastCompletedAt
        completedAt = undo.completedAt
        startedAt = undo.startedAt
        undoneCompletionAt = undo.completedAtMoment
        updatedAt = now
        completionUndo = nil
        return true
    }

    public mutating func reopen(at now: Date) {
        completedAt = nil
        updatedAt = now
    }

    @discardableResult
    public mutating func snooze(at now: Date) -> Bool {
        snooze(at: now, minutes: style.snoozeMinutes)
    }

    @discardableResult
    public mutating func snooze(at now: Date, minutes: Int) -> Bool {
        guard canSnooze(at: now) else { return false }
        snoozedUntil = now.addingTimeInterval(TimeInterval(minutes * 60))
        snoozeCount += 1
        updatedAt = now
        return true
    }
}

/// The nag list's leading check: empty until done, a finished check, or a recurring arrow after a
/// windowed nag is done for today.
public enum NagCheckMark: Equatable, Sendable {
    case archived
    case finished
    case doneTodayNextWindow
    case open
}
