import NagKit
import SwiftUI

struct ListEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private let isNew: Bool
    @State private var list: TaskList
    @State private var remind: Bool
    @State private var nag: NagTask
    @State private var newTagName = ""
    @State private var addingTag = false
    @State private var confirmDelete = false

    init(list: TaskList?, initialTag: UUID? = nil) {
        isNew = list == nil
        _list = State(initialValue: list ?? TaskList(title: "", tagIDs: initialTag.map { [$0] } ?? []))
        _remind = State(initialValue: false)
        _nag = State(initialValue: Self.newNag())
    }

    /// A weekly nag at 10 AM, starting at the next 10 AM.
    private static func newNag() -> NagTask {
        let calendar = Calendar.current
        let today = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: .now) ?? .now
        let start = today > .now ? today : calendar.date(byAdding: .day, value: 1, to: today) ?? today
        return NagTask(title: "", startAt: start, repeatRule: .daily)
    }

    private var title: String { list.title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isLinkedToExisting: Bool { model.state.task(nag.id) != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Weekend chores", text: $list.title)
                        .font(.headline)
                        .accessibilityIdentifier("listEditor.name")
                }

                tagsSection

                reminderSection

                if !isNew {
                    Section {
                        Button("Delete list", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "New List" : "Edit List")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(title.isEmpty || (remind && !nag.hasValidSchedule))
                        .accessibilityIdentifier("listEditor.save")
                }
            }
            .alert("New tag", isPresented: $addingTag) {
                TextField("Name", text: $newTagName)
                Button("Add") { addTag() }
                Button("Cancel", role: .cancel) { newTagName = "" }
            }
            .confirmationDialog("Delete this list?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    model.deleteList(list.id)
                    dismiss()
                }
            }
            .onAppear(perform: loadLinkedNag)
            .onChange(of: nag.repeatRule) { _, rule in
                if rule == .custom, nag.times.isEmpty {
                    let parts = model.calendar.dateComponents([.hour, .minute], from: nag.startAt)
                    nag.times = [NagTime(minute: (parts.hour ?? 10) * 60 + (parts.minute ?? 0))]
                }
            }
        }
    }

    private var tagsSection: some View {
        Section {
            if !list.tagIDs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s) {
                        ForEach(list.tagIDs.compactMap(model.state.tag)) { tag in
                            Button {
                                withAnimation(Motion.quick) { list.tagIDs.removeAll { $0 == tag.id } }
                            } label: {
                                HStack(spacing: Space.xs) {
                                    Text(tag.name)
                                    Image(systemName: "xmark")
                                        .font(.caption2.weight(.bold))
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, Space.m)
                                .frame(minHeight: 32)
                                .foregroundStyle(tag.color.color)
                                .background(tag.color.color.opacity(0.15), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(tag.name)")
                        }
                    }
                }
            }
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s) {
                        Text("Suggestions:")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        ForEach(suggestions) { tag in
                            Button(tag.name) {
                                withAnimation(Motion.quick) { list.tagIDs.append(tag.id) }
                            }
                            .font(.subheadline)
                            .buttonStyle(.bordered)
                            .tint(tag.color.color)
                        }
                    }
                }
            }
            Button("Add tag", systemImage: "plus") { addingTag = true }
                .accessibilityIdentifier("listEditor.addTag")
        } header: {
            Text("Tags")
        }
    }

    private var suggestions: [ListTag] {
        model.state.sortedTags.filter { !list.tagIDs.contains($0.id) }
    }

    @ViewBuilder
    private var reminderSection: some View {
        Section {
            Toggle("Nag me about this list", isOn: $remind.animation(Motion.quick))
                .accessibilityIdentifier("listEditor.remind")
            if remind {
                if isLinkedToExisting {
                    LabeledContent("Nag", value: nag.title)
                }
                Picker("Repeats", selection: $nag.repeatRule.animation(Motion.quick)) {
                    ForEach(RepeatRule.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if nag.repeatRule == .custom {
                    NavigationLink {
                        FrequencyView(task: $nag)
                    } label: {
                        LabeledContent("Frequency", value: nag.repeatLabel)
                    }
                } else {
                    DatePicker(nag.isRepeating ? "Starts" : "At", selection: $nag.startAt)
                }
                if nag.repeatRule == .everyNDays {
                    Stepper("Every \(nag.repeatEvery) days", value: $nag.repeatEvery, in: 1...365)
                }
                if nag.repeatRule == .monthly {
                    Picker("On day", selection: $nag.monthDay) {
                        ForEach(1...31, id: \.self) { Text("\($0)").tag($0) }
                    }
                }
                Picker("Escalation", selection: $nag.style.escalation) {
                    ForEach(Escalation.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Stop when list is done", isOn: $list.stopNagWhenDone)
            }
        } header: {
            Text("Reminder")
        } footer: {
            if remind {
                Text(isLinkedToExisting
                    ? "Ticking off a task counts as starting the nag, so it eases off for a while."
                    : "Creates a nag named after the list. It shows up in Nags too.")
            }
        }

        if !remind || !isLinkedToExisting {
            Section {
                NavigationLink("Link an existing nag") {
                    NagPickerView(selection: linkedNagBinding, excludingList: list.id)
                }
            }
        }
    }

    private var linkedNagBinding: Binding<NagTask?> {
        Binding(
            get: { isLinkedToExisting ? nag : nil },
            set: { picked in
                guard let picked else { return }
                nag = picked
                remind = true
            }
        )
    }

    private func loadLinkedNag() {
        guard let linked = model.state.linkedTask(forList: list.id), !isLinkedToExisting else { return }
        nag = linked
        remind = true
    }

    private func addTag() {
        let name = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        newTagName = ""
        guard !name.isEmpty else { return }
        if let existing = model.state.tags.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            if !list.tagIDs.contains(existing.id) { list.tagIDs.append(existing.id) }
            return
        }
        let used = Set(model.state.tags.map(\.colorName))
        let color = TagColor.allCases.first { !used.contains($0.rawValue) } ?? .gray
        let tag = ListTag(name: name, color: color)
        model.saveTag(tag)
        list.tagIDs.append(tag.id)
    }

    private func save() {
        list.title = title
        var reminder: NagTask?
        if remind {
            var nag = nag
            if !isLinkedToExisting {
                nag.title = title
                // A new repeating nag starts at its next time rather than already overdue. Custom nags
                // take their start from their times when saved.
                if nag.isRepeating, nag.repeatRule != .custom, nag.startAt < .now {
                    nag.startAt = nag.occurrence(after: .now, calendar: model.calendar) ?? nag.startAt
                }
            }
            reminder = nag
        }
        model.saveList(list, nag: reminder)
        dismiss()
    }
}

/// Picks a nag to link to a list. Nags already linked to another list say so.
struct NagPickerView: View {
    @Binding var selection: NagTask?
    let excludingList: UUID

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(nags) { nag in
                Button {
                    selection = nag
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(nag.title).foregroundStyle(.primary)
                            if let other = model.state.linkedList(for: nag), other.id != excludingList {
                                Text("Linked to \(other.title). Picking it moves it here.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if selection?.id == nag.id {
                            Image(systemName: "checkmark").foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
        .overlay {
            if nags.isEmpty { ContentUnavailableView("No nags yet", systemImage: "bell") }
        }
        .navigationTitle("Link a nag")
    }

    private var nags: [NagTask] {
        model.state.tasks.filter { !$0.isArchived && !$0.isFinished }
    }
}
