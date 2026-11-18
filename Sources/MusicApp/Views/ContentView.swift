import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        TabView(selection: $state.selectedTab) {
            NowPlayingView()
                .tabItem { Label("再生中", systemImage: "play.circle") }
                .tag(0)
            SearchView()
                .tabItem { Label("検索", systemImage: "magnifyingglass") }
                .tag(1)
            PlaylistsView()
                .tabItem { Label("プレイリスト", systemImage: "music.note.list") }
                .tag(2)
            QueueView()
                .tabItem { Label("キュー", systemImage: "list.number") }
                .tag(3)
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape") }
                .tag(4)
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
