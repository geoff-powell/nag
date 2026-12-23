import Foundation
import Testing
@testable import NagCore

struct TaskMergeLinkTests {
    @Test func staleLinkedCopyLosesToResolvedUnlinkedCopyInEitherOrder() {
        let id = UUID()
        let list = UUID()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var linked = NagTask(id: id, title: "Same", listID: list, now: t0)
        linked.updatedAt = t0
        var resolved = linked
        resolved.listID = nil
        resolved.listLinkChangedAt = t0

        #expect(TaskMerge.merge(linked, resolved).listID == nil)
        #expect(TaskMerge.merge(resolved, linked).listID == nil)
        #expect(TaskMerge.merge(linked, resolved) == TaskMerge.merge(resolved, linked))
    }

    @Test func laterLinkChangeWinsOverLaterEdit() {
        let id = UUID()
        let list = UUID()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var edited = NagTask(id: id, title: "Edited", now: t0)
        edited.updatedAt = t0.addingTimeInterval(100)
        var linked = NagTask(id: id, title: "Old", listID: list, now: t0)
        linked.updatedAt = t0.addingTimeInterval(10)
        linked.listLinkChangedAt = t0.addingTimeInterval(10)

        #expect(TaskMerge.merge(edited, linked).listID == list)
        #expect(TaskMerge.merge(linked, edited).title == "Edited")
    }
}
