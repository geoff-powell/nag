import NagKit
import SwiftUI

struct TaskEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private let isNew: Bool
    private let original: NagTask?
    private var onSave: (() -> Void)?
    /// When set, Done hands the edited nag back instead of saving it, so the caller can hold it until later.
    private var onStage: ((NagTask) -> Void)?
    @State private var task: NagTask
    @State private var startNow: Bool
    @State private var showMore = false
    @State private var atPlace: Bool
    @State private var confirmDelete = false
    @State private var suggesting: Suggestion?
    @FocusState private var focusedStep: UUID?

    /// Apple Intelligence help in progress.
    private enum Suggestion {
        case firstStep
        case steps
    }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(task: NagTask?) {
        self.init(task: task ?? NagTask(title: ""), original: task, startNow: task == nil)
    }

    /// Reviews a nag from a link before saving it. `onSave` runs after it's saved.
    init(draft: NagDraft, onSave: (() -> Void)? = nil) {
        self.init(task: draft.task, original: draft.original, startNow: false)
        self.onSave = onSave
    }

    /// Edits a nag that isn't saved yet. Nothing is saved or deleted here; `onStage` gets the edited copy.
    init(draft: NagDraft, onStage: @escaping (NagTask) -> Void) {
        self.init(task: draft.task, original: draft.original, startNow: false)
        self.onStage = onStage
    }

    private init(task: NagTask, original: NagTask?, startNow: Bool) {
        isNew = original == nil
        self.original = original
        _task = State(initialValue: task)
        _startNow = State(initialValue: startNow)
        _atPlace = State(initialValue: task.placeTrigger != nil)
    }

    static let stepEstimates = [1, 2, 3, 5, 10, 15, 20, 30, 45, 60]
    private var isCustom: Bool { task.repeatRule == .custom }
    private var selectedPreset: NagPreset? { NagPreset.matching(task, keys: model.state.keys) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What needs doing?", text: $task.title)
                        .font(.headline)
                    TextField("Notes, or the first tiny step", text: $task.notes, axis: .vertical)
                        .lineLimit(1...4)
                    if model.assistantEnabled {
                        suggestButton("Suggest a first step", for: .firstStep, action: suggestFirstStep)
                            .accessibilityIdentifier("assistant.firstStep")
                    }
                }

                stepsSection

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

                Section {
                    // A Grid, not a LazyVGrid, so cards in a row share the tallest card's height.
                    Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                        ForEach(presetRows, id: \.first?.id) { row in
                            GridRow {
                                ForEach(row) { preset in
                                    PresetCard(preset: preset, isSelected: preset == selectedPreset) {
                                        withAnimation(Motion.quick) {
                                            preset.apply(to: &task, keys: model.state.keys, now: .now, calendar: model.calendar)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } header: {
                    Text("Start from")
                } footer: {
                    if selectedPreset == nil {
                        Text("Custom settings. Tap a preset to start over.")
                    }
                }

                if canUsePlaces {
                    Section {
                        Picker("Start", selection: placeModeBinding.animation(Motion.list)) {
                            Text("At a time").tag(false)
                            Text("At a place").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("startMode")
                    }
                }

                if atPlace {
                    placeSection
                } else {
                    timeSection
                }

                if isCustom && !atPlace {
                    CustomScheduleSections(task: $task)
                }

                Section {
                    // A window sets its own pace.
                    if task.activeWindow == nil {
                        Picker("Nag every", selection: $task.style.intervalMinutes) {
                            ForEach(NagStyleChoices.minutes(NagStyleChoices.intervals, including: task.style.intervalMinutes), id: \.self) {
                                Text(NagFormat.minutes($0)).tag($0)
                            }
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
                    if !model.state.keys.isEmpty {
                        Picker("To finish", selection: proofBinding) {
                            Text("Tap Done").tag(UUID?.none)
                            ForEach(model.state.keys) { key in
                                Text("Scan \(key.name)").tag(UUID?.some(key.id))
                            }
                        }
                    }
                } header: {
                    Text("Nagging")
                } footer: {
                    Text("Snoozed nags still count as due for locks.")
                }

                if !model.state.lists.isEmpty {
                    listSection
                }
                Section {
                    DisclosureGroup("More options", isExpanded: $showMore.animation(Motion.quick)) {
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
                        if #available(iOS 26, *) {
                            Picker("Ring like an alarm", selection: $task.style.alarmMode) {
                                Text("Off").tag(NagAlarmMode.off)
                                Text("When nagging starts").tag(NagAlarmMode.atStart)
                                Text("At highest escalation").tag(NagAlarmMode.atTopTier)
                            }
                        }
                    }
                } footer: {
                    if showMore {
                        Text(moreOptionsFooter)
                    }
                }

                if !isNew, onStage == nil {
                    Section {
                        Button(task.isArchived ? "Restore nag" : "Archive nag",
                               systemImage: task.isArchived ? "arrow.uturn.backward" : "archivebox") {
                            model.setTaskArchived(task.id, archived: !task.isArchived)
                            dismiss()
                        }
                        .disabled(!task.isArchived && !model.canDeleteTask(task.id))
                        Button("Delete nag", role: .destructive) { confirmDelete = true }
                            .disabled(!model.canDeleteTask(task.id))
                    } footer: {
                        if !model.canDeleteTask(task.id) {
                            Text("A lock is waiting on this nag, so it can't be deleted until that lock is off.")
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "New nag" : "Edit nag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(onStage == nil ? "Save" : "Done") { save() }
                        .disabled(task.title.trimmingCharacters(in: .whitespaces).isEmpty || !task.hasValidSchedule)
                }
            }
            .onChange(of: task.repeatRule) { _, rule in
                if rule == .custom, task.times.isEmpty {
                    task.times = [NagTime(minute: minuteOfDay(task.startAt))]
                }
            }
            .confirmationDialog("Delete this nag?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    model.deleteTask(task.id)
                    dismiss()
                }
            }
        }
    }


    private var timeSection: some View {
        Section {
            if !isCustom {
                Toggle("Start nagging now", isOn: $startNow.animation(Motion.quick))
                if !startNow {
                    DatePicker("Starts", selection: $task.startAt)
                }
            }
            Picker("Repeat", selection: $task.repeatRule.animation(Motion.list)) {
                ForEach(RepeatRule.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .accessibilityIdentifier("repeat")
            if task.repeatRule == .everyNDays {
                Stepper("Every \(task.repeatEvery) days", value: $task.repeatEvery, in: 1...365)
            }
            if task.repeatRule == .monthly {
                Picker("On day", selection: $task.monthDay) {
                    ForEach(1...31, id: \.self) { Text("\($0)").tag($0) }
                }
            }
        } header: {
            Text("When")
        } footer: {
            if task.repeatRule == .monthly {
                Text("Months without that day use their last day.")
            }
        }
    }

    /// Places are optional: the choice only shows once a place is saved (or the nag already uses one).
    private var canUsePlaces: Bool {
        !model.state.places.isEmpty || task.placeTrigger != nil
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
                    guard let id else { return }
                    if let place = model.state.place(id) {
                        task.placeTrigger?.place = place.ref
                    }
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
            if let ref = task.placeTrigger?.place, model.state.resolvedPlace(ref) == nil {
                Text("This place was saved on another device, so it won't start here. Pick one of your places, or link it in Settings > Places.")
            } else if task.placeTrigger?.repeats == true {
                Text("Nags each time, until you mark it done. iPhone can be a few minutes late noticing.")
            } else {
                Text("Nags the next time, then it's done. iPhone can be a few minutes late noticing.")
            }
        }
    }

    /// Two cards per row, or one at accessibility text sizes.
    private var presetRows: [[NagPreset]] {
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return stride(from: 0, to: NagPreset.all.count, by: columns).map {
            Array(NagPreset.all[$0..<min($0 + columns, NagPreset.all.count)])
        }
    }

    private var moreOptionsFooter: String {
        let working = "Working time is how long Nag stays quiet after you tap Started."
        guard model.state.keys.isEmpty else { return working }
        return working + " To require a scan to finish, pair an NFC tag or QR code in Settings > Unlock keys."
    }

    private var proofBinding: Binding<UUID?> {
        Binding(
            get: { task.proof.keyID },
            set: { task.proof = $0.map(CompletionProof.scanKey) ?? .none }
        )
    }

    @ViewBuilder
    private var listSection: some View {
        Section {
            Picker(selection: listBinding) {
                Text("None").tag(UUID?.none)
                ForEach(model.state.lists) { list in
                    Text(list.title).tag(UUID?.some(list.id))
                }
            } label: {
                Label("List", systemImage: "checklist")
            }
            .accessibilityIdentifier("editor.list")
            if let list = task.listID.flatMap(model.state.list) {
                LabeledContent("Progress", value: "\(list.doneCount) of \(list.totalCount) done")
            }
        } header: {
            Text("List")
        } footer: {
            if let list = task.listID.flatMap(model.state.list),
               let other = model.state.linkedTask(forList: list.id), other.id != task.id {
                Text("\(list.title) is linked to \(other.title). Saving moves it to this nag.")
            } else if task.listID != nil {
                Text("Notifications show the list's progress and can tick off the next task.")
            }
        }
    }

    private var stepsSection: some View {
        Section {
            ForEach($task.steps) { $step in
                HStack {
                    TextField("Step", text: $step.title)
                        .focused($focusedStep, equals: step.id)
                        .submitLabel(.next)
                        .onSubmit(addStep)
                        .accessibilityIdentifier("step.title")
                    Picker("Estimate", selection: $step.estimateMinutes) {
                        Text("No estimate").tag(Int?.none)
                        ForEach(Self.stepEstimates, id: \.self) { Text(NagFormat.minutes($0)).tag(Int?.some($0)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("step.estimate")
                }
            }
            .onMove { from, to in
                withAnimation(Motion.list) { task.steps.move(fromOffsets: from, toOffset: to) }
            }
            .onDelete { offsets in
                withAnimation(Motion.list) { task.steps.remove(atOffsets: offsets) }
            }
            Button("Add step", systemImage: "plus", action: addStep)
                .accessibilityIdentifier("addStep")
            if model.assistantEnabled, task.steps.allSatisfy({ $0.title.trimmingCharacters(in: .whitespaces).isEmpty }) {
                suggestButton("Break into steps", for: .steps, action: suggestSteps)
                    .accessibilityIdentifier("assistant.steps")
            }
        } header: {
            HStack {
                Text("Steps")
                Spacer()
                if task.steps.count > 1 {
                    EditButton()
                        .font(.caption)
                        .textCase(nil)
                }
            }
        } footer: {
            if task.steps.isEmpty {
                Text("Break a routine into small steps. Nag shows one at a time, and the nag is done after the last one.")
            } else {
                let total = task.steps.compactMap(\.estimateMinutes).reduce(0, +)
                Text(total > 0
                    ? "About \(NagFormat.minutes(total)) in all. Each step done pauses nagging for the next step's estimate."
                    : "Each step done pauses nagging for a while. Add estimates to see when you'll finish.")
            }
        }
    }

    private func suggestButton(_ title: String, for kind: Suggestion, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: "sparkles")
                if suggesting == kind {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(suggesting != nil || task.title.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    /// Fills the notes with a first tiny step, after anything already there. Stays editable.
    private func suggestFirstStep() {
        suggesting = .firstStep
        let (title, notes) = (task.title, task.notes)
        Task {
            defer { suggesting = nil }
            guard let step = await model.assistant.firstStep(title: title, notes: notes) else { return }
            withAnimation(Motion.quick) {
                let existing = task.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                task.notes = existing.isEmpty ? step : "\(existing)\n\(step)"
            }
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
            withAnimation(Motion.list) { task.steps = steps }
        }
    }

    private func addStep() {
        let step = RoutineStep(title: "")
        withAnimation(Motion.list) { task.steps.append(step) }
        focusedStep = step.id
    }

    private var listBinding: Binding<UUID?> {
        Binding(
            get: { task.listID.flatMap { model.state.list($0) == nil ? nil : $0 } },
            set: { task.listID = $0 }
        )
    }

    private func minuteOfDay(_ date: Date) -> Int {
        let parts = model.calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 9) * 60 + (parts.minute ?? 0)
    }

    private func save() {
        if atPlace, task.placeTrigger != nil {
            task.repeatRule = .never
            // A new or changed trigger waits for the next visit. A nag that's already due keeps nagging.
            if original?.placeTrigger != task.placeTrigger || original?.isAwaitingPlace != false {
                task.waitForPlace()
            }
        } else if startNow && isNew && !isCustom {
            task.startAt = .now
        }
        task.alignStartToSchedule(previous: original, now: .now, calendar: model.calendar)
        if let onStage {
            onStage(task)
            dismiss()
            return
        }
        model.saveTask(task)
        onSave?()
        if #available(iOS 26, *), task.style.alarmMode != .off {
            Task {
                await NagAlarmSync.requestAuthorizationIfNeeded()
                model.sync()
            }
        }
        dismiss()
    }
}

/// A preset as a tappable card. The whole card is the tap target, and it shows when the nag's
/// settings match the preset.
private struct PresetCard: View {
    let preset: NagPreset
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: preset.symbol)
                        .font(.title3)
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
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2)
            }
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.name)
        .accessibilityValue(preset.summary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("preset.\(preset.id)")
    }
}
