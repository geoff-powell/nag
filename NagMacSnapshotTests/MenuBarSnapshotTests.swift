import SwiftUI
import XCTest
@testable import Nag

final class MenuBarSnapshotTests: SnapshotTestCase {
    @MainActor
    func testMenuBar() {
        assertWindow(MenuBarView(), model: Snapshot.model(Fixture.locks), size: nil)
    }
}
