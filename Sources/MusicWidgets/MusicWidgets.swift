import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MusicWidgets: WidgetBundle {
    init() {
        // Register the flipbook mask font in this process before any
        // Live Activity view is rendered (see YachiyoMaskFont).
        _ = YachiyoMaskFont.isAvailable
    }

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
                    VStack(spacing: 4) {
                        ExpandedWaveform(state: context.state)
                        FlipbookStringView(state: context.state, fontSize: 28)
                    }
                }
            } compactLeading: {
                RotationImageView(state: context.state, size: 22)
            } compactTrailing: {
                MiniWaveform(state: context.state)
            } minimal: {
                RotationImageView(state: context.state, size: 30)
            }
        }
    }
}

// MARK: - Pixel Yachiyo

/// The pixel-art Yachiyo for the expanded island's leading
/// region and the lock screen's header row. (The compact
/// leading and minimal regions show the rotating illustration
/// instead - see RotationImageView.) While playing she shows
/// the first animfx frame as a still: the single-cell glyph
/// window that used to
/// animate these slots never rendered on device (frozen on
/// the lock screen, invisible or collapsed to white blocks in
/// the island), so the animated flipbook lives only in
/// FlipbookStringView, the whole-string form that does tick.
/// While paused she idles and blinks every few seconds. The
/// sprites sit on black, which is exactly the island's
/// background, so the square edges disappear there.
struct YachiyoView: View {
    let state: MusicActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        Group {
            if state.isPlaying {
                Image(uiImage: YachiyoSprites.animFrame(0))
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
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

/// The rotating Yachiyo illustration for the island's compact
/// leading and minimal regions: one of 50 illustrations bundled
/// in this extension as base64 PNG text resources
/// (rotation-img-1.txt ... -5.txt, ten images per file, in
/// order). `state.frameIndex` picks the image; the app advances
/// it at random every 5-15 s for as long as the activity lives,
/// playing or paused. 0 means "no pick yet" and shows the
/// first image, as does any out-of-range value. The
/// illustrations sit on black, which is exactly the island's
/// background, so the square edges disappear there.
///
/// The images ride as plain text resources - the same route
/// the mask font takes - because the asset-catalog version of
/// this view rendered empty on device: the catalog restored by
/// Tools/render_icon.swift never reached this extension's
/// bundle in the CI build.
struct RotationImageView: View {
    let state: MusicActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        let index = (1...50).contains(state.frameIndex) ? state.frameIndex : 1
        Group {
            if let image = RotationSprites.image(index: index) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
    }
}

/// Decodes the bundled rotation illustrations on demand.
/// File N holds images (N-1)*10+1 ... N*10, one base64 PNG
/// per line. Decoded images are cached for the life of this
/// (short-lived) extension process.
enum RotationSprites {
    // Benign cache (worst case: a duplicate decode), hence
    // nonisolated(unsafe) under Swift 6 concurrency checking.
    nonisolated(unsafe) private static var cache: [Int: UIImage] = [:]

    static func image(index: Int) -> UIImage? {
        if let cached = cache[index] { return cached }
        let file = (index - 1) / 10 + 1
        let line = (index - 1) % 10
        guard let url = Bundle.main.url(
                forResource: "rotation-img-\(file)", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        let lines = text.split(separator: "\n")
        guard line < lines.count,
              let data = Data(base64Encoded: String(lines[line])),
              let image = UIImage(data: data) else {
            return nil
        }
        cache[index] = image
        return image
    }
}

/// The flipbook in its final form: the timer text drawn as a
/// whole string in the YachiyoMask font, whose digit glyphs
/// are sbix bitmaps of the animfx frames themselves (see
/// YachiyoMaskFont) - no fixedSize, no clip, no single-cell
/// window, so every digit cell shows its frame glyph at once
/// and the seconds-units glyph swaps every second: the mini
/// Yachiyos in the row dance through R1 R2 R3 R4 L1 L2 L3 L4
/// R1 R2 at 1 fps, looping every 10 s, the facing direction
/// flipping after every four frames. This whole-string form
/// is the one proven on device (2026-12-01): laid out plainly,
/// the timer redraw and the sbix glyph swap both work, in the
/// expanded island and on the lock screen alike - while the
/// earlier single-cell window (one digit clipped into a
/// square frame) stayed frozen or invisible everywhere, and
/// never appeared in the lock-screen banner at all. Anchored
/// to `state.startedAt`, so the string counts the track
/// position, not the wall clock. The line is limited to one
/// with a scale-down floor, so hour-plus tracks - whose extra
/// digits widen the string - still fit their surface. While
/// paused, or when the frame font is unavailable, it falls
/// back to the static first animfx frame at the same size.
struct FlipbookStringView: View {
    let state: MusicActivityAttributes.ContentState
    let fontSize: CGFloat

    var body: some View {
        if state.isPlaying && YachiyoMaskFont.isAvailable {
            Text(timerInterval: state.startedAt...Date.distantFuture,
                 countsDown: false)
                .font(.custom(YachiyoMaskFont.name, size: fontSize))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        } else {
            Image(uiImage: YachiyoSprites.animFrame(0))
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .frame(width: fontSize, height: fontSize)
        }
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
        VStack(alignment: .leading, spacing: 8) {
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
            // The dancing mini-Yachiyo row: the flipbook's
            // whole-string glyph view, the one form that ticks
            // on the lock screen (see FlipbookStringView).
            FlipbookStringView(state: state, fontSize: 44)
        }
        .padding(12)
        .activityBackgroundTint(Color.black.opacity(0.6))
        .activitySystemActionForegroundColor(.white)
    }
}
