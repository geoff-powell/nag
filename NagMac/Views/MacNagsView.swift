import NagKit
import SwiftUI

struct MacNagsView: View {
    @Environment(MacModel.self) private var model
    @State private var editing: MacTaskEditorItem?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            // The tick's date can be up to 30s old when a change re-renders the list.
            let now = max(context.date, .now)
            let groups = MacNagGroups(state: model.state, now: now, calendar: model.calendar)
            List {
                section("Now", groups.now, now: now)
                section("Coming up", groups.later, now: now)
                section("Future", groups.future, now: now)
                section("Done", groups.done, now: now)
                section("Archived", groups.archived, now: now)
            }
            .overlay {
                if model.state.tasks.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing to nag about", systemImage: "checkmark.seal")
                    } description: {
                        Text("Add the things you keep forgetting. Nag keeps at you until they're done, here and on your iPhone.")
                    } actions: {
                        Button("New nag") { editing = .new }
                    }
                    .transition(.opacity)
                }
            }
            // Rows slide between sections however they change: here, the menu bar, a notification or the iPhone.
            .animation(.snappy(duration: 0.32), value: [groups.now, groups.later, groups.future, groups.done, groups.archived].map { section in
                section.map { "\($0.id)|\($0.isSnoozed(at: now))|\($0.isStarted(at: now))|\($0.isFinished)" }
            })
        }
        .navigationTitle("Nags")
        .toolbar {
            ToolbarItem {
                Button("Clear done", systemImage: "checkmark.circle.badge.xmark") { model.clearFinished() }
                    .disabled(!model.state.tasks.contains { $0.isFinished && !$0.isArchived })
            }
            ToolbarItem {
                Button("New nag", systemImage: "plus") { editing = .new }
                    .keyboardShortcut("n")
            }
        }
        .sheet(item: $editing) { item in
            MacTaskEditor(task: item.task)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ tasks: [NagTask], now: Date) -> some View {
        if !tasks.isEmpty {
            Section(title) {
                ForEach(tasks) { task in
                    MacNagRow(task: task, now: now) { editing = .edit(task) }
                }
            }
        }
    }
}

enum MacTaskEditorItem: Identifiable {
    case new
    case edit(NagTask)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let task): task.id.uuidString
        }
    }

    var task: NagTask? {
        if case .edit(let task) = self { return task }
        return nil
    }
}

private struct MacNagRow: View {
    let task: NagTask
    let now: Date
    let onEdit: () -> Void
    @Environment(MacModel.self) private var model

    var body: some View {
        HStack(spacing: Space.m) {
            Button {
                if task.isFinished { model.reopen(task.id) } else { model.complete(task.id) }
            } label: {
                Image(systemName: checkSymbol)
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .foregroundStyle(checkColor)
            }
            .buttonStyle(.plain)
            .disabled(task.isArchived || (!task.isFinished && (model.needsPhoneScan(task) || !task.canComplete(at: now, calendar: model.calendar))))

            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(task.title)
                    .fontWeight(task.isOutstanding(at: now) ? .semibold : .regular)
                    .strikethrough(task.isFinished)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(task.isOutstanding(at: now) && !task.isSnoozed(at: now) ? Color.orange : Color.secondary)
                if let stepLabel = task.stepLabel, task.canComplete(at: now, calendar: model.calendar) {
                    Label(task.currentStep.map { "\(stepLabel) · \($0.title)" } ?? stepLabel, systemImage: "list.number")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if task.hasSteps, task.currentStep != nil, task.canComplete(at: now, calendar: model.calendar) {
                Button("Next step") { model.completeStep(task.id) }
                    .controlSize(.small)
                    .help(task.remainingSteps.count > 1 ? "Mark this step done" : "Mark the last step done")
            }
            if model.needsPhoneScan(task) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .foregroundStyle(.secondary)
                    .help("Needs a key scan on iPhone to finish")
            }
            if task.isRepeating {
                Image(systemName: "repeat").foregroundStyle(.secondary).help(task.repeatLabel)
            }
            if task.hasSteps {
                Image(systemName: "list.number").foregroundStyle(.secondary)
                    .help("\(task.steps.count) step\(task.steps.count == 1 ? "" : "s")")
            }
            if let source = task.source {
                Image(systemName: "arrow.down.app").foregroundStyle(.secondary).help("From \(source)")
            }
            if task.canSnooze(at: now) {
                Menu("Snooze") {
                    ForEach(SnoozeOption.allCases, id: \.self) { option in
                        Button(option.label) { model.snooze(task.id, minutes: option.minutes) }
                    }
                }
                .controlSize(.small)
            }
            if task.isOutstanding(at: now), !task.isStarted(at: now) {
                Button("Started") { model.start(task.id) }
                    .controlSize(.small)
            }
            Button(task.isArchived ? "Restore" : "Archive",
                   systemImage: task.isArchived ? "arrow.uturn.backward" : "archivebox") {
                model.setTaskArchived(task.id, archived: !task.isArchived)
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .disabled(!task.isArchived && !model.canDeleteTask(task.id))
            .help(task.isArchived ? "Restore nag" : "Archive nag")
        }
        .padding(.vertical, Space.xs)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onEdit)
        .contextMenu {
            Button("Edit…", action: onEdit)
            if let link = task.link {
                Link("Open original", destination: link)
            }
            Button("Duplicate") { model.duplicateTask(task.id) }
            if task.isOutstanding(at: now), !task.isStarted(at: now) {
                Button("Started") { model.start(task.id) }
            }
            if task.canSnooze(at: now) {
                Menu("Snooze") {
                    ForEach(SnoozeOption.allCases, id: \.self) { option in
                        Button(option.label) { model.snooze(task.id, minutes: option.minutes) }
                    }
                }
            }
            Divider()
            Button("Delete", role: .destructive) { model.deleteTask(task.id) }
                .disabled(!model.canDeleteTask(task.id))
        }
    }

