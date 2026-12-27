import NagKit
import SwiftUI

/// Settings › Tags: rename, recolor and delete the tags lists use.
struct TagsView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ListTag?

    var body: some View {
        List {
            Section {
                ForEach(model.state.sortedTags) { tag in
                    Button {
                        editing = tag
                    } label: {
                        HStack(spacing: Space.m) {
                            Circle()
                                .fill(tag.color.color)
                                .frame(width: 12, height: 12)
                            Text(tag.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(countLabel(model.state.listCount(taggedWith: tag.id)))
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityIdentifier("tag.\(tag.name)")
                }
                .onDelete { offsets in
                    let tags = model.state.sortedTags
                    for index in offsets { model.deleteTag(tags[index].id) }
                }
                Button("New tag", systemImage: "plus") {
                    let used = Set(model.state.tags.map(\.colorName))
                    editing = ListTag(name: "", color: TagColor.allCases.first { !used.contains($0.rawValue) } ?? .gray)
                }
            } footer: {
                Text("Tags group lists, and the Lists tab can filter by them. Deleting a tag keeps its lists.")
            }
        }
        .navigationTitle("Tags")
        .sheet(item: $editing) { tag in
            TagEditorView(tag: tag)
        }
    }

    private func countLabel(_ count: Int) -> String {
        count == 1 ? "1 list" : "\(count) lists"
    }
}

struct TagEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tag: ListTag
    @State private var confirmDelete = false
    private let isNew: Bool

    init(tag: ListTag) {
        _tag = State(initialValue: tag)
        isNew = tag.name.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("work", text: $tag.name)
                        .textInputAutocapitalization(.never)
                }
                Section {
                    HStack(spacing: Space.m) {
                        ForEach(TagColor.allCases, id: \.self) { color in
                            Button {
                                tag.color = color
                            } label: {
                                Circle()
                                    .fill(color.color)
                                    .frame(width: 30, height: 30)
                                    .overlay {
                                        if tag.color == color {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: Metrics.minTapTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(color.label)
                            .accessibilityAddTraits(tag.color == color ? .isSelected : [])
                        }
                    }
                } header: {
                    Text("Color")
                } footer: {
                    Text("Orange, indigo, blue and green aren't offered: they show a nag's state.")
                }
                if !isNew {
                    Section {
                        Button("Delete tag", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "New Tag" : "Edit Tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        model.saveTag(tag)
                        dismiss()
                    }
                    .disabled(tag.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog("Delete this tag?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    model.deleteTag(tag.id)
                    dismiss()
                }
            } message: {
                Text("It comes off every list. The lists stay.")
            }
        }
    }
}
