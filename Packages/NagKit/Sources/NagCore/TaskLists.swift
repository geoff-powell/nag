import Foundation

// MARK: - Models

/// One thing to tick off in a task list.
public struct TaskItem: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var completedAt: Date?
    public var createdAt: Date
    /// Last change on any device. Used to merge copies synced through iCloud.
    public var updatedAt: Date

    public init(id: UUID = UUID(), title: String, completedAt: Date? = nil, now: Date = .now) {
        self.id = id
        self.title = title
        self.completedAt = completedAt
        self.createdAt = now
        self.updatedAt = now
    }

    public var isDone: Bool { completedAt != nil }

    private enum CodingKeys: String, CodingKey {
        case id, title, completedAt, createdAt, updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

/// A backlog you come back to over days: a packing list, a sprint's follow-ups, house chores.
public struct TaskList: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var tagIDs: [UUID]
    /// In list order. Done items stay until deleted.
    public var items: [TaskItem]
    /// While every item is done, the linked nag stays quiet.
    public var stopNagWhenDone: Bool
    public var createdAt: Date
    /// Last change to the list itself on any device: title, tags, order, settings.
    public var updatedAt: Date
    /// IDs of deleted items and when they were deleted, so deletions sync between devices.
    public var deletedItems: [String: Date]

    public init(
        id: UUID = UUID(),
        title: String,
        tagIDs: [UUID] = [],
        items: [TaskItem] = [],
        stopNagWhenDone: Bool = true,
        now: Date = .now
    ) {
        self.id = id
        self.title = title
        self.tagIDs = tagIDs
        self.items = items
        self.stopNagWhenDone = stopNagWhenDone
        self.createdAt = now
        self.updatedAt = now
        self.deletedItems = [:]
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, tagIDs, items, stopNagWhenDone, createdAt, updatedAt, deletedItems
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        tagIDs = try c.decodeIfPresent([UUID].self, forKey: .tagIDs) ?? []
        items = try c.decodeIfPresent([TaskItem].self, forKey: .items) ?? []
        stopNagWhenDone = try c.decodeIfPresent(Bool.self, forKey: .stopNagWhenDone) ?? true
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        deletedItems = try c.decodeIfPresent([String: Date].self, forKey: .deletedItems) ?? [:]
    }
}

/// Groups lists, such as "work" and "personal".
public struct ListTag: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var colorName: String
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, color: TagColor = .purple, now: Date = .now) {
        self.id = id
        self.name = name
        self.colorName = color.rawValue
        self.updatedAt = now
    }

    public var color: TagColor {
        get { TagColor(rawValue: colorName) ?? .gray }
        set { colorName = newValue.rawValue }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, colorName, updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        colorName = try c.decodeIfPresent(String.self, forKey: .colorName) ?? TagColor.gray.rawValue
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }
}

/// Tag colors. Orange, indigo, blue and green are left out: they mean a nag's state elsewhere in Nag.
public enum TagColor: String, CaseIterable, Codable, Sendable {
    case red, pink, purple, yellow, brown, teal, gray

    public var label: String { rawValue.capitalized }
}

// MARK: - List rules

extension TaskList {
    public var doneCount: Int { items.filter(\.isDone).count }
    public var totalCount: Int { items.count }

    /// Has items, and every one is done. An empty list isn't complete.
    public var isComplete: Bool { !items.isEmpty && items.allSatisfy(\.isDone) }

    /// Open items, in list order.
    public var openItems: [TaskItem] { items.filter { !$0.isDone } }

    /// Done items, most recently completed first.
    public var doneItems: [TaskItem] {
        items.filter(\.isDone).sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }

    /// Latest change to the list or any of its items. Used to decide whether a deletion tombstone wins.
    public var lastEditedAt: Date { items.map(\.updatedAt).reduce(updatedAt, max) }

    public var nextOpenItem: TaskItem? { items.first { !$0.isDone } }

    public var fractionDone: Double { items.isEmpty ? 0 : Double(doneCount) / Double(totalCount) }

    /// "3 / 7".
    public var progressLabel: String { "\(doneCount) / \(totalCount)" }

    /// "1 of 5 done. Next: Clean gutters." for notifications.
    public var progressSentence: String {
        let progress = "\(doneCount) of \(totalCount) done."
        guard let next = nextOpenItem else { return progress }
        return "\(progress) Next: \(next.title)"
    }

    public func item(_ id: UUID) -> TaskItem? { items.first { $0.id == id } }

    public func hasTag(_ tagID: UUID) -> Bool { tagIDs.contains(tagID) }

