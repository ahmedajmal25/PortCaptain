import SwiftUI

@main struct PortCaptainApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        MenuBarExtra { ContentView(model: model) } label: { Image(nsImage: Logo.menuBar).accessibilityLabel("PortCaptain") }
            .menuBarExtraStyle(.window)
    }
}
