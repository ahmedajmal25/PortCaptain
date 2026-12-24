import SwiftUI

@main struct PortCaptainApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        MenuBarExtra("PortCaptain", systemImage: "powerplug") { ContentView(model: model) }
            .menuBarExtraStyle(.window)
    }
}
