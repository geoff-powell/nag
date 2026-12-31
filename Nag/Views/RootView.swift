import NagKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.fixedNow) private var fixedNow

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            Tab("Nags", systemImage: "bell.badge.fill", value: Router.Tab.nags) {
                NagListView()
            }
            .badge(model.outstandingCount(at: fixedNow ?? .now))

            Tab("Lists", systemImage: "checklist", value: Router.Tab.lists) {
                ListsView()
            }

            Tab("Locks", systemImage: "lock.fill", value: Router.Tab.locks) {
                LockListView()
            }

            Tab("Settings", systemImage: "gearshape.fill", value: Router.Tab.settings) {
                SettingsView()
            }
        }
        .tint(.orange)
        // Every completion and unlock in the app's UI reports here, wherever it happened.
        .celebrationFeedback(model.celebration)
        .sheet(item: $router.unlock) { item in
            UnlockView(profileID: item.id)
        }
        .sheet(item: $router.proof) { item in
            TaskProofSheet(taskID: item.id)
        }
        .sheet(item: $router.routine) { item in
            RoutineView(taskID: item.id)
        }
        .sheet(item: $router.incoming) { item in
            TaskEditorView(draft: item.draft)
        }
        .sheet(isPresented: $router.newNag) {
            TaskEditorView(task: nil)
        }
        .sheet(isPresented: $router.buddy) {
            NavigationStack {
                BuddyView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { router.buddy = false }
                        }
                    }
            }
        }
        .alert("Couldn't open that link", isPresented: hasLinkError) {
            Button("OK") { router.linkError = nil }
        } message: {
            Text(router.linkError ?? "")
        }
        .fullScreenCover(isPresented: needsOnboarding) {
            OnboardingView()
        }
    }

    private var hasLinkError: Binding<Bool> {
        Binding(
            get: { router.linkError != nil },
            set: { if !$0 { router.linkError = nil } }
        )
    }

    private var needsOnboarding: Binding<Bool> {
        Binding(
            get: { !model.state.settings.hasOnboarded },
            set: { _ in }
        )
    }
}
