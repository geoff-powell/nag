import NagKit
import SwiftUI

struct NagListView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.fixedNow) private var fixedNow
    @State private var editor: TaskEditorItem?
    @State private var feedbackTick = 0
    @State private var undo: (taskID: UUID, deadline: Date)?
    @State private var snoozeTaskID: UUID?
    @State private var quickText = ""
    @State private var readingQuickAdd = false
    @State private var showingReview = false
    @State private var showingPaste = false
    /// A nag pasted from an AI reply, opened in the editor once the paste sheet has closed.
    @State private var pastedDraft: NagDraft?

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                // The tick's date can be up to 30s old when a change re-renders the list, so a nag that
                // just started would read "Starts now" until the next tick.
                list(now: fixedNow ?? max(context.date, .now))
            }
            .navigationTitle("Nags")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Weekly review", systemImage: "chart.bar.xaxis") { showingReview = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Paste from AI", systemImage: "doc.on.clipboard") { showingPaste = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New nag", systemImage: "plus") { editor = .new }
                }
            }
            .sheet(isPresented: $showingPaste, onDismiss: {
                if let pastedDraft { editor = .draft(pastedDraft) }
                pastedDraft = nil
            }) {
                PasteFromAIView { pastedDraft = $0 }
            }
            .sheet(item: $editor) { item in
                switch item {
                case .draft(let draft): TaskEditorView(draft: draft)
                default: TaskEditorView(task: item.task)
                }
            }
            .sheet(isPresented: $showingReview) {
                NavigationStack {
                    WeeklyReviewView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingReview = false }
                            }
                        }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let undo {
                HStack(spacing: Space.m) {
                    CelebrationMark(model.celebration)
                        .font(.title3)
                        .foregroundStyle(.green)
                    Text("Marked done")
                    Button("Undo") {
                        withAnimation(Motion.list) {
                            model.undo(undo.taskID)
                            self.undo = nil
                        }
                    }
                    .fontWeight(.semibold)
                    Button("Dismiss", systemImage: "xmark") { self.undo = nil }
                        .labelStyle(.iconOnly)
                }
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 4, y: 2)
                .padding(.bottom, Space.m)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func list(now: Date) -> some View {
        let groups = NagGroups(tasks: model.state.tasks, now: now, calendar: model.calendar)
        return List {
            if !groups.now.isEmpty {
                Section("Now") {
                    ForEach(groups.now) { row($0, now: now) }
                }
            }
            if !groups.later.isEmpty {
                Section("Coming up") {
                    ForEach(groups.later) { row($0, now: now) }
                }
            }
            if !groups.future.isEmpty {
                Section("Future") {
                    ForEach(groups.future) { row($0, now: now) }
                }
            }
            if !groups.done.isEmpty {
                Section {
                    ForEach(groups.done) { row($0, now: now) }
                } header: {
                    HStack {
                        Text("Done")
                        Spacer()
                        if groups.done.contains(where: \.isFinished) {
                            Button("Clear") { withAnimation(Motion.list) { model.clearFinished() } }
                                .font(.caption)
                                .transition(.opacity)
                        }
                    }
                }
            }
            if !groups.archived.isEmpty {
                Section("Archived") {
                    ForEach(groups.archived) { row($0, now: now) }
                }
            }
        }
        .overlay {
            if model.state.tasks.isEmpty {
                ContentUnavailableView {
                    Label("Nothing to nag about", systemImage: "checkmark.seal")
                } description: {
                    Text("Add the things you keep forgetting. Nag will keep at you until they're done.")
                } actions: {
                    Button("New nag") { editor = .new }
                        .buttonStyle(.borderedProminent)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .safeAreaInset(edge: .top) {
            if model.assistantEnabled { quickAddField }
        }
        // Also animates changes that don't come from a tap here: a nag coming due, or Done and
        // Snooze from a notification or another device.
        .animation(Motion.list, value: groups.signature)
        .sensoryFeedback(trigger: feedbackTick) { _, _ in model.state.settings.haptics ? .selection : nil }
        // One dialog for the whole list: a dialog per row can fail to present inside a List.
        .confirmationDialog(
            "Snooze for",
            isPresented: Binding(get: { snoozeTaskID != nil }, set: { if !$0 { snoozeTaskID = nil } }),
            presenting: snoozeTaskID
        ) { taskID in
            ForEach(SnoozeOption.allCases, id: \.self) { option in
                Button(option.label) { snooze(taskID, minutes: option.minutes) }
            }
        }
    }

    /// Typed or dictated text like "dentist thu 3pm", read on device and opened in the editor to check.
    private var quickAddField: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(.secondary)
            TextField("Quick add, like “dentist thu 3pm”", text: $quickText)
                .submitLabel(.done)
                .onSubmit(readQuickAdd)
                .disabled(readingQuickAdd)
                .accessibilityIdentifier("quickAdd")
            if readingQuickAdd {
                ProgressView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    private func readQuickAdd() {
        let text = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !readingQuickAdd else { return }
        readingQuickAdd = true
        Task {
            defer { readingQuickAdd = false }
            guard let draft = try? await model.quickAddDraft(text) else { return }
            quickText = ""
            editor = .draft(draft)
        }
    }

    private func row(_ task: NagTask, now: Date) -> some View {
        NagRow(task: task, now: now, needsScan: model.proofKey(for: task) != nil) {
            complete(task)
        } onSteps: {
            router.showRoutine(task.id)
        }
        .contentShape(Rectangle())
        .onTapGesture { editor = .edit(task) }
        .swipeActions(edge: .leading) {
            if task.canComplete(at: now, calendar: model.calendar) {
                Button { complete(task, fromSwipe: true) } label: {
                    Label("Done", systemImage: "checkmark")
                }
                .tint(.green)
            }
            if task.hasSteps, task.canComplete(at: now, calendar: model.calendar) {
                Button { router.showRoutine(task.id) } label: {
                    Label("Steps", systemImage: "list.number")
                }
                .tint(.orange)
            }
            if task.isOutstanding(at: now), !task.isStarted(at: now) {
                Button { model.start(task.id) } label: {
                    Label("Started", systemImage: "play.circle")
                }
                .tint(.blue)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: task.canSnooze(at: now) || (task.isFinished && !task.isArchived)) {
            if task.canSnooze(at: now) {
                Button { snoozeTaskID = task.id } label: {
                    Label("Snooze", systemImage: "zzz")
                }
                .tint(.indigo)
            }
            if task.isFinished, !task.isArchived {
                Button { reopen(task) } label: {
                    Label("Reopen", systemImage: "arrow.uturn.backward")
                }
            }
            if task.isArchived || model.canDeleteTask(task.id) {
                Button {
                    afterSwipeCloses { model.setTaskArchived(task.id, archived: !task.isArchived) }
                } label: {
                    Label(task.isArchived ? "Restore" : "Archive",
                          systemImage: task.isArchived ? "arrow.uturn.backward" : "archivebox")
                }
                .tint(.gray)
            }
        }
        .listRowBackground(router.focusedTask == task.id ? Color.orange.opacity(0.15) : nil)
        .contextMenu {
            if let link = task.link {
                Link(destination: link) {
                    Label("Open original", systemImage: "arrow.up.forward.app")
                }
            }
            if task.hasSteps, task.canComplete(at: now, calendar: model.calendar) {
                Button("Step by step", systemImage: "list.number") { router.showRoutine(task.id) }
            }
            Button("Duplicate", systemImage: "plus.square.on.square") {
                withAnimation(Motion.list) { model.duplicateTask(task.id) }
            }
            if task.isOutstanding(at: now), !task.isStarted(at: now) {
                Button("Started", systemImage: "play.circle") { model.start(task.id) }
            }
            if task.canSnooze(at: now) {
                Menu("Snooze", systemImage: "zzz") {
                    ForEach(SnoozeOption.allCases, id: \.self) { option in
                        Button(option.label) { snooze(task, minutes: option.minutes) }
                    }
                }
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                withAnimation(Motion.list) { model.deleteTask(task.id) }
            }
            .disabled(!model.canDeleteTask(task.id))
        }
    }

    /// The check button fills in place and celebrates before calling this. From the swipe action, the
    /// celebration's haptic fires here and the row waits for the swipe to close before moving to Done.
    private func complete(_ task: NagTask, fromSwipe: Bool = false) {
        if model.proofKey(for: task) != nil {
            router.showProof(for: task.id)
            return
        }
        guard fromSwipe else {
            withAnimation(Motion.list) {
                model.complete(task.id)
                showUndo(for: task.id)
            }
            return
        }
        model.celebrate(reduceMotion: reduceMotion)
        afterSwipeCloses {
            withAnimation(Motion.list) {
                model.complete(task.id)
                showUndo(for: task.id)
            }
        }
    }

    private func snooze(_ task: NagTask, minutes: Int) {
        snooze(task.id, minutes: minutes)
    }

    private func snooze(_ taskID: UUID, minutes: Int) {
        feedbackTick += 1
        withAnimation(Motion.list) { model.snooze(taskID, minutes: minutes) }
    }

    private func reopen(_ task: NagTask) {
        feedbackTick += 1
        afterSwipeCloses { withAnimation(Motion.list) { model.reopen(task.id) } }
    }

    private func afterSwipeCloses(_ change: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: Motion.swipeSettle)
            change()
        }
    }

    private func showUndo(for taskID: UUID) {
        let deadline = Date.now.addingTimeInterval(NagUndo.toastDuration)
        undo = (taskID, deadline)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(NagUndo.toastDuration))
            guard undo?.deadline == deadline else { return }
            withAnimation(Motion.list) { undo = nil }
        }
    }
}

