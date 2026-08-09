import SwiftUI

struct PotliJiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var environment = AppEnvironment.shared

    var body: some Scene {
        Settings {
            AppSettingsRootView(registry: environment.moduleRegistry)
        }
        .windowResizability(.contentSize)
    }
}
