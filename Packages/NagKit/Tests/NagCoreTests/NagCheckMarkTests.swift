import Foundation
import Testing
@testable import NagCore

@Suite struct NagCheckMarkTests {
    let calendar = Fixture.calendar
    /// Every day, 9:30 AM to 5:00 PM, every 30 minutes.
    let window = NagWindow(startMinute: 9 * 60 + 30, endMinute: 17 * 60, weekdays: Set(1...7), intervalMinutes: 30)

    func windowed(startAt: Date) -> NagTask {
        var task = NagTask(title: "Stand up", startAt: startAt, now: Fixture.date(27, 8))
        task.setWindow(window)
        return task
    }

    @Test func newlyCreatedRepeatingNagWithNothingDueTodayStaysOpen() {
        // Next occurrence is tomorrow, and the nag has never been completed.
        let task = NagTask(title: "Meds", startAt: Fixture.date(29, 8), repeatRule: .daily, now: Fixture.date(28, 21))
        let now = Fixture.date(28, 21)
        #expect(task.isSatisfied(at: now, calendar: calendar))
        #expect(!task.wasCompleted(on: now, calendar: calendar))
        #expect(!task.showsFinishedCheck(at: now, calendar: calendar))
        #expect(task.checkMark(at: now, calendar: calendar) == .open)
    }

    @Test func newlyCreatedWindowedNagAfterTodaysWindowStaysOpen() {
        var task = windowed(startAt: Fixture.date(29, 9))
        task.alignStartToSchedule(previous: nil, now: Fixture.date(28, 18), calendar: calendar)
        let now = Fixture.date(28, 18)
        #expect(task.startAt == Fixture.date(29, 9, 30))
        #expect(task.lastCompletedAt == nil)
        #expect(task.isSatisfied(at: now, calendar: calendar))
        #expect(task.checkMark(at: now, calendar: calendar) == .open)
        #expect(!task.isDoneTodayAwaitingNextWindow(at: now, calendar: calendar))
    }

    @Test func windowedNagCompletedTodayShowsTheNextWindowMark() {
        var task = windowed(startAt: Fixture.date(28, 9, 30))
        let doneAt = Fixture.date(28, 11)
        task.complete(at: doneAt, calendar: calendar)
        let now = Fixture.date(28, 12)
        #expect(task.lastCompletedAt == doneAt)
        #expect(task.startAt == Fixture.date(29, 9, 30))
        #expect(task.isDoneTodayAwaitingNextWindow(at: now, calendar: calendar))
        #expect(!task.showsFinishedCheck(at: now, calendar: calendar))
        #expect(task.checkMark(at: now, calendar: calendar) == .doneTodayNextWindow)
    }

    @Test func dailyNagCompletedTodayKeepsTheFinishedCheck() {
        var task = NagTask(title: "Meds", startAt: Fixture.date(28, 8), repeatRule: .daily, now: Fixture.date(27, 20))
        task.complete(at: Fixture.date(28, 9), calendar: calendar)
        let now = Fixture.date(28, 12)
        #expect(task.showsFinishedCheck(at: now, calendar: calendar))
        #expect(!task.isDoneTodayAwaitingNextWindow(at: now, calendar: calendar))
        #expect(task.checkMark(at: now, calendar: calendar) == .finished)
    }

    @Test func finishedOneOffKeepsTheFinishedCheck() {
        var task = NagTask(title: "Taxes", startAt: Fixture.date(28, 8), now: Fixture.date(28, 7))
        task.complete(at: Fixture.date(28, 9), calendar: calendar)
        #expect(task.checkMark(at: Fixture.date(28, 10), calendar: calendar) == .finished)
    }

    @Test func windowedNagIsOpenAgainWhenTheNextWindowStarts() {
        var task = windowed(startAt: Fixture.date(28, 9, 30))
        task.complete(at: Fixture.date(28, 11), calendar: calendar)
        let nextMorning = Fixture.date(29, 9, 30)
        #expect(!task.isDoneTodayAwaitingNextWindow(at: nextMorning, calendar: calendar))
        #expect(task.checkMark(at: nextMorning, calendar: calendar) == .open)
        #expect(task.isOutstanding(at: nextMorning))
    }

    @Test func dueWindowedNagStaysOpen() {
        let task = windowed(startAt: Fixture.date(28, 9, 30))
        let now = Fixture.date(28, 11)
        #expect(task.isOutstanding(at: now))
        #expect(task.checkMark(at: now, calendar: calendar) == .open)
    }

    @Test func archivedNagUsesTheArchivedMark() {
        let now = Fixture.date(28, 10)
        let task = NagTask(title: "Old", startAt: Fixture.date(28, 8), now: Fixture.date(28, 7))
        var state = NagState(tasks: [task])
        state.setTaskArchived(task.id, archived: true, at: now)
        #expect(state.task(task.id)?.checkMark(at: now, calendar: calendar) == .archived)
    }
}
