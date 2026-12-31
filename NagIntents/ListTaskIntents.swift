import AppIntents
import NagCore

struct AddListTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Task to List"
    static let description = IntentDescription(
        "Adds a task to the end of a task list. A list's nag that went quiet because everything was done starts reminding again."
    )
    static let openAppWhenRun = false

    @Parameter(title: "List", requestValueDialog: "Which list?") var list: TaskListEntity
    @Parameter(title: "Task", requestValueDialog: "What's the task?") var task: String

    init() {}

    init(list: TaskListEntity, task: String) {
        self.list = list
        self.task = task
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$task) to \(\.$list)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            let (saved, _) = try NagActions.addListItems([task], listID: list.id)
            await finishIntent()
            let open = saved.openItems.count
            return .result(dialog: "Added to “\(saved.title)”. \(open == 1 ? "1 task" : "\(open) tasks") open.")
        } catch {
            throw intentError(error)
        }
    }
}

struct TickOffListTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Tick Off List Task"
    static let description = IntentDescription(
        "Ticks off a task on a task list, or the next open task when you don't name one. Ticking a task off counts as starting the list's nag."
    )
    static let openAppWhenRun = false

    @Parameter(title: "List", requestValueDialog: "Which list?") var list: TaskListEntity
    @Parameter(title: "Task", description: "Leave empty to tick off the next open task.") var task: String?

    init() {}

    static var parameterSummary: some ParameterSummary {
        Summary("Tick off \(\.$task) on \(\.$list)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let item: TaskItem
        do {
            var itemID: UUID?
            if let task, !task.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let current = SharedStore.shared.load().list(list.id) else { throw intentError(.noSuchList) }
                switch current.findItem(task, done: false) {
                case .success(let found): itemID = found.id
                case .failure(.noMatch): throw intentError("“\(task)” isn't on “\(current.title)”.")
                case .failure(.ambiguous(let titles)): throw intentError("More than one task matches “\(task)”: \(titles.joined(separator: ", ")).")
                }
            }
            item = try NagActions.setListItem(itemID, listID: list.id)
        } catch let failure as NagActions.Failure {
            throw intentError(failure)
        }
        await finishIntent()
        let progress = SharedStore.shared.load().list(list.id).map { " \($0.doneCount) of \($0.totalCount) done." } ?? ""
        return .result(dialog: "Ticked off “\(item.title)”.\(progress)")
    }
}