enum TaskEditorItem: Identifiable {
    case new
    case edit(NagTask)
    /// A nag read from quick-add text, waiting to be checked and saved.
    case draft(NagDraft)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let task): task.id.uuidString
        case .draft(let draft): "draft-\(draft.task.id.uuidString)"
        }
    }

    var task: NagTask? {
        switch self {
        case .new: nil
        case .edit(let task): task
        case .draft(let draft): draft.original
        }
    }
}

/// Splits nags into what's due now, what's coming in the next 24 hours, what's further out, and what's been done today.
struct NagGroups {
    var now: [NagTask] = []
    var later: [NagTask] = []
    var future: [NagTask] = []
    var done: [NagTask] = []
    var archived: [NagTask] = []

    init(tasks: [NagTask], now date: Date, calendar: Calendar) {
        for task in tasks {
            if task.isArchived {
                archived.append(task)
            } else if task.isOutstanding(at: date) {
                now.append(task)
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
        signature = [now, later, future, done, archived].map { section in
            section.map { "\($0.id)|\($0.isSnoozed(at: date))|\($0.isFinished)" }
        }
    }

    /// Which nag is in which section, in order, and whether each is snoozed or finished. Changes
    /// exactly when the list's layout does, not when a relative time like "Overdue 21m" ticks over.
    private(set) var signature: [[String]] = []
}
