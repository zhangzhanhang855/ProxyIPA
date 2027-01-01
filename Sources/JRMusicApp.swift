import SwiftUI

@main
struct JRMusicApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var library = LibraryController()

    var body: some Scene {
        WindowGroup {
            MusicRootView(library: library)
                .preferredColorScheme(library.state.appearance == "dark" ? .dark : .light)
                .tint(accent)
                .onChange(of: phase) { _, phase in
                    if phase != .active { library.saveCheckpoint() }
                }
        }
    }

    private var accent: Color {
        switch library.state.accent {
        case "purple": .purple
        case "blue": .blue
        case "green": .mint
        case "orange": .orange
        case "magenta": .pink.opacity(0.8)
        default: .pink
        }
    }
}
