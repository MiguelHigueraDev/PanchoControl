import SwiftUI

enum AppTab: Hashable {
    case flight
    case missions
    case connection
    case log
}

struct RootView: View {
    @Bindable var controller: PanchoController
    @State private var selectedTab: AppTab = .connection

    var body: some View {
        TabView(selection: $selectedTab) {
            FlightMapView(
                controller: controller,
                onOpenMissions: { selectedTab = .missions }
            )
            .tabItem {
                Label("Vuelo", systemImage: "location.north.circle.fill")
            }
            .tag(AppTab.flight)

            MissionsView(
                controller: controller,
                onOpenFlight: { selectedTab = .flight }
            )
            .tabItem {
                Label("Misiones", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
            }
            .tag(AppTab.missions)

            ConnectionView(controller: controller)
                .tabItem {
                    Label("RC-N3", systemImage: "antenna.radiowaves.left.and.right")
                }
                .tag(AppTab.connection)

            LogView(controller: controller)
                .tabItem {
                    Label("Log", systemImage: "doc.text.magnifyingglass")
                }
                .tag(AppTab.log)
        }
        .tint(.blue)
        .onAppear {
            if controller.isConnected {
                selectedTab = .flight
            } else if MFiTransport.findDJIController() != nil {
                controller.connectRC()
            } else {
                selectedTab = .connection
            }
        }
        .onChange(of: controller.isConnected) { _, connected in
            withAnimation(.snappy) {
                selectedTab = connected ? .flight : .connection
            }
        }
    }
}
