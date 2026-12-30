import Foundation
import Testing
@testable import NagCore

/// 2026-10-28 is a Wednesday.
@Suite struct TaskListTests {
    let calendar = Fixture.calendar

    func list(_ titles: [String], done: Set<Int> = [], now: Date = Fixture.date(27, 9)) -> TaskList {
        var list = TaskList(title: "Weekend chores", now: now)
        for (index, title) in titles.enumerated() {
            let item = list.addItem(title, now: now.addingTimeInterval(Double(index)))!
            if done.contains(index) { list.setItem(item.id, done: true, now: now.addingTimeInterval(Double(60 * index))) }
        }
        return list
    }

    @Test func progressCountsDoneItems() {
        let list = list(["Gutters", "Mow", "Bins"], done: [1])
        #expect(list.doneCount == 1)
        #expect(list.totalCount == 3)
        #expect(list.progressLabel == "1 / 3")
        #expect(list.progressSentence == "1 of 3 done. Next: Gutters")
        #expect(!list.isComplete)
    }

    @Test func emptyListIsNotComplete() {
        #expect(!TaskList(title: "Empty").isComplete)
        #expect(list(["A"], done: [0]).isComplete)
        #expect(list(["A"], done: [0]).progressSentence == "1 of 1 done.")
    }

    @Test func doneItemsShowNewestFirstAndOpenItemsKeepListOrder() {
        let now = Fixture.date(28, 9)
        var list = list(["A", "B", "C", "D"])
        list.setItem(list.items[2].id, done: true, now: now)
        list.setItem(list.items[0].id, done: true, now: now.addingTimeInterval(60))
        #expect(list.openItems.map(\.title) == ["B", "D"])
        #expect(list.doneItems.map(\.title) == ["A", "C"])
        // Completed items stay until deleted.
        #expect(list.items.count == 4)
    }

    @Test func untickingPutsAnItemBackAtItsListPosition() {
        var list = list(["A", "B", "C"], done: [0])
        list.setItem(list.items[0].id, done: false, now: Fixture.date(28, 9))
        #expect(list.openItems.map(\.title) == ["A", "B", "C"])
    }

    @Test func addingIgnoresBlankTitles() {
        var list = TaskList(title: "L")
        let blank = list.addItem("   ", now: Fixture.date(28, 9))
        let milk = list.addItem(" Milk ", now: Fixture.date(28, 9))
        #expect(blank == nil)
        #expect(milk?.title == "Milk")
    }

    @Test func movingOpenItemsKeepsDoneItemsAfterThem() {
        var list = list(["A", "B", "C", "D"], done: [1])
        list.moveOpenItems(fromOffsets: IndexSet(integer: 2), toOffset: 0, now: Fixture.date(28, 9))
        #expect(list.openItems.map(\.title) == ["D", "A", "C"])
        #expect(list.doneItems.map(\.title) == ["B"])
        list.moveOpenItems(fromOffsets: IndexSet(integer: 0), toOffset: 3, now: Fixture.date(28, 9))
        #expect(list.openItems.map(\.title) == ["A", "C", "D"])
    }

    @Test func deletingAnItemLeavesATombstone() {
        var list = list(["A", "B"])
        let id = list.items[0].id
        list.deleteItem(id, now: Fixture.date(28, 9))
        #expect(list.items.map(\.title) == ["B"])
        #expect(list.deletedItems[id.uuidString] == Fixture.date(28, 9))
    }

    @Test func tagsAreUniqueAndOrdered() {
        var list = TaskList(title: "L")
        let a = UUID(), b = UUID()
        list.setTags([a, b, a], now: Fixture.date(28, 9))
        #expect(list.tagIDs == [a, b])
    }

    @Test func unknownTagColorsShowAsGray() {
        var tag = ListTag(name: "work", color: .red)
        tag.colorName = "orange"
        #expect(tag.color == .gray)
        #expect(!TagColor.allCases.map(\.rawValue).contains { ["orange", "indigo", "blue", "green"].contains($0) })
    }
}

