import SwiftUI

public struct MainWindowView: View {
    @ObservedObject public var coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 16) {
                Label("Giga", systemImage: "waveform")
                    .font(.title.weight(.bold))
                    .padding(.leading, 16)
                    .padding(.top, 16)
                List(GigaTab.allCases, selection: $coordinator.selectedTab) { tab in
                Label(tab == .recording ? "Recordings" : "Settings", systemImage: tab == .recording ? "waveform.circle" : "gearshape")
                    .tag(tab)
            }
            }
            .navigationSplitViewColumnWidth(min: 132, ideal: 150, max: 180)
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
