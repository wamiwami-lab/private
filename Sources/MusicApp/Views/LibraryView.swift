import SwiftUI

/// Saved library: tracks the user explicitly downloaded through the
/// direct route. Files live in Documents (never purged), so rows here
/// play fully offline. Saving happens from the Now Playing screen's
/// download button; this view lists, plays and deletes them.
struct LibraryView: View {
    @EnvironmentObject var state: AppState

    private var player: DirectPlayer { state.direct }

    var body: some View {
        NavigationStack {
            Group {
                if !state.directMode {
                    ContentUnavailableView(
                        "直接再生がOFFです",
                        systemImage: "arrow.down.circle",
                        description: Text("設定タブで「直接再生（MAを経由しない）」をONにすると、保存した曲をここで再生できます。")
                    )
                } else if player.savedTracks.isEmpty {
                    ContentUnavailableView(
                        "保存した曲はまだありません",
                        systemImage: "arrow.down.circle",
                        description: Text("直接再生で曲を流して、再生中の画面にある ↓ ボタンを押すと保存されます。保存した曲はオフラインでも再生できます。")
                    )
                } else {
                    List {
                        Section {
                            ForEach(Array(player.savedTracks.enumerated()), id: \.element.id) { idx, track in
                                LibraryRow(track: track, isCurrent: track.videoId == player.currentTrack?.videoId)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        Task { await state.playDirectList(player.savedTracks, index: idx) }
                                    }
                            }
                            .onDelete { offsets in
                                for i in offsets {
                                    player.removeFromLibrary(player.savedTracks[i])
                                }
                            }
                        }
                        .listRowBackground(Color.white.opacity(0.06))
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background { AppBackground() }
            .navigationTitle("保存済み")
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}

private struct LibraryRow: View {
    let track: DirectTrack
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 14) {
            artwork
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(track.title).lineLimit(1)
                        .fontWeight(isCurrent ? .bold : .regular)
                    if isCurrent {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption).foregroundStyle(appAccentOn)
                    }
                }
                HStack(spacing: 6) {
                    if !track.artist.isEmpty {
                        Text(track.artist).lineLimit(1)
                    }
                    if track.duration > 0 {
                        Text(formatDuration(track.duration))
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var artwork: some View {
        Group {
            if let s = track.thumbnailURL, let url = URL(string: s) {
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
        .frame(width: 52, height: 52)
        .background(Color.white.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var placeholderIcon: some View {
        Image(systemName: "music.note")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
