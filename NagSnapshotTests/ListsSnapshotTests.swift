import SwiftUI
import XCTest
@testable import Nag

final class ListsSnapshotTests: SnapshotTestCase {
    @MainActor
    func testLists() {
        let router = Router()
        router.tab = .lists
        assertScreen(RootView(), model: Snapshot.model(Fixture.lists), router: router)
    }

    @MainActor
    func testEmptyLists() {
        let router = Router()
        router.tab = .lists
        assertScreen(RootView(), model: Snapshot.model(Fixture.empty), router: router)
    }

    @MainActor
    func testListDetail() {
        let state = Fixture.lists
        let router = Router()
        router.tab = .lists
        router.listPath = [state.lists.first { $0.title == "Weekend chores" }!.id]
        assertScreen(RootView(), model: Snapshot.model(state), router: router)
    }

    @MainActor
    func testListEditor() {
        let state = Fixture.lists
        let chores = state.lists.first { $0.title == "Weekend chores" }
        assertScreen(ListEditorView(list: chores), model: Snapshot.model(state))
    }
}
