import NagKit
import SwiftUI

struct MainView: View {
    @Environment(MacModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.section) {
                Label("Nags", systemImage: "bell.badge.fill").tag(MacModel.Section.nags)
                Label("Lists", systemImage: "checklist").tag(MacModel.Section.lists)
                Label("Locks", systemImage: "lock.fill").tag(MacModel.Section.locks)
                Label("Weekly review", systemImage: "chart.bar.xaxis").tag(MacModel.Section.review)
                Label("Settings", systemImage: "gearshape").tag(MacModel.Section.settings)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            switch model.section {
            case .nags: MacNagsView()
            case .lists: MacListsView()
            case .locks: MacLocksView()
            case .review: MacReviewView()
            case .settings: MacSettingsView()
            }
        }
        .tint(.orange)
        .sheet(item: $model.unlockRequest) { item in
            MacUnlockView(profileID: item.id)
        }
        .sheet(item: $model.incoming) { item in
            MacTaskEditor(draft: item.draft)
        }
    }
}
