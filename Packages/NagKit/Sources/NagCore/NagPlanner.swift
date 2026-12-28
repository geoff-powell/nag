import Foundation

extension Escalation {
    private var stepLength: TimeInterval? {
        switch self {
        case .steady: nil
        case .gentle: 3600
        case .relentless: 1800
        }
    }

    private var factor: Double {
        switch self {
        case .steady: 1
        case .gentle: 0.75
        case .relentless: 0.5
        }
    }

    private func floor(for base: TimeInterval) -> TimeInterval {
        switch self {
        case .steady: base
        case .gentle: base / 2
        case .relentless: 60
        }
    }

    /// Seconds between nags once a nag has been overdue for `overdue` seconds. Never under a minute,
    /// which is also the shortest repeating notification iOS allows.
    public func interval(base: TimeInterval, overdue: TimeInterval) -> TimeInterval {
        let base = max(60, base)
        guard let stepLength else { return base }
        let steps = (max(0, overdue) / stepLength).rounded(.down)
        return max(60, floor(for: base), base * pow(factor, steps))
    }

    /// The overdue duration at which the interval next tightens, if it still will.
    public func nextTightening(base: TimeInterval, overdue: TimeInterval) -> TimeInterval? {
        guard let stepLength else { return nil }
        let boundary = ((max(0, overdue) / stepLength).rounded(.down) + 1) * stepLength
        return interval(base: base, overdue: boundary) < interval(base: base, overdue: overdue) ? boundary : nil
    }
}

extension QuietHours {
    public var isActive: Bool { enabled && startMinute != endMinute }

    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        guard isActive else { return false }
        let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        return startMinute < endMinute
            ? (startMinute..<endMinute).contains(minute)
            : minute >= startMinute || minute < endMinute
    }

    /// `date`, or the moment quiet hours end if `date` falls inside them.
    public func nextAllowed(after date: Date, calendar: Calendar) -> Date {
        guard contains(date, calendar: calendar),
              let end = calendar.date(bySettingHour: endMinute / 60, minute: endMinute % 60, second: 0, of: date)
        else { return date }
        return end > date ? end : calendar.date(byAdding: .day, value: 1, to: end) ?? date
    }
}

extension NagTask {
    /// One alarm per occurrence, with a new alarm after a snooze. Started nags use normal check-ins.
    public func alarmDate(quietHours: QuietHours, focusFilter: FocusFilter, calendar: Calendar) -> Date? {
        guard style.alarmMode != .off, !focusFilter.quietHours, focusFilter.allows(style),
              let nagStart, workingUntil() == nil else { return nil }
        let date = style.alarmMode == .atTopTier
            ? max(nagStart, startAt.addingTimeInterval(NagMessages.tierStarts.last ?? 0))
            : nagStart
        return quietHours.nextAllowed(after: date, calendar: calendar)
    }
}

/// A notification the platform layer should have pending.
public struct PlannedNotification: Hashable, Sendable {
    public enum Trigger: Hashable, Sendable {
        case at(Date)
        /// Repeats forever until removed. Keeps nagging even if the app never runs again.
        case every(seconds: Int)
    }

    /// Encodes everything that matters, so unchanged notifications keep their identifier and aren't
    /// rescheduled (rescheduling a repeating trigger restarts its clock).
    public var identifier: String
    public var taskID: UUID
    public var trigger: Trigger
    public var title: String
    public var body: String
    public var category: String
    public var timeSensitive: Bool
    public var filterCriteria: String

    public init(
        identifier: String,
        taskID: UUID,
        trigger: Trigger,
        title: String,
        body: String,
        category: String,
        timeSensitive: Bool,
        filterCriteria: String = FocusUrgency.systemFilterCriteria
    ) {
        self.identifier = identifier
        self.taskID = taskID
        self.trigger = trigger
        self.title = title
        self.body = body
        self.category = category
        self.timeSensitive = timeSensitive
        self.filterCriteria = filterCriteria
    }
}

public struct NagPlan: Hashable, Sendable {
    public var notifications: [PlannedNotification]
    /// The next moment the plan changes shape: a nag starts, a snooze ends, escalation steps up, quiet
    /// hours end. iOS schedules a DeviceActivity wake-up here so the extension can re-plan.
    public var nextWake: Date?
    /// Nags whose current occurrence has started and isn't done (badge count).
    public var outstandingCount: Int
}

