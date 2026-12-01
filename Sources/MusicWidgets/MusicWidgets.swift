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
                        MaskFontDiagnostic(state: context.state)
                    }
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

/// The pixel-art Yachiyo. While playing she flipbook-animates via
/// the timer-text mask hack (AnimMaskView below), with the notes /
/// sparkles baked into the frames themselves; if the mask font is
/// unavailable she falls back to the static singing sprite. While
/// paused she idles and blinks every few seconds. The sprites sit
/// on black, which is exactly the island's background, so the
/// square edges disappear there.
struct YachiyoView: View {
    let state: MusicActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        Group {
            if state.isPlaying {
                if YachiyoMaskFont.isAvailable {
                    AnimMaskView(state: state, size: size)
                } else {
                    Image(uiImage: YachiyoSprites.singImage)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                }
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

/// Flipbook Yachiyo driven by timer text alone, with no content
/// updates: the animfx frames are stacked, and each one is masked
/// by a `Text(timerInterval:)` rendered in the YachiyoMask font,
/// whose '0' glyph is a solid block and whose other digits are
/// empty (see YachiyoMaskFont). The text is trailing-aligned in a
/// square frame, so only its seconds-units digit cell overlaps the
/// image; each layer's timer starts at a different whole-second
/// offset, so that digit reads '0' - turning the layer's mask
/// solid - during exactly one second of every ten. The visible
/// sequence is R1 R2 R3 R4 L1 L2 L3 L4 R1 R2 at 1 fps, looping
/// every 10 s: a decimal seconds digit cannot make an 8 s cycle,
/// so slots 8 and 9 repeat the first two poses instead of going
/// blank, and the facing direction flips after every four frames.
/// The phase is anchored to `ContentState.startedAt`, i.e. to the
/// track position, so the dance tracks the song, not the wall
/// clock. (Staggering a second timer by half a second could target
/// 2 fps; this build keeps the simpler 1 fps form.)
struct AnimMaskView: View {
    let state: MusicActivityAttributes.ContentState
    let size: CGFloat

    /// Frame (a `YachiyoSprites.animFrame` index) shown at each
    /// slot of the 10 s cycle.
    private static let slotFrames = [0, 1, 2, 3, 4, 5, 6, 7, 0, 1]

    var body: some View {
        ZStack {
            ForEach(0..<Self.slotFrames.count, id: \.self) { slot in
                Image(uiImage: YachiyoSprites.animFrame(Self.slotFrames[slot]))
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .mask {
                        // Geometry, kept as deterministic as
                        // possible. The font size equals the image
                        // side, and every glyph cell in YachiyoMask
                        // is exactly 1 em wide and 1 em tall, so a
                        // solid '0' cell is a square exactly the
                        // size of the image. The text stays at its
                        // intrinsic width (fixedSize) inside a
                        // fixed square frame with trailing
                        // alignment, which puts the last cell - the
                        // seconds-units digit - exactly over the
                        // image, and the frame clips the rest of
                        // the string so it cannot widen the layout.
                        // There is deliberately NO lineLimit here:
                        // a line-limited text wider than its frame
                        // can take the truncation path and replace
                        // its tail - the seconds-units digit
                        // itself - with an ellipsis, which is an
                        // empty glyph in this font, so the mask
                        // would never turn solid. That is the
                        // leading suspect for why the previous
                        // build showed no Yachiyo at all while the
                        // plain-drawn diagnostic text worked; it is
                        // not confirmed (no device-side proof), so
                        // the expanded island also carries a large
                        // copy of this view for diagnosis.
                        Text(timerInterval: layerStart(slot)...layerEnd(slot),
                             countsDown: false)
                            .font(.custom(YachiyoMaskFont.name, size: size))
                            .fixedSize()
                            .frame(width: size, height: size, alignment: .trailing)
                            .clipped()
                    }
            }
        }
        .frame(width: size, height: size)
        .clipped()
    }

    /// Layer `slot` must read seconds-units '0' while the track
    /// position's whole seconds are congruent to `slot` modulo 10,
    /// so its timer starts (10 - slot) seconds before the
    /// position-zero moment; every layer timer is therefore already
    /// running when the activity appears.
    private func layerStart(_ slot: Int) -> Date {
        state.startedAt.addingTimeInterval(Double(slot - 10))
    }

    private func layerEnd(_ slot: Int) -> Date {
        // Live Activities live at most 8 hours; timer text clamps
        // (stops advancing) at the end of its interval.
        layerStart(slot).addingTimeInterval(8 * 3600)
    }
}

/// Diagnostics for the mask hack, shown only in the expanded
/// island. Top row: the flipbook's timer text drawn as-is (not
/// used as a mask) in the YachiyoMask font, inside a small fixed
/// frame next to a plain-font label. Reading it on device: if the
/// bundled font reaches the rendering, only solid blocks come and
/// go (the '0' glyphs) and no digits are ever visible; if ordinary
/// digits count up instead, the font is not resolved and
/// AnimMaskView cannot work; if the frame stays empty even at a
/// '0' second, the glyphs render empty. (On the 28d1c79c build
/// this row showed the blocks coming and going, so the font and
/// the timer text are confirmed working.)
/// Bottom row: a large AnimMaskView - the same component and the
/// same `startedAt` anchor as the real display, only bigger -
/// next to one animfx frame drawn without any mask. If the still
/// shows but the large AnimMaskView stays black, the fault is in
/// the mask path, not in image decoding or the font. Remove once
/// the hack is confirmed.
struct MaskFontDiagnostic: View {
    let state: MusicActivityAttributes.ContentState

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text("MASK:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(timerInterval: state.startedAt...state.startedAt.addingTimeInterval(8 * 3600),
                     countsDown: false)
                    .font(.custom(YachiyoMaskFont.name, size: 14))
                    .lineLimit(1)
                    .frame(width: 72, height: 16, alignment: .leading)
                    .clipped()
                    .foregroundStyle(.white)
                Spacer()
            }
            HStack(spacing: 8) {
                AnimMaskView(state: state, size: 96)
                Image(uiImage: YachiyoSprites.animFrame(0))
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 48, height: 48)
                Spacer()
            }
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
