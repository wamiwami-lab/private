import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject var state: AppState
    @State private var showQueue = false

    // 案A「ジャケットが主役」: 地色はアートワークの色に染め、文字と操作は白で静かに従える。
    private let accentOn = Color(red: 1.0, green: 0.70, blue: 0.36)

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundLayer
                ScrollView {
                    VStack(spacing: 20) {
                        artwork
                        VStack(spacing: 4) {
                            Text(state.queue.currentItemName.isEmpty ? "再生していません" : state.queue.currentItemName)
                                .font(.title2.bold())
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                            Text(state.queue.currentItemArtist)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.72))
                        }
                        if state.queue.duration > 0 {
                            progressBar
                        }
                        transport
                        HStack(spacing: 24) {
                            Button {
                                Task { await state.toggleShuffle() }
                            } label: {
                                Image(systemName: "shuffle")
                                    .foregroundStyle(state.queue.shuffleEnabled ? accentOn : .white.opacity(0.45))
                            }
                            Button {
                                Task { await state.cycleRepeat() }
                            } label: {
                                Image(systemName: state.queue.repeatMode == "one" ? "repeat.1" : "repeat")
                                    .foregroundStyle(state.queue.repeatMode == "off" ? .white.opacity(0.45) : accentOn)
                            }
                            Text(state.queue.repeatMode == "off" ? "" : state.queue.repeatMode)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.7))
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
                                    .foregroundStyle(.white.opacity(0.65))
                                Image(systemName: "chevron.up")
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                        Text(state.sendspin.statusText)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding()
                }
            }
            .navigationTitle("MusicApp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .sheet(isPresented: $showQueue) {
                QueueView()
            }
        }
    }

    // 地は全画面共通の AppBackground（アートワークで染まる背景）を使う。
    private var backgroundLayer: some View {
        AppBackground()
    }

    private var progressBar: some View {
        VStack(spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white)
                        .frame(width: geo.size.width * CGFloat(min(state.queue.elapsed, state.queue.duration) / state.queue.duration))
                }
            }
            .frame(height: 4)
            HStack {
                Text(timeText(state.queue.elapsed))
                Spacer()
                Text("-" + timeText(max(state.queue.duration - state.queue.elapsed, 0)))
            }
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.65))
        }
        .padding(.horizontal)
    }

    private func timeText(_ t: Double) -> String {
        let s = Int(t.rounded())
        return "\(s / 60):\(String(format: "%02d", s % 60))"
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
        .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
    }

    // ジャケットがないときの仮ジャケット。試作Aの色（アンバー→橙→プラム）の
    // グラデーションで、グレーの無地にしない。
    private var placeholderArt: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(LinearGradient(
                colors: [Color(red: 0.96, green: 0.66, blue: 0.24),
                         Color(red: 0.89, green: 0.34, blue: 0.18),
                         Color(red: 0.48, green: 0.18, blue: 0.55)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Image(systemName: "music.note").font(.system(size: 64)).foregroundStyle(.white.opacity(0.85)))
    }

    private var transport: some View {
        HStack(spacing: 32) {
            Button { Task { await state.previous() } } label: {
                Image(systemName: "backward.fill")
            }
            Button { Task { await state.playPause() } } label: {
                ZStack {
                    Circle().fill(.white.opacity(0.16)).frame(width: 78, height: 78)
                    Image(systemName: state.queue.state == "playing" ? "pause.fill" : "play.fill")
                        .font(.system(size: 34))
                }
            }
            Button { Task { await state.next() } } label: {
                Image(systemName: "forward.fill")
            }
            Button { Task { await state.stop() } } label: {
                Image(systemName: "stop.fill")
            }
        }
        .font(.title)
        .foregroundStyle(.white)
    }

    private var volumeRow: some View {
        HStack {
            Image(systemName: "speaker.wave.1")
            Slider(value: $state.volume, in: 0...100, step: 1) { editing in
                if !editing { Task { await state.applyVolume() } }
            }
            .tint(.white)
            Image(systemName: "speaker.wave.3")
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal)
    }
}
