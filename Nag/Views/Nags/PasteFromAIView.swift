import NagKit
import SwiftUI

/// Adds nags from a ChatGPT or Claude reply copied on this iPhone. Assistants given Nag's instructions
/// reply with JSON or `nag://add` links, which this reads and shows before anything is saved.
struct PasteFromAIView: View {
    /// Opens one pasted nag in the editor, after this sheet closes.
    let onEdit: (NagDraft) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [NagDraft] = []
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
                        ForEach(drafts, id: \.task.id) { draft in
                            Button { edit(draft) } label: { row(draft) }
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
        var drafts: [NagDraft] = []
        var problems = found.problems
        for request in found.requests {
            do {
                drafts.append(try model.draft(for: request))
            } catch {
                problems.append("“\(request.title)”: \(error.localizedDescription)")
            }
        }
        self.drafts = drafts
        self.problems = problems
        pasted = true
        // One nag goes straight to the editor, like a `nag://add` link.
        if drafts.count == 1, problems.isEmpty { edit(drafts[0]) }
    }

    private func edit(_ draft: NagDraft) {
        onEdit(draft)
        dismiss()
    }

    private func addAll() {
        for draft in drafts {
            // Saves the reviewed nag, so a pasted update is applied to the nag as shown here.
            model.saveTask(draft.task)
        }
        dismiss()
    }
}
