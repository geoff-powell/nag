@preconcurrency import FamilyControls
import CoreLocation
import Foundation
import NagKit
import Observation
import UIKit
@preconcurrency import UserNotifications

/// The app's single source of truth. Views read `state` and call these methods; every change is written
/// to the shared store (so extensions see it), pushed to iCloud, and followed by a sync of shields,
/// DeviceActivity schedules and notifications.
@MainActor
@Observable
final class AppModel {
    let store: SharedStore
    private(set) var state: NagState
    private(set) var screenTimeStatus: AuthorizationStatus
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    /// On-device Apple Intelligence help. Never available in UI tests.
    let assistant: any NagAssisting
    /// The latest reward for finishing something in the app. RootView plays its haptic.
    private(set) var celebration: Celebration?

    /// Changes when completion history from another device arrives, so an open weekly review reloads.
    private(set) var historyRevision = 0

    var calendar: Calendar { .current }

    @ObservationIgnored private var changeObservation: SharedStore.ChangeObservation?
    @ObservationIgnored private var cloudSync: CloudTaskSync?
    @ObservationIgnored private var quietHoursSync: QuietHoursSync?
    @ObservationIgnored private var historySync: CloudHistorySync?
    @ObservationIgnored private var heartbeatSync: DeviceHeartbeatSync?
    @ObservationIgnored private var buddySharedSync: BuddySharedSync?
    /// Accountability buddy. `nil` in UI tests, which must never touch iCloud.
    @ObservationIgnored private(set) var buddy: BuddyController?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private(set) var placeMonitor: PlaceMonitor?
    /// Location access, mirrored from `placeMonitor` so views update when it changes.
    private(set) var locationStatus: CLAuthorizationStatus = .notDetermined
    /// UI and snapshot tests: no iCloud, no permission checks, and no shields, DeviceActivity schedules or
    /// notifications. On a real iPhone those are shared with the user's real Nag, so a test run must not touch them.
    @ObservationIgnored private let isolated: Bool
    @ObservationIgnored private var celebrationCount = 0
    @ObservationIgnored private let celebrationSeed = UInt64.random(in: .min ... .max)

    init(store: SharedStore, isolated: Bool = false) {
        self.store = store
        self.isolated = isolated
        self.assistant = isolated ? UnavailableNagAssistant() : NagAssistant.make()
        self.state = store.load()
        self.screenTimeStatus = isolated ? .notDetermined : AuthorizationCenter.shared.authorizationStatus
    }

    func start() {
        // Extensions write to the store too (a schedule locking, a timed unlock expiring). Any write
        // can log a completion, so the history is published after it as well.
        changeObservation = store.observeChanges { [weak self] in
            Task { @MainActor in
                self?.reload()
                self?.cloudSync?.reconcile()
                self?.historySync?.reconcile()
            }
        }
        guard !isolated else { return }
        let cloud = CloudTaskSync(store: store) { [weak self] in
            Task { @MainActor in
                self?.reload()
                self?.sync()
            }
        }
        cloudSync = cloud
        cloud.start()
        let quietHours = QuietHoursSync(store: store) { [weak self] in
            Task { @MainActor in
                self?.reload()
                self?.sync()
            }
        }
        quietHoursSync = quietHours
        quietHours.start()
        let history = CloudHistorySync(store: store) { [weak self] in
            Task { @MainActor in self?.historyRevision += 1 }
        }
        historySync = history
        history.start()
        // A Mac starting or stopping use re-plans, so the iPhone eases off or picks the nag back up.
        let heartbeat = DeviceHeartbeatSync(platform: .iPhone, store: store) { [weak self] in
            Task { @MainActor in
                self?.reload()
                self?.sync()
            }
        }
        heartbeatSync = heartbeat
        heartbeat.start()
        let buddyShared = BuddySharedSync(store: store) { [weak self] in
            Task { @MainActor in self?.reload() }
        }
        buddySharedSync = buddyShared
        buddyShared.start()
        let buddy = BuddyController(model: self)
        self.buddy = buddy
        if state.buddy.sharingEnabled {
            // Re-register each launch so CloudKit's change pushes keep arriving.
            UIApplication.shared.registerForRemoteNotifications()
        }
        NagShortcuts.updateAppShortcutParameters()
        startPlaceMonitor()
        sync()
    }