@Suite struct ListLinkTests {
    let calendar = Fixture.calendar
    let now = Fixture.date(28, 10)

    func state(done: Set<Int> = [], stop: Bool = true) -> (NagState, TaskList, NagTask) {
        var list = TaskList(title: "Weekend chores", stopNagWhenDone: stop, now: Fixture.date(27, 9))
        for (index, title) in ["Gutters", "Mow"].enumerated() {
            let item = list.addItem(title, now: Fixture.date(27, 9))!
            if done.contains(index) { list.setItem(item.id, done: true, now: Fixture.date(27, 9)) }
        }
        let task = NagTask(title: list.title, startAt: Fixture.date(28, 9), repeatRule: .weekly, listID: list.id, now: Fixture.date(27, 9))
        return (NagState(tasks: [task], lists: [list]), list, task)
    }

    @Test func linkingMovesTheListOffItsPreviousNag() {
        var (state, list, first) = state()
        let second = NagTask(title: "Other", now: now)
        state.tasks.append(second)
        state.link(taskID: second.id, toList: list.id, at: now)
        #expect(state.task(first.id)?.listID == nil)
        #expect(state.task(second.id)?.listID == list.id)
        #expect(state.linkedTask(forList: list.id)?.id == second.id)
    }

    @Test func linkingANagToAnotherListLeavesTheFirstListWithoutANag() {
        var (state, list, task) = state()
        let other = TaskList(title: "Other")
        state.lists.append(other)
        state.link(taskID: task.id, toList: other.id, at: now)
        #expect(state.linkedTask(forList: list.id) == nil)
        #expect(state.linkedTask(forList: other.id)?.id == task.id)
    }

    @Test func tickingOffAnItemStartsTheLinkedNag() {
        var (state, list, task) = state()
        let changed = state.setItem(list.items[0].id, inList: list.id, done: true, at: now)
        #expect(changed)
        #expect(state.task(task.id)?.startedAt == now)
        #expect(state.task(task.id)?.isWorking(at: now.addingTimeInterval(60)) == true)
    }

    @Test func tickingDoesntStartANagThatIsntDueYet() {
        var (state, list, task) = state()
        state.tasks[0].startAt = Fixture.date(29, 9)
        state.setItem(list.items[0].id, inList: list.id, done: true, at: now)
        #expect(state.task(task.id)?.startedAt == nil)
    }

    @Test func tickNextTicksTheFirstOpenItem() {
        var (state, list, _) = state(done: [0])
        let ticked = state.tickNextItem(inList: list.id, at: now)
        #expect(ticked?.title == "Mow")
        #expect(state.list(list.id)?.isComplete == true)
        let none = state.tickNextItem(inList: list.id, at: now)
        #expect(none == nil)
    }

    @Test func aFinishedListStopsItsNag() {
        let (state, _, task) = state(done: [0, 1])
        #expect(state.isSuppressed(task))
        #expect(state.activeTasks.isEmpty)
        #expect(state.dueCount(at: now, calendar: calendar) == 0)
        let plan = NagPlanner(calendar: calendar).plan(tasks: state.tasks, quietHours: QuietHours(), lists: state.lists, now: now)
        #expect(plan.notifications.isEmpty)
        #expect(plan.outstandingCount == 0)
    }

    @Test func addingAnOpenItemBringsTheNagBack() {
        var (state, list, task) = state(done: [0, 1])
        state.lists[0].addItem("Bins", now: now)
        #expect(!state.isSuppressed(task))
        let plan = NagPlanner(calendar: calendar).plan(tasks: state.tasks, quietHours: QuietHours(), lists: state.lists, now: now)
        #expect(!plan.notifications.isEmpty)
        _ = list
    }

