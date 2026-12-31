import NagKit
import SwiftUI

struct MenuBarView: View {
    @Environment(MacModel.self) private var model
    @Environment(AppUpdater.self) private var updater
    @Environment(\.fixedNow) private var fixedNow
    @State private var quickTitle = ""
    @State private var readingQuickAdd = false
    @State private var undo: (taskID: UUID, deadline: Date)?
    @State private var mode = Mode.nags

    enum Mode: Hashable {
        case nags
        case lists
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            // The tick's date can be up to 15s old when a change re-renders the menu.
            content(now: fixedNow ?? max(context.date, .now))
        }
        .frame(width: 340)
    }

    private func content(now: Date) -> some View {
        let groups = MacNagGroups(state: model.state, now: now, calendar: model.calendar)
        return VStack(alignment: .leading, spacing: Space.m) {
            Picker("Show", selection: $mode) {
                Text("Nags").tag(Mode.nags)
                Text("Lists").tag(Mode.lists)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if mode == .lists {
                MenuListsView()
            } else {
                nagsContent(groups: groups, now: now)
            }

            if case .ready(let version) = updater.phase {
                HStack(spacing: Space.s) {
                    Label("Nag \(version) is ready", systemImage: "arrow.down.circle")
                    Spacer()
                    Button("Restart to update") { updater.restartToUpdate() }
                        .controlSize(.small)
                        .disabled(model.strictEngagedLock != nil)
                        .help(model.strictEngagedLock.map { "“\($0.name)” is in strict mode. Update once it's off." } ?? "Install the update and relaunch")
                }
            }

            Divider()
            HStack {
                Button("Open Nag") { model.show(mode == .lists ? .lists : .nags) }
                Spacer()
                Button("Settings…") { model.show(.settings) }
                Button("Quit") { NSApp.terminate(nil) }
                    .disabled(model.strictEngagedLock != nil)
                    .help(model.strictEngagedLock.map { "“\($0.name)” is in strict mode" } ?? "Quit Nag")
            }
        }
        .padding(Space.m)
        .animation(.snappy(duration: 0.38), value: undo?.deadline)
    }

    private func readQuickAdd() {
        let text = quickTitle
        readingQuickAdd = true
        Task {
            await model.quickAddWithAssistant(text)
            quickTitle = ""
            readingQuickAdd = false
        }
    }

    @ViewBuilder
    private func nagsContent(groups: MacNagGroups, now: Date) -> some View {
        HStack(spacing: Space.s) {
            TextField("Add a nag and press Return", text: $quickTitle)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    model.quickAdd(quickTitle)
                    quickTitle = ""
                }
            if model.assistantEnabled {
                if readingQuickAdd {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Read with Apple Intelligence", systemImage: "sparkles", action: readQuickAdd)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(quickTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Read the time and repeat from what you typed, like “dentist thu 3pm”, then check it in the editor (⌘Return)")
                }
            }
        }

        if groups.now.isEmpty {
            Label("Nothing due. Nice.", systemImage: "checkmark.seal")
                .foregroundStyle(.secondary)
        } else {
            Text("Due now").font(.headline)
            ForEach(groups.now) { task in
                MenuNagRow(task: task, now: now) { showUndo(for: task.id) }
            }
        }

        if let undo {
            HStack(spacing: Space.s) {
                Text("Marked done")
                Spacer()
                Button("Undo") {
                    model.undo(undo.taskID)
                    self.undo = nil
                }
                Button("Dismiss", systemImage: "xmark") { self.undo = nil }
                    .labelStyle(.iconOnly)
            }
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.s)
            .background(.regularMaterial, in: Capsule())
            .transition(.opacity.combined(with: .move(edge: .top)))
        }

        if !groups.later.isEmpty {
            Text("Coming up").font(.headline)
            ForEach(groups.later.prefix(3)) { task in
                HStack(spacing: Space.s) {
                    Text(task.title).lineLimit(1)
                    Spacer()
                    Group {
                        if task.isAwaitingPlace, let trigger = task.placeTrigger {
                            Text(trigger.event.shortLabel(model.state.placeName(trigger.place)))
                        } else {
                            Text(task.startAt.relative(to: now))
                        }
                    }
                    .foregroundStyle(.secondary)
                    .font(.caption)
                }
            }
        }

        if !model.state.profiles.isEmpty {
            Divider()
            Text("Locks").font(.headline)
            ForEach(model.state.profiles) { profile in
                HStack(spacing: Space.s) {
                    Image(systemName: profile.symbol)
                        .foregroundStyle(profile.isShielding(at: now) ? .orange : .secondary)
                        .frame(width: Metrics.iconColumnCompact)
                    Text(profile.name).lineLimit(1)
                    Spacer()
                    StatusPill(profile: profile, now: now)
                    switch profile.status {
                    case .off:
                        Button("Lock") { model.lockNow(profile.id) }
                            .disabled(profile.blockedApps.isEmpty)
                    case .locked:
                        Button("Unlock…") { model.showUnlock(profile.id) }
                    case .unlocked:
                        Button("Relock") { model.relockNow(profile.id) }
                    }
                }
                .controlSize(.small)
            }
        }
    }
    private func showUndo(for taskID: UUID) {
        let deadline = Date.now.addingTimeInterval(NagUndo.toastDuration)
        undo = (taskID, deadline)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(NagUndo.toastDuration))
            guard undo?.deadline == deadline else { return }
            undo = nil
        }
    }
}

