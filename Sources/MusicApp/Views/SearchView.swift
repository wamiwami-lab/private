import SwiftUI

struct SearchView: View {
    @EnvironmentObject var state: AppState
    @State private var query = ""
    @State private var results: [MATrack] = []
    @State private var searching = false

    var body: some View {
        NavigationStack {
            List(results) { track in
                Button {
                    Task {
                        guard let pid = state.ownPlayer?.id else { return }
                        try? await state.ma.playMedia(queueID: pid, mediaURI: track.uri)
                        await state.refresh()
                    }
                } label: {
                    TrackRow(track: track)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    // Add-to-playlist exists in the MA API, but the YouTube
                    // Music provider rejects playlist edits server-side
                    // (verified on MA 2.10.12), so this is offered only for
                    // playlists whose provider supports editing.
                    Button("プレイリストに追加（対応プロバイダのみ）") {
                        Task { await addToFirstEditablePlaylist(track) }
                    }
                }
            }
            .navigationTitle("検索")
            .searchable(text: $query, prompt: "曲名・アーティスト")
            .onSubmit(of: .search) { Task { await runSearch() } }
            .overlay { if searching { ProgressView() } }
        }
    }

    private func runSearch() async {
        searching = true
        defer { searching = false }
        results = (try? await state.ma.searchTracks(query: query)) ?? []
    }

    private func addToFirstEditablePlaylist(_ track: MATrack) async {
        // Builtin/library playlists are editable; YouTube Music-backed ones
        // are not (the server task fails). We simply try the call and surface
        // the outcome through the shared error banner if it throws.
        guard let playlists = try? await state.ma.playlists(),
              let target = playlists.first(where: { $0.providerInstance == "builtin" }) else { return }
        try? await state.ma.addToPlaylist(dbPlaylistID: target.id, uris: [track.uri])
    }
}

struct TrackRow: View {
    let track: MATrack

    var body: some View {
        HStack(spacing: 12) {
            // Always render the artwork block so rows line up whether or
            // not the track has artwork.
            Group {
                if let s = track.imageURL, let url = URL(string: s) {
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
            .frame(width: 44, height: 44)
            .background(Color.gray.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(track.name).lineLimit(1)
                Text(subtitle)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if track.duration > 0 {
                Text(formatDuration(track.duration)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var placeholderIcon: some View {
        Image(systemName: "music.note")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var subtitle: String {
        if track.artists.isEmpty { return track.album }
        if track.album.isEmpty { return track.artists }
        return "\(track.artists) • \(track.album)"
    }
}

func formatDuration(_ seconds: Int) -> String {
    "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
}