    @discardableResult
    public mutating func addItem(_ title: String, now: Date) -> TaskItem? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let item = TaskItem(title: title, now: now)
        items.append(item)
        updatedAt = now
        return item
    }

    public mutating func renameItem(_ id: UUID, to title: String, now: Date) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let index = items.firstIndex(where: { $0.id == id }), items[index].title != title else { return }
        items[index].title = title
        items[index].updatedAt = now
    }

    /// Ticks an item off, or puts it back. Returns whether anything changed.
    @discardableResult
    public mutating func setItem(_ id: UUID, done: Bool, now: Date) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].isDone != done else { return false }
        items[index].completedAt = done ? now : nil
        items[index].updatedAt = now
        return true
    }

    public mutating func deleteItem(_ id: UUID, now: Date) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        deletedItems[id.uuidString] = now
        updatedAt = now
    }

    /// Reorders the open items, as shown in the Open section. Done items keep their relative order.
    public mutating func moveOpenItems(fromOffsets source: IndexSet, toOffset destination: Int, now: Date) {
        var open = openItems
        let moving = source.sorted().filter { $0 < open.count }.map { open[$0] }
        guard !moving.isEmpty else { return }
        let before = open[..<min(destination, open.count)].filter { item in !moving.contains { $0.id == item.id } }.count
        open.removeAll { item in moving.contains { $0.id == item.id } }
        open.insert(contentsOf: moving, at: min(before, open.count))
        var it = open.makeIterator()
        let reordered = items.map { $0.isDone ? $0 : it.next()! }
        guard reordered.map(\.id) != items.map(\.id) else { return }
        items = reordered
        updatedAt = now
    }

    public mutating func setTags(_ ids: [UUID], now: Date) {
        var seen = Set<UUID>()
        let unique = ids.filter { seen.insert($0).inserted }
        guard unique != tagIDs else { return }
        tagIDs = unique
        updatedAt = now
    }
}

// MARK: - State

extension NagState {
    /// The nag that reminds you about `listID`.
    public func linkedTask(forList listID: UUID) -> NagTask? {
        tasks.first { $0.listID == listID }
    }

    public func linkedList(for task: NagTask) -> TaskList? {
        task.listID.flatMap(list)
    }

    /// Lists with `tagID`, or every list for `nil`.
    public func lists(taggedWith tagID: UUID?) -> [TaskList] {
        guard let tagID else { return lists }
        return lists.filter { $0.hasTag(tagID) }
    }

