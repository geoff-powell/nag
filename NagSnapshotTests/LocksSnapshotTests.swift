import SwiftUI
import XCTest
@testable import Nag

final class LocksSnapshotTests: SnapshotTestCase {
    @MainActor
    func testLocks() {
        let router = Router()
        router.tab = .locks
        assertScreen(RootView(), model: Snapshot.model(Fixture.locks), router: router)
    }

    @MainActor
    func testUnlock() {
        let state = Fixture.locks
        assertScreen(UnlockView(profileID: state.profiles[0].id), model: Snapshot.model(state))
    }
}
