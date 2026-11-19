import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject var state: AppState
    @State private var showQueue = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    artwork
                VStack(spacing: 4) {
                    Text(state.queue.currentItemName.isEmpty ? "再生していません" : state.queue.currentItemName)
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)
                    Text(state.queue.currentItemArtist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if state.queue.duration > 0 {
                    ProgressView(value: min(state.queue.elapsed, state.queue.duration),
                                 total: state.queue.duration)
                        .padding(.horizontal)
                }
                transport
                HStack(spacing: 24) {
                    Button {
                        Task { await state.toggleShuffle() }
                    } label: {
                        Image(systemName: "shuffle")
                            .foregroundStyle(state.queue.shuffleEnabled ? .blue : .gray)
                    }
                    Button {
                        Task { await state.cycleRepeat() }
                    } label: {
                        Image(systemName: state.queue.repeatMode == "one" ? "repeat.1" : "repeat")
                            .foregroundStyle(state.queue.repeatMode == "off" ? .gray : .blue)
                    }
                    Text(state.queue.repeatMode == "off" ? "" : state.queue.repeatMode)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.title3)
                volumeRow
                Button {
                    showQueue = true
                } label: {
                    HStack {
                        Image(systemName: "list.number")
                        Text("キュー")
                        Spacer()
                        Text("\(state.queue.items) 曲")
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.up")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                Text(state.sendspin.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle("MusicApp")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showQueue) {
                QueueView()
            }
        }
    }

    private var artwork: some View {
        Group {
            if let urlString = state.queue.currentImageURL, let url = URL(string: urlString) {
                AsyncImage(url: url) { img in
                    img.resizable().scaledToFit()
                } placeholder: {
                    placeholderArt
                }
            } else {
                placeholderArt
            }
        }
        .frame(width: 340, height: 340)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(radius: 8)
    }

    private var placeholderArt: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(.quaternary)
            .overlay(Image(systemName: "music.note").font(.system(size: 64)).foregroundStyle(.secondary))
    }

    private var transport: some View {
        HStack(spacing: 32) {
            Button { Task { await state.previous() } } label: {
                Image(systemName: "backward.fill")
            }
            Button { Task { await state.playPause() } } label: {
                Image(systemName: state.queue.state == "playing" ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 56))
            }
            Button { Task { await state.next() } } label: {
                Image(systemName: "forward.fill")
            }
            Button { Task { await state.stop() } } label: {
                Image(systemName: "stop.fill")
            }
        }
        .font(.title)
    }

    private var volumeRow: some View {
        HStack {
            Image(systemName: "speaker.wave.1")
            Slider(value: $state.volume, in: 0...100, step: 1) { editing in
                if !editing { Task { await state.applyVolume() } }
            }
            Image(systemName: "speaker.wave.3")
        }
        .padding(.horizontal)
    }
}