    @Test func aFinishedListKeepsNaggingWhenStopIsOff() {
        let (state, _, task) = state(done: [0, 1], stop: false)
        #expect(!state.isSuppressed(task))
        #expect(state.dueCount(at: now, calendar: calendar) == 1)
    }

    @Test func notificationsShowListProgressAndTheListCategory() {
        let (state, _, _) = state(done: [0])
        let plan = NagPlanner(calendar: calendar).plan(tasks: state.tasks, quietHours: QuietHours(), lists: state.lists, now: now)
        let notification = try! #require(plan.notifications.first)
        #expect(notification.body.hasPrefix("1 of 2 done. Next: Mow"))
        #expect(notification.category == NagID.Category.list)
    }

    @Test func progressChangesRescheduleTheNotification() {
        var (state, list, _) = state()
        let planner = NagPlanner(calendar: calendar)
        let before = planner.plan(tasks: state.tasks, quietHours: QuietHours(), lists: state.lists, now: now)
        state.lists[0].setItem(list.items[1].id, done: true, now: now)
        let after = planner.plan(tasks: state.tasks, quietHours: QuietHours(), lists: state.lists, now: now)
        #expect(Set(before.notifications.map(\.identifier)).isDisjoint(with: after.notifications.map(\.identifier)))
    }

    @Test func deletingAListUnlinksButKeepsItsNag() {
        var (state, list, task) = state()
        state.deleteList(list.id, at: now)
        #expect(state.lists.isEmpty)
        #expect(state.task(task.id)?.listID == nil)
        #expect(state.deletedLists[list.id.uuidString] == now)
    }

    @Test func deletingATagRemovesItFromListsButKeepsThem() {
        var (state, list, _) = state()
        let tag = ListTag(name: "home")
        state.tags = [tag]
        state.lists[0].setTags([tag.id], now: now)
        state.deleteTag(tag.id, at: now)
        #expect(state.tags.isEmpty)
        #expect(state.list(list.id)?.tagIDs == [])
        #expect(state.lists(taggedWith: tag.id).isEmpty)
        #expect(state.lists(taggedWith: nil).count == 1)
    }

    @Test func tickNextActionWorksThroughTheStore() throws {
        let (state, _, task) = state()
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = SharedStore(directory: directory)
        store.update { $0 = state }
        let item = try NagActions.tickNextItem(taskID: task.id, store: store, now: now)
        #expect(item.title == "Gutters")
        #expect(store.load().lists[0].doneCount == 1)
        #expect(store.load().task(task.id)?.startedAt == now)
    }

    @Test func olderStateFilesStillLoad() throws {
        let legacy = #"{"tasks":[],"profiles":[],"keys":[],"settings":{},"deletedTasks":{}}"#
        let state = try JSONDecoder().decode(NagState.self, from: Data(legacy.utf8))
        #expect(state.lists.isEmpty)
        #expect(state.tags.isEmpty)
    }

    @Test func listsRoundTrip() throws {
        let (state, _, _) = state(done: [1])
        let decoded = try JSONDecoder().decode(NagState.self, from: JSONEncoder().encode(state))
        #expect(decoded == state)
    }
}

@Suite struct NagWindowTests {
    let calendar = Fixture.calendar
    /// Weekdays, 9:30 AM to 5:00 PM, every 30 minutes.
    let window = NagWindow(startMinute: 9 * 60 + 30, endMinute: 17 * 60, weekdays: [2, 3, 4, 5, 6], intervalMinutes: 30)

    func task(startAt: Date, escalation: Escalation = .steady, window: NagWindow? = nil) -> NagTask {
        var task = NagTask(title: "Stand up", startAt: startAt, style: NagStyle(escalation: escalation), now: Fixture.date(27, 8))
        task.setWindow(window ?? self.window)
        return task
    }

