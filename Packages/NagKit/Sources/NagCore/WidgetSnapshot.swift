import Foundation

public struct NagSummary: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var dueAt: Date
    public var isOverdue: Bool
    public var isSnoozed: Bool
    public var isStarted: Bool
    /// False when completion requires a key scan, even if the underlying task is otherwise completable.
    public var canComplete: Bool
    public var canSnooze: Bool
    public var needsKeyScan: Bool

    public init(
        id: UUID,
        title: String,
        dueAt: Date,
        isOverdue: Bool,
        isSnoozed: Bool,
        isStarted: Bool,
        canComplete: Bool,
        canSnooze: Bool,
        needsKeyScan: Bool
    ) {
        self.id = id
        self.title = title
        self.dueAt = dueAt
        self.isOverdue = isOverdue
        self.isSnoozed = isSnoozed
        self.isStarted = isStarted
        self.canComplete = canComplete
        self.canSnooze = canSnooze
        self.needsKeyScan = needsKeyScan
    }
}

public struct LockSummary: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var symbol: String
    public var isShielding: Bool
    public var isLockEngaged: Bool
    public var openUntil: Date?
    public var waitEndsAt: Date?
    public var stepsRemaining: Int

    public init(
        id: UUID,
        name: String,
        symbol: String,
        isShielding: Bool,
        isLockEngaged: Bool = true,
        openUntil: Date?,
        waitEndsAt: Date?,
        stepsRemaining: Int
    ) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.isShielding = isShielding
        self.isLockEngaged = isLockEngaged
        self.openUntil = openUntil
        self.waitEndsAt = waitEndsAt
        self.stepsRemaining = stepsRemaining
    }
}

private extension LockSummary {
    static func make(
        from profile: LockProfile,
        state: NagState,
        now: Date,
        calendar: Calendar
    ) -> LockSummary {
        let waitMinutes = profile.requirements.compactMap { requirement -> Int? in
            if case .wait(let minutes) = requirement.kind { return minutes }
            return nil
        }.max()
        let waitEndsAt = profile.session?.unlockRequestedAt.flatMap { requested in
            waitMinutes.map { requested.addingTimeInterval(TimeInterval($0 * 60)) }
        }
        return LockSummary(
            id: profile.id,
            name: profile.name,
            symbol: profile.symbol,
            isShielding: profile.isShielding(at: now),
            isLockEngaged: profile.isEngaged,
            openUntil: profile.unlockedUntil,
            waitEndsAt: waitEndsAt,
            stepsRemaining: UnlockEvaluator.evaluate(
                profile,
                state: state,
                steps: nil,
                now: now,
                calendar: calendar
            ).filter { !$0.isMet }.count
        )
    }
}

public struct WidgetSnapshot: Hashable, Sendable {
    public var dueCount: Int
    public var oldestOverdue: NagSummary?
    public var due: [NagSummary]
    public var locks: [LockSummary]
    public var nextChange: Date?

    public init(
        dueCount: Int,
        oldestOverdue: NagSummary?,
        due: [NagSummary],
        locks: [LockSummary],
        nextChange: Date?
    ) {
        self.dueCount = dueCount
        self.oldestOverdue = oldestOverdue
        self.due = due
        self.locks = locks
        self.nextChange = nextChange
    }

    public static func needsKeyScan(_ task: NagTask, in state: NagState) -> Bool {
        task.proof.keyID.flatMap(state.key) != nil
    }

