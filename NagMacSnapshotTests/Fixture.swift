import Foundation
import NagKit
@testable import Nag

/// The UI tests' seed (see `MacUITesting`), plus a nag for each section the seed leaves empty and a few locks.
enum Fixture {
    static var nags: NagState {
        let now = Snapshot.now
        var state = MacUITesting.seed("sample", now: now, calendar: Snapshot.calendar)

        var dentist = NagTask(title: "Call the dentist", startAt: now.addingTimeInterval(-90 * 60), now: now.addingTimeInterval(-86_400))
        _ = dentist.snooze(at: now.addingTimeInterval(-5 * 60), minutes: 30)

        let passport = NagTask(
            title: "Renew passport",
            notes: "Photos are in the desk drawer",
            startAt: now.addingTimeInterval(5 * 86_400),
            source: "Reminders",
            now: now
        )

        let parcel = NagTask(title: "Return the parcel", startAt: now.addingTimeInterval(-3 * 86_400), now: now.addingTimeInterval(-4 * 86_400))

        state.tasks += [dentist, passport, parcel]
        state.setTaskArchived(parcel.id, archived: true, at: now)
        return state
    }

    /// Locked, open for a while, and off on a schedule. The apps are made up, so every Mac draws the same
    /// placeholder icon for them.
    static var locks: NagState {
        let now = Snapshot.now
        var state = nags
        let meds = state.tasks.first { $0.title == "Take meds" }!

        var social = LockProfile(
            name: "Social",
            symbol: "bubble.left.and.bubble.right.fill",
            requirements: [
                UnlockRequirement(kind: .completeTasks([meds.id])),
                UnlockRequirement(kind: .typePhrase("I'll check messages after lunch")),
            ],
            strict: true
        )
        social.blockedApps = [
            BlockedApp(bundleID: "dev.nag.snapshots.chat", name: "Chat"),
            BlockedApp(bundleID: "dev.nag.snapshots.feed", name: "Feed"),
        ]
        social.status = .locked(LockSession(startedAt: now.addingTimeInterval(-45 * 60)))

        var games = LockProfile(name: "Games", symbol: "gamecontroller.fill", requirements: [UnlockRequirement(kind: .clearDueNags)])
        games.blockedApps = [BlockedApp(bundleID: "dev.nag.snapshots.game", name: "Game")]
        games.status = .unlocked(LockSession(startedAt: now.addingTimeInterval(-2 * 3600)), until: now.addingTimeInterval(25 * 60))

        let work = LockProfile(
            name: "Work hours",
            symbol: "briefcase.fill",
            requirements: [UnlockRequirement(kind: .wait(minutes: 10))],
            schedule: LockSchedule(),
            lockWhileNagsDue: true
        )

        state.profiles = [social, games, work]
        return state
    }

    /// The seed's lists, with a daily nag linked to "Weekend chores".
    static var lists: NagState {
        let now = Snapshot.now
        var state = nags
        let chores = state.lists.first { $0.title == "Weekend chores" }!
        var reminder = NagTask(title: "Weekend chores", startAt: now.addingTimeInterval(30 * 60), repeatRule: .daily, now: now.addingTimeInterval(-86_400))
        reminder.listID = chores.id
        state.tasks.append(reminder)
        return state
    }
}
