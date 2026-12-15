import SwiftUI
import XCTest
@testable import Nag

/// The Lists section of the main window, sized like the other sections in `MainWindowSnapshotTests`.
final class ListsSnapshotTests: SnapshotTestCase {
    @MainActor
    func testLists() {
        assertWindow(MacListsView().tint(.orange), model: Snapshot.model(Fixture.lists), size: MainWindowSnapshotTests.size)
    }

    @MainActor
    func testListDetail() {
        let model = Snapshot.model(Fixture.lists)
        model.listPath = [model.state.lists.first { $0.title == "Sprint follow-ups" }!.id]
        assertWindow(MacListsView().tint(.orange), model: model, size: MainWindowSnapshotTests.size)
    }

    @MainActor
    func testListEditor() {
        let state = Fixture.lists
        let chores = state.lists.first { $0.title == "Weekend chores" }
        assertWindow(MacListEditor(list: chores).tint(.orange), model: Snapshot.model(state), size: nil)
    }
}
