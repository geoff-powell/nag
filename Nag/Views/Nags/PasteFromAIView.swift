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
    @State private var problems: [String] = []
    @State private var pasted = false
    @State private var copiedInstructions = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PasteButton(payloadType: String.self) { strings in
                        Task { @MainActor in read(strings.joined(separator: "\n")) }
                    }
                    .accessibilityIdentifier("pasteFromAI")
                } footer: {
                    Text("Copy a reply from ChatGPT, Claude or another assistant, then paste it here. Nothing is added until you tap Add.")
                }

                if !drafts.isEmpty {
                    Section(drafts.count == 1 ? "1 nag" : "\(drafts.count) nags") {
                        ForEach(drafts) { item in
                            Button { edit(item) } label: { row(item.draft) }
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
                TaskEditorView(draft: item.draft) { saved(item) }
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

    private func row(_ draft: NagDraft) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(draft.task.title)
            Group {
                if draft.task.startAt <= .now.addingTimeInterval(60) {
                    Text("Starts now")
                } else {
                    Text("Starts \(draft.task.startAt.formatted(date: .abbreviated, time: .shortened))")
                }
                if draft.task.repeatRule != .never { Text(draft.task.repeatRule.label) }
                if !draft.isNew { Text("Updates an existing nag") }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    private func read(_ text: String) {
        let found = PastedNags(text: text, now: .now, calendar: model.calendar)
        let batch = model.drafts(for: found.requests)
        self.drafts = batch.drafts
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

    /// The editor saved this nag, so Add must not apply its pasted version over the edit.
    private func saved(_ item: NagState.BatchDraft) {
        drafts.removeAll { $0.id == item.id }
        if drafts.isEmpty, problems.isEmpty { dismiss() }
    }

    private func addAll() {
        var remaining: [NagState.BatchDraft] = []
        var failed: [String] = []
        for item in drafts {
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
            problems = failed
        }
    }
}
