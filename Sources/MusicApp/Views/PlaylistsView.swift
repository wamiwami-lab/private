import SwiftUI

struct PlaylistsView: View {
    @EnvironmentObject var state: AppState
    @State private var playlists: [MAPlaylist] = []

    var body: some View {
        NavigationStack {
            List(playlists) { playlist in
                NavigationLink {
                    PlaylistTracksView(playlist: playlist)
                } label: {
                    PlaylistRow(playlist: playlist)
                }
            }
            .navigationTitle("プレイリスト")
            .task { await load() }
            .refreshable { await load() }
        }
    }

    private func load() async {
        let fetched = (try? await state.ma.playlists()) ?? []
        // Most recently played first (timestamps recorded when a playlist
        // is started from this app); never-played ones keep MA's order.
        let lastPlayed = MAClient.playlistLastPlayed()
        playlists = fetched.enumerated()
            .sorted { a, b in
                let ta = lastPlayed[a.element.id] ?? 0
                let tb = lastPlayed[b.element.id] ?? 0
                return ta != tb ? ta > tb : a.offset < b.offset
            }
            .map { $0.element }
    }
}

struct PlaylistRow: View {
    let playlist: MAPlaylist

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let s = playlist.imageURL, let url = URL(string: s) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let img): img.resizable().scaledToFill()
                        default: placeholderIcon
                        }
                    }
                } else {
                    placeholderIcon
                }
            }
            .frame(width: 48, height: 48)
            .background(Color.gray.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(playlist.name).lineLimit(2)
        }
    }

    private var placeholderIcon: some View {
        Image(systemName: "music.note.list")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PlaylistTracksView: View {
    @EnvironmentObject var state: AppState
    let playlist: MAPlaylist
    @State private var tracks: [MATrack] = []
    @State private var loading = true

    var body: some View {
        List {
            if loading {
                ProgressView("読み込み中…")
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                Button {
                    // Play this specific track; the rest of the playlist
                    // follows in the queue (implemented in MAClient).
                    Task {
                        try? await state.ma.playPlaylistTrack(playlist: playlist, trackIndex: index)
                        await state.refresh()
                    }
                } label: {
                    TrackRow(track: track)
                }
                .buttonStyle(.plain)
            }
        }
        .navigationTitle(playlist.name)
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        guard let pid = playlist.providerItemID, let inst = playlist.providerInstance else {
            tracks = []
            return
        }
        tracks = (try? await state.ma.playlistTracks(itemID: pid, providerInstance: inst, limit: 500)) ?? []
    }
}