    /// Started during launch, because iOS relaunches Nag in the background to deliver an arrival or
    /// departure, and only a monitor opened then receives it.
    private func startPlaceMonitor() {
        let monitor = PlaceMonitor(store: store) { [weak self] started in
            self?.placeEventArrived(started: started)
        }
        monitor.onAuthorizationChange = { [weak self] in
            guard let self, let monitor = self.placeMonitor else { return }
            self.locationStatus = monitor.authorization
            monitor.refresh(state: self.state)
        }
        placeMonitor = monitor
        locationStatus = monitor.authorization
        monitor.start()
    }

    /// An arrival or departure was recorded. Locks, shields and notifications catch up through the
    /// usual sync, and nags it started nag straight away.
    private func placeEventArrived(started: [UUID]) {
        let background = UIApplication.shared.beginBackgroundTask(withName: "nag.place")
        reload()
        cloudSync?.reconcile()
        sync()
        Task {
            await waitForSync()
            for id in started {
                guard let task = state.task(id), let trigger = task.placeTrigger else { continue }
                await NotificationSync.nagNow(task, placeName: state.placeName(trigger.place))
            }
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
    }

    func becameActive() {
        reload()
        cloudSync?.reconcile()
        quietHoursSync?.reconcile()
        heartbeatSync?.reconcile()
        buddySharedSync?.reconcile()
        historySync?.reconcile()
        sync()
        Task { await refreshPermissions() }
        Task { await buddy?.refresh() }
    }

    func reload() {
        let previousListTitles = state.lists.map(\.title)
        state = store.load()
        buddy?.stateChanged(state)
        refreshShortcutsIfListTitlesChanged(from: previousListTitles)
    }

    /// Siri phrases such as "Add to my packing list" name lists, so they need the current titles.
    private func refreshShortcutsIfListTitlesChanged(from previousTitles: [String]) {
        if state.lists.map(\.title) != previousTitles {
            NagShortcuts.updateAppShortcutParameters()
        }
    }

    /// Applies a change to the stored state, then syncs everything that depends on it.
    func update(_ change: (inout NagState) -> Void) {
        let previousQuietHours = state.settings.syncedQuietHours
        let previousListTitles = state.lists.map(\.title)
        let previousShared = state.buddy.shared
        state = store.update { state in
            change(&state)
            state.pruneDeletedBuddyItems(at: .now)
            return state
        }
        cloudSync?.reconcile()
        if state.settings.syncedQuietHours != previousQuietHours {
            quietHoursSync?.reconcile()
        }
        if state.buddy.shared != previousShared {
            buddySharedSync?.reconcile()
        }
        buddy?.stateChanged(state)
        refreshShortcutsIfListTitlesChanged(from: previousListTitles)
        sync()
    }

    /// Runs NagEngine after any earlier sync finishes, so syncs never overlap.
    func sync() {
        guard !isolated else { return }
        // Cheap when nothing changed: only places that are new, moved or no longer needed are touched.
        placeMonitor?.refresh(state: state)
        let previous = syncTask
        let store = store
        syncTask = Task {
            await previous?.value
            await NagEngine.sync(store: store)
            reload()
            // ActivityKit stays app-process-only. In particular, NagMonitor must not update or end
            // activities: extension execution limits make that unsupported spike unsafe for v1.
            await LiveActivities.reconcile(state: state, now: .now, calendar: calendar)
        }
    }

    func waitForSync() async {
        await syncTask?.value
    }

    // MARK: - Nags

    func outstandingCount(at now: Date) -> Int {
        state.dueCount(at: now, calendar: calendar)
    }

    /// The key a nag must be scanned with, if it has one that still exists.
    func proofKey(for task: NagTask) -> UnlockKey? {
        task.proof.keyID.flatMap(state.key)
    }

    func saveTask(_ task: NagTask) {
        update { state in
            let saved = state.save(task, now: .now)
            // A list has at most one nag, so linking this one unlinks any other.
            if let listID = saved.listID { state.link(taskID: saved.id, toList: listID, at: .now) }
        }
        refreshWordingIfNeeded(task.id)
    }

    // MARK: - Apple Intelligence

    /// Apple Intelligence help is switched on in Settings and the on-device model is ready.
    var assistantEnabled: Bool {
        state.settings.useAppleIntelligence && assistant.isAvailable
    }

    /// Writes fresh notification lines for a nag in its tone, in the background, when it has none for
    /// its current title and tone. Kept on this device only.
    func refreshWordingIfNeeded(_ id: UUID) {
        guard assistantEnabled, let task = state.task(id), state.needsWording(task) else { return }
        let tone = state.tone(for: task)
        let assistant = assistant
        Task {
            let lines = await assistant.wording(title: task.title, notes: task.notes, tone: tone)
            guard !lines.isEmpty else { return }
            update { state in
                // The nag may have been renamed or retoned while the lines were being written.
                guard let current = state.task(id), current.title == task.title, state.tone(for: current) == tone else { return }
                state.setWording(lines, for: id, tone: tone, now: .now)
            }
        }
    }

    /// What typed text like "dentist thu 3pm" would save, for the editor to show. Falls back to the text
    /// as the title when the model can't read it.
    func quickAddDraft(_ text: String) async throws(NagRequestError) -> NagDraft {
        let fields = await assistant.quickAdd(text)
        return try draft(for: QuickAddFields.request(for: text, fields: fields, now: .now, calendar: calendar))
    }

    /// Adds a nag from Shortcuts or Siri, or updates the one made earlier from the same source item.
    @discardableResult
    func apply(_ request: NagRequest) throws(NagRequestError) -> NagDraft {
        var result: Result<NagDraft, NagRequestError> = .failure(.missingTitle)
        let calendar = calendar
        update { state in
            do throws(NagRequestError) {
                result = .success(try state.apply(request, now: .now, calendar: calendar))
            } catch {
                result = .failure(error)
            }
        }
        return try result.get()
    }

    /// What a `nag://add` link would save, for the editor to show before anything changes.
    func draft(for request: NagRequest) throws(NagRequestError) -> NagDraft {
        reload()
        return try state.draft(for: request, now: .now, calendar: calendar)
    }

    /// Drafts for a pasted batch, with duplicate source items merged. See `NagState.drafts(for:now:calendar:)`.
    func drafts(for requests: [NagRequest]) -> (drafts: [NagState.BatchDraft], failures: [(request: NagRequest, error: NagRequestError)]) {
        reload()
        return state.drafts(for: requests, now: .now, calendar: calendar)
    }

    func duplicateTask(_ id: UUID) {
        guard let task = state.task(id) else { return }
        saveTask(task.duplicate(now: .now))
    }

    func canDeleteTask(_ id: UUID) -> Bool {
        !state.isTaskRequiredByEngagedLock(id)
    }

    func setTaskArchived(_ id: UUID, archived: Bool) {
        update { $0.setTaskArchived(id, archived: archived, at: .now) }
        if state.task(id)?.isArchived == true {
            NotificationSync.removeDeliveredUndoFollowUp(taskID: id)
        }
    }

    func deleteTask(_ id: UUID) {
        guard canDeleteTask(id) else { return }
        update { $0.deleteTask(id, at: .now) }
    }

    /// Marks a nag done. Nags that need a key scan go through `complete(_:scannedFingerprint:)` instead.
    func complete(_ id: UUID) {
        perform { try NagActions.complete(taskID: id, store: $0, now: .now, calendar: calendar) }
    }

    /// Marks a nag done if `fingerprint` matches its key. Returns false for the wrong tag or code.
    @discardableResult
    func complete(_ id: UUID, scannedFingerprint fingerprint: String) -> Bool {
        guard let task = state.task(id), !task.isArchived else { return false }
        let key = proofKey(for: task)
        if let key, key.fingerprint != fingerprint { return false }
        // The key was verified here. NagActions has no scanned-key escape hatch so callers outside
        // the app can never bypass proof requirements.
        mutateTask(id) { $0.complete(at: .now, calendar: calendar, keyScanned: key != nil) }
        return true
    }

    /// Marks a routine's current step done. The last step completes the nag, unless it needs a key scan,
    /// which is returned so the caller can ask for it.
    @discardableResult
    func completeStep(_ id: UUID) -> NagActions.StepOutcome? {
        var outcome: NagActions.StepOutcome?
        perform { store in
            outcome = try NagActions.completeStep(taskID: id, store: store, now: .now, calendar: calendar)
        }
        return outcome
    }

    func reopen(_ id: UUID) {
        mutateTask(id) { $0.reopen(at: .now) }
    }

    func undo(_ id: UUID) {
        reload()
        guard state.task(id)?.canUndoCompletion(at: .now) == true else { return }
        mutateTask(id) { _ = $0.undoCompletion(at: .now) }
        NotificationSync.removeDeliveredUndoFollowUp(taskID: id)
    }

    func snooze(_ id: UUID) {
        perform { try NagActions.snooze(taskID: id, minutes: nil, store: $0, now: .now, calendar: calendar) }
    }

    func snooze(_ id: UUID, minutes: Int) {
        perform { try NagActions.snooze(taskID: id, minutes: minutes, store: $0, now: .now, calendar: calendar) }
    }

    func start(_ id: UUID) {
        perform { try NagActions.start(taskID: id, store: $0, now: .now, calendar: calendar) }
    }

    /// What got done, on this device and others through iCloud, for the weekly review. Read on demand:
    /// it isn't part of `state`.
    func loadHistory() -> CompletionHistory {
        store.loadHistory()
    }

    func clearFinished() {
        let finished = state.tasks.filter { !$0.isArchived && $0.isClearable && canDeleteTask($0.id) }.map(\.id)
        guard !finished.isEmpty else { return }
        update { state in
            for id in finished { state.deleteTask(id, at: .now) }
        }
    }

    func completeFromNotification(_ id: UUID) async {
        reload()
        complete(id)
        await waitForSync()
        if let task = state.task(id), task.canUndoCompletion(at: .now) {
            await NotificationSync.undoFollowUp(task: task)
        }
    }

    func undoFromNotification(_ id: UUID) async {
        undo(id)
        await waitForSync()
    }

    func snoozeFromNotification(_ id: UUID) async {
        reload()
        snooze(id)
        await waitForSync()
    }

    func snoozeFromNotification(_ id: UUID, minutes: Int) async {
        reload()
        snooze(id, minutes: minutes)
        await waitForSync()
    }

    func startFromNotification(_ id: UUID) async {
        reload()
        start(id)
        await waitForSync()
    }

    // MARK: - Lists

    func saveList(_ list: TaskList) {
        update { state in
            var list = list
            list.title = list.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if state.list(list.id) != list { list.updatedAt = .now }
            state.upsertList(list)
        }
    }

    /// Saves a list from its editor along with its reminder: `nag` is linked to the list (created if
    /// new), or `nil` unlinks whichever nag the list had.
    func saveList(_ editedList: TaskList, nag: NagTask?) {
        let calendar = calendar
        update { state in
            var list = state.list(editedList.id) ?? editedList
            let title = editedList.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if list.title != title || list.stopNagWhenDone != editedList.stopNagWhenDone {
                list.title = title
                list.stopNagWhenDone = editedList.stopNagWhenDone
                list.updatedAt = .now
            }
            list.setTags(editedList.tagIDs, now: .now)
            state.upsertList(list)
            guard var nag else {
                state.unlinkList(list.id, at: .now)
                return
            }
            let previous = state.task(nag.id)
            nag.listID = list.id
            nag.moveStartOffWeekendIfWeekdays(calendar: calendar)
            nag.alignStartToSchedule(previous: previous, now: .now, calendar: calendar)
            nag.adoptLiveState(from: previous)
            state.save(nag, now: .now)
            state.link(taskID: nag.id, toList: list.id, at: .now)
        }
    }

    func deleteList(_ id: UUID) {
        update { $0.deleteList(id, at: .now) }
    }

    func mutateList(_ id: UUID, _ change: (inout TaskList) -> Void) {
        update { state in
            guard let index = state.lists.firstIndex(where: { $0.id == id }) else { return }
            change(&state.lists[index])
        }
    }

    func addItem(_ title: String, to listID: UUID) {
        mutateList(listID) { $0.addItem(title, now: .now) }
    }

    func setItem(_ itemID: UUID, inList listID: UUID, done: Bool) {
        update { $0.setItem(itemID, inList: listID, done: done, at: .now) }
    }

    func deleteItem(_ itemID: UUID, from listID: UUID) {
        mutateList(listID) { $0.deleteItem(itemID, now: .now) }
    }

    func saveTag(_ tag: ListTag) {
        update { state in
            var tag = tag
            tag.name = tag.name.trimmingCharacters(in: .whitespacesAndNewlines)
            tag.updatedAt = .now
            state.upsertTag(tag)
        }
    }

    func deleteTag(_ id: UUID) {
        update { $0.deleteTag(id, at: .now) }
    }

    func tickNextFromNotification(_ taskID: UUID) async {
        reload()
        perform { try NagActions.tickNextItem(taskID: taskID, store: $0, now: .now) }
        await waitForSync()
    }

    private func mutateTask(_ id: UUID, _ change: (inout NagTask) -> Void) {
        update { state in
            guard let index = state.tasks.firstIndex(where: { $0.id == id }) else { return }
            change(&state.tasks[index])
        }
    }

    /// Runs a shared-store action, then performs the app-only reconciliation done by `update`.
    @discardableResult
    private func perform<Result>(_ action: (SharedStore) throws -> Result) -> NagActions.Failure? {
        let previousQuietHours = state.settings.syncedQuietHours
        do {
            _ = try action(store)
        } catch let error as NagActions.Failure {
            reload()
            return error
        } catch {
            reload()
            return nil
        }
        reload()
        cloudSync?.reconcile()
        if state.settings.syncedQuietHours != previousQuietHours {
            quietHoursSync?.reconcile()
        }
        sync()
        return nil
    }

    // MARK: - Locks

    func profile(_ id: UUID) -> LockProfile? {
        state.profile(id)
    }

    func evaluate(_ profile: LockProfile, steps: Int?, now: Date = .now) -> [RequirementStatus] {
        UnlockEvaluator.evaluate(profile, state: state, steps: steps, now: now, calendar: calendar)
    }

    /// Saves a lock's settings. Never changes whether it's locked: that only happens through the
    /// lock and unlock methods, so editing can't be used as a way out.
    func saveProfile(_ profile: LockProfile) {
        update { state in
            if let index = state.profiles.firstIndex(where: { $0.id == profile.id }) {
                var updated = profile
                updated.status = state.profiles[index].status
                updated.lastScheduledLockAt = state.profiles[index].lastScheduledLockAt
                updated.lastFocusLockAt = state.profiles[index].lastFocusLockAt
                updated.autoLockPausedUntil = state.profiles[index].autoLockPausedUntil
                updated.lastPlaceLockAt = state.profiles[index].lastPlaceLockAt
                state.profiles[index] = updated
            } else {
                state.profiles.append(profile)
            }
        }
    }

    func deleteProfile(_ id: UUID) {
        guard let profile = state.profile(id), !profile.isEngaged else { return }
        ShieldController.clear(profileID: id)
        update { $0.deleteProfile(id, at: .now) }
    }

    func lockNow(_ id: UUID) {
        perform { try NagActions.lockNow(profileID: id, store: $0, now: .now, calendar: calendar) }
    }

    func startWaitTimer(_ id: UUID) {
        mutateProfile(id) { $0.requestUnlock(at: .now) }
    }

    func recordProof(profileID: UUID, requirementID: UUID) {
        mutateProfile(profileID) { $0.recordProof(requirementID) }
    }

    /// Unlocks if every requirement is met. `steps` comes from the pedometer for walk requirements.
    @discardableResult
    func unlock(_ id: UUID, steps: Int?) -> Bool {
        guard let profile = state.profile(id), profile.isLocked,
              UnlockEvaluator.allMet(profile, state: state, steps: steps, now: .now, calendar: calendar)
        else { return false }
        mutateProfile(id) { $0.grantUnlock(at: .now) }
        return true
    }

    func relockNow(_ id: UUID) {
        mutateProfile(id) { $0.relockNow(at: .now) }
    }

    var emergencyUnlocksLeft: Int {
        state.emergencyUnlocksLeft(at: .now, calendar: calendar)
    }

    func emergencyUnlock(_ id: UUID) {
        guard emergencyUnlocksLeft > 0, state.profile(id)?.isEngaged == true else { return }
        update { state in
            guard let index = state.profiles.firstIndex(where: { $0.id == id }) else { return }
            state.profiles[index].emergencyUnlock(at: .now)
            state.settings.emergencyUnlocksUsed.append(.now)
        }
    }

    private func mutateProfile(_ id: UUID, _ change: (inout LockProfile) -> Void) {
        update { state in
            guard let index = state.profiles.firstIndex(where: { $0.id == id }) else { return }
            change(&state.profiles[index])
        }
    }

    // MARK: - Keys

    func key(matching fingerprint: String) -> UnlockKey? {
        state.keys.first { $0.fingerprint == fingerprint }
    }

    /// Adds a key. Returns the name of an existing key if this tag or code is already paired.
    func addKey(_ key: UnlockKey) -> String? {
        if let existing = self.key(matching: key.fingerprint) { return existing.name }
        update { $0.keys.append(key) }
        return nil
    }

    func canDeleteKey(_ id: UUID) -> Bool {
        !state.isKeyRequiredByEngagedLock(id)
    }

    func deleteKey(_ id: UUID) {
        guard canDeleteKey(id) else { return }
        update { $0.keys.removeAll { $0.id == id } }
    }

    // MARK: - Focus

    /// Applies the Focus filter the system sent (or clears it when the Focus ends), then waits for shields
    /// and notifications to catch up before iOS suspends Nag again.
    func applyFocusFilter(lockIDs: Set<UUID>, minimumUrgency: FocusUrgency, quietHours: Bool) async {
        reload()
        let calendar = calendar
        update { state in
            state.applyFocusFilter(
                lockIDs: lockIDs,
                minimumUrgency: minimumUrgency,
                quietHours: quietHours,
                now: .now,
                calendar: calendar
            )
        }
        await waitForSync()
    }

    // MARK: - Places

    func savePlace(_ place: SavedPlace) {
        update { $0.savePlace(place) }
    }

    func deletePlace(_ id: UUID) {
        update { $0.deletePlace(id) }
    }

    func linkPlace(_ ref: PlaceRef, to placeID: UUID?) {
        update { $0.linkPlace(ref, to: placeID) }
    }

    /// Asks for location access: "While Using" first, then "Always" once that's granted.
    func requestLocation() {
        guard let placeMonitor else { return }
        if locationStatus == .notDetermined {
            placeMonitor.requestWhenInUse()
        } else if locationStatus == .authorizedWhenInUse {
            placeMonitor.requestAlways()
        }
    }

    // MARK: - Celebrations

    /// Picks the reward for a nag finished or a lock unlocked from the app's own UI, and returns it so
    /// the view can play the animation where it happened. Widget, Siri and notification completions
    /// don't celebrate.
    @discardableResult
    func celebrate(reduceMotion: Bool) -> Celebration {
        let celebration = Celebration.make(
            index: celebrationCount,
            seed: celebrationSeed,
            haptics: state.settings.haptics,
            reduceMotion: reduceMotion
        )
        celebrationCount += 1
        self.celebration = celebration
        return celebration
    }

    // MARK: - Settings

    func updateSettings(_ change: (inout AppSettings) -> Void) {
        update { change(&$0.settings) }
    }

    func finishOnboarding() {
        updateSettings { $0.hasOnboarded = true }
    }

    // MARK: - Permissions

    func refreshPermissions() async {
        guard !isolated else { return }
        notificationStatus = await NotificationSync.authorizationStatus()
        screenTimeStatus = AuthorizationCenter.shared.authorizationStatus
        let approved = screenTimeStatus == .approved
        if state.settings.screenTimeApproved != approved {
            updateSettings { $0.screenTimeApproved = approved }
        }
    }

    func requestNotifications() async {
        _ = await NotificationSync.requestAuthorization()
        await refreshPermissions()
        sync()
    }

    /// Asks for Screen Time access. Returns an error message if it wasn't granted.
    func requestScreenTime() async -> String? {
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
        } catch {
            await refreshPermissions()
            return error.localizedDescription
        }
        await refreshPermissions()
        return nil
    }
}
