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
                // DIAGNOSTIC (ROT-DIAG-3): pure SwiftUI text, no
                // images and no state, to test whether this
                // activity's compact regions render at all. The
                // expanded view renders perfectly (device photo,
                // 2026-12-02), so if even this stays a grey box,
                // the pill is not showing this activity's compact
                // content. The rotation view stays in minimal.
                Text("L")
                    .font(.system(size: 14, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.red)
            } compactTrailing: {
                Text("R")
                    .font(.system(size: 14, weight: .black))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.blue)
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
/// leading and minimal regions: one of 50 illustrations whose
/// PNG data is embedded as base64 in this target's code
/// (RotationImageData1.swift ... 5.swift, ten images each) and
/// decoded in-process - the same route YachiyoSprites takes.
/// `state.frameIndex` picks the image; the app advances it at
/// random every 5-15 s for as long as the activity lives,
/// playing or paused. 0 means "no pick yet" and shows the
/// first image, as does any out-of-range value. The
/// illustrations sit on black, which is exactly the island's
/// background, so the square edges disappear there.
///
/// Two bundle-resource routes were tried first and both
/// rendered empty on device, even though the CI build log
/// verified the files were copied into this extension's
/// bundle: an asset catalog restored by Tools/render_icon.swift,
/// then plain text resources read via Bundle.main. If decoding
/// somehow still fails, the view falls back to an orange tile
/// with the index number, so the failure is visible as such
/// instead of masquerading as an empty region.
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
                ZStack {
                    Color.orange
                    Text("\(index)")
                        .font(.system(size: size * 0.5, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// Decodes the embedded rotation illustrations on demand.
/// Group N holds images (N-1)*10+1 ... N*10. Decoded images
/// are cached for the life of this (short-lived) extension
/// process.
enum RotationSprites {
    // Benign cache (worst case: a duplicate decode), hence
    // nonisolated(unsafe) under Swift 6 concurrency checking.
    nonisolated(unsafe) private static var cache: [Int: UIImage] = [:]

    private static let groups: [[String]] = [
        RotationImageData1.images,
        RotationImageData2.images,
        RotationImageData3.images,
        RotationImageData4.images,
        RotationImageData5.images,
    ]

    static func image(index: Int) -> UIImage? {
        if let cached = cache[index] { return cached }
        let group = (index - 1) / 10
        let line = (index - 1) % 10
        guard groups.indices.contains(group),
              line < groups[group].count,
              let data = Data(base64Encoded: groups[group][line]),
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
