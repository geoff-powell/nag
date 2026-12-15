import NagKit
import SwiftUI

struct MacListsView: View {
    @Environment(MacModel.self) private var model
    @State private var editing: MacListEditorItem?

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.listPath) {
            let lists = model.filteredLists
            List {
                if !model.state.tags.isEmpty {
                    TagFilterChips()
                        .listRowSeparator(.hidden)
                }
                ForEach(lists) { list in
                    NavigationLink(value: list.id) {
                        MacListRow(list: list)
                    }
                    .contextMenu {
                        Button("Edit…") { editing = .edit(list) }
                        Divider()
                        Button("Delete", role: .destructive) { model.deleteList(list.id) }
                    }
                }
            }
            .overlay {
                if model.state.lists.isEmpty {
                    ContentUnavailableView {
                        Label("No lists yet", systemImage: "checklist")
                    } description: {
                        Text("Keep a backlog you come back to over days, and let a nag remind you to tick it off.")
                    } actions: {
                        Button("New list") { editing = .new }
                    }
                } else if lists.isEmpty {
                    ContentUnavailableView("No lists with this tag", systemImage: "tag")
                }
            }
            .navigationTitle("Lists")
            .navigationDestination(for: UUID.self) { id in
                MacListDetail(listID: id)
            }
            .toolbar {
                ToolbarItem {
                    Button("New list", systemImage: "plus") { editing = .new }
                        .keyboardShortcut("n")
                }
            }
        }
        .sheet(item: $editing) { item in
            MacListEditor(list: item.list)
        }
    }
}

enum MacListEditorItem: Identifiable {
    case new
    case edit(TaskList)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let list): list.id.uuidString
        }
    }

    var list: TaskList? {
        if case .edit(let list) = self { return list }
        return nil
    }
}

