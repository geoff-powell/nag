import Foundation
import Testing
@testable import NagCore

@Suite struct NagPlannerWindowReviewTests {
    let calendar = Fixture.calendar
    let window = NagWindow(startMinute: 9 * 60 + 30, endMinute: 17 * 60, weekdays: [2, 3, 4, 5, 6], intervalMinutes: 30)
    let mondayOnly = NagWindow(startMinute: 9 * 60 + 30, endMinute: 17 * 60, weekdays: [2], intervalMinutes: 30)

    func task(startAt: Date, escalation: Escalation = .steady, window: NagWindow) -> NagTask {
        var task = NagTask(title: "Stand up", startAt: startAt, style: NagStyle(escalation: escalation), now: Fixture.date(27, 8))
        task.setWindow(window)
        return task
    }

    func planner() -> NagPlanner {
        NagPlanner(maxPending: 500, horizon: 48 * 3600, calendar: calendar)
    }

    @Test func mondayOnlyWindowPlannedFridayStillWakes() {
        let task = task(startAt: Fixture.date(2, 9, 30, month: 11), window: mondayOnly)
        let plan = planner().plan(tasks: [task], quietHours: QuietHours(), now: Fixture.date(30, 18))
        #expect(plan.notifications.isEmpty)
        let wake = try! #require(plan.nextWake)
        #expect(wake > Fixture.date(30, 18))
        #expect(wake <= Fixture.date(2, 9, 30, month: 11))
    }

    @Test func inWindowPlanWakesJustAfterEnd() {
        let task = task(startAt: Fixture.date(28, 9, 30), window: window)
        // Last reminder of the window already fired.
        let plan = planner().plan(tasks: [task], quietHours: QuietHours(), now: Fixture.date(28, 17))
        #expect(plan.nextWake == Fixture.date(28, 17).addingTimeInterval(1))
    }

    @Test func handoffThrottlesWindowFires() {
        let task = task(startAt: Fixture.date(28, 9, 30), window: window)
        let handoffUntil = Fixture.date(28, 14)
        let plan = planner().plan(tasks: [task], quietHours: QuietHours(), handoffUntil: handoffUntil, now: Fixture.date(28, 9, 31))
        let dates = plan.notifications.compactMap { n -> Date? in
            if case .at(let date) = n.trigger { return date }
            return nil
        }.sorted()
        let before = dates.filter { $0 < handoffUntil }
        let step = max(DeviceHandoff.reducedInterval, 1800)
        #expect(zip(before, before.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= step })
        #expect(dates.contains { $0 >= handoffUntil })
    }

    @Test func startedYesterdayDoesNotCheckInToday() {
        var task = task(startAt: Fixture.date(28, 9, 30), escalation: .relentless, window: window)
        task.startedAt = Fixture.date(28, 10)
        task.startAt = Fixture.date(29, 9, 30)
        let plan = planner().plan(tasks: [task], quietHours: QuietHours(), now: Fixture.date(29, 8))
        let fires = plan.notifications.compactMap { n -> (Date, String)? in
            if case .at(let date) = n.trigger, calendar.component(.day, from: date) == 29 { return (date, n.body) }
            return nil
        }.sorted { $0.0 < $1.0 }
        // Normal escalation tightens within the day (steady check-ins would stay at 30 minutes).
        #expect(fires.count > 16)
        let first = try! #require(fires.first)
        #expect(first.1 == NagMessages.body(title: "Stand up", notes: "", number: 1, overdue: 0))
    }
}
