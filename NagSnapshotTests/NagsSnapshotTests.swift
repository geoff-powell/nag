import SwiftUI
import XCTest
@testable import Nag

final class NagsSnapshotTests: SnapshotTestCase {
    @MainActor
    func testList() {
        assertScreen(RootView(), model: Snapshot.model(Fixture.nags))
    }

    @MainActor
    func testEmptyList() {
        assertScreen(RootView(), model: Snapshot.model(Fixture.empty))
    }

    @MainActor
    func testEditor() {
        let state = Fixture.nags
        let meds = state.tasks.first { $0.title == "Take meds" }
        assertScreen(TaskEditorView(task: meds), model: Snapshot.model(state))
    }
}