private struct MenuNagRow: View {
    let task: NagTask
    let now: Date
    let onComplete: () -> Void
    @Environment(MacModel.self) private var model

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(task.title).fontWeight(.medium).lineLimit(2)
                Text(status + (model.state.linkedList(for: task).map { " · ☑️ \($0.doneCount)/\($0.totalCount)" } ?? ""))
                    .font(.caption)
                    .foregroundStyle(task.isSnoozed(at: now) ? Color.indigo : task.isStarted(at: now) ? Color.blue : Color.orange)
            }
            Spacer()
            if model.needsPhoneScan(task) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .help("Scan on iPhone to finish")
            } else {
                Button("Done") {
                    model.complete(task.id)
                    onComplete()
                }
            }
            if task.canSnooze(at: now) {
                Menu {
                    ForEach(SnoozeOption.allCases, id: \.self) { option in
                        Button(option.label) { model.snooze(task.id, minutes: option.minutes) }
                    }
                } label: {
                    Label("Snooze", systemImage: "zzz")
                        .labelStyle(.iconOnly)
                }
                .help("Choose a snooze length")
            }
            if !task.isStarted(at: now) {
                Button("Started") { model.start(task.id) }
            }
        }
        .controlSize(.small)
    }

    private var status: String {
        let step = task.currentStep.flatMap { step in task.stepLabel.map { "\($0): \(step.title) · " } } ?? ""
        return step + baseStatus
    }

    private var baseStatus: String {
        if task.isSnoozed(at: now) {
            return "Snoozed until \(task.snoozedUntil?.formatted(date: .omitted, time: .shortened) ?? "")"
        }
        if task.isStarted(at: now), let startedAt = task.startedAt {
            let checkingIn = task.isWorking(at: now) ? "" : " · checking in"
            return "Started \(NagFormat.duration(now.timeIntervalSince(startedAt))) ago\(checkingIn)"
        }
        return "Overdue \(NagFormat.duration(now.timeIntervalSince(task.startAt)))"
    }
}

/// The menu bar's Lists tab: tag chips, lists with progress, and each list's open tasks to tick off.
private struct MenuListsView: View {
    @Environment(MacModel.self) private var model
    @State private var expanded: Set<UUID> = []
    @State private var newItems: [UUID: String] = [:]

    var body: some View {
        if !model.state.tags.isEmpty {
            TagFilterChips()
        }
        let lists = model.filteredLists
        if lists.isEmpty {
            Label(model.state.lists.isEmpty ? "No lists yet" : "No lists with this tag", systemImage: "checklist")
                .foregroundStyle(.secondary)
            if model.state.lists.isEmpty {
                Button("New list…") { model.show(.lists) }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(lists) { list in
                        row(list)
                    }
                }
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func row(_ list: TaskList) -> some View {
        let isExpanded = expanded.contains(list.id)
        Button {
            if isExpanded { expanded.remove(list.id) } else { expanded.insert(list.id) }
        } label: {
            HStack(spacing: Space.s) {
                Text(list.title).fontWeight(.medium).lineLimit(1)
                Spacer()
                Text("\(list.doneCount)/\(list.totalCount)")
                    .monospacedDigit()
                    .foregroundStyle(list.isComplete ? .green : .secondary)
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(list.title), \(list.doneCount) of \(list.totalCount) done")
        ProgressView(value: list.fractionDone)
            .tint(list.isComplete ? .green : .orange)
            .controlSize(.small)
        if isExpanded {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(list.openItems) { item in
                    Button {
                        model.setItem(item.id, inList: list.id, done: true)
                    } label: {
                        Label(item.title, systemImage: "circle")
                            .lineLimit(2)
                    }
                    .buttonStyle(.plain)
                    .help("Tick off")
                }
                if list.openItems.isEmpty {
                    Text(list.items.isEmpty ? "Nothing on this list yet." : "All done.")
                        .foregroundStyle(.secondary)
                }
                TextField("Quick add task", text: Binding(
                    get: { newItems[list.id, default: ""] },
                    set: { newItems[list.id] = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    model.addItem(newItems[list.id, default: ""], toList: list.id)
                    newItems[list.id] = ""
                }
                Button("Open list") { model.openList(list.id) }
                    .buttonStyle(.link)
            }
            .padding(.leading, Space.m)
        }
    }
}

/// Splits nags into due now, coming up within 24 hours, future, and done today.
struct MacNagGroups {
    var now: [NagTask] = []
    var later: [NagTask] = []
    var future: [NagTask] = []
    var done: [NagTask] = []
    var archived: [NagTask] = []

    /// Nags quiet because their list is done, or waiting for their next time window, count as coming up.
    init(state: NagState, now date: Date, calendar: Calendar) {
        for task in state.tasks {
            if task.isArchived {
                archived.append(task)
            } else if state.isDue(task, at: date, calendar: calendar) {
                now.append(task)
            } else if task.isOutstanding(at: date) {
                later.append(task)
            } else if task.isFinished || task.lastCompletedAt.map({ calendar.isDate($0, inSameDayAs: date) }) == true {
                done.append(task)
            } else if task.isFuture(at: date) {
                future.append(task)
            } else {
                later.append(task)
            }
        }
        now.sort { $0.startAt < $1.startAt }
        later.sort { $0.startAt < $1.startAt }
        future.sort { $0.startAt < $1.startAt }
        done.sort { ($0.lastCompletedAt ?? .distantPast) > ($1.lastCompletedAt ?? .distantPast) }
    }
}
