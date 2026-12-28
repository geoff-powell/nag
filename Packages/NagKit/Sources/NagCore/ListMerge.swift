import Foundation

/// Lists and tags as they sync between devices, apart from the nags so older builds never see them.
public struct SyncedLists: Codable, Hashable, Sendable {
    public var lists: [TaskList]
    public var tags: [ListTag]
    public var deletedLists: [String: Date]
    public var deletedTags: [String: Date]

    public init(lists: [TaskList] = [], tags: [ListTag] = [], deletedLists: [String: Date] = [:], deletedTags: [String: Date] = [:]) {
        self.lists = lists
        self.tags = tags
        self.deletedLists = deletedLists
        self.deletedTags = deletedTags
    }

    private enum CodingKeys: String, CodingKey {
        case lists, tags, deletedLists, deletedTags
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lists = try c.decodeIfPresent([TaskList].self, forKey: .lists) ?? []
        tags = try c.decodeIfPresent([ListTag].self, forKey: .tags) ?? []
        deletedLists = try c.decodeIfPresent([String: Date].self, forKey: .deletedLists) ?? [:]
        deletedTags = try c.decodeIfPresent([String: Date].self, forKey: .deletedTags) ?? [:]
    }
}

public enum ListMerge {
    /// Merges two copies of the synced lists. Deterministic and order independent, so every device
    /// converges on the same result.
    public static func merge(_ local: SyncedLists, _ remote: SyncedLists, now: Date) -> SyncedLists {
        let deletedLists = mergeTombstones(local.deletedLists, remote.deletedLists, now: now)
        let deletedTags = mergeTombstones(local.deletedTags, remote.deletedTags, now: now)

        var lists: [UUID: TaskList] = [:]
        for list in local.lists + remote.lists {
            lists[list.id] = lists[list.id].map { merge($0, list, now: now) } ?? list
        }
        var tags: [UUID: ListTag] = [:]
        for tag in local.tags + remote.tags {
            tags[tag.id] = tags[tag.id].map { merge($0, tag) } ?? tag
        }

        let keptTags = tags.values
            .filter { tag in deletedTags[tag.id.uuidString].map { tag.updatedAt > $0 } ?? true }
            .sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
        let tagIDs = Set(keptTags.map(\.id))
        let keptLists = lists.values
            .filter { list in deletedLists[list.id.uuidString].map { list.lastEditedAt > $0 } ?? true }
            .map { list in
                var list = list
                list.tagIDs.removeAll { !tagIDs.contains($0) }
                return list
            }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        return SyncedLists(lists: keptLists, tags: keptTags, deletedLists: deletedLists, deletedTags: deletedTags)
    }

    /// The later edit wins for the list itself. Items merge one by one, so ticking off different tasks on
    /// two devices keeps both.
    public static func merge(_ a: TaskList, _ b: TaskList, now: Date) -> TaskList {
        guard a != b else { return a }
        let (newer, older) = a.updatedAt != b.updatedAt
            ? (a.updatedAt > b.updatedAt ? (a, b) : (b, a))
            : (tieKey(a) >= tieKey(b) ? (a, b) : (b, a))
        var merged = newer
        merged.deletedItems = mergeTombstones(a.deletedItems, b.deletedItems, now: now)

        var items: [UUID: TaskItem] = [:]
        for item in a.items + b.items {
            items[item.id] = items[item.id].map { merge($0, item) } ?? item
        }
        let order = newer.items.map(\.id)
            + older.items
                .filter { item in !newer.items.contains { $0.id == item.id } }
                .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
                .map(\.id)
        merged.items = order.compactMap { id in
            guard let item = items[id] else { return nil }
            if let deletedAt = merged.deletedItems[id.uuidString], deletedAt >= item.updatedAt { return nil }
            return item
        }
        return merged
    }

    private static func tieKey(_ list: TaskList) -> String {
        [
            list.title,
            list.stopNagWhenDone ? "1" : "0",
            list.tagIDs.map(\.uuidString).joined(separator: ","),
            list.items.map(\.id.uuidString).joined(separator: ","),
        ].joined(separator: "\u{1F}")
    }

    /// The later edit wins; on a tie, the done copy.
    public static func merge(_ a: TaskItem, _ b: TaskItem) -> TaskItem {
        guard a != b else { return a }
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        if a.isDone != b.isDone { return a.isDone ? a : b }
        return a.title >= b.title ? a : b
    }

    public static func merge(_ a: ListTag, _ b: ListTag) -> ListTag {
        guard a != b else { return a }
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt ? a : b }
        return (a.name, a.colorName) >= (b.name, b.colorName) ? a : b
    }

    static func mergeTombstones(_ a: [String: Date], _ b: [String: Date], now: Date) -> [String: Date] {
        a.merging(b) { max($0, $1) }.filter { now.timeIntervalSince($0.value) < TaskMerge.tombstoneLifetime }
    }
}

extension NagState {
    public var syncedLists: SyncedLists {
        SyncedLists(
            lists: lists.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) },
            tags: tags.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) },
            deletedLists: deletedLists,
            deletedTags: deletedTags
        )
    }

    public mutating func apply(_ synced: SyncedLists) {
        lists = synced.lists
        tags = synced.tags
        deletedLists = synced.deletedLists
        deletedTags = synced.deletedTags
    }
}
