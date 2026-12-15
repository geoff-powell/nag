import AppIntents
import Foundation
import NagCore

struct TaskListEntity: AppEntity, Identifiable {
    var id: UUID
    var title: String
    var progress: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Task List"
    static let defaultQuery = TaskListEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: title),
            subtitle: LocalizedStringResource(stringLiteral: progress)
        )
    }

    init(_ list: TaskList) {
        id = list.id
        title = list.title
        progress = "\(list.doneCount) of \(list.totalCount) done"
    }
}

struct TaskListEntityQuery: EntityQuery, EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [TaskListEntity] {
        let ids = Set(identifiers)
        return SharedStore.shared.load().lists.filter { ids.contains($0.id) }.map(TaskListEntity.init)
    }

    func entities(matching string: String) async throws -> [TaskListEntity] {
        SharedStore.shared.load().lists
            .filter { $0.title.localizedStandardContains(string) }
            .map(TaskListEntity.init)
    }

    func suggestedEntities() async throws -> [TaskListEntity] {
        SharedStore.shared.load().lists
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            .map(TaskListEntity.init)
    }
}