/// `All` plus a chip per tag, filtering lists by `MacModel.listTagFilter`.
struct TagFilterChips: View {
    @Environment(MacModel.self) private var model

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s) {
                chip("All", color: .accentColor, selected: model.listTagFilter == nil) { model.listTagFilter = nil }
                ForEach(model.state.sortedTags) { tag in
                    chip(tag.name, color: tag.color.color, selected: model.listTagFilter == tag.id) {
                        model.listTagFilter = model.listTagFilter == tag.id ? nil : tag.id
                    }
                }
            }
        }
    }

    private func chip(_ title: String, color: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(selected ? .semibold : .regular))
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.xs)
                .foregroundStyle(selected ? Color.white : color)
                .background(selected ? color : color.opacity(0.15), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct MacListRow: View {
    let list: TaskList
    @Environment(MacModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack {
                Text(list.title).font(.headline)
                Spacer()
                Text(list.progressLabel)
                    .monospacedDigit()
                    .foregroundStyle(list.isComplete ? .green : .secondary)
            }
            ProgressView(value: list.fractionDone)
                .tint(list.isComplete ? .green : .orange)
            HStack(spacing: Space.xs) {
                ForEach(tags) { TagPill($0) }
                Spacer()
                Text(reminder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Space.xs)
        // Without this, macOS folds the row's text into the progress bar's label.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(list.title)
        .accessibilityValue("\(list.doneCount) of \(list.totalCount) done. \(reminder)")
        .accessibilityIdentifier("list.\(list.title)")
    }

    private var tags: [ListTag] {
        list.tagIDs.compactMap { id in model.state.tags.first { $0.id == id } }
    }

    private var reminder: String {
        model.state.linkedTask(forList: list.id).map { "🔔 \($0.listReminderLabel)" } ?? "No reminder"
    }
}

struct MacListDetail: View {
    let listID: UUID
    @Environment(MacModel.self) private var model
    @Environment(\.fixedNow) private var fixedNow
    @State private var newItem = ""
    @State private var editingList: MacListEditorItem?
    @State private var editingNag: MacTaskEditorItem?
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
        let open = list.openItems
        let done = list.doneItems
        return List {
            if !list.tagIDs.isEmpty {
                HStack(spacing: Space.xs) {
                    ForEach(list.tagIDs.compactMap { id in model.state.tags.first { $0.id == id } }) { TagPill($0) }
                }
                .listRowSeparator(.hidden)
            }
            reminderCard(list)
                .listRowSeparator(.hidden)

            Section("Open") {
                ForEach(open) { item in
                    itemRow(item, in: list)
                }
                .onMove { model.moveOpenItems(inList: listID, from: $0, to: $1) }
                HStack(spacing: Space.s) {
                    Image(systemName: "plus").foregroundStyle(.secondary)
                    TextField("Add task", text: $newItem)
                        .textFieldStyle(.plain)
                        .focused($addFocused)
                        .onSubmit {
                            model.addItem(newItem, toList: listID)
                            newItem = ""
                            addFocused = true
                        }
                }
            }
            if !done.isEmpty {
                Section("Done") {
                    ForEach(done) { item in
                        itemRow(item, in: list)
                    }
                }
            }
        }
        .animation(.snappy(duration: 0.3), value: list.items)
        .navigationTitle(list.title)
        // A NavigationStack in a split view's detail column has no back button of its own on macOS.
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Lists", systemImage: "chevron.backward") { model.listPath.removeAll() }
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back to Lists")
                    .accessibilityIdentifier("list.back")
            }
            ToolbarItem {
                Button("Edit list", systemImage: "pencil") { editingList = .edit(list) }
            }
            ToolbarItem {
                Button("Delete list", systemImage: "trash") { confirmDelete = true }
            }
        }
        .confirmationDialog("Delete “\(list.title)”?", isPresented: $confirmDelete) {
            Button("Delete list", role: .destructive) { model.deleteList(listID) }
        } message: {
            Text("Its nag stays, but stops showing the list.")
        }
        .sheet(item: $editingList) { item in
            MacListEditor(list: item.list)
        }
        .sheet(item: $editingNag) { item in
            MacTaskEditor(task: item.task)
        }
    }

    @ViewBuilder
    private func reminderCard(_ list: TaskList) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: "bell.badge")
                .foregroundStyle(.orange)
            if let nag = model.state.linkedTask(forList: listID) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("Nags you: \(nag.listReminderLabel)")
                    Text(nagStatus(nag, list: list))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Edit nag…") { editingNag = .edit(nag) }
            } else {
                Text("No reminder").foregroundStyle(.secondary)
                Spacer()
                Button("Add reminder…") { editingList = .edit(list) }
            }
        }
        .padding(Space.m)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.card))
    }

    private func nagStatus(_ nag: NagTask, list: TaskList) -> String {
        if model.state.isSuppressed(nag) { return "Quiet while everything is done" }
        if nag.isOutstanding(at: now) { return "Due now" }
        if nag.isFinished { return "Done" }
        return "Next: \(nag.startAt.relative(to: now))"
    }

    private var now: Date { fixedNow ?? .now }

    private func itemRow(_ item: TaskItem, in list: TaskList) -> some View {
        HStack(spacing: Space.m) {
            Button {
                model.setItem(item.id, inList: listID, done: !item.isDone)
            } label: {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isDone ? Color.green : .secondary)
                    .contentTransition(.symbolEffect(.replace.downUp))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isDone ? "Mark “\(item.title)” not done" : "Mark “\(item.title)” done")
            MacItemTitle(item: item, listID: listID)
            Spacer()
            if let completedAt = item.completedAt {
                Text(Self.completedLabel(completedAt, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Delete task", systemImage: "xmark") { model.deleteItem(item.id, inList: listID) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
                .help("Delete task")
        }
        .contextMenu {
            Button(item.isDone ? "Mark not done" : "Mark done") {
                model.setItem(item.id, inList: listID, done: !item.isDone)
            }
            Divider()
            Button("Delete", role: .destructive) { model.deleteItem(item.id, inList: listID) }
        }
    }

    /// "Today", "Yesterday", "Mon", or a date for anything older than a week.
    static func completedLabel(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if now.timeIntervalSince(date) < 6 * 86_400 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// A task's title, editable in place.
private struct MacItemTitle: View {
    let item: TaskItem
    let listID: UUID
    @Environment(MacModel.self) private var model
    @State private var title = ""

    var body: some View {
        TextField("Task", text: $title)
            .textFieldStyle(.plain)
            .strikethrough(item.isDone)
            .foregroundStyle(item.isDone ? .secondary : .primary)
            .onAppear { title = item.title }
            .onChange(of: item.title) { _, new in title = new }
            .onSubmit {
                model.renameItem(item.id, inList: listID, to: title)
                title = model.state.list(listID)?.item(item.id)?.title ?? title
            }
            .accessibilityIdentifier("item.\(item.title)")
    }
}

struct MacListEditor: View {
    @Environment(MacModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let isNew: Bool
    private let listID: UUID
    @State private var title: String
    @State private var tagIDs: [UUID]
    @State private var stopNagWhenDone: Bool
    @State private var newTags: [ListTag] = []
    @State private var tagName = ""
    @State private var remind: Bool
    @State private var nag: NagTask
    @State private var confirmDelete = false

    init(list: TaskList?) {
        isNew = list == nil
        listID = list?.id ?? UUID()
        _title = State(initialValue: list?.title ?? "")
        _tagIDs = State(initialValue: list?.tagIDs ?? [])
        _stopNagWhenDone = State(initialValue: list?.stopNagWhenDone ?? true)
        // The linked nag is filled in on appear, where the model is available.
        _remind = State(initialValue: false)
        _nag = State(initialValue: Self.newNag(title: list?.title ?? ""))
    }

    private var allTags: [ListTag] {
        (model.state.tags + newTags).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var otherNags: [NagTask] {
        model.state.tasks.filter { !$0.isArchived && !$0.isFinished && ($0.listID == nil || $0.listID == listID) }
    }

    private var isSimpleRepeat: Bool {
        [.never, .daily, .weekdays, .weekly].contains(nag.repeatRule)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Name") {
                    TextField("List name", text: $title)
                }
                tagsSection
                reminderSection
            }
            .formStyle(.grouped)

            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) { confirmDelete = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || (remind && !nag.hasValidSchedule))
            }
            .padding()
        }
        .frame(width: 500, height: 560)
        .onAppear(perform: loadNag)
        .confirmationDialog("Delete “\(title)”?", isPresented: $confirmDelete) {
            Button("Delete list", role: .destructive) {
                model.deleteList(listID)
                dismiss()
            }
        } message: {
            Text("Its nag stays, but stops showing the list.")
        }
    }

    private var tagsSection: some View {
        Section("Tags") {
            if !tagIDs.isEmpty {
                HStack(spacing: Space.xs) {
                    ForEach(tagIDs.compactMap { id in allTags.first { $0.id == id } }) { tag in
                        Button {
                            tagIDs.removeAll { $0 == tag.id }
                        } label: {
                            HStack(spacing: Space.xxs) {
                                TagPill(tag)
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("Remove \(tag.name)")
                    }
                }
            }
            TextField("Add tag", text: $tagName)
                .onSubmit(addTag)
            let suggestions = allTags.filter { !tagIDs.contains($0.id) }
            if !suggestions.isEmpty {
                HStack(spacing: Space.xs) {
                    Text("Suggestions:").foregroundStyle(.secondary)
                    ForEach(suggestions) { tag in
                        Button { tagIDs.append(tag.id) } label: { TagPill(tag) }
                            .buttonStyle(.plain)
                    }
                }
                .font(.caption)
            }
        }
    }

    @ViewBuilder
    private var reminderSection: some View {
        Section {
            Toggle("Nag me about this list", isOn: $remind)
            if remind {
                if isSimpleRepeat {
                    Picker("Repeats", selection: $nag.repeatRule) {
                        ForEach([RepeatRule.never, .daily, .weekdays, .weekly], id: \.self) { Text($0.label).tag($0) }
                    }
                    DatePicker(nag.repeatRule == .weekly ? "Starts (and weekday)" : "Time", selection: $nag.startAt,
                               displayedComponents: nag.repeatRule == .daily || nag.repeatRule == .weekdays ? .hourAndMinute : [.date, .hourAndMinute])
                } else {
                    LabeledContent("Repeats", value: nag.repeatLabel)
                }
                Picker("Escalation", selection: $nag.style.escalation) {
                    ForEach(Escalation.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Stop when list is done", isOn: $stopNagWhenDone)
            }
            Picker("Or link an existing nag", selection: Binding(
                get: { remind && model.state.task(nag.id) != nil ? nag.id : nil },
                set: { id in
                    if let id, let task = model.state.task(id) {
                        nag = task
                        remind = true
                    } else {
                        nag = Self.newNag(title: title)
                    }
                }
            )) {
                Text("None").tag(UUID?.none)
                ForEach(otherNags) { Text($0.title).tag(UUID?.some($0.id)) }
            }
        } header: {
            Text("Reminder")
        } footer: {
            Text(remind && !isSimpleRepeat
                ? "Edit the nag in Nags to change its schedule."
                : "Turning this on creates a nag titled after the list, so it shows up in Nags too.")
                .foregroundStyle(.secondary)
        }
    }

    private func loadNag() {
        guard let linked = model.state.linkedTask(forList: listID) else { return }
        nag = linked
        remind = true
    }

    private func addTag() {
        let name = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        tagName = ""
        guard !name.isEmpty else { return }
        let tag = allTags.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            ?? {
                let used = Set(allTags.map(\.colorName))
                let color = TagColor.allCases.first { !used.contains($0.rawValue) } ?? .purple
                let created = ListTag(name: name, color: color)
                newTags.append(created)
                return created
            }()
        if !tagIDs.contains(tag.id) { tagIDs.append(tag.id) }
    }

    private func save() {
        var reminder: NagTask?
        if remind {
            var task = nag
            // A nag made from this editor follows the list's name.
            if model.state.task(task.id) == nil { task.title = title }
            reminder = task
        }
        model.saveList(
            id: listID,
            title: title,
            tagIDs: tagIDs,
            stopNagWhenDone: stopNagWhenDone,
            newTags: newTags.filter { tagIDs.contains($0.id) },
            reminder: reminder
        )
        dismiss()
    }

    /// A daily nag at the next 9:00 AM.
    private static func newNag(title: String) -> NagTask {
        let calendar = Calendar.current
        let nine = calendar.nextDate(after: .now, matching: DateComponents(hour: 9, minute: 0), matchingPolicy: .nextTime) ?? .now
        return NagTask(title: title, startAt: nine, repeatRule: .daily)
    }
}

extension NagTask {
    /// "Every day 9:00 AM", "Sat 10:00 AM", or the window or custom times.
    var listReminderLabel: String {
        let time = startAt.formatted(date: .omitted, time: .shortened)
        switch repeatRule {
        case .custom: return repeatLabel
        case .never: return startAt.formatted(date: .abbreviated, time: .shortened)
        case .weekly: return "\(startAt.formatted(.dateTime.weekday(.abbreviated))) \(time)"
        default: return "\(repeatLabel) \(time)"
        }
    }
}
