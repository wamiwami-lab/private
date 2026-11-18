import SwiftUI

@main
struct MusicApp: App {
    @StateObject private var state = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .task {
                    await state.connect()
                }
                .onChange(of: scenePhase) { _, phase in
                    // Backgrounding suspends the app and kills the
                    // sockets; rebuild them when the user comes back.
                    if phase == .active {
                        Task { await state.reconnectIfNeeded() }
                    }
                }
        }
    }
}