    func fires(_ task: NagTask, quietHours: QuietHours = QuietHours(), now: Date, horizon: TimeInterval = 48 * 3600) -> [Date] {
        NagPlanner(maxPending: 500, horizon: horizon, calendar: calendar)
            .plan(tasks: [task], quietHours: quietHours, now: now)
            .notifications
            .map { notification -> Date in
                guard case .at(let date) = notification.trigger else { Issue.record("Windowed nags never repeat"); return .distantPast }
                return date
            }
    }

    @Test func countsRemindersADay() {
        #expect(window.remindersPerDay == 16)
        #expect(window.lastReminderMinute == 17 * 60)
        #expect(NagWindow(startMinute: 540, endMinute: 600, weekdays: [2], intervalMinutes: 45).remindersPerDay == 2)
        #expect(NagWindow(startMinute: 540, endMinute: 600, weekdays: [2], intervalMinutes: 45).lastReminderMinute == 585)
    }

    @Test func summarySaysHowOftenAndHowMany() {
        let summary = window.summary()
        #expect(summary.hasPrefix("Every weekday, "))
        #expect(summary.contains("every 30 minutes. 16 reminders a day, last one at "))
        #expect(NagWindow(startMinute: 540, endMinute: 541, weekdays: [2], intervalMinutes: 60).summary().contains("1 reminder a day"))
        #expect(NagWindow(weekdays: []).summary() == "Choose at least one day.")
    }

    @Test func invalidWindowsAreRejected() {
        #expect(!NagWindow(startMinute: 600, endMinute: 600).isValid)
        #expect(!NagWindow(weekdays: []).isValid)
        #expect(!NagWindow(intervalMinutes: 1).isValid)
        var task = task(startAt: Fixture.date(28, 9, 30), window: NagWindow(startMinute: 600, endMinute: 600))
        #expect(!task.hasValidSchedule)
        task.setWindow(window)
        #expect(task.hasValidSchedule)
    }

    @Test func setWindowKeepsATimeForOlderBuilds() {
        let task = task(startAt: Fixture.date(28, 9, 30))
        #expect(task.repeatRule == .custom)
        #expect(task.times.map(\.minute) == [570])
        #expect(task.times.first?.weekdays == [2, 3, 4, 5, 6])
    }

    @Test func remindsEveryIntervalInsideTheWindowOnly() {
        let dates = fires(task(startAt: Fixture.date(28, 9, 30)), now: Fixture.date(28, 8), horizon: 24 * 3600)
        #expect(dates.count == 16)
        #expect(dates.first == Fixture.date(28, 9, 30))
        #expect(dates.last == Fixture.date(28, 17))
        #expect(zip(dates, dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) == 1800 })
    }

    @Test func plansTheNextDaysWindowToo() {
        let dates = fires(task(startAt: Fixture.date(28, 9, 30)), now: Fixture.date(28, 8))
        #expect(dates.count == 32)
        #expect(dates.contains(Fixture.date(29, 9, 30)))
        #expect(!dates.contains { $0 > Fixture.date(28, 17) && $0 < Fixture.date(29, 9, 30) })
    }

    @Test func skipsUnselectedDays() {
        // Friday the 30th, then the weekend.
        let dates = fires(task(startAt: Fixture.date(30, 9, 30)), now: Fixture.date(30, 8), horizon: 72 * 3600)
        #expect(dates.allSatisfy { calendar.component(.day, from: $0) == 30 })
    }

    @Test func staysOnTheWindowsGridWhenPlannedMidWindow() {
        let dates = fires(task(startAt: Fixture.date(28, 9, 30)), now: Fixture.date(28, 12, 5), horizon: 6 * 3600)
        #expect(dates.first == Fixture.date(28, 12, 30))
    }

    @Test func quietHoursWin() {
        let quiet = QuietHours(enabled: true, startMinute: 16 * 60, endMinute: 8 * 60)
        let dates = fires(task(startAt: Fixture.date(28, 9, 30)), quietHours: quiet, now: Fixture.date(28, 8), horizon: 24 * 3600)
        #expect(dates.last == Fixture.date(28, 15, 30))
        #expect(dates.count == 13)
    }

