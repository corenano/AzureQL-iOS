import SwiftUI

@main
struct AzureQLApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var theme = ThemeSettings()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .environmentObject(theme)
                .tint(theme.accent)
                .preferredColorScheme(theme.colorScheme)
        }
    }
}
