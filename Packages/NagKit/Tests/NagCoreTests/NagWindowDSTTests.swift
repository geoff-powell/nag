import Foundation
import Testing
@testable import NagCore

@Suite struct NagWindowDSTTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()
    let window = NagWindow(startMinute: 60, endMinute: 4 * 60, weekdays: Set(1...7), intervalMinutes: 30)

    func check(month: Int, day: Int) throws {
        let day = calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
        let instance = try #require(window.instance(startingOn: day, calendar: calendar))
        let end = calendar.dateComponents([.day, .hour, .minute], from: instance.end)
        #expect(end.hour == 4 && end.minute == 0)
        #expect(end.day == calendar.component(.day, from: day))
    }

    @Test func springForwardEndsAtFourLocal() throws { try check(month: 3, day: 8) }
    @Test func fallBackEndsAtFourLocal() throws { try check(month: 11, day: 1) }
}