    @Test func escalationShortensTheIntervalButNeverLeavesTheWindow() {
        let dates = fires(task(startAt: Fixture.date(28, 9, 30), escalation: .relentless), now: Fixture.date(28, 8), horizon: 24 * 3600)
        #expect(dates.count > 16)
        #expect(dates.last! <= Fixture.date(28, 17))
        #expect(dates.first == Fixture.date(28, 9, 30))
    }

    @Test func eachWindowStartsItsOwnEscalation() {
        // Left undone on Wednesday: Thursday starts again at the base interval.
        let dates = fires(task(startAt: Fixture.date(28, 9, 30), escalation: .gentle), now: Fixture.date(29, 8), horizon: 12 * 3600)
        #expect(Array(dates.prefix(2)) == [Fixture.date(29, 9, 30), Fixture.date(29, 10)])
    }

    @Test func doneEndsTodaysWindow() {
        var task = task(startAt: Fixture.date(28, 9, 30))
        task.complete(at: Fixture.date(28, 12), calendar: calendar)
        #expect(task.startAt == Fixture.date(29, 9, 30))
        let dates = fires(task, now: Fixture.date(28, 12, 1))
        #expect(dates.first == Fixture.date(29, 9, 30))
    }

    @Test func snoozingDelaysTheNextReminderInsideTheWindow() {
        var task = task(startAt: Fixture.date(28, 9, 30))
        task.snoozedUntil = Fixture.date(28, 16, 50)
        let dates = fires(task, now: Fixture.date(28, 16, 45), horizon: 3600)
        #expect(dates == [Fixture.date(28, 16, 50)])
    }

    @Test func isDueOnlyInsideTheWindow() {
        let state = NagState(tasks: [task(startAt: Fixture.date(28, 9, 30))])
        #expect(state.dueCount(at: Fixture.date(28, 12), calendar: calendar) == 1)
        #expect(state.dueCount(at: Fixture.date(28, 18), calendar: calendar) == 0)
        #expect(state.dueCount(at: Fixture.date(29, 8), calendar: calendar) == 0)
    }

    @Test func windowsCrossingMidnightBelongToTheDayTheyStart() {
        // Wednesday only, 10 PM to 2 AM.
        let late = NagWindow(startMinute: 22 * 60, endMinute: 2 * 60, weekdays: [4], intervalMinutes: 60)
        #expect(late.instance(containing: Fixture.date(29, 1), calendar: calendar)?.start == Fixture.date(28, 22))
        #expect(late.instance(containing: Fixture.date(29, 23), calendar: calendar) == nil)
        #expect(late.instance(containing: Fixture.date(28, 1), calendar: calendar) == nil)
        let dates = fires(task(startAt: Fixture.date(28, 22), window: late), now: Fixture.date(28, 21), horizon: 24 * 3600)
        #expect(dates == [Fixture.date(28, 22), Fixture.date(28, 23), Fixture.date(29, 0), Fixture.date(29, 1), Fixture.date(29, 2)])
    }

    @Test func newWindowStartsNowWhenAlreadyOpen() {
        var task = NagTask(title: "Water", startAt: Fixture.date(29, 9), now: Fixture.date(28, 8))
        task.setWindow(window)
        task.alignStartToSchedule(previous: nil, now: Fixture.date(28, 11), calendar: calendar)
        #expect(task.startAt == Fixture.date(28, 9, 30))
        task.alignStartToSchedule(previous: nil, now: Fixture.date(28, 18), calendar: calendar)
        #expect(task.startAt == Fixture.date(29, 9, 30))
    }

