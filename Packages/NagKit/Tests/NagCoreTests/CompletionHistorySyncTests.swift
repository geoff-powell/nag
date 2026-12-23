import Foundation
import Testing
@testable import NagCore

@Suite struct CompletionHistorySyncTests {
    let calendar = Fixture.calendar
    /// Wednesday 28 October. Its week starts on Sunday the 25th, so records from 23 August on are kept
    /// individually and earlier weeks are rolled up.
    let now = Fixture.date(28, 12)
    let meds = UUID()
    let walk = UUID()

    private func record(_ nag: UUID, done: Date, title: String = "Meds") -> CompletionRecord {
        CompletionRecord(nagID: nag, title: title, scheduledAt: done.addingTimeInterval(-600), completedAt: done)
    }

    /// A rollup for the week starting Sunday 2 August, well before the cutoff.
    private func augustRollup(_ nag: UUID, count: Int, calendar: Calendar? = nil) -> CompletionRollup {
        let calendar = calendar ?? self.calendar
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: Fixture.date(5, 12, month: 8))!.start
        return CompletionRollup(nagID: nag, title: "Meds", weekStart: weekStart, count: count, totalStartDelay: Double(count) * 60)
    }

    // MARK: - Records

    @Test func recentCompletionsFromAnotherDeviceAreAddedOnce() {
        let shared = record(meds, done: Fixture.date(27, 8))
        var phone = CompletionHistory(records: [shared])
        let mac = CompletionHistory(records: [shared, record(walk, done: Fixture.date(28, 9), title: "Walk")])

        phone.merge(mac, now: now, calendar: calendar)

        #expect(phone.records.map(\.nagID) == [meds, walk])
        let review = WeeklyReview.make(history: phone, tasks: [], week: now, now: now, calendar: calendar)
        #expect(review.doneCount == 2)
    }

    @Test func mergingTheSameHistoryAgainChangesNothing() {
        var phone = CompletionHistory(records: [record(meds, done: Fixture.date(27, 8))], rollups: [augustRollup(meds, count: 3)])
        var mac = CompletionHistory(records: [record(walk, done: Fixture.date(28, 9))], rollups: [augustRollup(walk, count: 2)])
        mac.removeCompletion(nagID: meds, completedAt: Fixture.date(26, 8))

        phone.merge(mac, now: now, calendar: calendar)
        let once = phone
        phone.merge(mac, now: now, calendar: calendar)

        #expect(phone == once)
    }

    @Test func completionsTooOldToKeepIndividuallyArentImported() {
        // This device has already rolled up August, so these would be counted twice.
        var phone = CompletionHistory(rollups: [augustRollup(meds, count: 2)])
        let stale = CompletionHistory(records: [record(meds, done: Fixture.date(4, 8, month: 8)), record(meds, done: Fixture.date(5, 8, month: 8))])

        phone.merge(stale, now: now, calendar: calendar)

        #expect(phone.records.isEmpty)
        #expect(phone.rollups.map(\.count) == [2])
    }

    // MARK: - Undo

    @Test func anUndoOnAnotherDeviceRemovesTheCompletion() {
        let done = Fixture.date(27, 8)
        var phone = CompletionHistory(records: [record(meds, done: done)])
        var mac = CompletionHistory(records: [record(meds, done: done)])
        mac.removeCompletion(nagID: meds, completedAt: done)

        phone.merge(mac, now: now, calendar: calendar)

        #expect(phone.records.isEmpty)
        #expect(phone.undone == [CompletionKey(nagID: meds, completedAt: done)])
    }

    @Test func aStaleCopyDoesntBringAnUndoneCompletionBack() {
        let done = Fixture.date(27, 8)
        var phone = CompletionHistory(records: [record(meds, done: done)])
        phone.removeCompletion(nagID: meds, completedAt: done)
        let staleMac = CompletionHistory(records: [record(meds, done: done)])

        phone.merge(staleMac, now: now, calendar: calendar)

        #expect(phone.records.isEmpty)
    }

    @Test func anUndoThatArrivesFirstStillWins() {
        // The undo came through nag sync before the record came through history sync.
        let done = Fixture.date(27, 8)
        var phone = CompletionHistory()
        phone.apply([.undone(nagID: meds, completedAt: done)])

        phone.record(record(meds, done: done))

        #expect(phone.records.isEmpty)
    }

    @Test func undosAreForgottenOnceTooOldToSync() {
        var history = CompletionHistory()
        history.removeCompletion(nagID: meds, completedAt: Fixture.date(5, 8, month: 1))
        history.removeCompletion(nagID: walk, completedAt: Fixture.date(27, 8))

        history.prune(now: now, calendar: calendar)

        #expect(history.undone == [CompletionKey(nagID: walk, completedAt: Fixture.date(27, 8))])
    }

    @Test func undosOutliveTheDetailWindow() {
        var history = CompletionHistory()
        history.removeCompletion(nagID: meds, completedAt: Fixture.date(5, 8, month: 8))
        history.prune(now: now, calendar: calendar)
        #expect(history.undone.count == 1)
    }

    @Test func aStaleRollupCantReviveAnUndoneCompletion() {
        let done = Fixture.date(5, 8, month: 8)
        let shared = record(meds, done: done)
        var phone = CompletionHistory(records: [shared])
        var mac = CompletionHistory(records: [shared])
        phone.removeCompletion(nagID: meds, completedAt: done)

        mac.merge(phone, now: now, calendar: calendar)
        #expect(mac.rollups.isEmpty)
        #expect(mac.records.isEmpty)

        phone.merge(mac, now: now, calendar: calendar)
        #expect(phone.rollups.isEmpty)
    }

    @Test func stalePeerRecordsArriveAsRollups() {
        var phone = CompletionHistory()
        let stale = CompletionHistory(records: [record(meds, done: Fixture.date(4, 8, month: 8)), record(meds, done: Fixture.date(5, 8, month: 8))])

        phone.merge(stale, now: now, calendar: calendar)

        #expect(phone.records.isEmpty)
        #expect(phone.rollups.map(\.count) == [2])
    }

    @Test func recordsRolledUpByTheCapAreNotCountedAgain() {
        let start = Fixture.date(23, 0, month: 8)
        let all = (0..<(CompletionHistory.maxRecords + 20)).map { record(UUID(), done: start.addingTimeInterval(Double($0) * 60)) }
        var phone = CompletionHistory(records: all)
        let mac = CompletionHistory(records: all)

        phone.merge(mac, now: now, calendar: calendar)
        let once = phone
        #expect(once.records.count == CompletionHistory.maxRecords)
        for _ in 0..<3 { phone.merge(mac, now: now, calendar: calendar) }

        #expect(phone.records.count == once.records.count)
        #expect(phone.rollups.map(\.count) == once.rollups.map(\.count))
    }

    // MARK: - Rollups

    @Test func rolledUpWeeksTakeTheLargerTotalInsteadOfTheSum() {
        var phone = CompletionHistory(rollups: [augustRollup(meds, count: 5)])
        let mac = CompletionHistory(rollups: [augustRollup(meds, count: 6), augustRollup(walk, count: 2)])

        phone.merge(mac, now: now, calendar: calendar)

        let review = WeeklyReview.make(history: phone, tasks: [], week: Fixture.date(5, 12, month: 8), now: now, calendar: calendar)
        #expect(review.doneCount == 8)
        #expect(phone.rollups.count == 2)

        var mac2 = mac
        mac2.merge(CompletionHistory(rollups: [augustRollup(meds, count: 5)]), now: now, calendar: calendar)
        #expect(mac2.rollups.first { $0.nagID == meds }?.count == 6)
    }

    @Test func localRecordsAreRolledUpBeforeTheOtherDevicesRollupIsMatched() {
        // This device last pruned before August left the detail window, so it still has the records.
        let records = (0..<4).map { record(meds, done: Fixture.date(3 + $0, 8, month: 8)) }
        var phone = CompletionHistory(records: records)
        let mac = CompletionHistory(rollups: [augustRollup(meds, count: 4)])

        phone.merge(mac, now: now, calendar: calendar)

        #expect(phone.records.isEmpty)
        #expect(phone.rollups.map(\.count) == [4])
    }

    @Test func rollupsForWeeksStillKeptIndividuallyAreIgnored() {
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)!.start
        var phone = CompletionHistory(records: [record(meds, done: Fixture.date(27, 8))])
        let mac = CompletionHistory(rollups: [CompletionRollup(nagID: meds, title: "Meds", weekStart: thisWeek, count: 1)])

        phone.merge(mac, now: now, calendar: calendar)

        #expect(phone.rollups.isEmpty)
        #expect(WeeklyReview.make(history: phone, tasks: [], week: now, now: now, calendar: calendar).doneCount == 1)
    }

    @Test func rollupsFromAnotherTimeZoneLineUpWithTheSameWeek() {
        var losAngeles = calendar
        losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        var phone = CompletionHistory(rollups: [augustRollup(meds, count: 3)])
        let mac = CompletionHistory(rollups: [augustRollup(meds, count: 4, calendar: losAngeles)])

        phone.merge(mac, now: now, calendar: calendar)

        #expect(phone.rollups.count == 1)
        #expect(phone.rollups.first?.count == 4)
        #expect(phone.rollups.first?.weekStart == augustRollup(meds, count: 0).weekStart)
    }

    // MARK: - Payload

    @Test func payloadRoundTrips() throws {
        var history = CompletionHistory(records: [record(meds, done: Fixture.date(27, 8))], rollups: [augustRollup(meds, count: 3)])
        history.removeCompletion(nagID: walk, completedAt: Fixture.date(26, 8))

        let payload = try #require(history.syncPayload())

        #expect(CompletionHistory(syncPayload: payload) == history)
        #expect(CompletionHistory(syncPayload: Data("not a payload".utf8)) == nil)
    }

    @Test func aFullHistoryFitsInItsShareOfICloud() throws {
        let records = (0..<CompletionHistory.maxRecords).map { index in
            record(UUID(), done: Fixture.date(23, 0, month: 8).addingTimeInterval(Double(index) * 3_600), title: "Nag \(index)")
        }
        let rollups = (0..<CompletionHistory.maxRollups).map { index in
            CompletionRollup(nagID: UUID(), title: "Nag \(index)", weekStart: Fixture.date(1, 0, month: 1).addingTimeInterval(Double(index) * 3_600), count: 7)
        }
        let history = CompletionHistory(records: records, rollups: rollups)

        let payload = try #require(history.syncPayload())
        let decoded = try #require(CompletionHistory(syncPayload: payload))

        #expect(payload.count <= CompletionHistory.maxSyncBytes)
        #expect(decoded.records.last == records.last)
    }

    @Test func anOversizedPayloadDropsTheOldestRollupsFirst() throws {
        let rollups = (0..<200).map { index in
            CompletionRollup(nagID: UUID(), title: "Nag \(index)", weekStart: Fixture.date(1, 0, month: 1).addingTimeInterval(Double(index) * 3_600), count: 1)
        }
        let records = [record(meds, done: Fixture.date(27, 8))]
        let history = CompletionHistory(records: records, rollups: rollups)
        let full = try #require(history.syncPayload())
        let smaller = try #require(history.syncPayload(maxBytes: full.count / 2))

        let trimmed = try #require(CompletionHistory(syncPayload: smaller))

        #expect(trimmed.records == records)
        #expect(trimmed.rollups.count < rollups.count)
        #expect(trimmed.rollups.last == rollups.last)
    }

    @Test func historiesSavedBeforeSyncStillLoad() throws {
        let json = #"{"records":[],"rollups":[]}"#
        let history = try JSONDecoder().decode(CompletionHistory.self, from: Data(json.utf8))
        #expect(history.undone.isEmpty)
    }

    // MARK: - Store

    @Test func theStoreSavesMergedHistory() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SharedStore(directory: directory)
        let mac = CompletionHistory(records: [record(meds, done: Fixture.date(27, 8))])

        store.updateHistory { $0.merge(mac, now: now, calendar: calendar) }

        #expect(store.loadHistory().records == mac.records)
    }
}
