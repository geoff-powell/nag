import NagKit
import SwiftUI

struct ListsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var filter: UUID?
    @State private var editingNew = false

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.listPath) {
            List {
                if !model.state.tags.isEmpty {
                    Section {
                        TagFilterBar(tags: model.state.sortedTags, selection: $filter)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                    .listSectionSpacing(0)
                }
                ForEach(lists) { list in
                    NavigationLink(value: list.id) {
                        TaskListRow(list: list)
                    }
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            withAnimation(Motion.list) { model.deleteList(list.id) }
                        }
                    }
                }
            }
            // The chips bring their own 16pt above and below.
            .contentMargins(.top, model.state.tags.isEmpty ? nil : 0, for: .scrollContent)
            .animation(Motion.list, value: lists.map(\.id))
            .overlay {
                if lists.isEmpty {
                    ContentUnavailableView {
                        Label(filter == nil ? "No lists yet" : "No lists with this tag", systemImage: "checklist")
                    } description: {
                        Text("Lists hold the things you work through over days: packing, chores, follow-ups. Link one to a nag and it'll remind you to come back.")
                    } actions: {
                        Button("New list") { editingNew = true }
                    }
                }
            }
            .navigationTitle("Lists")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("New list", systemImage: "plus") { editingNew = true }
                        .accessibilityIdentifier("lists.new")
                }
            }
            .navigationDestination(for: UUID.self) { id in
                ListDetailView(listID: id)
            }
            .sheet(isPresented: $editingNew) {
                ListEditorView(list: nil, initialTag: filter)
            }
            .onChange(of: model.state.tags) { _, tags in
                if let filter, !tags.contains(where: { $0.id == filter }) { self.filter = nil }
            }
        }
    }

    private var lists: [TaskList] {
        model.state.lists(taggedWith: filter)
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }
}

/// All, then one chip per tag. Tapping a chip shows only that tag's lists.
struct TagFilterBar: View {
    let tags: [ListTag]
    @Binding var selection: UUID?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s) {
                chip("All", color: .orange, isOn: selection == nil) { selection = nil }
                ForEach(tags) { tag in
                    chip(tag.name, color: tag.color.color, isOn: selection == tag.id) {
                        selection = selection == tag.id ? nil : tag.id
                    }
                }
            }
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.l)
        }
        .sensoryFeedback(.selection, trigger: selection)
    }

    private func chip(_ title: String, color: Color, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(Motion.quick, action)
        } label: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, Space.m)
                .frame(minHeight: 32)
                .foregroundStyle(.primary)
                .background(isOn ? color.opacity(0.3) : Color.secondary.opacity(0.15), in: Capsule())
                .overlay { if isOn { Capsule().strokeBorder(color, lineWidth: 2) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("tagFilter.\(title)")
    }
}

struct TaskListRow: View {
    let list: TaskList
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(list.title)
                    .font(.headline)
                Spacer()
                Text(list.progressLabel)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: list.fractionDone)
                .tint(list.isComplete ? .green : .orange)
                .accessibilityHidden(true)
            HStack(spacing: Space.xs) {
                ForEach(list.tagIDs.compactMap(model.state.tag)) { TagPill($0) }
                Spacer(minLength: Space.s)
                Text(reminderLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(list.doneCount) of \(list.totalCount) done")
        .accessibilityIdentifier("list.\(list.title)")
    }

    private var reminderLabel: String {
        guard let nag = model.state.linkedTask(forList: list.id) else { return "No reminder" }
        return "🔔 " + NagReminderLabel.short(nag, calendar: model.calendar)
    }
}

enum NagReminderLabel {
    /// "Daily 9:00 AM", "Sat 10:00 AM", or the custom schedule.
    static func short(_ task: NagTask, calendar: Calendar) -> String {
        let time = task.startAt.formatted(date: .omitted, time: .shortened)
        return switch task.repeatRule {
        case .never: task.startAt.formatted(date: .abbreviated, time: .shortened)
        case .daily: "Daily \(time)"
        case .weekdays: "Weekdays \(time)"
        case .weekly: "\(task.startAt.formatted(.dateTime.weekday(.abbreviated))) \(time)"
        default: task.repeatLabel
        }
    }

    /// "Nags you daily at 9:00 AM".
    static func sentence(_ task: NagTask, calendar: Calendar) -> String {
        let time = task.startAt.formatted(date: .omitted, time: .shortened)
        return switch task.repeatRule {
        case .never: "Nags you \(task.startAt.formatted(.relative(presentation: .named)))"
        case .daily: "Nags you daily at \(time)"
        case .weekdays: "Nags you on weekdays at \(time)"
        case .weekly: "Nags you every \(task.startAt.formatted(.dateTime.weekday(.wide))) at \(time)"
        default: "Nags you \(task.repeatLabel)"
        }
    }
}
