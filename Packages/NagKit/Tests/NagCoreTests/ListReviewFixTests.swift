import Foundation
import Testing
@testable import NagCore

@Suite struct ListReviewFixTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func itemTickAfterDeleteKeepsListAndMetadata() {
        var list = TaskList(title: "L", now: t0)
        let item = list.addItem("A", now: t0)!
        let t1 = t0.addingTimeInterval(10), t2 = t0.addingTimeInterval(20)
        var ticked = list
        ticked.setItem(item.id, done: true, now: t2)
        let local = SyncedLists(deletedLists: [list.id.uuidString: t1])
        let remote = SyncedLists(lists: [ticked])
        let merged = ListMerge.merge(local, remote, now: t2)
        #expect(merged.lists.count == 1)
        #expect(merged.lists[0].updatedAt == ticked.updatedAt)
        #expect(merged.lists[0].title == "L")
    }

    @Test func tieMergeIsOrderIndependent() {
        var a = TaskList(title: "Same", now: t0)
        var b = a
        a.stopNagWhenDone = true
        b.stopNagWhenDone = false
        let t = UUID()
        a.tagIDs = [t]
        #expect(ListMerge.merge(a, b, now: t0) == ListMerge.merge(b, a, now: t0))
        var c = a, d = a
        c.items = [TaskItem(title: "x", now: t0), TaskItem(title: "y", now: t0)]
        d.items = c.items.reversed()
        #expect(ListMerge.merge(c, d, now: t0) == ListMerge.merge(d, c, now: t0))
    }

    @Test func moveOpenKeepsDoneInPlace() {
        var list = TaskList(title: "L", now: t0)
        let a = list.addItem("A", now: t0)!
        let d = list.addItem("D", now: t0)!
        let b = list.addItem("B", now: t0)!
        list.setItem(d.id, done: true, now: t0)
        list.moveOpenItems(fromOffsets: IndexSet(integer: 1), toOffset: 0, now: t0.addingTimeInterval(1))
        #expect(list.items.map(\.id) == [b.id, d.id, a.id])
    }

    @Test func resolveListLinkConflictsKeepsLatest() {
        let listID = UUID()
        var old = NagTask(title: "old", now: t0)
        var new = NagTask(title: "new", now: t0.addingTimeInterval(5))
        old.listID = listID
        new.listID = listID
        var state = NagState()
        state.tasks = [old, new]
        state.resolveListLinkConflicts()
        #expect(state.tasks[0].listID == nil)
        #expect(state.tasks[0].updatedAt == old.updatedAt)
        #expect(state.tasks[1].listID == listID)
    }
}