    @Test func nagsWithAndWithoutAWindowDecode() throws {
        let windowed = task(startAt: Fixture.date(28, 9, 30))
        let plain = NagTask(title: "Plain", now: Fixture.date(28, 8))
        for task in [windowed, plain] {
            #expect(try JSONDecoder().decode(NagTask.self, from: JSONEncoder().encode(task)) == task)
        }
        // A window from a newer build that this one can't read is dropped, not fatal.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(windowed)) as! [String: Any]
        json["window"] = ["startMinute": "soon"]
        let decoded = try JSONDecoder().decode(NagTask.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.window == nil)
        #expect(decoded.times.map(\.minute) == [570])
    }

    @Test func repeatLabelDescribesTheWindow() {
        #expect(task(startAt: Fixture.date(28, 9, 30)).repeatLabel.contains("every 30 min"))
    }
}

@Suite struct ListMergeTests {
    let now = Fixture.date(28, 12)

    func base() -> TaskList {
        var list = TaskList(title: "Chores", now: Fixture.date(27, 9))
        list.addItem("A", now: Fixture.date(27, 9))
        list.addItem("B", now: Fixture.date(27, 9))
        return list
    }

    @Test func ticksOnTwoDevicesAreBothKept() {
        var phone = base(), mac = phone
        phone.setItem(phone.items[0].id, done: true, now: Fixture.date(28, 10))
        mac.setItem(mac.items[1].id, done: true, now: Fixture.date(28, 11))
        let merged = ListMerge.merge(phone, mac, now: now)
        #expect(merged.doneCount == 2)
        #expect(merged == ListMerge.merge(mac, phone, now: now))
    }

    @Test func theLaterEditWinsForAnItem() {
        var phone = base(), mac = phone
        phone.setItem(phone.items[0].id, done: true, now: Fixture.date(28, 10))
        mac.setItem(mac.items[0].id, done: true, now: Fixture.date(28, 10))
        mac.setItem(mac.items[0].id, done: false, now: Fixture.date(28, 11))
        #expect(ListMerge.merge(phone, mac, now: now).doneCount == 0)
    }

    @Test func doneWinsATie() {
        var phone = base(), mac = phone
        phone.items[0].completedAt = Fixture.date(28, 10)
        phone.items[0].updatedAt = Fixture.date(28, 10)
        mac.items[0].title = "Renamed"
        mac.items[0].updatedAt = Fixture.date(28, 10)
        #expect(ListMerge.merge(phone, mac, now: now).items[0].isDone)
        #expect(ListMerge.merge(mac, phone, now: now).items[0].isDone)
    }

    @Test func deletedItemsStayDeletedAndNewItemsAreKept() {
        var phone = base(), mac = phone
        phone.deleteItem(phone.items[0].id, now: Fixture.date(28, 10))
        mac.addItem("C", now: Fixture.date(28, 9))
        let merged = ListMerge.merge(phone, mac, now: now)
        #expect(merged.items.map(\.title) == ["B", "C"])
    }

    @Test func deletedListsAndTagsSync() {
        let tag = ListTag(name: "home", now: Fixture.date(27, 9))
        var list = base()
        list.tagIDs = [tag.id]
        let mac = SyncedLists(lists: [list], tags: [tag])
        var phoneState = NagState(lists: [list], tags: [tag])
        phoneState.deleteTag(tag.id, at: Fixture.date(28, 10))
        let merged = ListMerge.merge(phoneState.syncedLists, mac, now: now)
        #expect(merged.tags.isEmpty)
        #expect(merged.lists.first?.tagIDs == [])

        phoneState.deleteList(list.id, at: Fixture.date(28, 11))
        let afterDelete = ListMerge.merge(phoneState.syncedLists, mac, now: now)
        #expect(afterDelete.lists.isEmpty)
        #expect(afterDelete == ListMerge.merge(mac, phoneState.syncedLists, now: now))
    }

    @Test func oldTombstonesExpire() {
        let synced = SyncedLists(deletedLists: ["x": Fixture.date(1, 9, month: 9)])
        #expect(ListMerge.merge(synced, SyncedLists(), now: now).deletedLists.isEmpty)
    }
}

