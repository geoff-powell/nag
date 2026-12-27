import Foundation

/// One finished occurrence of a nag, kept for the weekly review.
public struct CompletionRecord: Codable, Hashable, Sendable {
    public var nagID: UUID
    /// The nag's title when it was done, so the review can still name nags that were deleted since.
    public var title: String
    /// When the occurrence was due.
    public var scheduledAt: Date
    /// When it was marked done.
    public var completedAt: Date
    /// When it was started, if it was started before it was done.
    public var startedAt: Date?
    /// Snoozes used on the occurrence.
    public var snoozes: Int
    /// The nag's key was scanned to prove it.
    public var keyScanned: Bool

    public init(
        nagID: UUID,
        title: String,
        scheduledAt: Date,
        completedAt: Date,
        startedAt: Date? = nil,
        snoozes: Int = 0,
        keyScanned: Bool = false
    ) {
        self.nagID = nagID
        self.title = title
        self.scheduledAt = scheduledAt
        self.completedAt = completedAt
        self.startedAt = startedAt
        self.snoozes = snoozes
        self.keyScanned = keyScanned
    }

    /// How long after it was due the nag was started, or done if it was never started. Getting to it
    /// early counts as on time.
    public var startDelay: TimeInterval {
        max(0, (startedAt ?? completedAt).timeIntervalSince(scheduledAt))
    }
}

/// Completions of one nag in one week, after the individual records were rolled up to save space.
public struct CompletionRollup: Codable, Hashable, Sendable {
    public var nagID: UUID
    public var title: String
    /// Start of the week, in the calendar used when it was rolled up.
    public var weekStart: Date
    public var count: Int
    /// Sum of the records' `startDelay`s.
    public var totalStartDelay: TimeInterval
    public var snoozes: Int
    public var keyScans: Int

    public init(
        nagID: UUID,
        title: String,
        weekStart: Date,
        count: Int = 0,
        totalStartDelay: TimeInterval = 0,
        snoozes: Int = 0,
        keyScans: Int = 0
    ) {
        self.nagID = nagID
        self.title = title
        self.weekStart = weekStart
        self.count = count
        self.totalStartDelay = totalStartDelay
        self.snoozes = snoozes
        self.keyScans = keyScans
    }

    /// A moment safely inside the rolled-up week, even if the time zone has changed since. Use this, not
    /// `weekStart`, to find which week the rollup belongs to.
    public var midweek: Date { weekStart.addingTimeInterval(3.5 * 86_400) }
}

/// Identifies one completion, so an undo can be remembered after its record is gone.
public struct CompletionKey: Codable, Hashable, Sendable {
    public var nagID: UUID
    public var completedAt: Date

    public init(nagID: UUID, completedAt: Date) {
        self.nagID = nagID
        self.completedAt = completedAt
    }
}

/// A change to the history, found by comparing the nag store before and after a write.
public enum CompletionChange: Hashable, Sendable {
    case completed(CompletionRecord)
    case undone(nagID: UUID, completedAt: Date)
}

/// What got done, kept on this device in its own file so extensions that load the nags don't pay for
/// it, and synced with other devices through iCloud. Recent completions are kept individually; older
/// ones are rolled up into weekly totals per nag.
public struct CompletionHistory: Codable, Hashable, Sendable {
    /// Weeks of individual records kept, counting the current week. Older records are rolled up.
    public static let detailWeeks = 10
    /// Most individual records kept, whatever their age. The oldest beyond this are rolled up.
    public static let maxRecords = 1_500
    /// Most weekly rollups kept. The oldest beyond this are dropped.
    public static let maxRollups = 1_000
    /// Weeks an undo is remembered, counting the current week. Longer than `detailWeeks` so a device
    /// that was offline for a while can't bring an undone completion back through a rollup.
    public static let undoRetentionWeeks = detailWeeks + 16
    /// Most undos remembered. The oldest beyond this are forgotten.
    public static let maxUndone = 1_000

    /// Oldest first.
    public var records: [CompletionRecord]
    /// Oldest week first.
    public var rollups: [CompletionRollup]
    /// Completions that were undone, kept while they're recent enough to sync so another device's copy
    /// can't bring them back.
    public var undone: [CompletionKey]

    public init(records: [CompletionRecord] = [], rollups: [CompletionRollup] = [], undone: [CompletionKey] = []) {
        self.records = records
        self.rollups = rollups
        self.undone = undone
    }

    private enum CodingKeys: String, CodingKey {
        case records, rollups, undone
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        records = try c.decodeIfPresent([CompletionRecord].self, forKey: .records) ?? []
        rollups = try c.decodeIfPresent([CompletionRollup].self, forKey: .rollups) ?? []
        undone = try c.decodeIfPresent([CompletionKey].self, forKey: .undone) ?? []
    }

