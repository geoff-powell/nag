import NagKit
import SwiftUI

struct NagRow: View {
    let task: NagTask
    let now: Date
    let needsScan: Bool
    let onComplete: () -> Void
    /// Opens the routine one step at a time. Only used for nags with steps.
    var onSteps: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The check was just tapped: show it filled while the completion lands.
    @State private var checking = false
    @State private var checkBounces = 0

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Button(action: tapCheck) {
                Image(systemName: checkSymbol)
                    .font(.title2)
                    .foregroundStyle(checkColor)
                    .contentTransition(.symbolEffect(.replace.magic(fallback: .replace.downUp.byLayer)))
                    .symbolEffect(.bounce.up, options: .speed(1.4), value: checkBounces)
            }
            .buttonStyle(.plain)
            .disabled(checking || !task.canComplete(at: now, calendar: model.calendar))
            .accessibilityLabel(needsScan ? "Scan to finish" : checkMark == .doneTodayNextWindow ? "Done for today" : "Mark done")
            .accessibilityIdentifier("complete.\(task.title)")
            .accessibilityValue(checkState)

            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(task.title)
                    .font(.body.weight(task.isOutstanding(at: now) ? .semibold : .regular))
                    .strikethrough(task.isFinished)
                    .foregroundStyle(task.isFinished ? .secondary : .primary)
                if !task.notes.isEmpty {
                    Text(task.notes)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let stepLabel = task.stepLabel, task.canComplete(at: now, calendar: model.calendar) {
                    Button(action: onSteps) {
                        Label {
                            Text(task.currentStep.map { "\(stepLabel) · \($0.title)" } ?? stepLabel)
                                .lineLimit(1)
                        } icon: {
                            Image(systemName: "list.number")
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .tint(.orange)
                    .accessibilityIdentifier("steps.\(task.title)")
                }
                Label {
                    Text(statusText)
                        .contentTransition(.opacity)
                } icon: {
                    Image(systemName: statusSymbol)
                        .contentTransition(.symbolEffect(.replace))
                }
                .font(.caption)
                .foregroundStyle(statusColor)
                .accessibilityIdentifier("status.\(task.title)")
                if task.isRepeating || needsScan || task.source != nil || list != nil || task.hasSteps {
                    tags
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("tags.\(task.title)")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, Space.xs)
    }

    /// Fills the check in place first, then completes, so the row only moves once the tap has landed.
    /// The celebration's haptic fires on the tap; its animation plays in the undo toast.
    private func tapCheck() {
        guard !needsScan else {
            onComplete()
            return
        }
        withAnimation(Motion.quick) { checking = true }
        checkBounces += 1
        model.celebrate(reduceMotion: reduceMotion)
        Task { @MainActor in
            try? await Task.sleep(for: Motion.checkBeat)
            onComplete()
            checking = false
        }
    }

    private var checkMark: NagCheckMark {
        if checking {
            return task.activeWindow != nil ? .doneTodayNextWindow : .finished
        }
        return task.checkMark(at: now, calendar: model.calendar)
    }

    private var checkState: String {
        switch checkMark {
        case .archived: "archived"
        case .finished: "done"
        case .doneTodayNextWindow: "doneToday"
        case .open:
            if task.isSnoozed(at: now) { "snoozed" }
            else { task.isOutstanding(at: now) ? "due" : "upcoming" }
        }
    }

    private var checkSymbol: String {
        switch checkMark {
        case .archived: "archivebox"
        case .finished: "checkmark.circle.fill"
        case .doneTodayNextWindow: "arrow.clockwise.circle.fill"
        case .open: needsScan ? "wave.3.right.circle" : "circle"
        }
    }

    private var checkColor: Color {
        switch checkMark {
        case .archived: .secondary
        case .finished: .green
        case .doneTodayNextWindow: .yellow
        case .open: task.isOutstanding(at: now) ? .orange : .secondary
        }
    }

    private var statusText: String {
        if task.isArchived { return "Archived" }
        if model.state.isSuppressed(task) { return "List done · quiet until something's open" }
        if task.isOutstanding(at: now), !task.isInWindow(at: now, calendar: model.calendar),
           let next = task.activeWindow?.nextStart(after: now, calendar: model.calendar) {
            return "Outside its hours · back \(next.formatted(.relative(presentation: .named)))"
        }
        if task.isFinished, let done = task.completedAt {
            return "Done \(done.formatted(.relative(presentation: .named)))"
        }
        if task.isSnoozed(at: now), let until = task.snoozedUntil {
            return "Snoozed until \(until.formatted(date: .omitted, time: .shortened))"
        }
        if task.isStarted(at: now), let startedAt = task.startedAt {
            let checkingIn = task.isWorking(at: now) ? "" : " · checking in"
            return "Started \(NagFormat.duration(now.timeIntervalSince(startedAt))) ago\(checkingIn)"
        }
        if task.isOutstanding(at: now) {
            let overdue = now.timeIntervalSince(task.startAt)
            let snoozes = task.snoozesLeft.map { $0 == 0 ? " · no snoozes left" : " · \($0) snooze\($0 == 1 ? "" : "s") left" } ?? ""
            return (overdue < 60 ? "Due now" : "Overdue \(NagFormat.duration(overdue))") + snoozes
        }
        if task.isAwaitingPlace, let trigger = task.placeTrigger {
            let place = model.state.placeName(trigger.place)
            return task.lastCompletedAt == nil ? trigger.event.label(place) : "Done · again \(trigger.event.label(place).lowercased())"
        }
        if !task.isFinished, task.wasCompleted(on: now, calendar: model.calendar) {
            return "Done today · next \(task.startAt.formatted(.relative(presentation: .named)))"
        }
        return "Starts \(task.startAt.formatted(.relative(presentation: .named)))"
    }

    private var tags: Text {
        var parts: [Text] = []
        if task.isRepeating { parts.append(Text("\(Image(systemName: "repeat")) \(task.repeatLabel)")) }
        if let trigger = task.placeTrigger {
            let label = trigger.event.shortLabel(model.state.placeName(trigger.place))
            parts.append(Text("\(Image(systemName: trigger.repeats ? "mappin.and.ellipse" : "mappin")) \(label)"))
        }
        if task.hasSteps, task.stepLabel == nil || !task.canComplete(at: now, calendar: model.calendar) {
            parts.append(Text("\(Image(systemName: "list.number")) \(task.steps.count) step\(task.steps.count == 1 ? "" : "s")"))
        }
        if needsScan { parts.append(Text("\(Image(systemName: "wave.3.right")) Scan to finish")) }
        if let source = task.source { parts.append(Text("\(Image(systemName: "arrow.down.app")) \(source)")) }
        if let list { parts.append(Text("\(Image(systemName: "checklist")) \(list.doneCount)/\(list.totalCount)")) }
        return parts.dropFirst().reduce(parts.first ?? Text("")) { Text("\($0)   \($1)") }
    }

    private var list: TaskList? {
        model.state.linkedList(for: task)
    }

    private var statusSymbol: String {
        if task.isArchived { return "archivebox" }
        if task.isSnoozed(at: now) { return "zzz" }
        if task.isStarted(at: now) { return "play.circle" }
        if task.isAwaitingPlace { return "mappin.and.ellipse" }
        return task.isOutstanding(at: now) ? "bell.fill" : "clock"
    }

    private var statusColor: Color {
        if task.isSnoozed(at: now) { return .indigo }
        if task.isStarted(at: now) { return .blue }
        return task.isOutstanding(at: now) ? .orange : .secondary
    }
}