/// Turns nags into notifications.
///
/// Nags that are already due get one repeating notification each, which keeps firing with no help from
/// the app. Nags that start later get one-off notifications along their escalation curve, earliest
/// first, within iOS's limit of 64 pending notifications per app.
public struct NagPlanner: Sendable {
    public var maxPending: Int
    public var horizon: TimeInterval
    /// Repeating notifications can't respect quiet hours by themselves. Without a background wake-up to
    /// remove them at night, plan only one-off notifications.
    public var allowRepeating: Bool
    public var calendar: Calendar

    public init(maxPending: Int = 60, horizon: TimeInterval = 48 * 3600, allowRepeating: Bool = true, calendar: Calendar = .current) {
        self.maxPending = maxPending
        self.horizon = horizon
        self.allowRepeating = allowRepeating
        self.calendar = calendar
    }

    public func plan(
        tasks: [NagTask],
        quietHours: QuietHours,
        focusFilter: FocusFilter = FocusFilter(),
        tone: NagTone = .standard,
        handoffUntil: Date? = nil,
        wording: [String: NagWording] = [:],
        lists: [TaskList] = [],
        now: Date
    ) -> NagPlan {
        let listsByID = Dictionary(lists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A nag whose list is done stays quiet until something is open again.
        let tasks = tasks.filter { task in
            guard let list = task.listID.flatMap({ listsByID[$0] }) else { return true }
            return !(list.stopNagWhenDone && list.isComplete)
        }
        let outstandingCount = tasks.filter { $0.isOutstanding(at: now) && $0.isInWindow(at: now, calendar: calendar) }.count
        // A Focus filter that switches quiet hours on silences all nags until the Focus ends. No wake-up
        // is planned: the system runs the Focus filter intent when the Focus ends, which re-plans.
        if focusFilter.quietHours {
            return NagPlan(notifications: [], nextWake: nil, outstandingCount: outstandingCount)
        }

        var repeating: [PlannedNotification] = []
        var oneOffs: [(date: Date, notification: PlannedNotification)] = []
        var wake: Date?
        func considerWake(_ date: Date) {
            if date > now, date < (wake ?? .distantFuture) { wake = date }
        }

        let quietNow = quietHours.contains(now, calendar: calendar)
        let until = now.addingTimeInterval(horizon)
        // Another device has the nag until this moment: sparse reminders before it, the usual escalation
        // after it, and a wake-up at it so repeating notifications come back.
        let handoff = handoffUntil.flatMap { $0 > now ? $0 : nil }
        if let handoff { considerWake(handoff) }

        for task in tasks {
            guard focusFilter.allows(task.style), let start = task.nagStart else { continue }
            let effectiveTone = task.style.tone ?? tone
            let base = TimeInterval(max(1, task.style.intervalMinutes) * 60)
            let checkIn = task.isStarted(at: now)
            let contentCheckIn = checkIn
            if checkIn, let workingUntil = task.workingUntil() { considerWake(workingUntil) }
            let list = task.listID.flatMap { listsByID[$0] }
            let category = NagID.Category.forTask(task, canSnooze: (task.snoozesLeft ?? 1) > 0, hasList: list != nil)
            let filterCriteria = FocusUrgency.filterCriteria(for: task.style)
            let progress = list?.progressSentence
            let step = NagMessages.stepLine(for: task)
            // Lines written on this device for this nag, if they still fit its title and tone.
            let pool = wording[task.id.uuidString].flatMap { $0.applies(to: task, tone: effectiveTone) ? $0.lines : nil }
            let contentKey = StableHash.hex(
                "\(task.title)|\(task.notes)|\(category)|\(task.style.breakThroughFocus)|\(filterCriteria)|\(effectiveTone.rawValue)|\(checkIn)"
                    + (progress.map { "|\($0)" } ?? "")
                    + (step.map { "|\($0)" } ?? "")
                    + (pool.map { "|w:\($0.joined(separator: "\n"))" } ?? "")
            )
            let prefix = "\(NagID.nagNotificationPrefix)\(task.id.uuidString)|"
            func withProgress(_ body: String, first: Bool = false) -> String {
                guard let progress else { return body }
                return first ? progress : "\(progress) \(body)"
            }

            // Windowed nags only get one-offs: a repeating notification would keep going after the window.
            if let window = task.activeWindow {
                let dates = windowFireDates(for: task, window: window, from: start, handoffUntil: handoff, quietHours: quietHours, now: now, until: until)
                if let first = dates.first { considerWake(first.date) }
                // Wake independent of fire dates so the plan is rebuilt when the window ends and
                // before the next one begins, even if no fire falls inside the horizon.
                if let current = window.instance(containing: now, calendar: calendar) {
                    considerWake(current.end.addingTimeInterval(1))
                }
                if let nextStart = window.nextStart(after: now, calendar: calendar) {
                    let entersHorizon = nextStart.addingTimeInterval(-horizon)
                    considerWake(entersHorizon > now ? entersHorizon : nextStart)
                }
                for (date, number, instanceStart, checkIn) in dates {
                    let overdue = date.timeIntervalSince(instanceStart)
                    oneOffs.append((date, PlannedNotification(
                        identifier: "\(prefix)\(Int(date.timeIntervalSince1970))|\(checkIn == contentCheckIn ? contentKey : contentKey + "|w\(checkIn)")",
                        taskID: task.id,
                        trigger: .at(date),
                        title: task.title,
                        body: NagMessages.withStep(step, withProgress(
                            checkIn
                                ? NagMessages.checkInBody(title: task.title, number: number, working: date.timeIntervalSince(task.startedAt ?? start), tone: effectiveTone)
                                : NagMessages.pooledLine(pool, number: number)
                                    ?? NagMessages.body(title: task.title, notes: task.notes, number: number, overdue: overdue, tone: effectiveTone),
                            first: number <= 1 && !checkIn
                        )),
                        category: category,
                        timeSensitive: task.style.breakThroughFocus,
                        filterCriteria: filterCriteria
                    )))
                }
                continue
            }

            if start <= now, allowRepeating, !quietNow, handoff == nil {
                let overdue = now.timeIntervalSince(task.startAt)
                let escalation = checkIn ? Escalation.steady : task.style.escalation
                let seconds = Int(escalation.interval(base: base, overdue: overdue).rounded())
                let tier = checkIn ? 0 : NagMessages.tier(overdue: overdue)
                repeating.append(PlannedNotification(
                    identifier: "\(prefix)every|\(seconds)|\(tier)|\(contentKey)",
                    taskID: task.id,
                    trigger: .every(seconds: seconds),
                    title: task.title,
                    body: NagMessages.withStep(step, withProgress(checkIn
                        ? NagMessages.checkInRepeatingBody(title: task.title, tone: effectiveTone)
                        : NagMessages.pooledRepeatingLine(pool, tier: tier)
                            ?? NagMessages.repeatingBody(title: task.title, tier: tier, tone: effectiveTone))),
                    category: category,
                    timeSensitive: task.style.breakThroughFocus,
                    filterCriteria: filterCriteria
                ))
                if let tightening = escalation.nextTightening(base: base, overdue: overdue) {
                    considerWake(task.startAt.addingTimeInterval(tightening))
                }
                if !checkIn, let tierChange = NagMessages.nextTierChange(overdue: overdue) {
                    considerWake(task.startAt.addingTimeInterval(tierChange))
                }
                continue
            }

            considerWake(start)
            let dates: [(date: Date, number: Int)]
            if let handoff {
                dates = handoffFireDates(
                    for: task,
                    from: start,
                    base: base,
                    checkIn: checkIn,
                    handoffUntil: handoff,
                    resumesRepeating: start <= now && allowRepeating && !quietNow,
                    quietHours: quietHours,
                    now: now,
                    until: until
                )
            } else {
                dates = fireDates(for: task, from: start, base: base, checkIn: checkIn, quietHours: quietHours, now: now, until: until)
            }
            for (date, number) in dates {
                let overdue = date.timeIntervalSince(task.startAt)
                oneOffs.append((date, PlannedNotification(
                    identifier: "\(prefix)\(Int(date.timeIntervalSince1970))|\(contentKey)",
                    taskID: task.id,
                    trigger: .at(date),
                    title: task.title,
                    body: NagMessages.withStep(step, withProgress(
                        checkIn
                            ? NagMessages.checkInBody(
                                title: task.title,
                                number: number,
                                working: date.timeIntervalSince(start),
                                tone: effectiveTone
                            )
                            : NagMessages.pooledLine(pool, number: number) ?? NagMessages.body(
                                title: task.title,
                                notes: task.notes,
                                number: number,
                                overdue: overdue,
                                tone: effectiveTone
                            ),
                        first: number <= 1 && !checkIn
                    )),
                    category: category,
                    timeSensitive: task.style.breakThroughFocus,
                    filterCriteria: filterCriteria
                )))
            }
        }

        if quietNow, tasks.contains(where: { focusFilter.allows($0.style) && $0.isNagging(at: now) }) {
            considerWake(quietHours.nextAllowed(after: now, calendar: calendar))
        }

        oneOffs.sort { $0.date < $1.date }
        let budget = max(0, maxPending - repeating.count)
        return NagPlan(
            notifications: repeating + oneOffs.prefix(budget).map(\.notification),
            nextWake: wake,
            outstandingCount: outstandingCount
        )
    }

    /// Fire dates while another device has the nag: one-offs every `DeviceHandoff.reducedInterval` from
    /// `start` up to `handoffUntil`, then the usual curve. Both parts stay anchored on `start` so
    /// re-planning keeps the same dates.
    ///
    /// A nag that's already due would normally get a repeating notification. Here it gets one-offs from
    /// `handoffUntil` on instead, stepping along its escalation from that point. They keep it nagging at
    /// full pace if the wake-up at `handoffUntil` that brings repeating back comes late.
    func handoffFireDates(
        for task: NagTask,
        from start: Date,
        base: TimeInterval,
        checkIn: Bool,
        handoffUntil: Date,
        resumesRepeating: Bool,
        quietHours: QuietHours,
        now: Date,
        until: Date
    ) -> [(date: Date, number: Int)] {
        var result: [(date: Date, number: Int)] = []
        func append(_ date: Date, _ number: Int) {
            if date > now, date <= until, result.last.map({ $0.date < date }) ?? true, result.count < maxPending {
                result.append((date, number))
            }
        }

        let reduced = max(DeviceHandoff.reducedInterval, base)
        // Start from the last step at or before `now`, so long-overdue nags don't loop from their start.
        var step = max(0, (now.timeIntervalSince(start) / reduced).rounded(.down))
        var number = 0
        while result.count < maxPending {
            let next = start.addingTimeInterval(step * reduced)
            guard next < handoffUntil, next <= until else { break }
            step += 1
            number = Int(step)
            let fire = quietHours.nextAllowed(after: next, calendar: calendar)
            if fire < handoffUntil { append(fire, number) }
        }

        let escalation = checkIn ? Escalation.steady : task.style.escalation
        if resumesRepeating {
            var next = handoffUntil
            var number = max(2, number + 1)
            var iterations = 0
            while next <= until, result.count < maxPending, iterations < 20_000 {
                iterations += 1
                let fire = quietHours.nextAllowed(after: next, calendar: calendar)
                append(fire, number)
                number += 1
                next = fire.addingTimeInterval(escalation.interval(base: base, overdue: fire.timeIntervalSince(task.startAt)))
            }
        } else {
            for date in fireDates(for: task, from: start, base: base, checkIn: checkIn, quietHours: quietHours, now: now, until: until)
            where date.date >= handoffUntil {
                append(date.date, date.number)
            }
        }
        return result
    }

    /// Fire dates after `now` inside the nag's windows, each with the start of its window. Every window
    /// starts its own escalation curve, so a nag left undone yesterday doesn't start today at full pace.
    /// Fires after a window's end are dropped, including ones quiet hours push past it.
    func windowFireDates(
        for task: NagTask,
        window: NagWindow,
        from start: Date,
        handoffUntil: Date? = nil,
        quietHours: QuietHours,
        now: Date,
        until: Date
    ) -> [(date: Date, number: Int, instanceStart: Date, checkIn: Bool)] {
        var result: [(date: Date, number: Int, instanceStart: Date, checkIn: Bool)] = []
        let base = TimeInterval(window.intervalMinutes * 60)
        let reduced = max(DeviceHandoff.reducedInterval, base)
        for instance in window.instances(from: max(now, start), through: until, calendar: calendar) {
            // Checked in only if started during this window instance.
            let checkIn = task.isStarted(at: now) && task.startedAt.map { $0 >= instance.start && $0 <= instance.end } == true
            let escalation = checkIn ? Escalation.steady : task.style.escalation
            var next = max(instance.start, start)
            var number = 0
            var iterations = 0
            while next <= instance.end, next <= until, result.count < maxPending, iterations < 2_000 {
                iterations += 1
                let fire = quietHours.nextAllowed(after: next, calendar: calendar)
                guard fire <= instance.end else { break }
                number += 1
                if fire > now, fire <= until, result.last?.date != fire {
                    result.append((fire, number, instance.start, checkIn))
                }
                if let handoffUntil, fire < handoffUntil {
                    next = fire.addingTimeInterval(reduced)
                } else {
                    next = fire.addingTimeInterval(escalation.interval(base: base, overdue: fire.timeIntervalSince(instance.start)))
                }
            }
            if result.count >= maxPending { break }
        }
        return result
    }

    /// Fire dates after `now`, following the escalation curve from `start`. Anchored on `start` rather than
    /// `now` so re-planning produces the same dates (and identifiers) instead of pushing nags back.
    func fireDates(
        for task: NagTask,
        from start: Date,
        base: TimeInterval,
        checkIn: Bool = false,
        quietHours: QuietHours,
        now: Date,
        until: Date
    ) -> [(date: Date, number: Int)] {
        var result: [(date: Date, number: Int)] = []
        var next = start
        var number = 0
        var iterations = 0
        while next <= until, result.count < maxPending, iterations < 20_000 {
            iterations += 1
            let fire = quietHours.nextAllowed(after: next, calendar: calendar)
            number += 1
            if fire > now, fire <= until, result.last?.date != fire {
                result.append((fire, number))
            }
            let overdue = fire.timeIntervalSince(task.startAt)
            let escalation = checkIn ? Escalation.steady : task.style.escalation
            next = fire.addingTimeInterval(escalation.interval(base: base, overdue: overdue))
        }
        return result
    }
}

/// Nag copy that gets pushier the longer something is ignored. Varied on purpose: the same words every
/// time are easy to tune out.
public enum NagMessages {
    static let tierStarts: [TimeInterval] = [0, 15 * 60, 60 * 60, 3 * 60 * 60]

