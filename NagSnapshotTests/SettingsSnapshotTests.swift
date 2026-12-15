import SwiftUI
import XCTest
@testable import Nag

final class SettingsSnapshotTests: SnapshotTestCase {
    @MainActor
    func testSettings() {
        let router = Router()
        router.tab = .settings
        assertScreen(RootView(), model: Snapshot.model(Fixture.nags), router: router)
    }
}
