import CoreLocation
import Foundation
import NagKit
import Observation
import ServiceManagement
@preconcurrency import UserNotifications

struct PresentedID: Identifiable, Hashable {
    let id: UUID
}

/// A nag from a `nag://add` link, waiting in the editor for the user to save it.
struct IncomingDraft: Identifiable {
    let id = UUID()
    let draft: NagDraft
}

/// The Mac app's source of truth. Same shape as the iPhone's AppModel, plus a tick that does what
/// DeviceActivity does on iOS: run schedules, expire timed unlocks, and auto-lock while nags are due.
@MainActor
@Observable
final class MacModel {
    enum Section: Hashable {
        case nags
        case lists
        case locks
        case review
        case settings
    }

    let store: SharedStore
    private(set) var state: NagState
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var launchAtLogin = false
    /// When the last tick ran. Views that only need to refresh at tick rate, like the menu bar label, read it.
    private(set) var lastTick = Date.now
    var section: Section = .nags
    /// The list open in the Lists section, if any.
    var listPath: [UUID] = []
    /// The tag the Lists section and the menu bar are filtered by. `nil` shows every list.
    var listTagFilter: UUID?
    var unlockRequest: PresentedID?
    /// A nag from a link, shown in the editor.
    var incoming: IncomingDraft?
    /// On-device Apple Intelligence help.
    let assistant: any NagAssisting = NagAssistant.make()
    /// Changes when completion history from another device arrives, so an open weekly review reloads.
    private(set) var historyRevision = 0

    var calendar: Calendar { .current }

    /// Called after every state change and tick, to re-apply blocking and panels.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var openMainWindow: (() -> Void)?

    @ObservationIgnored private var changeObservation: SharedStore.ChangeObservation?
    @ObservationIgnored private var cloudSync: CloudTaskSync?
    @ObservationIgnored private var quietHoursSync: QuietHoursSync?
    @ObservationIgnored private var historySync: CloudHistorySync?
    @ObservationIgnored private var heartbeatSync: DeviceHeartbeatSync?
    @ObservationIgnored private let presence = MacPresence()
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var notificationTask: Task<Void, Never>?
    @ObservationIgnored private var lastNotificationSync = Date.distantPast
    @ObservationIgnored private(set) var placeMonitor: PlaceMonitor?
    /// Location access, mirrored from `placeMonitor` so views update when it changes.
    private(set) var locationStatus: CLAuthorizationStatus = .notDetermined

    static let tickInterval: Duration = .seconds(15)

    /// Stays off iCloud, notifications and launch at login, for UI and snapshot tests. See `MacUITesting`.
    let isolated: Bool

    init(store: SharedStore, isolated: Bool = false) {
        self.store = store
        self.isolated = isolated
        self.state = store.load()
        self.launchAtLogin = !isolated && SMAppService.mainApp.status == .enabled
    }

    func start() {
        changeObservation = store.observeChanges { [weak self] in
            Task { @MainActor in self?.storeChanged() }
        }
        startTicking()
        guard !isolated else { return }
        let cloud = CloudTaskSync(store: store) { [weak self] in
            Task { @MainActor in
                self?.reload()
                self?.syncNotifications()
            }
        }
        cloudSync = cloud
        cloud.start()
        let quietHours = QuietHoursSync(store: store) { [weak self] in
            Task { @MainActor in
                self?.reload()
                self?.syncNotifications()
            }
        }
        quietHoursSync = quietHours
        quietHours.start()
        let history = CloudHistorySync(store: store) { [weak self] in
            Task { @MainActor in self?.historyRevision += 1 }
        }
        historySync = history
        history.start()
        // The Mac only publishes. Its own nagging never depends on the iPhone's heartbeat.
        let heartbeat = DeviceHeartbeatSync(platform: .mac, store: store) {}
        heartbeatSync = heartbeat
        heartbeat.start()
        presence.onChange = { [weak self] in self?.publishPresence() }
        presence.start()
        startPlaceMonitor()
        Task { await refreshPermissions() }
    }

