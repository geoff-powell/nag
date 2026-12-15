import Foundation
import Testing
@testable import NagCore

@Suite struct WidgetSnapshotWindowTests {
    let calendar = Fixture.calendar
    let window = NagWindow(startMinute: 9 * 60, endMinute: 10 * 60, weekdays: [1, 2, 3, 4, 5, 6, 7], intervalMinutes: 30)

    private func windowedTask() -> NagTask {
        var task = NagTask(title: "Windowed", startAt: Fixture.date(28, 8), now: Fixture.date(28, 7))
        task.setWindow(window)
        return task
    }

    @Test func outsideWindowIsNotDue() {
        let snapshot = WidgetSnapshot.make(
            from: NagState(tasks: [windowedTask()]), now: Fixture.date(28, 12), calendar: calendar)
        #expect(snapshot.dueCount == 0)
        #expect(snapshot.due.isEmpty)
    }

    @Test func nextChangeAfterInclusiveWindowEnd() {
        let end = Fixture.date(28, 10)
        let snapshot = WidgetSnapshot.make(from: NagState(tasks: [windowedTask()]), now: end, calendar: calendar)
        #expect(snapshot.nextChange == end.addingTimeInterval(1))
    }
}
