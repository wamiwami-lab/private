import SwiftUI

struct PlaylistsView: View {
    @EnvironmentObject var state: AppState
    @State private var playlists: [MAPlaylist] = []

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(playlists) { playlist in
                        NavigationLink {
                            PlaylistTracksView(playlist: playlist)
                        } label: {
                            PlaylistTile(playlist: playlist)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
                }
            }
            .navigationTitle("プレイリスト")
            .toolbarColorScheme(.dark, for: .navigationBar)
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

/// One square tile in the playlist grid: artwork filling the square,
/// the playlist name overlaid at the bottom over a dark gradient
/// (YouTube Music style).
struct PlaylistTile: View {
    let playlist: MAPlaylist

    var body: some View {
        Color.white.opacity(0.10)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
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
            .overlay(alignment: .bottomLeading) {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(colors: [.clear, .black.opacity(0.65)],
                                   startPoint: .center, endPoint: .bottom)
                    Text(playlist.name)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var placeholderIcon: some View {
        Image(systemName: "music.note.list")
            .font(.largeTitle)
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
        ZStack {
            AppBackground()
            ScrollView {
            LazyVStack(spacing: 0) {
                if loading {
                    ProgressView("読み込み中…")
                        .tint(.white)
                        .padding()
                }
                if !tracks.isEmpty {
                    Button {
                        Task { await state.playPlaylistShuffled(playlist) }
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "shuffle")
                            Text("シャッフル再生").bold()
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(appAccentDeep)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    FlashRow {
                        // Play this specific track; the rest of the playlist
                        // follows in the queue (implemented in MAClient).
                        Task {
                            await state.playPlaylist(playlist, trackIndex: index)
                        }
                    } content: {
                        TrackRow(track: track)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    }
                    Divider().padding(.leading, 72)
                }
            }
            }
        }
        .navigationTitle(playlist.name)
        .toolbarColorScheme(.dark, for: .navigationBar)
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
