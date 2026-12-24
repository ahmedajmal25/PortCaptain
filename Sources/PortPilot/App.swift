import SwiftUI

@main struct PortPilotApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        MenuBarExtra("PortPilot", systemImage: "powerplug") { ContentView(model: model) }
            .menuBarExtraStyle(.window)
    }
}
