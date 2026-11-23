import SwiftUI

struct PlaylistsView: View {
    @EnvironmentObject var state: AppState
    @State private var playlists: [MAPlaylist] = []

    // 配置の作り直し（2026-11-23）：3列の小さなタイル＋名前の重ね書きをやめ、
    // 2列の大きなタイルにし、名前はジャケットの下に独立して置く（カタログ型）。
    private let columns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16),
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(playlists) { playlist in
                        NavigationLink {
                            PlaylistTracksView(playlist: playlist)
                        } label: {
                            PlaylistTile(playlist: playlist)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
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

/// One catalog-style entry: a large square artwork with the playlist
/// name set below it (not overlaid), so the artwork stays clean and the
/// name reads at full contrast.
struct PlaylistTile: View {
    let playlist: MAPlaylist

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(playlist.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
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
                    header
                    Button {
                        Task { await state.playPlaylistShuffled(playlist) }
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "shuffle")
                            Text("シャッフル再生").bold()
                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(appAccentDeep)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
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
                            .padding(.vertical, 10)
                    }
                    Divider().padding(.leading, 86)
                }
            }
            }
        }
        .navigationTitle(playlist.name)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .task { await load() }
    }

    // 曲一覧の頭に、プレイリストの顔（ジャケット＋名前＋曲数）を置く。
    private var header: some View {
        HStack(spacing: 14) {
            Group {
                if let s = playlist.imageURL, let url = URL(string: s) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let img): img.resizable().scaledToFill()
                        default: headerPlaceholder
                        }
                    }
                } else {
                    headerPlaceholder
                }
            }
            .frame(width: 64, height: 64)
            .background(Color.white.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text("\(tracks.count) 曲")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var headerPlaceholder: some View {
        Image(systemName: "music.note.list")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
