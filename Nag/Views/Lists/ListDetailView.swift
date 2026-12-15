import NagKit
import SwiftUI

struct ListDetailView: View {
    let listID: UUID

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.fixedNow) private var fixedNow
    @State private var newItem = ""
    @State private var showDone = true
    @State private var editing = false
    @State private var editingNag: NagTask?
    @State private var confirmDelete = false
    @FocusState private var addFocused: Bool

    var body: some View {
        if let list = model.state.list(listID) {
            content(list)
        } else {
            ContentUnavailableView("This list was deleted", systemImage: "checklist")
        }
    }

    private func content(_ list: TaskList) -> some View {
        List {
            if !list.tagIDs.isEmpty {
                Section {
                    HStack(spacing: Space.xs) {
                        ForEach(list.tagIDs.compactMap(model.state.tag)) { TagPill($0) }
                    }
                    .padding(.vertical, Space.l)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: Space.l, bottom: 0, trailing: Space.l))
                }
                .listSectionSpacing(0)
                .environment(\.defaultMinListRowHeight, 0)
            }

            Section {
                reminderRow(list)
            }

            Section {
                ForEach(list.openItems) { item in
                    ItemRow(item: item, now: now) { model.setItem(item.id, inList: list.id, done: true) }
                        .swipeActions { deleteButton(item, list: list) }
                }
                .onMove { source, destination in
                    model.mutateList(list.id) { $0.moveOpenItems(fromOffsets: source, toOffset: destination, now: .now) }
                }
                HStack(spacing: Space.m) {
                    Image(systemName: "plus")
                        .foregroundStyle(.orange)
                        .frame(width: 28)
                    TextField("Add task", text: $newItem)
                        .focused($addFocused)
                        .submitLabel(.done)
                        .onSubmit { add(to: list) }
                        .accessibilityIdentifier("list.addTask")
                }
            } header: {
                Text("Open")
            }

            if !list.doneItems.isEmpty {
                Section(isExpanded: $showDone.animation(Motion.list)) {
                    ForEach(list.doneItems) { item in
                        ItemRow(item: item, now: now) { model.setItem(item.id, inList: list.id, done: false) }
                            .swipeActions { deleteButton(item, list: list) }
                    }
                } header: {
                    Text("Done")
                }
            }
        }
        .listStyle(.insetGrouped)
        // The tags bring their own 16pt above and below.
        .contentMargins(.top, list.tagIDs.isEmpty ? nil : 0, for: .scrollContent)
        .animation(Motion.list, value: list.items)
        .navigationTitle(list.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Edit list", systemImage: "pencil") { editing = true }
                    EditButton()
                    Button("Delete list", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
                .accessibilityIdentifier("list.more")
            }
        }
        .sheet(isPresented: $editing) {
            ListEditorView(list: list)
        }
        .sheet(item: $editingNag) { nag in
            TaskEditorView(task: nag)
        }
        .confirmationDialog("Delete this list?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.deleteList(list.id)
                dismiss()
            }
        } message: {
            if model.state.linkedTask(forList: list.id) != nil {
                Text("Its nag stays, without the list.")
            }
        }
    }

    @ViewBuilder
    private func reminderRow(_ list: TaskList) -> some View {
        if let nag = model.state.linkedTask(forList: list.id) {
            Button {
                editingNag = nag
            } label: {
                HStack(spacing: Space.m) {
                    Image(systemName: model.state.isSuppressed(nag) ? "bell.slash.fill" : "bell.fill")
                        .foregroundStyle(.orange)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(NagReminderLabel.sentence(nag, now: now, calendar: model.calendar))
                            .foregroundStyle(.primary)
                        Text(nextLabel(nag, list: list))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .accessibilityIdentifier("list.reminder")
        } else {
            Button("Nag me about this list", systemImage: "bell.badge") { editing = true }
                .accessibilityIdentifier("list.addReminder")
        }
    }

    private func nextLabel(_ nag: NagTask, list: TaskList) -> String {
        if model.state.isSuppressed(nag) { return "Quiet until something's open again" }
        if nag.isOutstanding(at: now) { return "Due now" }
        return "Next: \(nag.startAt.relative(to: now))"
    }

    private var now: Date { fixedNow ?? .now }

    private func deleteButton(_ item: TaskItem, list: TaskList) -> some View {
        Button("Delete", systemImage: "trash", role: .destructive) {
            model.deleteItem(item.id, from: list.id)
        }
    }

    private func add(to list: TaskList) {
        let title = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        model.addItem(title, to: list.id)
        newItem = ""
        addFocused = true
    }
}

private struct ItemRow: View {
    let item: TaskItem
    let now: Date
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: Space.m) {
            Button(action: toggle) {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isDone ? .green : .secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isDone ? "Mark not done" : "Mark done")
            .accessibilityIdentifier("item.\(item.title)")
            .sensoryFeedback(.success, trigger: item.isDone) { _, done in done }

            Text(item.title)
                .strikethrough(item.isDone)
                .foregroundStyle(item.isDone ? .secondary : .primary)
            Spacer()
            if let completedAt = item.completedAt {
                Text(completedLabel(completedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func completedLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