    public var isEmpty: Bool { records.isEmpty && rollups.isEmpty }

    /// Adds a completion. The same completion seen twice, say once here and again through iCloud, is
    /// only kept once, and one that was undone isn't added back.
    public mutating func record(_ record: CompletionRecord) {
        let key = CompletionKey(nagID: record.nagID, completedAt: record.completedAt)
        guard !undone.contains(key),
              !records.contains(where: { $0.nagID == record.nagID && $0.completedAt == record.completedAt })
        else { return }
        let index = records.lastIndex { $0.completedAt <= record.completedAt }.map { $0 + 1 } ?? 0
        records.insert(record, at: index)
    }

    /// Forgets a completion that was undone, and remembers that it was.
    public mutating func removeCompletion(nagID: UUID, completedAt: Date) {
        records.removeAll { $0.nagID == nagID && $0.completedAt == completedAt }
        let key = CompletionKey(nagID: nagID, completedAt: completedAt)
        if !undone.contains(key) { undone.append(key) }
    }

    public mutating func apply(_ changes: [CompletionChange]) {
        for change in changes {
            switch change {
            case .completed(let record): self.record(record)
            case .undone(let nagID, let completedAt): removeCompletion(nagID: nagID, completedAt: completedAt)
            }
        }
    }

    /// Start of the oldest week whose undos are remembered.
    public static func undoCutoff(now: Date, calendar: Calendar) -> Date {
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        return calendar.date(byAdding: .weekOfYear, value: -(undoRetentionWeeks - 1), to: thisWeek) ?? thisWeek
    }

    /// Start of the oldest week whose completions are kept individually.
    public static func detailCutoff(now: Date, calendar: Calendar) -> Date {
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        return calendar.date(byAdding: .weekOfYear, value: -(detailWeeks - 1), to: thisWeek) ?? thisWeek
    }

    /// Rolls up records from before the last `detailWeeks` weeks, and anything past `maxRecords`, into
    /// weekly totals per nag. Then drops the oldest rollups past `maxRollups`, and undos older than
    /// `undoRetentionWeeks` or past `maxUndone`.
    public mutating func prune(now: Date, calendar: Calendar) {
        let cutoff = Self.detailCutoff(now: now, calendar: calendar)
        let undoCutoff = Self.undoCutoff(now: now, calendar: calendar)
        undone.removeAll { $0.completedAt < undoCutoff }
        if undone.count > Self.maxUndone {
            undone = Array(undone.sorted { $0.completedAt < $1.completedAt }.suffix(Self.maxUndone))
        }
        var keep = records.drop { $0.completedAt < cutoff }
        var old = Array(records.prefix(records.count - keep.count))
        if keep.count > Self.maxRecords {
            old += keep.prefix(keep.count - Self.maxRecords)
            keep = keep.suffix(Self.maxRecords)
        }
        guard !old.isEmpty || rollups.count > Self.maxRollups else { return }
        records = Array(keep)

        for record in old {
            let weekStart = calendar.dateInterval(of: .weekOfYear, for: record.completedAt)?.start
                ?? calendar.startOfDay(for: record.completedAt)
            let index: Int
            if let existing = rollups.firstIndex(where: { $0.nagID == record.nagID && $0.weekStart == weekStart }) {
                index = existing
            } else {
                rollups.append(CompletionRollup(nagID: record.nagID, title: record.title, weekStart: weekStart))
                index = rollups.count - 1
            }
            rollups[index].title = record.title
            rollups[index].count += 1
            rollups[index].totalStartDelay += record.startDelay
            rollups[index].snoozes += record.snoozes
            rollups[index].keyScans += record.keyScanned ? 1 : 0
        }
        rollups.sort { ($0.weekStart, $0.nagID.uuidString) < ($1.weekStart, $1.nagID.uuidString) }
        if rollups.count > Self.maxRollups {
            rollups.removeFirst(rollups.count - Self.maxRollups)
        }
    }

