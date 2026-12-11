import SwiftUI

public struct MainWindowView: View {
    @ObservedObject public var coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        NavigationSplitView {
            List(GigaTab.allCases, selection: $coordinator.selectedTab) { tab in
                Label(tab.rawValue, systemImage: tab == .recording ? "waveform.circle" : "gearshape")
                    .tag(tab)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 230)
        } detail: {
            switch coordinator.selectedTab {
            case .recording:
                RecordingTabView(coordinator: coordinator)
            case .settings:
                SettingsView(coordinator: coordinator)
            }
        }
        .frame(minWidth: 880, minHeight: 560)
    }
}
