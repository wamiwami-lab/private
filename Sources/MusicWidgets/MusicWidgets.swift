import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MusicWidgets: WidgetBundle {
    var body: some Widget {
        MusicLiveActivity()
    }
}

struct MusicLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MusicActivityAttributes.self) { context in
            LockScreenView(state: context.state)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    YachiyoView(state: context.state, size: 46)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(context.state.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(context.state.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedWaveform(state: context.state)
                }
            } compactLeading: {
                YachiyoView(state: context.state, size: 22)
            } compactTrailing: {
                MiniWaveform(state: context.state)
            } minimal: {
                YachiyoView(state: context.state, size: 20)
            }
        }
    }
}

// MARK: - Pixel Yachiyo

/// The pixel-art Yachiyo. While playing she shows the animfx
/// animation frames: the app derives the frame from the playback
/// position and pushes it in the content state (at most once per
/// second), and the notes / sparkles are baked into the frames
/// themselves. While paused she idles and blinks every few seconds.
/// The sprites sit on black, which is exactly the island's
/// background, so the square edges disappear there.
struct YachiyoView: View {
    let state: MusicActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        Group {
            if state.isPlaying {
                Image(uiImage: YachiyoSprites.animFrame(state.frameIndex))
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .id(state.frameIndex)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.3), value: state.frameIndex)
            } else {
                TimelineView(.periodic(from: .now, by: 0.85)) { ctx in
                    let tick = Int(ctx.date.timeIntervalSince1970 / 0.85) % 4
                    Image(uiImage: tick == 2 ? YachiyoSprites.blinkImage : YachiyoSprites.idleImage)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                }
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Waveforms

private let mint = Color(red: 0.35, green: 0.95, blue: 0.7)

/// The compact island's 6-bar waveform, sampled around the live
/// playback position from the track's real peaks.
struct MiniWaveform: View {
    let state: MusicActivityAttributes.ContentState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
            let peaks = state.windowPeaks(at: ctx.date, count: 6)
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<peaks.count, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(mint)
                        .frame(width: 3, height: 3 + CGFloat(peaks[i]) / 255 * 13)
                }
            }
            .frame(height: 18)
            .opacity(state.isPlaying ? 1 : 0.45)
        }
    }
}

/// The expanded island's full-track waveform with a progress tint,
/// plus elapsed / duration labels.
struct ExpandedWaveform: View {
    let state: MusicActivityAttributes.ContentState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { ctx in
            let elapsed = state.elapsed(at: ctx.date)
            let frac = state.duration > 0 ? elapsed / state.duration : 0
            let bars = state.fullPeaks(count: 56)
            VStack(spacing: 4) {
                HStack(alignment: .center, spacing: 1.5) {
                    ForEach(0..<bars.count, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Double(i) / Double(bars.count) <= frac
                                  ? mint : Color.white.opacity(0.3))
                            .frame(width: 3, height: 3 + CGFloat(bars[i]) / 255 * 17)
                    }
                }
                .frame(height: 22)
                HStack {
                    Text(Self.mmss(elapsed))
                    Spacer()
                    Text(Self.mmss(state.duration))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    static func mmss(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Lock screen

struct LockScreenView: View {
    let state: MusicActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 10) {
            YachiyoView(state: state, size: 40)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 1) {
                Text(state.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(state.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            MiniWaveform(state: state)
        }
        .padding(12)
        .activityBackgroundTint(Color.black.opacity(0.6))
        .activitySystemActionForegroundColor(.white)
    }
}