    public static func make(
        from state: NagState,
        now: Date,
        calendar: Calendar,
        limit: Int = 4
    ) -> WidgetSnapshot {
        var allDue: [NagSummary] = []
        allDue.reserveCapacity(state.tasks.count)
        var nextChange: Date?

        func consider(_ date: Date?) {
            guard let date, date > now, date < (nextChange ?? .distantFuture) else { return }
            nextChange = date
        }

        for task in state.tasks {
            guard !task.isArchived, !task.isFinished, !state.isSuppressed(task) else { continue }
            let nagStart = task.nagStart
            if let window = task.activeWindow {
                consider(window.instance(containing: now, calendar: calendar)?.end.addingTimeInterval(1))
                consider(window.nextStart(after: now, calendar: calendar))
            }
            if !task.isOutstanding(at: now) { consider(nagStart) }
            consider(task.snoozedUntil)
            consider(task.workingUntil())

            guard state.isDue(task, at: now, calendar: calendar) else { continue }
            let actions = NagActionAvailability.make(task: task, state: state, now: now, calendar: calendar)
            allDue.append(NagSummary(
                id: task.id,
                title: task.title,
                dueAt: nagStart ?? task.startAt,
                isOverdue: task.isNagging(at: now) && task.isInWindow(at: now, calendar: calendar),
                isSnoozed: task.isSnoozed(at: now),
                isStarted: task.isStarted(at: now),
                canComplete: actions.canComplete,
                canSnooze: actions.canSnooze,
                needsKeyScan: actions.needsKeyScan
            ))
        }

        allDue.sort {
            if $0.isSnoozed != $1.isSnoozed { return !$0.isSnoozed }
            if $0.dueAt != $1.dueAt { return $0.dueAt < $1.dueAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        let oldestOverdue = allDue.first(where: \.isOverdue)
        let visibleDue = allDue.prefix(max(0, limit))

        var locks: [LockSummary] = []
        locks.reserveCapacity(state.profiles.count)
        for profile in state.profiles where profile.isEngaged {
            let openUntil = profile.unlockedUntil
            consider(openUntil)
            let summary = LockSummary.make(from: profile, state: state, now: now, calendar: calendar)
            consider(summary.waitEndsAt)
            locks.append(summary)
        }
        locks.sort {
            if $0.isShielding != $1.isShielding { return $0.isShielding }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }

        return WidgetSnapshot(
            dueCount: allDue.count,
            oldestOverdue: oldestOverdue,
            due: Array(visibleDue),
            locks: locks,
            nextChange: nextChange
        )
    }

    public static func sample(now: Date = .now) -> WidgetSnapshot {
        let due = NagSummary(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            title: "Take medication",
            dueAt: now.addingTimeInterval(-25 * 60),
            isOverdue: true,
            isSnoozed: false,
            isStarted: false,
            canComplete: true,
            canSnooze: true,
            needsKeyScan: false
        )
        let lock = LockSummary(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            name: "Focus",
            symbol: "lock.fill",
            isShielding: true,
            openUntil: nil,
            waitEndsAt: nil,
            stepsRemaining: 2
        )
        return WidgetSnapshot(dueCount: 1, oldestOverdue: due, due: [due], locks: [lock], nextChange: nil)
    }
}

/// What Nag's Control Center controls display. `lockID` is nil for an unconfigured control.
public struct ControlState: Hashable, Sendable {
    public var dueCount: Int
    public var lock: LockSummary?
    /// Engaged rather than shielding, so a temporarily unlocked lock honestly remains on.
    public var isLockEngaged: Bool

    /// Fixed values for control previews in the gallery.
    public static func preview(dueCount: Int, lock: LockSummary?, isLockEngaged: Bool) -> ControlState {
        ControlState(dueCount: dueCount, lock: lock, isLockEngaged: isLockEngaged)
    }

    public static func make(
        from state: NagState,
        lockID: UUID?,
        now: Date,
        calendar: Calendar
    ) -> ControlState {
        let profile = lockID.flatMap(state.profile)
        return ControlState(
            dueCount: WidgetSnapshot.make(from: state, now: now, calendar: calendar).dueCount,
            lock: profile.map { LockSummary.make(from: $0, state: state, now: now, calendar: calendar) },
            isLockEngaged: profile?.isEngaged ?? false
        )
    }
}
