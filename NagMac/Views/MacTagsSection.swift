import NagKit
import SwiftUI

/// Settings → Tags: rename, recolor and delete the tags lists are grouped by.
struct MacTagsSection: View {
    @Environment(MacModel.self) private var model
    @State private var newName = ""

    var body: some View {
        Section {
            ForEach(model.state.sortedTags) { tag in
                MacTagRow(tag: tag)
            }
            TextField("New tag", text: $newName)
                .onSubmit {
                    let used = Set(model.state.tags.map(\.colorName))
                    let color = TagColor.allCases.first { !used.contains($0.rawValue) } ?? .purple
                    model.saveTag(ListTag(name: newName, color: color))
                    newName = ""
                }
        } header: {
            Text("Tags")
        } footer: {
            Text("Tags group lists. Deleting a tag takes it off its lists; the lists stay.")
                .foregroundStyle(.secondary)
        }
    }
}

private struct MacTagRow: View {
    let tag: ListTag
    @Environment(MacModel.self) private var model
    @State private var name = ""

    var body: some View {
        HStack(spacing: Space.s) {
            Menu {
                ForEach(TagColor.allCases, id: \.self) { color in
                    Button {
                        var updated = tag
                        updated.color = color
                        model.saveTag(updated)
                    } label: {
                        Label(color.label, systemImage: color == tag.color ? "checkmark.circle.fill" : "circle.fill")
                    }
                }
            } label: {
                Image(systemName: "circle.fill")
                    .foregroundStyle(tag.color.color)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .help("Color: \(tag.color.label)")
            .accessibilityLabel("\(tag.name) color")

            TextField("Tag name", text: $name)
                .textFieldStyle(.plain)
                .onAppear { name = tag.name }
                .onChange(of: tag.name) { _, new in name = new }
                .onSubmit {
                    var updated = tag
                    updated.name = name
                    model.saveTag(updated)
                    name = model.state.tags.first { $0.id == tag.id }?.name ?? name
                }
            Spacer()
            let count = model.state.listCount(taggedWith: tag.id)
            Text(count == 1 ? "1 list" : "\(count) lists")
                .foregroundStyle(.secondary)
            Button("Delete \(tag.name)", systemImage: "trash") { model.deleteTag(tag.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Delete tag")
        }
    }
}
