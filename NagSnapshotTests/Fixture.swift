import Foundation
import NagKit
@testable import Nag

/// The UI tests' seed (see `UITesting`), plus a nag for each section the seed leaves empty and a few locks.
enum Fixture {
    static var empty: NagState {
        UITesting.seed("empty", now: Snapshot.now, calendar: Snapshot.calendar)
    }

    static var nags: NagState {
        let now = Snapshot.now
        var state = UITesting.seed("sample", now: now, calendar: Snapshot.calendar)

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

    /// Locked, open for a while, and off on a schedule. "Social" needs the meds nag done, a typed phrase
    /// and a wait that's already over.
    static var locks: NagState {
        let now = Snapshot.now
        var state = nags
        let meds = state.tasks.first { $0.title == "Take meds" }!

        var social = LockProfile(
            name: "Social",
            symbol: "bubble.left.and.bubble.right.fill",
            selectionSummary: SelectionSummary(apps: 3, webDomains: 1),
            requirements: [
                UnlockRequirement(kind: .completeTasks([meds.id])),
                UnlockRequirement(kind: .typePhrase("I'll check messages after lunch")),
                UnlockRequirement(kind: .wait(minutes: 15)),
            ]
        )
        var session = LockSession(startedAt: now.addingTimeInterval(-45 * 60))
        session.unlockRequestedAt = now.addingTimeInterval(-20 * 60)
        social.status = .locked(session)

        var games = LockProfile(
            name: "Games",
            symbol: "gamecontroller.fill",
            selectionSummary: SelectionSummary(categories: 1),
            requirements: [UnlockRequirement(kind: .clearDueNags)]
        )
        games.status = .unlocked(LockSession(startedAt: now.addingTimeInterval(-2 * 3600)), until: now.addingTimeInterval(25 * 60))

        let work = LockProfile(
            name: "Work hours",
            symbol: "briefcase.fill",
            selectionSummary: SelectionSummary(apps: 5),
            requirements: [UnlockRequirement(kind: .wait(minutes: 10))],
            schedule: LockSchedule(),
            lockWhileNagsDue: true
        )

        state.profiles = [social, games, work]
        return state
    }

    /// The seed's "Weekend chores" list with a daily nag linked to it, plus a travel list with tasks
    /// ticked off yesterday and on Sunday.
    static var lists: NagState {
        let now = Snapshot.now
        var state = nags

        let chores = state.lists.first { $0.title == "Weekend chores" }!
        var reminder = NagTask(title: "Weekend chores", startAt: now.addingTimeInterval(30 * 60), repeatRule: .daily, now: now.addingTimeInterval(-86_400))
        reminder.listID = chores.id

        let travel = ListTag(name: "travel", color: .purple, now: now)
        var trip = TaskList(title: "Trip to Lisbon", tagIDs: [travel.id], now: now.addingTimeInterval(-3 * 86_400))
        for title in ["Book flights", "Renew travel insurance", "Pack adapters", "Download offline maps"] {
            trip.addItem(title, now: now.addingTimeInterval(-3 * 86_400))
        }
        trip.setItem(trip.items[0].id, done: true, now: now.addingTimeInterval(-2 * 86_400))
        trip.setItem(trip.items[1].id, done: true, now: now.addingTimeInterval(-86_400))

        state.tasks.append(reminder)
        state.tags.append(travel)
        state.lists.append(trip)
        return state
    }
}
