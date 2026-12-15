import NagKit
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest
@testable import Nag

/// Renders production screens with a seeded store, a fixed clock, UTC and en_US, so a golden only changes
/// when the UI does. Run through the NagSnapshotTests scheme, which sets the time zone and locale.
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

    /// Light and dark at the default text size, and the first accessibility size, which switches some
    /// layouts (the editor's preset cards drop to one column).
    struct Variant {
        let name: String
        let style: UIUserInterfaceStyle
        let size: UIContentSizeCategory

        static let light = Variant(name: "light", style: .light, size: .large)
        static let dark = Variant(name: "dark", style: .dark, size: .large)
        static let largeText = Variant(name: "largeText", style: .light, size: .accessibilityMedium)
        static let all = [light, dark, largeText]
    }

    @MainActor
    static func model(_ state: NagState) -> AppModel {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "NagSnapshotTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = SharedStore(directory: directory)
        store.update { $0 = state }
        return AppModel(store: store, isolated: true)
    }
}

class SnapshotTestCase: XCTestCase {
    /// The iPhone 18 Pro screen. Drawing in the key window keeps the real safe areas, tab bar and glass.
    static let screen = ViewImageConfig(
        safeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0),
        size: CGSize(width: 402, height: 874),
        traits: UITraitCollection()
    )

    override func setUp() async throws {
        try await super.setUp()
        guard TimeZone.current.secondsFromGMT() == 0, Locale.current.identifier == Snapshot.locale.identifier else {
            throw SnapshotEnvironmentError("Run the NagSnapshotTests scheme: it sets TZ=UTC and the en_US locale the goldens use.")
        }
        try await MainActor.run {
            guard UIScreen.main.bounds.size == Self.screen.size, UIScreen.main.scale == 3 else {
                throw SnapshotEnvironmentError("Run on the iPhone 18 Pro simulator (iOS 27.2) the goldens were recorded on.")
            }
            // Liquid Glass adds noise that changes from frame to frame. Reduce Transparency draws it opaque.
            guard UIAccessibility.isReduceTransparencyEnabled else {
                throw SnapshotEnvironmentError("Turn on Reduce Transparency in the simulator. scripts/snapshot-tests.sh does this for you.")
            }
            UIView.setAnimationsEnabled(false)
        }
    }

    /// Snapshots `view` full screen on the simulator (iPhone 18 Pro) once per variant.
    @MainActor
    func assertScreen(
        _ view: some View,
        model: AppModel,
        router: Router = Router(),
        variants: [Snapshot.Variant] = Snapshot.Variant.all,
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) {
        for variant in variants {
            let screen = view
                .environment(model)
                .environment(router)
                .environment(\.fixedNow, Snapshot.now)
                .environment(\.timeZone, Snapshot.timeZone)
                .environment(\.locale, Snapshot.locale)
                .environment(\.calendar, Snapshot.calendar)
                .transaction { $0.disablesAnimations = true }
            let controller = UIHostingController(rootView: screen)
            let traits = UITraitCollection { traits in
                traits.userInterfaceStyle = variant.style
                traits.preferredContentSizeCategory = variant.size
            }
            assertSnapshot(
                of: controller,
                as: .settled(.screen(Self.screen, traits: traits)),
                named: variant.name,
                file: file,
                testName: testName,
                line: line
            )
        }
    }
}

extension Snapshotting where Value == UIViewController, Format == UIImage {
    /// The view controller drawn in the key window, compared pixel by pixel.
    static func screen(_ config: ViewImageConfig, traits: UITraitCollection) -> Snapshotting {
        let strategy = Snapshotting.image(on: config, drawHierarchyInKeyWindow: true, traits: traits)
        return Snapshotting(pathExtension: strategy.pathExtension, diffing: .pixels(), asyncSnapshot: strategy.snapshot)
    }
}

extension Snapshotting {
    /// Renders twice and keeps the second. Liquid Glass samples what's behind it late, so the first
    /// render can still show the previous screen through the toolbar buttons.
    static func settled(_ strategy: Snapshotting) -> Snapshotting {
        Snapshotting(pathExtension: strategy.pathExtension, diffing: strategy.diffing) { value in
            Async { callback in
                strategy.snapshot(value).run { _ in
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
                    strategy.snapshot(value).run(callback)
                }
            }
        }
    }
}

extension Diffing where Value == UIImage {
    /// Compares on the CPU, which the simulator does the same way every run. A pixel differs when a channel
    /// is off by more than `tolerance` out of 255, and up to `allowed` pixels may differ: enough for the
    /// glass toolbar buttons' edges, far fewer than changing one character of text.
    static func pixels(tolerance: Int = 8, allowed: Int = 100) -> Diffing {
        let image = Diffing.image
        return Diffing(toData: image.toData, fromData: image.fromData) { reference, snapshot in
            let attachments = [("reference", reference), ("failure", snapshot), ("difference", difference(reference, snapshot))]
                .map { name, image in
                    let attachment = XCTAttachment(image: image)
                    attachment.name = name
                    return attachment
                }
            guard let old = rgba(reference), let new = rgba(snapshot), old.size == new.size else {
                return ("Snapshot is \(snapshot.size) at \(snapshot.scale)x; the reference is \(reference.size) at \(reference.scale)x.", attachments)
            }
            var different = 0
            for pixel in stride(from: 0, to: old.bytes.count, by: 4)
            where (0..<4).contains(where: { abs(Int(old.bytes[pixel + $0]) - Int(new.bytes[pixel + $0])) > tolerance }) {
                different += 1
            }
            guard different > allowed else { return nil }
            return ("\(different) pixels differ from the reference; up to \(allowed) may.", attachments)
        }
    }

    private static func rgba(_ image: UIImage) -> (bytes: [UInt8], size: CGSize)? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width, height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? (bytes, CGSize(width: width, height: height)) : nil
    }

    private static func difference(_ reference: UIImage, _ snapshot: UIImage) -> UIImage {
        UIGraphicsImageRenderer(size: reference.size, format: .init(for: .init(displayScale: reference.scale))).image { _ in
            reference.draw(at: .zero)
            snapshot.draw(at: .zero, blendMode: .difference, alpha: 1)
        }
    }
}

struct SnapshotEnvironmentError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