    /// Merges in another device's history. Running it again with the same history changes nothing.
    ///
    /// Nothing is counted twice. Undos on either device win, and are remembered for
    /// `undoRetentionWeeks`. Remaining limit: a completion undone on one device can still be counted
    /// if the other device rolled it up before seeing the undo and the undo is later forgotten.
    /// The other device's records older than the detail window arrive as rollups. Records come across
    /// only while they're recent enough to be kept individually here, and once this device is at
    /// `maxRecords`, only if newer than its oldest record (older ones were rolled up already). Both
    /// devices usually saw the same completions (nags sync too), so where both rolled up a week for a
    /// nag, the larger total wins rather than the sum. Rollups are matched by the week they fall in
    /// here, so devices in different time zones still line up.
    public mutating func merge(_ other: CompletionHistory, now: Date, calendar: Calendar) {
        let allUndone = Set(undone).union(other.undone)
        var other = other
        other.records.removeAll { allUndone.contains(CompletionKey(nagID: $0.nagID, completedAt: $0.completedAt)) }
        other.prune(now: now, calendar: calendar)
        for key in allUndone where !undone.contains(key) {
            removeCompletion(nagID: key.nagID, completedAt: key.completedAt)
        }
        prune(now: now, calendar: calendar)
        let cutoff = Self.detailCutoff(now: now, calendar: calendar)
        let capFloor: Date? = records.count >= Self.maxRecords ? records.first?.completedAt : nil
        for record in other.records where record.completedAt >= cutoff {
            if let capFloor, record.completedAt < capFloor { continue }
            self.record(record)
        }
        for var rollup in other.rollups where rollup.midweek < cutoff {
            rollup.weekStart = calendar.dateInterval(of: .weekOfYear, for: rollup.midweek)?.start ?? rollup.weekStart
            if let index = rollups.firstIndex(where: { $0.nagID == rollup.nagID && Self.sameWeek($0, rollup, calendar: calendar) }) {
                if rollup.count > rollups[index].count { rollups[index] = rollup }
            } else {
                rollups.append(rollup)
            }
        }
        rollups.sort { ($0.weekStart, $0.nagID.uuidString) < ($1.weekStart, $1.nagID.uuidString) }
        prune(now: now, calendar: calendar)
    }

    private static func sameWeek(_ a: CompletionRollup, _ b: CompletionRollup, calendar: Calendar) -> Bool {
        calendar.dateInterval(of: .weekOfYear, for: a.midweek)?.start == calendar.dateInterval(of: .weekOfYear, for: b.midweek)?.start
    }

    /// The completions made and undone between two versions of the nag store.
    ///
    /// Every way of finishing a nag (the app, the Mac, widgets, Siri, notifications, MCP, and other
    /// devices through iCloud) ends with `NagTask.complete`, which leaves a fresh `completionUndo`
    /// snapshot of the occurrence it finished. That snapshot still has the snoozes and start time from
    /// before completing reset them. Undoing sets `undoneCompletionAt`.
    public static func changes(from before: NagState, to after: NagState) -> [CompletionChange] {
        var previous: [UUID: NagTask] = [:]
        for task in before.tasks where previous[task.id] == nil { previous[task.id] = task }

        var changes: [CompletionChange] = []
        for task in after.tasks {
            let old = previous[task.id]
            if let undone = task.undoneCompletionAt, undone != old?.undoneCompletionAt {
                changes.append(.undone(nagID: task.id, completedAt: undone))
            }
            guard let snapshot = task.completionUndo,
                  snapshot.completedAtMoment != old?.completionUndo?.completedAtMoment,
                  task.lastCompletedAt == snapshot.completedAtMoment,
                  task.undoneCompletionAt != snapshot.completedAtMoment
            else { continue }
            let completedAt = snapshot.completedAtMoment
            // A start from an earlier occurrence, or after the fact, isn't when this one was started.
            let startedAt = snapshot.startedAt.flatMap { $0 >= snapshot.startAt && $0 <= completedAt ? $0 : nil }
            changes.append(.completed(CompletionRecord(
                nagID: task.id,
                title: task.title,
                scheduledAt: snapshot.startAt,
                completedAt: completedAt,
                startedAt: startedAt,
                snoozes: snapshot.snoozeCount,
                keyScanned: snapshot.keyScanned
            )))
        }
        return changes
    }
}

extension CompletionHistory {
    /// Most bytes one device's history takes in iCloud key-value storage, which holds 1 MB in all,
    /// shared with the nags and any other devices' histories.
    public static let maxSyncBytes = 150_000

    /// This history as one device publishes it: compressed JSON, with the oldest rollups and then the
    /// oldest records left out if it would take more than `maxBytes`.
    public func syncPayload(maxBytes: Int = maxSyncBytes) -> Data? {
        var history = self
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        while true {
            guard let json = try? encoder.encode(history),
                  let data = try? (json as NSData).compressed(using: .lzfse) as Data
            else { return nil }
            if data.count <= maxBytes || history.isEmpty { return data }
            if !history.rollups.isEmpty {
                history.rollups.removeFirst(max(1, history.rollups.count / 4))
            } else {
                history.records.removeFirst(max(1, history.records.count / 4))
            }
        }
    }

    /// `nil` when the payload can't be read, such as one from a newer version.
    public init?(syncPayload data: Data) {
        guard let json = try? (data as NSData).decompressed(using: .lzfse) as Data,
              let history = try? JSONDecoder().decode(CompletionHistory.self, from: json)
        else { return nil }
        self = history
    }
}