    private var checkMark: NagCheckMark {
        task.checkMark(at: now, calendar: model.calendar)
    }

    private var checkSymbol: String {
        switch checkMark {
        case .archived: "archivebox"
        case .finished: "checkmark.circle.fill"
        case .doneTodayNextWindow: "arrow.clockwise.circle.fill"
        case .open: "circle"
        }
    }

    private var checkColor: Color {
        switch checkMark {
        case .archived: .secondary
        case .finished: .green
        case .doneTodayNextWindow: .yellow
        case .open: task.isOutstanding(at: now) ? .orange : .secondary
        }
    }

    private var status: String {
        let progress = model.state.linkedList(for: task).map { " · ☑️ \($0.doneCount)/\($0.totalCount)" } ?? ""
        return baseStatus + progress
    }

    private var baseStatus: String {
        if task.isArchived { return "Archived" }
        if task.isFinished, let at = task.completedAt { return "Done \(at.formatted(.relative(presentation: .named)))" }
        if task.isSnoozed(at: now), let until = task.snoozedUntil {
            return "Snoozed until \(until.formatted(date: .omitted, time: .shortened))"
        }
        if task.isStarted(at: now), let startedAt = task.startedAt {
            let checkingIn = task.isWorking(at: now) ? "" : " · checking in"
            return "Started \(NagFormat.duration(now.timeIntervalSince(startedAt))) ago\(checkingIn)"
        }
        if task.isOutstanding(at: now) {
            let overdue = now.timeIntervalSince(task.startAt)
            let left = task.snoozesLeft.map { " · \($0) snooze\($0 == 1 ? "" : "s") left" } ?? ""
            return (overdue < 60 ? "Due now" : "Overdue \(NagFormat.duration(overdue))") + left
        }
        if task.isAwaitingPlace, let trigger = task.placeTrigger {
            let place = model.state.placeName(trigger.place)
            return task.lastCompletedAt == nil ? trigger.event.label(place) : "Done · again \(trigger.event.label(place).lowercased())"
        }
        if task.wasCompleted(on: now, calendar: model.calendar) {
            return "Done today · next \(task.startAt.formatted(.relative(presentation: .named)))"
        }
        return "Starts \(task.startAt.formatted(.relative(presentation: .named)))"
    }
}

