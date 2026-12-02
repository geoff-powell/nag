import Foundation

/// A random ID for this install, so each device can write its own entries in iCloud.
enum DeviceIdentity {
    static let key = "nag.deviceID"

    static func id(in defaults: UserDefaults) -> String {
        if let existing = defaults.string(forKey: key) { return existing }
        let id = UUID().uuidString
        defaults.set(id, forKey: key)
        return id
    }
}
