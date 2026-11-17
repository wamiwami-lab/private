import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        TabView {
            NowPlayingView()
                .tabItem { Label("再生中", systemImage: "play.circle") }
            SearchView()
                .tabItem { Label("検索", systemImage: "magnifyingglass") }
            PlaylistsView()
                .tabItem { Label("プレイリスト", systemImage: "music.note.list") }
            QueueView()
                .tabItem { Label("キュー", systemImage: "list.number") }
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
        }
        .alert("エラー", isPresented: Binding(
            get: { state.errorText != nil },
            set: { if !$0 { state.errorText = nil } }
        )) {
            Button("OK") { state.errorText = nil }
        } message: {
            Text(state.errorText ?? "")
        }
    }
}