    public static func tier(overdue: TimeInterval) -> Int {
        tierStarts.lastIndex { overdue >= $0 } ?? 0
    }

    static func nextTierChange(overdue: TimeInterval) -> TimeInterval? {
        tierStarts.first { $0 > overdue }
    }

    public static func body(
        title: String,
        notes: String,
        number: Int,
        overdue: TimeInterval,
        tone: NagTone = .standard
    ) -> String {
        if number <= 1 {
            return notes.isEmpty ? firstStep(for: tone) : notes
        }
        let late = NagFormat.duration(overdue)
        let lines = lines(for: tone, tier: tier(overdue: overdue), number: number, late: late)
        return lines[number % lines.count]
    }

    /// "Step 2 of 5: Shoes on" for a routine, or `nil` for a plain nag.
    public static func stepLine(for task: NagTask) -> String? {
        guard let label = task.stepLabel else { return nil }
        guard let step = task.currentStep else { return label }
        return "\(label): \(step.title)"
    }

    /// Puts the current step first, so it shows even when the body is cut short.
    public static func withStep(_ step: String?, _ body: String) -> String {
        guard let step else { return body }
        return "\(step)\n\(body)"
    }

    public static func repeatingBody(title: String, tier: Int, tone: NagTone = .standard) -> String {
        switch tone {
        case .gentle:
            switch tier {
            case 0: "When you're ready, try the smallest step."
            case 1: "A small start still counts. Try two minutes."
            case 2: "This can wait for your next small step."
            default: "Be kind to yourself. One tiny step is enough."
            }
        case .standard:
            switch tier {
            case 0: "It's time. Start with the smallest step."
            case 1: "Still not done. Two minutes is enough to start."
            case 2: "Overdue. This takes less time than ignoring me."
            default: "I'm not going to stop until this is done."
            }
        case .pushy:
            switch tier {
            case 0: "Start now. Do the smallest step."
            case 1: "No more waiting. Give it two minutes."
            case 2: "It's overdue. Do the first step now."
            default: "Do it now. One tiny step, no excuses."
            }
        }
    }

