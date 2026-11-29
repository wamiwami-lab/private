import SwiftUI

/// Queue view for the direct route: a plain list of the DirectPlayer
/// queue. Tapping a row jumps playback to that track. (No reorder or
/// delete in v1 — the queue is rebuilt by starting a new list.)
struct DirectQueueView: View {
    @EnvironmentObject var state: AppState

    private var player: DirectPlayer { state.direct }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(player.queue.enumerated()), id: \.element.id) { idx, track in
                        DirectQueueRow(track: track, isCurrent: idx == player.currentIndex)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                Task { await player.playAt(queueIndex: idx) }
                            }
                    }
                }
                .listRowBackground(Color.white.opacity(0.06))
            }
            .scrollContentBackground(.hidden)
            .background { AppBackground() }
            .navigationTitle("キュー（直接再生）")
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}

private struct DirectQueueRow: View {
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
