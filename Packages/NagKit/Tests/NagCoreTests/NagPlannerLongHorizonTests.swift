import Foundation
import Testing
@testable import NagCore

@Suite struct NagPlannerLongHorizonTests {
    let calendar = Fixture.calendar

    @Test func weeklyWindowSixDaysOutFiresWithEightDayHorizon() {
        let mondayOnly = NagWindow(startMinute: 9 * 60 + 30, endMinute: 17 * 60, weekdays: [2], intervalMinutes: 30)
        var task = NagTask(title: "Weekly", startAt: Fixture.date(2, 9, 30, month: 11), style: NagStyle(), now: Fixture.date(27, 8))
        task.setWindow(mondayOnly)
        let now = Fixture.date(27, 18) // Tuesday; next Monday is 6 days out
        let planner = NagPlanner(maxPending: 500, horizon: 192 * 3600, calendar: calendar)
        let plan = planner.plan(tasks: [task], quietHours: QuietHours(), now: now)
        let dates = plan.notifications.compactMap { n -> Date? in
            if case .at(let date) = n.trigger { return date }
            return nil
        }
        #expect(!dates.isEmpty)
        #expect(dates.allSatisfy { $0 >= Fixture.date(2, 9, 30, month: 11) && $0 <= Fixture.date(2, 17, month: 11) })
    }
}
