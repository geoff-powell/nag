import AppKit
import NagKit
import SnapshotTesting
import SwiftUI
import XCTest
@testable import Nag

/// Renders production views in an offscreen window with a seeded store, a fixed clock, UTC and en_US, so a
/// golden only changes when the UI does. Run through the NagMacSnapshotTests scheme, which sets the time
/// zone and locale.
enum Snapshot {
    /// Tuesday 10 March 2026, 09:30 UTC.
    static let now = Date(timeIntervalSince1970: 1_773_135_000)

    static let timeZone = TimeZone(identifier: "UTC")!
    static let locale = Locale(identifier: "en_US")

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        return calendar
    }

    struct Variant {
        let name: String
        let appearance: NSAppearance.Name

        static let light = Variant(name: "light", appearance: .aqua)
        static let dark = Variant(name: "dark", appearance: .darkAqua)
        static let all = [light, dark]
    }

    @MainActor
    static func model(_ state: NagState) -> MacModel {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "NagMacSnapshotTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = SharedStore(directory: directory)
        store.update { $0 = state }
        return MacModel(store: store, isolated: true)
    }
}

class SnapshotTestCase: XCTestCase {
    /// Settings read and write user defaults. A throwaway suite keeps the real app's out of the goldens.
    private var defaults: UserDefaults!
    private var suiteName = ""

    override func setUp() async throws {
        try await super.setUp()
        guard TimeZone.current.secondsFromGMT() == 0, Locale.current.identifier == Snapshot.locale.identifier else {
            throw SnapshotEnvironmentError("Run the NagMacSnapshotTests scheme: it sets TZ=UTC and the en_US locale the goldens use.")
        }
        suiteName = "NagMacSnapshotTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    /// Snapshots `view` once per variant: in a titled window of `size`, like the main window, or, if `size`
    /// is nil, at its fitting size with no title bar, like a sheet or the menu bar extra.
    @MainActor
    func assertWindow(
        _ view: some View,
        model: MacModel,
        size: CGSize?,
        variants: [Snapshot.Variant] = Snapshot.Variant.all,
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) {
        for variant in variants {
            let content = view
                .environment(model)
                .environment(MCPController(defaults: defaults))
                .environment(AppUpdater(version: "1.0"))
                .environment(\.fixedNow, Snapshot.now)
                .environment(\.timeZone, Snapshot.timeZone)
                .environment(\.locale, Snapshot.locale)
                .environment(\.calendar, Snapshot.calendar)
                .defaultAppStorage(defaults)
                .transaction { $0.disablesAnimations = true }
            let hostingView = NSHostingView(rootView: content)
            let window = ScaledWindow(
                contentRect: CGRect(origin: .zero, size: size ?? hostingView.fittingSize),
                styleMask: size == nil ? [.borderless] : [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Nag"
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: variant.appearance)
            window.contentView = hostingView
            if size == nil { window.setContentSize(hostingView.fittingSize) }
            assertSnapshot(of: window, as: .image, named: variant.name, file: file, testName: testName, line: line)
            window.close()
        }
    }
}

/// Lays out at 2x whatever the Mac's display, so goldens match between a Retina Mac and a CI runner.
private final class ScaledWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
}

extension Snapshotting where Value == NSWindow, Format == NSImage {
    /// The whole window, title bar and toolbar included, drawn at 2x in sRGB.
    static var image: Snapshotting {
        SimplySnapshotting.image(precision: 1, perceptualPrecision: 0.98).pullback { window in
            MainActor.assumeIsolated { render(window) }
        }
    }

    @MainActor
    private static func render(_ window: NSWindow) -> NSImage {
        let frameView = window.contentView!.superview!
        frameView.layoutSubtreeIfNeeded()
        // SwiftUI fills lists and toolbars over a couple of run loop turns.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        frameView.layoutSubtreeIfNeeded()
        let size = frameView.bounds.size
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!.retagging(with: .sRGB)!
        rep.size = size
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}

struct SnapshotEnvironmentError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
