import SwiftUI

@main
struct MusicApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .task {
                    await state.connect()
                }
        }
    }
}