    private func startTicking() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: Self.tickInterval)
            }
        }
    }

    /// The Mac only watches places while Nag is running, which it usually is, in the menu bar.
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

    private func placeEventArrived(started: [UUID]) {
        reload()
        cloudSync?.reconcile()
        tick()
        syncNotifications()
        Task {
            await waitForNotificationSync()
            for id in started {
                guard let task = state.task(id), let trigger = task.placeTrigger else { continue }
                await NotificationSync.nagNow(task, placeName: state.placeName(trigger.place))
            }
        }
    }

    /// Brings locks up to date, then re-enforces. Notifications are re-planned at least once a minute
    /// so escalation and quiet hours stay current.
    func tick(now: Date = .now) {
        var autoUnlocked: [LockProfile] = []
        let updated = store.update { state in
            autoUnlocked = LockMaintenance.run(&state, now: now, calendar: calendar)
            return state
        }
        let changed = updated != state
        if changed { state = updated }
        lastTick = now
        onChange?()

        for profile in autoUnlocked where !isolated {
            Task {
                await NotificationSync.alert(title: "\(profile.name) unlocked", body: Self.unlockedMessage(for: profile), profileID: profile.id)
            }
        }
        if changed || now.timeIntervalSince(lastNotificationSync) >= 60 {
            syncNotifications()
        }
        publishPresence(now: now)
    }

    /// Tells the iPhone whether this Mac is carrying the nag. Rate limited by `DeviceHeartbeatSync`.
    func publishPresence(now: Date = .now) {
        let canNag = NagPanelController.isEnabled
            || notificationStatus == .authorized
            || notificationStatus == .provisional
        let activity = DeviceHandoff.macActivity(
            secondsSinceInput: presence.secondsSinceInput,
            screenLocked: presence.screenLocked,
            asleep: presence.asleep,
            canNag: canNag,
            enabled: state.settings.deviceHandoff
        )
        heartbeatSync?.publish(activity, now: now)
    }

    func reload() {
        state = store.load()
        onChange?()
    }

    /// The store changed. Nag's own changes are already in `state`; anything else came from outside, such
    /// as the `--mcp` server or the HTTP MCP server, so it gets the same follow-up as a change made here.
    /// Any write can log a completion, wherever it came from, so the history is published first.
    private func storeChanged() {
        historySync?.reconcile()
        let latest = store.load()
        guard latest != state else { return }
        let nagsChanged = latest.tasks != state.tasks
            || latest.lists != state.lists
            || latest.tags != state.tags
            || latest.settings.focusFilter != state.settings.focusFilter
        state = latest
        onChange?()
        if nagsChanged {
            cloudSync?.reconcile()
            syncNotifications()
        }
    }

    func update(_ change: (inout NagState) -> Void) {
        let previousQuietHours = state.settings.syncedQuietHours
        state = store.update { state in
            change(&state)
            return state
        }
        cloudSync?.reconcile()
        if state.settings.syncedQuietHours != previousQuietHours {
            quietHoursSync?.reconcile()
        }
        tick()
        syncNotifications()
    }

    /// Re-plans notifications, after any earlier sync finishes so they never overlap.
    func syncNotifications() {
        lastNotificationSync = .now
        placeMonitor?.refresh(state: state)
        guard !isolated else { return }
        let previous = notificationTask
        let store = store
        let calendar = calendar
        notificationTask = Task {
            await previous?.value
            let state = store.load()
            let now = Date()
            let planner = NagPlanner(allowRepeating: !state.settings.quietHours.isActive, calendar: calendar)
            let plan = planner.plan(
                tasks: state.tasks,
                quietHours: state.settings.quietHours,
                focusFilter: state.settings.focusFilter,
                tone: state.settings.nagTone,
                wording: state.wording,
                lists: state.lists,
                now: now
            )
            await NotificationSync.apply(plan, tasks: state.activeTasks, now: now)
        }
    }

    func waitForNotificationSync() async {
        await notificationTask?.value
    }

    static func unlockedMessage(for profile: LockProfile) -> String {
        if let until = profile.unlockedUntil {
            return "Nice work. Your apps are open until \(until.formatted(date: .omitted, time: .shortened))."
        }
        return "Nice work. Everything's done, so your apps are open."
    }

    // MARK: - Navigation

    func showUnlock(_ profileID: UUID) {
        section = .locks
        unlockRequest = PresentedID(id: profileID)
        openMainWindow?()
    }

    func show(_ section: Section) {
        self.section = section
        openMainWindow?()
    }

    // MARK: - Nags

    func dueCount(at now: Date) -> Int {
        state.dueCount(at: now, calendar: calendar)
    }

    /// Keys live on the iPhone, so nags that need a scan can only be finished there.
    func needsPhoneScan(_ task: NagTask) -> Bool {
        task.proof.keyID != nil
    }

    /// Saves the nag and its list link. Another nag on the same list is unlinked.
    func saveTask(_ task: NagTask) {
        update { state in
            let saved = state.save(task, now: .now)
            let listID = saved.listID.flatMap { state.list($0)?.id }
            state.link(taskID: saved.id, toList: listID, at: .now)
        }
        refreshWordingIfNeeded(task.id)
    }

    // MARK: - Apple Intelligence

    /// Apple Intelligence help is switched on in Settings and the on-device model is ready.
    var assistantEnabled: Bool {
        state.settings.useAppleIntelligence && assistant.isAvailable
    }

    /// Writes fresh notification lines for a nag in its tone, in the background, when it has none for
    /// its current title and tone. Kept on this Mac only.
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

    /// Reads typed text like "dentist thu 3pm" and opens the editor on it. Nothing is saved until the
    /// user does. Falls back to the text as the title when the model can't read it.
    func quickAddWithAssistant(_ text: String) async {
        let fields = await assistant.quickAdd(text)
        let request = QuickAddFields.request(for: text, fields: fields, now: .now, calendar: calendar)
        guard let draft = try? draft(for: request) else { return }
        incoming = IncomingDraft(draft: draft)
        show(.nags)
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

    /// Opens the editor on what a `nag://add` link describes. Returns an error message for a bad link.
    func openLink(_ url: URL) -> String? {
        do {
            let request = try NagRequest(url: url, now: .now, calendar: calendar)
            incoming = IncomingDraft(draft: try draft(for: request))
            show(.nags)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func quickAdd(_ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        saveTask(NagTask(title: title))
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

    func complete(_ id: UUID) {
        guard let task = state.task(id), !needsPhoneScan(task) else { return }
        mutateTask(id) { $0.complete(at: .now, calendar: calendar) }
    }

    /// Marks a routine's current step done. The last step completes the nag, unless it needs a key scan
    /// on the iPhone, in which case it waits there with every step done.
    func completeStep(_ id: UUID) {
        guard let task = state.task(id), task.hasSteps else { return }
        let needsScan = needsPhoneScan(task)
        let calendar = calendar
        mutateTask(id) { task in
            let now = Date.now
            if task.completeCurrentStep(at: now, calendar: calendar), !needsScan {
                task.complete(at: now, calendar: calendar)
            }
        }
    }

    func snooze(_ id: UUID) {
        mutateTask(id) { _ = $0.snooze(at: .now) }
    }

    func snooze(_ id: UUID, minutes: Int) {
        mutateTask(id) { _ = $0.snooze(at: .now, minutes: minutes) }
    }

    func start(_ id: UUID) {
        mutateTask(id) { $0.start(at: .now) }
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

    func completeFromNotification(_ id: UUID) async {
        reload()
        complete(id)
        await waitForNotificationSync()
        if let task = state.task(id), task.canUndoCompletion(at: .now) {
            await NotificationSync.undoFollowUp(task: task)
        }
    }

    func undoFromNotification(_ id: UUID) async {
        undo(id)
        await waitForNotificationSync()
    }

    func snoozeFromNotification(_ id: UUID) async {
        reload()
        snooze(id)
        await waitForNotificationSync()
    }

    func snoozeFromNotification(_ id: UUID, minutes: Int) async {
        reload()
        snooze(id, minutes: minutes)
        await waitForNotificationSync()
    }

    func startFromNotification(_ id: UUID) async {
        reload()
        start(id)
        await waitForNotificationSync()
    }

    /// Ticks off the next task on the nag's list, from the notification's action.
    func tickNextFromNotification(_ taskID: UUID) async {
        // Fails quietly when the list is gone or already done; the re-plan below tidies up.
        _ = try? NagActions.tickNextItem(taskID: taskID, store: store)
        reload()
        cloudSync?.reconcile()
        tick()
        syncNotifications()
        await waitForNotificationSync()
    }

    /// What got done, on this Mac and others through iCloud, for the weekly review. Read on demand: it
    /// isn't part of `state`.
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

    private func mutateTask(_ id: UUID, _ change: (inout NagTask) -> Void) {
        update { state in
            guard let index = state.tasks.firstIndex(where: { $0.id == id }) else { return }
            change(&state.tasks[index])
        }
    }

    // MARK: - Lists

    /// Lists matching the tag filter, by title.
    var filteredLists: [TaskList] {
        let tag = listTagFilter.flatMap { id in state.tags.contains { $0.id == id } ? id : nil }
        return state.lists(taggedWith: tag)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func openList(_ id: UUID) {
        guard state.list(id) != nil else { return show(.lists) }
        listPath = [id]
        show(.lists)
    }

    /// Creates or updates a list's own settings, and its reminder. Items are left alone, so ticks made
    /// elsewhere while the editor was open aren't lost. `reminder == nil` unlinks the list's nag.
    func saveList(
        id: UUID,
        title: String,
        tagIDs: [UUID],
        stopNagWhenDone: Bool,
        newTags: [ListTag],
        reminder: NagTask?
    ) {
        let now = Date.now
        let calendar = calendar
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        update { state in
            for tag in newTags { state.upsertTag(tag) }
            var list = state.list(id) ?? TaskList(id: id, title: title, now: now)
            if list.title != title || list.stopNagWhenDone != stopNagWhenDone {
                list.title = title
                list.stopNagWhenDone = stopNagWhenDone
                list.updatedAt = now
            }
            list.setTags(tagIDs.filter { tagID in state.tags.contains { $0.id == tagID } }, now: now)
            state.upsertList(list)
            if var nag = reminder {
                nag.moveStartOffWeekendIfWeekdays(calendar: calendar)
                let previous = state.task(nag.id)
                nag.alignStartToSchedule(previous: previous, now: now, calendar: calendar)
                nag.adoptLiveState(from: previous)
                let saved = state.save(nag, now: now)
                state.link(taskID: saved.id, toList: id, at: now)
            } else {
                state.unlinkList(id, at: now)
            }
        }
    }

    func deleteList(_ id: UUID) {
        listPath.removeAll { $0 == id }
        update { $0.deleteList(id, at: .now) }
    }

    func addItem(_ title: String, toList id: UUID) {
        mutateList(id) { _ = $0.addItem(title, now: .now) }
    }

    func setItem(_ itemID: UUID, inList listID: UUID, done: Bool) {
        update { $0.setItem(itemID, inList: listID, done: done, at: .now) }
    }

    func renameItem(_ itemID: UUID, inList listID: UUID, to title: String) {
        mutateList(listID) { $0.renameItem(itemID, to: title, now: .now) }
    }

    func deleteItem(_ itemID: UUID, inList listID: UUID) {
        mutateList(listID) { $0.deleteItem(itemID, now: .now) }
    }

    func moveOpenItems(inList listID: UUID, from source: IndexSet, to destination: Int) {
        mutateList(listID) { $0.moveOpenItems(fromOffsets: source, toOffset: destination, now: .now) }
    }

    func saveTag(_ tag: ListTag) {
        var tag = tag
        tag.name = tag.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.name.isEmpty, state.tags.first(where: { $0.id == tag.id }) != tag else { return }
        tag.updatedAt = .now
        update { $0.upsertTag(tag) }
    }

    func deleteTag(_ id: UUID) {
        if listTagFilter == id { listTagFilter = nil }
        update { $0.deleteTag(id, at: .now) }
    }

    private func mutateList(_ id: UUID, _ change: (inout TaskList) -> Void) {
        update { state in
            guard let index = state.lists.firstIndex(where: { $0.id == id }) else { return }
            change(&state.lists[index])
        }
    }

    // MARK: - Locks

    var strictEngagedLock: LockProfile? {
        state.profiles.first { $0.isEngaged && $0.strict }
    }

    func profile(_ id: UUID) -> LockProfile? {
        state.profile(id)
    }

    func evaluate(_ profile: LockProfile, now: Date) -> [RequirementStatus] {
        UnlockEvaluator.evaluate(profile, state: state, steps: nil, now: now, calendar: calendar)
    }

    /// Saves a lock's settings without changing whether it's locked.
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
        guard state.profile(id)?.isEngaged == false else { return }
        update { $0.deleteProfile(id, at: .now) }
    }

    func lockNow(_ id: UUID) {
        mutateProfile(id) { $0.lock(at: .now) }
    }

    func startWaitTimer(_ id: UUID) {
        mutateProfile(id) { $0.requestUnlock(at: .now) }
    }

    func recordProof(profileID: UUID, requirementID: UUID) {
        mutateProfile(profileID) { $0.recordProof(requirementID) }
    }

    @discardableResult
    func unlock(_ id: UUID) -> Bool {
        guard let profile = state.profile(id), profile.isLocked,
              UnlockEvaluator.allMet(profile, state: state, steps: nil, now: .now, calendar: calendar)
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

    // MARK: - Focus

    /// Applies the Focus filter macOS sent (or clears it when the Focus ends). The tick that follows
    /// re-applies blocking and the panel; notifications are re-planned before returning.
    func applyFocusFilter(lockIDs: Set<UUID>, minimumUrgency: FocusUrgency, quietHours: Bool) async {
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
        await waitForNotificationSync()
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

    func requestLocation() {
        placeMonitor?.requestWhenInUse()
    }

    // MARK: - Settings

    func updateSettings(_ change: (inout AppSettings) -> Void) {
        update { change(&$0.settings) }
    }

    var hasLaunchedBefore: Bool {
        UserDefaults.standard.bool(forKey: "hasLaunchedBefore")
    }

    func markLaunched() {
        UserDefaults.standard.set(true, forKey: "hasLaunchedBefore")
    }

    func refreshPermissions() async {
        guard !isolated else { return }
        notificationStatus = await NotificationSync.authorizationStatus()
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func requestNotifications() async {
        _ = await NotificationSync.requestAuthorization()
        await refreshPermissions()
        syncNotifications()
    }

    /// Returns an error message if the change didn't take.
    func setLaunchAtLogin(_ enabled: Bool) -> String? {
        defer { launchAtLogin = SMAppService.mainApp.status == .enabled }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
