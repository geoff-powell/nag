import NagKit
import SwiftUI

/// Adds nags from a ChatGPT or Claude reply copied on this iPhone. Assistants given Nag's instructions
/// reply with JSON or `nag://add` links, which this reads and shows before anything is saved.
struct PasteFromAIView: View {
    /// Opens one pasted nag in the editor, after this sheet closes.
    let onEdit: (NagDraft) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [NagState.BatchDraft] = []
    /// The row open in the editor, for a batch of several.
    @State private var editing: NagState.BatchDraft?
    /// Rows edited in the batch, held here and saved only by Add.
    @State private var edited: [UUID: NagTask] = [:]
    @State private var reading = false
    @State private var problems: [String] = []
    @State private var pasted = false
    @State private var copiedInstructions = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PasteButton(payloadType: String.self) { strings in
                        Task { @MainActor in await read(strings.joined(separator: "\n")) }
                    }
                    .disabled(reading)
                    .accessibilityIdentifier("pasteFromAI")
                    if reading { ProgressView("Reading…") }
                } footer: {
                    Text("Copy a reply from ChatGPT, Claude or another assistant, then paste it here. Nothing is added until you tap Add.")
                }

                if !drafts.isEmpty {
                    Section(drafts.count == 1 ? "1 nag" : "\(drafts.count) nags") {
                        ForEach(drafts) { item in
                            Button { edit(item) } label: { row(item.draft, task: edited[item.id]) }
                                .tint(.primary)
                        }
                        .onDelete { drafts.remove(atOffsets: $0) }
                    }
                }

                if pasted, drafts.isEmpty, problems.isEmpty {
                    Section {
                        Text("No nags found. Give your assistant the instructions below, then copy its reply.")
                            .foregroundStyle(.secondary)
                    }
                }

                if !problems.isEmpty {
                    Section("Couldn't read") {
                        ForEach(problems, id: \.self) { Text($0).foregroundStyle(.red) }
                    }
                }

                Section {
                    Button(copiedInstructions ? "Copied" : "Copy instructions for your AI", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = PastedNags.assistantInstructions(timeZone: model.calendar.timeZone)
                        copiedInstructions = true
                    }
                } header: {
                    Text("Set up your assistant")
                } footer: {
                    Text("""
                        Paste these into ChatGPT's custom instructions, a Claude project or a custom GPT. Then ask \
                        it to “nag me about” something and copy its reply.
                        """)
                }
            }
            .navigationTitle("Paste from AI")
            .sheet(item: $editing) { item in
                TaskEditorView(draft: stagedDraft(item)) {
                    stage($0, for: item)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(drafts.count > 1 ? "Add \(drafts.count)" : "Add", action: addAll)
                        .disabled(drafts.isEmpty)
                        .accessibilityIdentifier("addPasted")
                }
            }
        }
    }

    private func row(_ draft: NagDraft, task: NagTask?) -> some View {
        let shown = task ?? draft.task
        return VStack(alignment: .leading, spacing: Space.xxs) {
            Text(shown.title)
            Group {
                if shown.startAt <= .now.addingTimeInterval(60) {
                    Text("Starts now")
                } else {
                    Text("Starts \(shown.startAt.formatted(date: .abbreviated, time: .shortened))")
                }
                if shown.repeatRule != .never { Text(shown.repeatRule.label) }
                if !draft.isNew { Text("Updates an existing nag") }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    private func read(_ text: String) async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        let now = Date.now
        let calendar = model.calendar
        // A long or messy paste shouldn't freeze the sheet while it's parsed.
        let found = await Task.detached { PastedNags(text: text, now: now, calendar: calendar) }.value
        let batch = model.drafts(for: found.requests)
        self.drafts = batch.drafts
        self.edited = [:]
        self.problems = found.problems + batch.failures.map { "“\($0.request.title)”: \($0.error.localizedDescription)" }
        pasted = true
        // One nag goes straight to the editor, like a `nag://add` link.
        if drafts.count == 1, problems.isEmpty { onEdit(drafts[0].draft); dismiss() }
    }

    private func edit(_ item: NagState.BatchDraft) {
        if drafts.count == 1 {
            onEdit(item.draft)
            dismiss()
        } else {
            editing = item
        }
    }

    /// The editor starts from the row's edited copy, if it has one.
    private func stagedDraft(_ item: NagState.BatchDraft) -> NagDraft {
        var draft = item.draft
        if let task = edited[item.id] { draft.task = task }
        return draft
    }

    /// The editor finished with this nag. It's held until Add, which saves it instead of the pasted version.
    private func stage(_ task: NagTask, for item: NagState.BatchDraft) {
        edited[item.id] = task
    }

    private func addAll() {
        model.reload()
        var remaining: [NagState.BatchDraft] = []
        var failed: [String] = []
        for item in drafts {
            if var task = edited[item.id] {
                let current = model.state.task(item.id)
                if item.draft.original != nil, current == nil {
                    failed.append("“\(task.title)”: This nag was deleted, so it wasn't updated.")
                    continue
                }
                task.adoptLiveState(from: current)
                model.saveTask(task)
                continue
            }
            var itemFailed = false
            for request in item.requests {
                do {
                    // Applies to the nags as they are now, so a completion or snooze made while this
                    // sheet was open isn't overwritten by the copy read at paste time.
                    try model.apply(request)
                } catch {
                    failed.append("“\(request.title)”: \(error.localizedDescription)")
                    itemFailed = true
                }
            }
            if itemFailed { remaining.append(item) }
        }
        if failed.isEmpty {
            dismiss()
        } else {
            drafts = remaining
            edited = [:]
            problems = failed
        }
    }
}
