import NagKit
import SwiftUI

struct MacSettingsView: View {
    @Environment(MacModel.self) private var model
    @Environment(AppUpdater.self) private var updater
    @AppStorage(NagPanelController.showPanelKey) private var showNagPanel = true
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Notifications", value: notificationLabel)
                HStack {
                    if model.notificationStatus == .notDetermined {
                        Button("Allow notifications") { Task { await model.requestNotifications() } }
                    }
                    Button("Open Notification Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("Send a test nag") {
                        Task { await NotificationSync.alert(title: "This is a nag", body: "If you can see this, Nag can reach you.") }
                    }
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text("Set Nag's alert style to Persistent in System Settings so nags stay on screen until you deal with them.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Show the nag panel while nags are due", isOn: $showNagPanel)
                    .onChange(of: showNagPanel) { model.tick() }
                Toggle("Take over from my iPhone while I'm using this Mac", isOn: settingBinding(\.deviceHandoff))
                Toggle("Open at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { loginError = model.setLaunchAtLogin($0) }
                ))
                if let loginError {
                    Text(loginError).foregroundStyle(.red)
                }
            } header: {
                Text("On this Mac")
            } footer: {
                Text("The nag panel sits in the corner of the screen until everything due is done. \(DeviceHandoff.explanation) Open at login keeps locks working after a restart.")
                    .foregroundStyle(.secondary)
            }

            MacPlacesSection()

            Section("Quiet hours") {
                Toggle("Quiet hours", isOn: quietHoursBinding(\.enabled))
                if model.state.settings.quietHours.enabled {
                    DatePicker("From", selection: minuteBinding(\.startMinute), displayedComponents: .hourAndMinute)
                    DatePicker("Until", selection: minuteBinding(\.endMinute), displayedComponents: .hourAndMinute)
                }
            }

            Section {
                LabeledContent("Focus filter", value: focusFilterLabel)
            } footer: {
                Text("In System Settings > Focus, pick a Focus and add a Nag filter to turn on locks, quiet less urgent nags or switch quiet hours on while it's active.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Nag tone", selection: settingBinding(\.nagTone)) {
                    ForEach(NagTone.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            } footer: {
                Text(model.state.settings.nagTone.explanation)
                    .foregroundStyle(.secondary)
            }

            if model.assistant.status != .unsupported {
                Section {
                    Toggle("Use Apple Intelligence", isOn: settingBinding(\.useAppleIntelligence))
                        .disabled(!model.assistant.isAvailable)
                } footer: {
                    Text(model.assistant.status.settingsFooter)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Stepper(
                    "Emergency unlocks: \(model.state.settings.emergencyUnlocksPerMonth) a month",
                    value: settingBinding(\.emergencyUnlocksPerMonth),
                    in: 0...10
                )
                .disabled(model.state.anyLockEngaged)
            } footer: {
                Text(model.state.anyLockEngaged ? "Can't be changed while a lock is on." : "")
                    .foregroundStyle(.secondary)
            }

            MacTagsSection()

            updatesSection

            MCPSettingsSection()

            Section {
                Label("Nags, lists, quiet hours and the weekly review sync with Nag on your iPhone through iCloud. Locks and other settings stay on each device.", systemImage: "icloud")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .task { await model.refreshPermissions() }
    }

    @ViewBuilder
    private var updatesSection: some View {
        @Bindable var updater = updater
        Section {
            LabeledContent("Version", value: updater.version)
            if updater.phase != .unavailable {
                Toggle("Check for updates automatically", isOn: $updater.automaticallyChecks)
                LabeledContent("Status", value: updateStatus)
                HStack {
                    if case .ready(let version) = updater.phase {
                        Button("Restart to update to \(version)") { updater.restartToUpdate() }
                            .disabled(model.strictEngagedLock != nil)
                    }
                    Button("Check for updates") { updater.checkNow() }
                        .disabled(!updater.canCheck || updater.phase == .checking || updater.isReady)
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Text(updatesFooter)
                .foregroundStyle(.secondary)
        }
    }

    private var updateStatus: String {
        switch updater.phase {
        case .unavailable: "Off in development builds"
        case .idle: updater.lastChecked.map { "Checked \($0.formatted(.relative(presentation: .named)))" } ?? "Checks every few hours"
        case .checking: "Checking…"
        case .upToDate: "Nag is up to date"
        case .ready(let version): "Version \(version) is ready"
        case .failed(let message): "Couldn't check: \(message)"
        }
    }

    private var updatesFooter: String {
        if model.strictEngagedLock != nil, updater.isReady {
            return "The update waits until the strict lock is off. Nag can't restart while it's on."
        }
        return "Nag downloads updates in the background and asks before installing. If you don't restart, the update installs the next time Nag quits."
    }

    private var focusFilterLabel: String {
        let filter = model.state.settings.focusFilter
        guard filter.isActive else { return "Not active" }
        let names = model.state.profiles.filter { filter.lockIDs.contains($0.id) }.map(\.name)
        return FocusFilterSummary.make(lockNames: names, minimumUrgency: filter.minimumUrgency, quietHours: filter.quietHours).title
    }

    private var notificationLabel: String {
        switch model.notificationStatus {
        case .authorized: "Allowed"
        case .denied: "Off — turn on in System Settings"
        case .provisional, .ephemeral: "Quiet"
        default: "Not asked yet"
        }
    }

    private func settingBinding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.state.settings[keyPath: keyPath] },
            set: { value in model.updateSettings { $0[keyPath: keyPath] = value } }
        )
    }

    private func quietHoursBinding<Value>(_ keyPath: WritableKeyPath<QuietHours, Value>) -> Binding<Value> {
        Binding(
            get: { model.state.settings.quietHours[keyPath: keyPath] },
            set: { value in
                var quietHours = model.state.settings.quietHours
                quietHours[keyPath: keyPath] = value
                model.updateSettings { $0.setQuietHours(quietHours, at: .now) }
            }
        )
    }

    private func minuteBinding(_ keyPath: WritableKeyPath<QuietHours, Int>) -> Binding<Date> {
        Binding(
            get: {
                let minute = model.state.settings.quietHours[keyPath: keyPath]
                return model.calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now) ?? .now
            },
            set: { date in
                let parts = model.calendar.dateComponents([.hour, .minute], from: date)
                var quietHours = model.state.settings.quietHours
                quietHours[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                model.updateSettings { $0.setQuietHours(quietHours, at: .now) }
            }
        )
    }
}
