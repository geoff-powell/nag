import NagKit
import SwiftUI

/// Repeats › Custom on its own screen, for editors with no room to show it inline.
struct FrequencyView: View {
    @Binding var task: NagTask

    var body: some View {
        Form {
            CustomScheduleSections(task: $task)
        }
        .navigationTitle("Frequency")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A custom schedule: set times on chosen days, or a time window with a reminder every few minutes.
struct CustomScheduleSections: View {
    @Binding var task: NagTask
    @Environment(\.calendar) private var calendar
    @State private var savedTimes: [NagTime]?

    private static let intervals = [5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240]

    private enum Mode: Hashable {
        case times
        case window
    }

    var body: some View {
        Section {
            Picker("When", selection: modeBinding.animation(Motion.list)) {
                Text("At set times").tag(Mode.times)
                Text("During a time window").tag(Mode.window)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .accessibilityIdentifier("schedule.mode")
        } header: {
            Text("When")
        }

        if task.window != nil {
            windowSection
        } else {
            timesSection
        }
    }

    private var modeBinding: Binding<Mode> {
        Binding(
            get: { task.window == nil ? .times : .window },
            set: { mode in
                switch mode {
                case .window:
                    if task.window == nil { savedTimes = task.times }
                    let first = task.times.first
                    task.setWindow(NagWindow(
                        startMinute: first?.minute ?? 9 * 60 + 30,
                        endMinute: min((first?.minute ?? 9 * 60 + 30) + 450, 1439),
                        weekdays: first?.weekdays ?? [2, 3, 4, 5, 6]
                    ))
                case .times:
                    task.window = nil
                    if let saved = savedTimes, !saved.isEmpty { task.times = saved }
                    savedTimes = nil
                }
            }
        )
    }

    private var window: Binding<NagWindow> {
        Binding(
            get: { task.window ?? NagWindow() },
            set: { task.setWindow($0) }
        )
    }

    private var windowSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Space.s) {
                WeekdayPicker(selection: window.weekdays)
                HStack(spacing: Space.m) {
                    quickPick("Weekdays", [2, 3, 4, 5, 6])
                    quickPick("Every day", Set(1...7))
                    quickPick("Weekends", [1, 7])
                }
                .font(.subheadline)
            }
            .padding(.vertical, Space.xs)
            DatePicker("From", selection: minuteBinding(window.startMinute), displayedComponents: .hourAndMinute)
                .accessibilityIdentifier("window.from")
            DatePicker("To", selection: minuteBinding(window.endMinute), displayedComponents: .hourAndMinute)
                .accessibilityIdentifier("window.to")
            Picker("Every", selection: window.intervalMinutes) {
                ForEach(NagStyleChoices.minutes(Self.intervals, including: window.wrappedValue.intervalMinutes), id: \.self) {
                    Text(NagFormat.minutes($0)).tag($0)
                }
            }
            .accessibilityIdentifier("window.every")
        } header: {
            Text("Days and hours")
        } footer: {
            Text(window.wrappedValue.summary(calendar: calendar))
                .foregroundStyle(window.wrappedValue.isValid ? Color.secondary : Color.red)
                .contentTransition(.numericText())
                .animation(Motion.quick, value: window.wrappedValue)
                .accessibilityIdentifier("window.summary")
        }
    }

    private func quickPick(_ title: String, _ days: Set<Int>) -> some View {
        Button(title) {
            withAnimation(Motion.quick) { window.wrappedValue.weekdays = days }
        }
        .buttonStyle(.borderless)
        .fontWeight(window.wrappedValue.weekdays == days ? .semibold : .regular)
    }

    private var timesSection: some View {
        Section {
            ForEach($task.times) { $time in
                VStack(alignment: .leading, spacing: Space.s) {
                    DatePicker("Time", selection: minuteBinding($time.minute), displayedComponents: .hourAndMinute)
                    WeekdayPicker(selection: $time.weekdays)
                }
                .padding(.vertical, Space.xs)
            }
            .onDelete { offsets in
                withAnimation(Motion.list) { task.times.remove(atOffsets: offsets) }
            }
            Button("Add time", systemImage: "plus") {
                withAnimation(Motion.list) {
                    task.times.append(NagTime(minute: task.times.last.map { ($0.minute + 60) % 1440 } ?? 9 * 60))
                }
            }
        } header: {
            Text("Times")
        } footer: {
            Group {
                if !task.hasValidSchedule {
                    Text("Add at least one time, and pick at least one day for each.")
                        .foregroundStyle(.red)
                } else {
                    Text("Nags at each time on its days. Swipe a time to remove it.")
                }
            }
            .animation(Motion.quick, value: task.hasValidSchedule)
        }
    }

    private func minuteBinding(_ minute: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                calendar.date(bySettingHour: minute.wrappedValue / 60, minute: minute.wrappedValue % 60, second: 0, of: .now) ?? .now
            },
            set: {
                let parts = calendar.dateComponents([.hour, .minute], from: $0)
                minute.wrappedValue = (parts.hour ?? 9) * 60 + (parts.minute ?? 0)
            }
        )
    }
}
