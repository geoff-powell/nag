#if os(iOS)
import Foundation
import NagCore
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Brings shields, DeviceActivity schedules and notifications in line with the stored state.
///
/// Runs in the app and in the monitor extension, so it's nonisolated and quick. Every entry point
/// (launch, foreground, notification actions, background refresh, DeviceActivity callbacks) ends here.
public enum NagEngine {
    private static let syncGate = SyncGate()

    /// - Parameter tolerance: How early a DeviceActivity callback may arrive. Schedule boundaries and
    ///   unlock expiries within this window are treated as reached.
    public static func sync(
        store: SharedStore = .shared,
        now: Date = .now,
        calendar: Calendar = .current,
        tolerance: TimeInterval = 0
    ) async {
        await syncGate.run {
            _ = await core(
                store: store,
                now: now,
                calendar: calendar,
                tolerance: tolerance,
                applyScreenTime: true
            )
        }
    }

    /// Everything `sync` does except ManagedSettings and DeviceActivity, for processes without the
    /// Family Controls entitlement. Shields catch up when the app or DeviceActivity monitor next runs.
    public static func syncWithoutScreenTime(
        store: SharedStore = .shared,
        now: Date = .now,
        calendar: Calendar = .current,
        tolerance: TimeInterval = 0
    ) async -> (state: NagState, plan: NagPlan, autoUnlocked: [LockProfile]) {
        await syncGate.run {
            await core(
                store: store,
                now: now,
                calendar: calendar,
                tolerance: tolerance,
                applyScreenTime: false
            )
        }
    }

    private static func core(
        store: SharedStore,
        now: Date,
        calendar: Calendar,
        tolerance: TimeInterval,
        applyScreenTime: Bool
    ) async -> (state: NagState, plan: NagPlan, autoUnlocked: [LockProfile]) {
        let (state, autoUnlocked): (NagState, [LockProfile])
        if applyScreenTime {
            (state, autoUnlocked) = store.update { state in
                let unlocked = LockMaintenance.run(&state, now: now, calendar: calendar, tolerance: tolerance)
                return (state, unlocked)
            }
        } else {
            state = store.load()
            autoUnlocked = []
        }

        if applyScreenTime {
            ShieldController.apply(state.profiles, now: now)
        }

        // Repeating notifications can't pause for quiet hours on their own; they rely on the quiet-hours
        // DeviceActivity, which needs Screen Time access.
        // Without Screen Time there's no DeviceActivity wake at nextWake, so look further ahead.
        let planner = NagPlanner(
            horizon: state.settings.screenTimeApproved ? 48 * 3600 : 8 * 24 * 3600,
            allowRepeating: state.settings.screenTimeApproved || !state.settings.quietHours.isActive,
            calendar: calendar
        )
        let plan = planner.plan(
            tasks: state.tasks,
            quietHours: state.settings.quietHours,
            focusFilter: state.settings.focusFilter,
            tone: state.settings.nagTone,
            handoffUntil: state.settings.deviceHandoff
                ? DeviceHandoff.handoffUntil(heartbeats: state.devices, now: now)
                : nil,
            wording: state.wording,
            lists: state.lists,
            now: now
        )

        if applyScreenTime {
            if state.settings.screenTimeApproved {
                ActivityScheduler.sync(state: state, plan: plan, now: now, calendar: calendar)
            }
        }
        await NotificationSync.apply(plan, tasks: state.activeTasks, now: now)
        if #available(iOS 26, *), Bundle.main.bundleURL.pathExtension == "app" {
            await NagAlarmSync.apply(state: store.load(), now: .now, calendar: calendar)
        }

        for profile in autoUnlocked {
            await NotificationSync.alert(
                title: "\(profile.name) unlocked",
                body: unlockedMessage(for: profile),
                profileID: profile.id
            )
        }
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
        #endif
        return (state, plan, autoUnlocked)
    }

    public static func unlockedMessage(for profile: LockProfile) -> String {
        if let until = profile.unlockedUntil {
            return "Nice work. Your apps are open until \(until.formatted(date: .omitted, time: .shortened))."
        }
        return "Nice work. Everything's done, so your apps are open."
    }

    /// For DeviceActivity callbacks, which are synchronous: runs `sync` and waits for it, bounded so the
    /// extension is never stuck.
    /// Live Activities are deliberately excluded: v1 keeps ActivityKit writes in the foreground app
    /// instead of relying on the monitor extension's tight and unverified execution budget.
    public static func handleActivityCallback(store: SharedStore = .shared) {
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            await sync(store: store, tolerance: 90)
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + 20)
    }
}

private actor SyncGate {
    private var tail: Task<Void, Never>?

    func run<Value: Sendable>(
        _ operation: @Sendable @escaping () async -> Value
    ) async -> Value {
        let previous = tail
        let task = Task {
            await previous?.value
            return await operation()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }
}
#endif