    /// Tags by name.
    public var sortedTags: [ListTag] {
        tags.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func listCount(taggedWith tagID: UUID) -> Int {
        lists.filter { $0.hasTag(tagID) }.count
    }

    /// The nag's list is done and it was asked to stop then, so it stays quiet until the list has
    /// something open again.
    public func isSuppressed(_ task: NagTask) -> Bool {
        guard let list = linkedList(for: task) else { return false }
        return list.stopNagWhenDone && list.isComplete
    }

    /// Nags that can remind right now: everything except nags whose finished list stops them.
    public var activeTasks: [NagTask] {
        tasks.filter { !isSuppressed($0) }
    }

    /// The nag counts as due for badges and locks: outstanding, not stopped by its list, and inside its
    /// window if it has one.
    public func isDue(_ task: NagTask, at now: Date, calendar: Calendar) -> Bool {
        task.isOutstanding(at: now) && !isSuppressed(task) && task.isInWindow(at: now, calendar: calendar)
    }

    public func dueCount(at now: Date, calendar: Calendar) -> Int {
        tasks.filter { isDue($0, at: now, calendar: calendar) }.count
    }

    /// Adds `list`, or replaces the list with its ID.
    public mutating func upsertList(_ list: TaskList) {
        if let index = lists.firstIndex(where: { $0.id == list.id }) {
            lists[index] = list
        } else {
            lists.append(list)
        }
    }

    /// Deletes the list and unlinks its nag, which stays.
    public mutating func deleteList(_ id: UUID, at now: Date) {
        lists.removeAll { $0.id == id }
        deletedLists[id.uuidString] = now
        for index in tasks.indices where tasks[index].listID == id {
            tasks[index].listID = nil
            tasks[index].listLinkChangedAt = now
            tasks[index].updatedAt = now
        }
    }

    /// Links a nag to a list. A list has at most one nag and a nag at most one list, so any other nag on
    /// `listID` is unlinked. `listID == nil` unlinks the nag.
    public mutating func link(taskID: UUID, toList listID: UUID?, at now: Date) {
        if let listID {
            for index in tasks.indices where tasks[index].listID == listID && tasks[index].id != taskID {
                tasks[index].listID = nil
                tasks[index].listLinkChangedAt = now
                tasks[index].updatedAt = now
            }
        }
        guard let index = tasks.firstIndex(where: { $0.id == taskID }), tasks[index].listID != listID else { return }
        tasks[index].listID = listID
        tasks[index].listLinkChangedAt = now
        tasks[index].updatedAt = now
    }

    /// After a merge, keeps one nag per list: the latest update wins (tie: higher ID). Others are
    /// unlinked with `listLinkChangedAt` set to the winner's `updatedAt` (not the clock), so every
    /// device resolves it identically and the unlink beats stale linked copies in a merge.
    public mutating func resolveListLinkConflicts() {
        let byList = Dictionary(grouping: tasks.indices.filter { tasks[$0].listID != nil }) { tasks[$0].listID! }
        for indices in byList.values where indices.count > 1 {
            let keep = indices.max {
                (tasks[$0].updatedAt, tasks[$0].id.uuidString) < (tasks[$1].updatedAt, tasks[$1].id.uuidString)
            }!
            let stamp = tasks[keep].updatedAt
            for index in indices where index != keep {
                tasks[index].listID = nil
                tasks[index].listLinkChangedAt = stamp
            }
        }
    }

    /// Unlinks whichever nag reminds you about `listID`.
    public mutating func unlinkList(_ listID: UUID, at now: Date) {
        for index in tasks.indices where tasks[index].listID == listID {
            tasks[index].listID = nil
            tasks[index].listLinkChangedAt = now
            tasks[index].updatedAt = now
        }
    }

    public mutating func upsertTag(_ tag: ListTag) {
        if let index = tags.firstIndex(where: { $0.id == tag.id }) {
            tags[index] = tag
        } else {
            tags.append(tag)
        }
    }

    /// Deletes the tag and takes it off every list. The lists stay.
    public mutating func deleteTag(_ id: UUID, at now: Date) {
        tags.removeAll { $0.id == id }
        deletedTags[id.uuidString] = now
        for index in lists.indices where lists[index].hasTag(id) {
            lists[index].tagIDs.removeAll { $0 == id }
            lists[index].updatedAt = now
        }
    }

    /// Ticks an item off or puts it back. Ticking one off starts the linked nag, so it stops escalating
    /// for a while.
    @discardableResult
    public mutating func setItem(_ itemID: UUID, inList listID: UUID, done: Bool, at now: Date) -> Bool {
        guard let index = lists.firstIndex(where: { $0.id == listID }),
              lists[index].setItem(itemID, done: done, now: now) else { return false }
        if done { noteListProgress(listID, at: now) }
        return true
    }

    /// Ticks off the first open item, as the notification's action does. Returns the item ticked off.
    @discardableResult
    public mutating func tickNextItem(inList listID: UUID, at now: Date) -> TaskItem? {
        guard let item = list(listID)?.nextOpenItem,
              setItem(item.id, inList: listID, done: true, at: now) else { return nil }
        return item
    }

    /// Marks the linked nag as started: someone is working through the list.
    mutating func noteListProgress(_ listID: UUID, at now: Date) {
        guard let index = tasks.firstIndex(where: { $0.listID == listID }),
              tasks[index].isOutstanding(at: now) else { return }
        tasks[index].startedAt = now
        tasks[index].updatedAt = now
    }
}

// MARK: - Lookup

/// Why a list or task named by Siri, Shortcuts or an MCP client couldn't be found.
public enum ListLookupError: Error, Hashable, Sendable {
    case noMatch
    /// More than one matched: their titles.
    case ambiguous([String])
}

/// An ID, then an exact title ignoring case, then a single title containing `text`.
func lookUp<T>(_ text: String, in candidates: [T], id: (T) -> UUID, title: (T) -> String) -> Result<T, ListLookupError> {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return .failure(.noMatch) }
    if let uuid = UUID(uuidString: text), let match = candidates.first(where: { id($0) == uuid }) { return .success(match) }
    let exact = candidates.filter { title($0).localizedCaseInsensitiveCompare(text) == .orderedSame }
    if exact.count == 1 { return .success(exact[0]) }
    let matches = exact.isEmpty ? candidates.filter { title($0).localizedStandardContains(text) } : exact
    switch matches.count {
    case 0: return .failure(.noMatch)
    case 1: return .success(matches[0])
    default: return .failure(.ambiguous(matches.map(title)))
    }
}

extension NagState {
    /// The list `text` names: its ID or its title.
    public func findList(_ text: String) -> Result<TaskList, ListLookupError> {
        lookUp(text, in: lists, id: \.id, title: \.title)
    }

    /// The tag called `name`, ignoring case.
    public func tag(named name: String) -> ListTag? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return tags.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// The tag called `name`, made with an unused color if there isn't one yet.
    public mutating func tag(named name: String, creatingAt now: Date) -> ListTag? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let existing = tag(named: name) { return existing }
        let used = Set(tags.map(\.colorName))
        let tag = ListTag(name: name, color: TagColor.allCases.first { !used.contains($0.rawValue) } ?? .gray, now: now)
        tags.append(tag)
        return tag
    }
}

extension TaskList {
    /// The task `text` names: its ID or its title. Open tasks are preferred when `done` is false, done
    /// ones when it's true.
    public func findItem(_ text: String, done: Bool? = nil) -> Result<TaskItem, ListLookupError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: trimmed), let match = items.first(where: { $0.id == uuid }) { return .success(match) }
        let exact = items.filter { $0.title.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        if exact.count == 1 { return .success(exact[0]) }
        if exact.count > 1 {
            if let done {
                let narrowed = exact.filter { $0.isDone == done }
                if narrowed.count == 1 { return .success(narrowed[0]) }
            }
            return .failure(.ambiguous(exact.map(\.title)))
        }
        if let done {
            let preferred = items.filter { $0.isDone == done }
            let found = lookUp(text, in: preferred, id: \.id, title: \.title)
            if case .success = found { return found }
            if case .failure(.ambiguous) = found { return found }
        }
        return lookUp(text, in: items, id: \.id, title: \.title)
    }
}