    public static func checkInBody(
        title: String,
        number: Int,
        working: TimeInterval,
        tone: NagTone = .standard
    ) -> String {
        let lines = checkInLines(for: tone)
        return lines[number % lines.count]
    }

    public static func checkInRepeatingBody(title: String, tone: NagTone = .standard) -> String {
        switch tone {
        case .gentle: "How's it going? Take one small next step when you're ready."
        case .standard: "How's it going? Mark it done when it is."
        case .pushy: "Keep moving. Do the next step, then mark it done."
        }
    }

    private static func firstStep(for tone: NagTone) -> String {
        switch tone {
        case .gentle: "When you're ready, start with one small step."
        case .standard: "It's time. Start with the smallest step."
        case .pushy: "Start now. Do the smallest step."
        }
    }

    private static func lines(for tone: NagTone, tier: Int, number: Int, late: String) -> [String] {
        switch tone {
        case .gentle:
            switch tier {
            case 0: [
                "A good moment for one small step.",
                "This is still here when you're ready.",
                "Try just the first tiny step.",
            ]
            case 1: [
                "\(late) later. A two-minute start still counts.",
                "No judgment. Pick one small next step.",
                "When you're ready, do the first tiny step.",
            ]
            case 2: [
                "\(late) overdue. One small step can restart it.",
                "Be kind to yourself. Try just two minutes.",
                "This can begin with one manageable step.",
            ]
            default: [
                "Still here to help. Choose one tiny step.",
                "\(late) overdue. Start small when you're ready.",
                "A fresh start can be just one small action.",
            ]
            }
        case .standard:
            switch tier {
            case 0: [
                "Nag #\(number). Now's a good moment.",
                "Hey. This is still waiting for you.",
                "Quick one: just start it.",
            ]
            case 1: [
                "Still not done, \(late) later. Two minutes is enough to start.",
                "Nag #\(number). You said you'd do this.",
                "Overdue by \(late). Do the first tiny step.",
            ]
            case 2: [
                "Nag #\(number). Seriously, \(late) overdue.",
                "This takes less time than ignoring me.",
                "Future you is asking. \(late) overdue.",
            ]
            default: [
                "Nag #\(number). I'm not going to stop.",
                "\(late) overdue. Still here. Still nagging.",
                "Do it now and I'll go quiet.",
            ]
            }
        case .pushy:
            switch tier {
            case 0: [
                "Nag #\(number). Start the first step now.",
                "Stop waiting. Do one tiny step.",
                "Start it now. Just the first action.",
            ]
            case 1: [
                "\(late) late. Give it two minutes now.",
                "Nag #\(number). Do the first step already.",
                "It's overdue. Start with one tiny step now.",
            ]
            case 2: [
                "Nag #\(number). \(late) overdue. Act now.",
                "Enough waiting. Do one small step now.",
                "It's overdue. Take the first action now.",
            ]
            default: [
                "Nag #\(number). No more delays. Start now.",
                "\(late) overdue. Do one tiny step now.",
                "Do the first step now. No more excuses.",
            ]
            }
        }
    }

    private static func checkInLines(for tone: NagTone) -> [String] {
        switch tone {
        case .gentle: [
            "Still on it? Try one small next step when you're ready.",
            "How's it going? A tiny next step still counts.",
            "A gentle check-in. Keep going when you're ready.",
        ]
        case .standard: [
            "Still on it? Nudge when you're done.",
            "How's it going? Mark it done when it is.",
            "A gentle check-in. Keep going when you're ready.",
        ]
        case .pushy: [
            "Still on it? Do the next step, then mark it done.",
            "Keep moving. Take one small next step now.",
            "Check-in time. Finish the next step now.",
        ]
        }
    }
}
