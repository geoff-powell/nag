import SwiftUI
import XCTest
@testable import Nag

/// Each main window section as its detail pane, at the size it has when `MainWindowController` opens the
/// window (860 points wide, less the sidebar). The sidebar is left out: AppKit draws its vibrant labels
/// outside what a view snapshot can capture, so it would always come out blank.
final class MainWindowSnapshotTests: SnapshotTestCase {
    static let size = CGSize(width: 680, height: 600)

    @MainActor
    func testNags() {
        assertWindow(section(MacNagsView()), model: Snapshot.model(Fixture.nags), size: Self.size)
    }

    @MainActor
    func testLocks() {
        assertWindow(section(MacLocksView()), model: Snapshot.model(Fixture.locks), size: Self.size)
    }

    @MainActor
    func testSettings() {
        assertWindow(section(MacSettingsView()), model: Snapshot.model(Fixture.nags), size: Self.size)
    }

    @MainActor
    func testEditor() {
        let state = Fixture.nags
        let meds = state.tasks.first { $0.title == "Take meds" }
        assertWindow(MacTaskEditor(task: meds).tint(.orange), model: Snapshot.model(state), size: nil)
    }

    /// What `MainView` puts in the detail column.
    private func section(_ view: some View) -> some View {
        NavigationStack { view }.tint(.orange)
    }
}