@Suite struct ListLookupTests {
    @Test func findsListsByIDExactTitleOrUniquePart() throws {
        let work = TaskList(title: "Work errands"), home = TaskList(title: "Home errands"), work2 = TaskList(title: "Work")
        let state = NagState(lists: [work, home, work2])
        #expect(try state.findList(work.id.uuidString).get().id == work.id)
        #expect(try state.findList("work").get().id == work2.id)
        #expect(try state.findList("home").get().id == home.id)
        #expect(state.findList("errands") == .failure(.ambiguous(["Work errands", "Home errands"])))
        #expect(state.findList("garden") == .failure(.noMatch))
        #expect(state.findList("  ") == .failure(.noMatch))
    }

    @Test func findItemPrefersOpenOrDoneTasks() throws {
        var list = TaskList(title: "L")
        let first = list.addItem("Bins", now: Fixture.date(28, 9))!
        let second = list.addItem("Bins", now: Fixture.date(28, 9))!
        list.setItem(first.id, done: true, now: Fixture.date(28, 10))
        #expect(try list.findItem("bins", done: false).get().id == second.id)
        #expect(try list.findItem("bins", done: true).get().id == first.id)
        #expect(list.findItem("bins") == .failure(.ambiguous(["Bins", "Bins"])))
    }

    @Test func findItemPrefersAnExactTitleOverAPartialOneInTheOtherState() throws {
        var list = TaskList(title: "L")
        let milk = list.addItem("Buy milk", now: Fixture.date(28, 9))!
        let eggs = list.addItem("Buy milk and eggs", now: Fixture.date(28, 9))!
        list.setItem(milk.id, done: true, now: Fixture.date(28, 10))
        #expect(try list.findItem("Buy milk", done: true).get().id == milk.id)
        #expect(try list.findItem("Buy milk", done: false).get().id == milk.id)
        #expect(try list.findItem("eggs", done: true).get().id == eggs.id)
    }

    @Test func tagNamedCreatesOnce() {
        var state = NagState()
        let a = state.tag(named: "Work", creatingAt: Fixture.date(28, 9))
        let b = state.tag(named: " work ", creatingAt: Fixture.date(28, 9))
        #expect(a?.id == b?.id)
        #expect(state.tags.count == 1)
        #expect(state.tag(named: "", creatingAt: Fixture.date(28, 9)) == nil)
    }

    @Test func actionsAddAndTickThroughTheStore() throws {
        let store = SharedStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let list = TaskList(title: "L")
        store.update { $0.lists = [list] }
        let (saved, added) = try NagActions.addListItems(["A", "B", " "], listID: list.id, store: store, now: Fixture.date(28, 9))
        #expect(saved.items.map(\.title) == ["A", "B"])
        #expect(added.map(\.title) == ["A", "B"])
        let ticked = try NagActions.setListItem(nil, listID: list.id, store: store, now: Fixture.date(28, 10))
        #expect(ticked.title == "A")
        #expect(throws: NagActions.Failure.alreadyDone) { try NagActions.setListItem(ticked.id, listID: list.id, store: store) }
        #expect(throws: NagActions.Failure.alreadyOpen) { try NagActions.setListItem(saved.items[1].id, listID: list.id, done: false, store: store) }
        let back = try NagActions.setListItem(ticked.id, listID: list.id, done: false, store: store, now: Fixture.date(28, 11))
        #expect(!back.isDone)
        #expect(throws: NagActions.Failure.noSuchTask) { try NagActions.setListItem(UUID(), listID: list.id, store: store) }
        #expect(throws: NagActions.Failure.noTaskTitle) { try NagActions.addListItems([" "], listID: list.id, store: store) }
        #expect(throws: NagActions.Failure.noSuchList) { try NagActions.addListItems(["x"], listID: UUID(), store: store) }
    }
}
