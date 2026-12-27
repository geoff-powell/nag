import Foundation
import NagCore

/// Syncs the completion history behind the weekly review between the iPhone and the Mac.
///
/// Each device publishes its history under its own iCloud key and merges in every other device's
/// (see `CompletionHistory.merge`), so writes never cross and nothing bounces back and forth. Without
/// the iCloud entitlement this quietly does nothing.
public final class CloudHistorySync: @unchecked Sendable {
    public static let keyPrefix = "nag.history.v1."

    public let deviceID: String
    private let store: SharedStore
    private let cloud: NSUbiquitousKeyValueStore
    private let onLocalChange: @Sendable () -> Void
    private var observer: (any NSObjectProtocol)?

    private var ownKey: String { Self.keyPrefix + deviceID }

    /// - Parameter onLocalChange: Called after history from another device changed the local history.
    public init(
        store: SharedStore,
        cloud: NSUbiquitousKeyValueStore = .default,
        defaults: UserDefaults = .standard,
        onLocalChange: @escaping @Sendable () -> Void
    ) {
        deviceID = DeviceIdentity.id(in: defaults)
        self.store = store
        self.cloud = cloud
        self.onLocalChange = onLocalChange
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            queue: .main
        ) { [weak self] notification in
            let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            guard keys?.contains(where: { $0.hasPrefix(Self.keyPrefix) }) ?? true else { return }
            self?.reconcile()
        }
        cloud.synchronize()
        reconcile()
    }

    /// Merges every other device's history into the local one, then publishes the local history if
    /// it changed. Cheap enough to call after any change to the store.
    public func reconcile(now: Date = .now, calendar: Calendar = .current) {
        let ownKey = ownKey
        let others = cloud.dictionaryRepresentation.compactMap { key, value -> CompletionHistory? in
            guard key.hasPrefix(Self.keyPrefix), key != ownKey, let data = value as? Data else { return nil }
            return CompletionHistory(syncPayload: data)
        }

        var localChanged = false
        let history = store.updateHistory { history in
            let before = history
            for other in others { history.merge(other, now: now, calendar: calendar) }
            localChanged = history != before
            return history
        }

        if let payload = history.syncPayload(), payload != cloud.data(forKey: ownKey) {
            cloud.set(payload, forKey: ownKey)
        }
        if localChanged { onLocalChange() }
    }
}