struct MacTaskEditor: View {
    @Environment(MacModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let isNew: Bool
    private let original: NagTask?
    @State private var task: NagTask
    @State private var startNow: Bool
    @State private var showMore = false
    @State private var useWindow: Bool
    @State private var window: NagWindow
    @State private var atPlace: Bool
    @State private var suggesting: Suggestion?

    /// Apple Intelligence help in progress.
    private enum Suggestion {
        case firstStep
        case steps
    }

    init(task: NagTask?) {
        self.init(task: task ?? NagTask(title: ""), original: task, startNow: task == nil)
    }

    /// Reviews a nag from a link before saving it.
    init(draft: NagDraft) {
        self.init(task: draft.task, original: draft.original, startNow: false)
    }

    private init(task: NagTask, original: NagTask?, startNow: Bool) {
        isNew = original == nil
        self.original = original
        _useWindow = State(initialValue: task.activeWindow != nil)
        _window = State(initialValue: task.window ?? NagWindow(weekdays: task.times.first?.weekdays ?? [2, 3, 4, 5, 6]))
        // The window lives in `window` while editing and goes back on the nag when it's saved.
        var task = task
        task.window = nil
        _task = State(initialValue: task)
        _startNow = State(initialValue: startNow)
        _atPlace = State(initialValue: task.placeTrigger != nil)
    }

    private var scheduleIsValid: Bool {
        isCustom && useWindow ? window.isValid : task.hasValidSchedule
    }

    private var isCustom: Bool { task.repeatRule == .custom }
    private var selectedPreset: NagPreset? { NagPreset.matching(task, keys: model.state.keys) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("What needs doing?", text: $task.title)
                    TextField("Notes, or the first tiny step", text: $task.notes, axis: .vertical)
                        .lineLimit(1...4)
                    if model.assistantEnabled {
                        suggestButton("Suggest a first step", for: .firstStep, action: suggestFirstStep)
                    }
                }
                if task.source != nil || task.link != nil {
                    Section {
                        if let source = task.source {
                            LabeledContent("From", value: source)
                        }
                        if let link = task.link {
                            Link("Open original", destination: link)
                        }
                    }
                }
                stepsSection
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(NagPreset.all) { preset in
                            MacPresetCard(preset: preset, isSelected: preset == selectedPreset) {
                                preset.apply(to: &task, keys: model.state.keys, now: .now, calendar: model.calendar)
                            }
                        }
                    }
                    // Cards fill the row's height, so they line up whatever their summary length.
                    .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("Start from")
                } footer: {
                    if selectedPreset == nil {
                        Text("Custom settings. Click a preset to start over.")
                            .foregroundStyle(.secondary)
                    }
                }
                if !model.state.places.isEmpty || task.placeTrigger != nil {
                    Picker("Start", selection: placeModeBinding) {
                        Text("At a time").tag(false)
                        Text("At a place").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                if atPlace {
                    placeSection
                } else {
                    whenSection
                }
                if isCustom && !atPlace {
                    timesSection
                }
                listSection
                Section {
                    Picker("Nag every", selection: $task.style.intervalMinutes) {
                        ForEach(NagStyleChoices.minutes(NagStyleChoices.intervals, including: task.style.intervalMinutes), id: \.self) {
                            Text(NagFormat.minutes($0)).tag($0)
                        }
                    }
                    Picker("Escalation", selection: $task.style.escalation) {
                        ForEach(Escalation.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Snoozes allowed", selection: $task.style.maxSnoozes) {
                        ForEach(NagStyleChoices.snoozeLimits(including: task.style.maxSnoozes), id: \.self) {
                            Text(NagStyleChoices.snoozeLimitLabel($0)).tag($0)
                        }
                    }
                } header: {
                    Text("Nagging")
                } footer: {
                    Text("Snoozed nags still count as due for locks.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    DisclosureGroup("More options", isExpanded: $showMore) {
                        Picker("Snooze for", selection: $task.style.snoozeMinutes) {
                            ForEach(NagStyleChoices.minutes(NagStyleChoices.snoozeLengths, including: task.style.snoozeMinutes), id: \.self) {
                                Text(NagFormat.minutes($0)).tag($0)
                            }
                        }
                        Picker("Tone", selection: $task.style.tone) {
                            Text("Use the default").tag(NagTone?.none)
                            ForEach(NagTone.allCases, id: \.self) { Text($0.label).tag(NagTone?.some($0)) }
                        }
                        Picker("Working time", selection: $task.style.workMinutes) {
                            ForEach(NagStyleChoices.minutes(NagStyleChoices.workLengths, including: task.style.workMinutes), id: \.self) {
                                Text(NagFormat.minutes($0)).tag($0)
                            }
                        }
                        Toggle("Break through Focus", isOn: $task.style.breakThroughFocus)
                    }
                } footer: {
                    if showMore {
                        Text("Working time is how long Nag stays quiet after you click Started.")
                            .foregroundStyle(.secondary)
                    }
                }
                if model.needsPhoneScan(task) {
                    Section {
                        Label("Finishing this needs a key scan on your iPhone.", systemImage: "iphone.radiowaves.left.and.right")
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) {
                        model.deleteTask(task.id)
                        dismiss()
                    }
                    .disabled(!model.canDeleteTask(task.id))
                    .help(model.canDeleteTask(task.id) ? "" : "An active lock needs this nag done.")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if atPlace, task.placeTrigger != nil {
                        task.repeatRule = .never
                        // A new or changed trigger waits for the next visit. A nag that's already due keeps nagging.
                        if original?.placeTrigger != task.placeTrigger || original?.isAwaitingPlace != false {
                            task.waitForPlace()
                        }
                    } else if isNew && startNow && !isCustom {
                        task.startAt = .now
                    }
                    task.setWindow(isCustom && useWindow ? window : nil)
                    task.alignStartToSchedule(previous: original, now: .now, calendar: model.calendar)
                    model.saveTask(task)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(task.title.trimmingCharacters(in: .whitespaces).isEmpty || !scheduleIsValid)
            }
            .padding()
        }
        .frame(width: 560, height: 640)
        .onChange(of: task.repeatRule) { _, rule in
            if rule == .custom, task.times.isEmpty {
                task.times = [NagTime(minute: minuteOfDay(task.startAt))]
            }
        }
    }

    private var stepsSection: some View {
        Section {
            ForEach(Array(task.steps.enumerated()), id: \.element.id) { index, step in
                HStack {
                    Text("\(index + 1).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    TextField("Step", text: stepBinding(step.id, \.title))
                        .labelsHidden()
                    Picker("Estimate", selection: stepBinding(step.id, \.estimateMinutes)) {
                        Text("No estimate").tag(Int?.none)
                        ForEach([1, 2, 3, 5, 10, 15, 20, 30, 45, 60], id: \.self) { Text(NagFormat.minutes($0)).tag(Int?.some($0)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button("Move up", systemImage: "chevron.up") { moveStep(at: index, by: -1) }
                        .disabled(index == 0)
                    Button("Move down", systemImage: "chevron.down") { moveStep(at: index, by: 1) }
                        .disabled(index == task.steps.count - 1)
                    Button("Remove step", systemImage: "minus.circle") {
                        task.steps.removeAll { $0.id == step.id }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            .onMove { from, to in task.steps.move(fromOffsets: from, toOffset: to) }
            HStack {
                Button("Add step", systemImage: "plus") {
                    task.steps.append(RoutineStep(title: ""))
                }
                if model.assistantEnabled, task.steps.allSatisfy({ $0.title.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    Spacer()
                    suggestButton("Break into steps", for: .steps, action: suggestSteps)
                }
            }
        } header: {
            Text("Steps")
        } footer: {
            Text(task.steps.isEmpty
                ? "Break a routine into small steps. Nag shows one at a time, and the nag is done after the last one."
                : "Shown one at a time in the reminder panel. Each step done pauses nagging for the next step's estimate.")
                .foregroundStyle(.secondary)
        }
    }

    private func suggestButton(_ title: String, for kind: Suggestion, action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Button(title, systemImage: "sparkles", action: action)
                .disabled(suggesting != nil || task.title.trimmingCharacters(in: .whitespaces).isEmpty)
            if suggesting == kind {
                ProgressView().controlSize(.small)
            }
        }
    }

    /// Fills the notes with a first tiny step, after anything already there. Stays editable.
    private func suggestFirstStep() {
        suggesting = .firstStep
        let (title, notes) = (task.title, task.notes)
        Task {
            defer { suggesting = nil }
            guard let step = await model.assistant.firstStep(title: title, notes: notes) else { return }
            let existing = task.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            task.notes = existing.isEmpty ? step : "\(existing)\n\(step)"
        }
    }

    /// Fills the steps with a suggested breakdown. Only offered while there are no steps to overwrite.
    private func suggestSteps() {
        suggesting = .steps
        let (title, notes) = (task.title, task.notes)
        Task {
            defer { suggesting = nil }
            let steps = await model.assistant.steps(title: title, notes: notes)
            guard !steps.isEmpty else { return }
            task.steps = steps
        }
    }

    private func stepBinding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<RoutineStep, Value>) -> Binding<Value> {
        Binding(
            get: { task.steps.first { $0.id == id }.map { $0[keyPath: keyPath] } ?? RoutineStep(title: "")[keyPath: keyPath] },
            set: { value in
                guard let index = task.steps.firstIndex(where: { $0.id == id }) else { return }
                task.steps[index][keyPath: keyPath] = value
            }
        )
    }

    private func moveStep(at index: Int, by offset: Int) {
        let target = index + offset
        guard task.steps.indices.contains(target) else { return }
        task.steps.swapAt(index, target)
    }

    private var whenSection: some View {
        Section("When") {
            if !isCustom {
                if isNew { Toggle("Start nagging now", isOn: $startNow) }
                if !startNow || !isNew {
                    DatePicker("Starts", selection: $task.startAt)
                }
            }
            Picker("Repeat", selection: $task.repeatRule) {
                ForEach(RepeatRule.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if task.repeatRule == .everyNDays {
                Stepper("Every \(task.repeatEvery) days", value: $task.repeatEvery, in: 1...365)
            }
            if task.repeatRule == .monthly {
                Picker("On day", selection: $task.monthDay) {
                    ForEach(1...31, id: \.self) { Text("\($0)").tag($0) }
                }
                Text("Months without that day use their last day.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var placeModeBinding: Binding<Bool> {
        Binding(
            get: { atPlace },
            set: { on in
                atPlace = on
                if on {
                    task.placeTrigger = original?.placeTrigger
                        ?? model.state.places.first.map { PlaceTrigger(place: $0.ref) }
                } else {
                    task.placeTrigger = nil
                    if task.startAt >= PlaceTrigger.waitingThreshold {
                        task.startAt = .now
                        startNow = isNew
                    }
                }
            }
        )
    }

    private var placeSection: some View {
        Section {
            Picker("Place", selection: Binding(
                get: { task.placeTrigger?.place.id },
                set: { id in
                    if let id, let place = model.state.place(id) { task.placeTrigger?.place = place.ref }
                }
            )) {
                if let ref = task.placeTrigger?.place, model.state.place(ref.id) == nil {
                    Text(model.state.placeName(ref)).tag(UUID?.some(ref.id))
                }
                ForEach(model.state.places) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            Picker("Nag me", selection: Binding(
                get: { task.placeTrigger?.event ?? .arrive },
                set: { task.placeTrigger?.event = $0 }
            )) {
                Text("When I arrive").tag(PlaceEvent.arrive)
                Text("When I leave").tag(PlaceEvent.leave)
            }
            Toggle("Every time", isOn: Binding(
                get: { task.placeTrigger?.repeats ?? true },
                set: { task.placeTrigger?.repeats = $0 }
            ))
        } header: {
            Text("Where")
        } footer: {
            Group {
                if let ref = task.placeTrigger?.place, model.state.resolvedPlace(ref) == nil {
                    Text("This place was saved on another device, so it won't start on this Mac. Pick one of yours, or link it in Settings.")
                } else {
                    Text("The Mac only notices while Nag is running. Your iPhone notices even with Nag closed.")
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private var timesSection: some View {
        Section {
            Picker("When", selection: $useWindow) {
                Text("At set times").tag(false)
                Text("During a time window").tag(true)
            }
            .pickerStyle(.radioGroup)
            if useWindow {
                windowRows
            } else {
                setTimeRows
            }
        } header: {
            Text("Times")
        } footer: {
            if useWindow {
                Text(window.summary(calendar: model.calendar))
                    .foregroundStyle(window.isValid ? Color.secondary : Color.red)
            }
        }
    }

    @ViewBuilder
    private var windowRows: some View {
        HStack {
            Text("Days")
            Spacer()
            ForEach(1...7, id: \.self) { day in
                Toggle(model.calendar.veryShortWeekdaySymbols[day - 1], isOn: Binding(
                    get: { window.weekdays.contains(day) },
                    set: { on in
                        if on { window.weekdays.insert(day) } else { window.weekdays.remove(day) }
                    }
                ))
                .toggleStyle(.button)
                .help(model.calendar.weekdaySymbols[day - 1])
            }
        }
        HStack {
            Spacer()
            Button("Weekdays") { window.weekdays = [2, 3, 4, 5, 6] }
            Button("Every day") { window.weekdays = Set(1...7) }
            Button("Weekends") { window.weekdays = [1, 7] }
        }
        .buttonStyle(.link)
        .controlSize(.small)
        DatePicker("From", selection: minuteBinding($window.startMinute), displayedComponents: .hourAndMinute)
        DatePicker("To", selection: minuteBinding($window.endMinute), displayedComponents: .hourAndMinute)
        Picker("Every", selection: $window.intervalMinutes) {
            ForEach(Self.windowIntervals(including: window.intervalMinutes), id: \.self) {
                Text(NagFormat.minutes($0)).tag($0)
            }
        }
    }

    private static func windowIntervals(including current: Int) -> [Int] {
        let base = [5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240].filter(NagWindow.intervalRange.contains)
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    @ViewBuilder
    private var listSection: some View {
        let lists = model.state.lists.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        if !lists.isEmpty || task.listID != nil {
            Section {
                HStack {
                    Picker("List", selection: $task.listID) {
                        Text("None").tag(UUID?.none)
                        ForEach(lists) { list in
                            Text("☑️ \(list.title)  \(list.progressLabel)").tag(UUID?.some(list.id))
                        }
                    }
                    if let listID = task.listID, model.state.list(listID) != nil {
                        Button("Show list") {
                            dismiss()
                            model.openList(listID)
                        }
                    }
                }
            } footer: {
                if let list = task.listID.flatMap(model.state.list) {
                    Text(list.stopNagWhenDone
                        ? "Notifications show the list's progress. This nag stays quiet while everything on it is done."
                        : "Notifications show the list's progress and can tick off the next task.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var setTimeRows: some View {
        Group {
            ForEach($task.times) { $time in
                HStack {
                    DatePicker("Time", selection: minuteBinding($time.minute), displayedComponents: .hourAndMinute)
                        .labelsHidden()
                    Spacer()
                    ForEach(1...7, id: \.self) { day in
                        Toggle(model.calendar.veryShortWeekdaySymbols[day - 1], isOn: Binding(
                            get: { time.weekdays.contains(day) },
                            set: { on in
                                if on { time.weekdays.insert(day) } else { time.weekdays.remove(day) }
                            }
                        ))
                        .toggleStyle(.button)
                        .help(model.calendar.weekdaySymbols[day - 1])
                    }
                    Button("Remove time", systemImage: "minus.circle") {
                        task.times.removeAll { $0.id == time.id }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }
            Button("Add time", systemImage: "plus") {
                task.times.append(NagTime(minute: task.times.last.map { ($0.minute + 60) % 1440 } ?? 9 * 60))
            }
            if !task.hasValidSchedule {
                Text("Add at least one time, and pick at least one day for each.").foregroundStyle(.red)
            }
        }
    }

    private func minuteOfDay(_ date: Date) -> Int {
        let parts = model.calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 9) * 60 + (parts.minute ?? 0)
    }

    private func minuteBinding(_ minute: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                model.calendar.date(bySettingHour: minute.wrappedValue / 60, minute: minute.wrappedValue % 60, second: 0, of: .now) ?? .now
            },
            set: { minute.wrappedValue = minuteOfDay($0) }
        )
    }
}

/// A preset as a clickable card that shows when the nag's settings match it.
private struct MacPresetCard: View {
    let preset: NagPreset
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: preset.symbol)
                        .foregroundStyle(.tint)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                }
                .accessibilityHidden(true)
                Text(preset.name)
                    .font(.headline)
                Text(preset.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2)
            }
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(preset.summary)
        .accessibilityLabel(preset.name)
        .accessibilityValue(preset.summary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
