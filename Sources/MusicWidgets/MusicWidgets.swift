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
/// the timer-text frame-glyph hack (FlipbookGlyphView below),
/// with the notes / sparkles baked into the frames themselves;
/// if the frame font is unavailable she falls back to the static
/// singing sprite. While paused she idles and blinks every few
/// seconds. The sprites sit on black, which is exactly the
/// island's background, so the square edges disappear there.
struct YachiyoView: View {
    let state: MusicActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        Group {
            if state.isPlaying {
                if YachiyoMaskFont.isAvailable {
                    FlipbookGlyphView(state: state, size: size)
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
/// updates and no mask: a single `Text(timerInterval:)` drawn in
/// the YachiyoMask font, whose digit glyphs are sbix bitmaps of
/// the animfx frames themselves (see YachiyoMaskFont). The text
/// is trailing-aligned in a square frame, so only its
/// seconds-units digit cell is visible, and that cell shows the
/// frame for the current second. The visible sequence is
/// R1 R2 R3 R4 L1 L2 L3 L4 R1 R2 at 1 fps, looping every 10 s:
/// a decimal seconds digit cannot make an 8 s cycle, so slots 8
/// and 9 repeat the first two poses instead of going blank, and
/// the facing direction flips after every four frames. The phase
/// is anchored to `ContentState.startedAt`, i.e. to the track
/// position, so the dance tracks the song, not the wall clock.
/// (Staggering a second timer by half a second could target
/// 2 fps; this build keeps the simpler 1 fps form.)
///
/// This replaces the mask design (frames stacked as images, each
/// masked by a timer text whose '0' glyph was a solid block):
/// across two geometry fixes the masked version never displayed
/// anything on device, while the same timer text drawn outside
/// a mask ticked correctly - the working hypothesis is that the
/// timer text inside a mask is frozen when the activity view is
/// archived. Drawing the glyphs directly needs no mask at all.
struct FlipbookGlyphView: View {
    let state: MusicActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        // Geometry: the font size equals the display side, and
        // every glyph cell in YachiyoMask is exactly 1 em wide
        // and 1 em tall with the frame bitmap filling the whole
        // cell, so one digit cell is exactly the square shown.
        // The text sits in the fixed square frame with trailing
        // alignment, which puts the last cell - the
        // seconds-units digit - over the frame, and the clip
        // keeps the rest of the string from widening the layout.
        // There is deliberately NO fixedSize here: on device
        // (2026-12-01) the fixedSize version of this view stayed
        // frozen on the lock screen and vanished entirely from
        // the expanded island's leading region (zero-sized or
        // pushed out of frame), while the same timer text drawn
        // un-fixed and un-clipped (the MASK diagnostic row)
        // ticked its seconds-units glyph every second - so the
        // intrinsic-size pin is the prime suspect and is
        // dropped. There is also NO lineLimit: a line-limited
        // text wider than its frame can take the truncation
        // path and replace its tail - the seconds-units digit
        // itself - with an ellipsis, which is an empty glyph in
        // this font.
        Text(timerInterval: state.startedAt...state.startedAt.addingTimeInterval(8 * 3600),
             countsDown: false)
            .font(.custom(YachiyoMaskFont.name, size: size))
            .frame(width: size, height: size, alignment: .trailing)
            .clipped()
    }
}

/// The flipbook's timer text drawn as a whole string in the
/// YachiyoMask font: no fixedSize, no clip, no single-cell
/// window - every digit cell shows its frame glyph at once.
/// This is the control form that was proven on device
/// (2026-12-01): in the expanded island's un-clipped MASK row,
/// the seconds-units glyph - and only that glyph - swapped
/// every second, i.e. the timer redraw and the sbix glyph swap
/// both work when the text is laid out plainly. Anchored to
/// `state.startedAt` like every other flipbook view, so the
/// string counts the track position. While paused, or when
/// the frame font is unavailable, it falls back to the static
/// first animfx frame, mirroring the branching around
/// FlipbookGlyphView. Lock-screen diagnostic only (see
/// FlipbookDiagnostic); remove once the hack is confirmed.
struct FlipbookStringView: View {
    let state: MusicActivityAttributes.ContentState

    var body: some View {
        if state.isPlaying && YachiyoMaskFont.isAvailable {
            Text(timerInterval: state.startedAt...Date.distantFuture,
                 countsDown: false)
                .font(.custom(YachiyoMaskFont.name, size: 32))
        } else {
            Image(uiImage: YachiyoSprites.animFrame(0))
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .frame(width: 32, height: 32)
        }
    }
}

/// One-row diagnostic for the flipbook font: the flipbook's
/// timer text drawn as-is in the YachiyoMask font, inside a
/// small fixed frame next to a plain-font label. Reading it on
/// device: if the bundled font reaches the rendering, tiny
/// Yachiyo frames show in place of the digits and change every
/// second (only the ':' stays invisible); if ordinary digits
/// count up instead, the font is not resolved and
/// FlipbookGlyphView cannot work. (On the mask-era builds this
/// row is what proved the font and the per-second timer text
/// work: its solid '0' blocks came and went every second.) The
/// fuller diagnostic block lives on the lock screen
/// (FlipbookDiagnostic), because the expanded island's bottom
/// region clips anything taller than this one row. Remove once
/// the hack is confirmed.
struct MaskFontDiagnostic: View {
    let state: MusicActivityAttributes.ContentState

    var body: some View {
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
    }
}

/// Fuller flipbook diagnostic, shown only on the lock screen,
/// which has the vertical room the expanded island lacks:
/// (a) the flipbook itself at 64 pt - the same component and
/// the same `startedAt` anchor as the real display, only
/// bigger; (b) the whole-string glyph view (FlipbookStringView),
/// the control form proven on device to tick every second - if
/// (b) animates here but (a) does not, the single-cell
/// frame/clip is the remaining suspect; (c) one animfx frame
/// drawn as a plain image, so if the still shows but the glyph
/// views stay black the fault is in the glyph path, not in
/// image decoding. The MASK row that used to sit here is
/// retired - it answered its question (the font resolves and
/// the timer text ticks); it still lives in the expanded
/// island as the control. Remove once the hack is confirmed.
struct FlipbookDiagnostic: View {
    let state: MusicActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if YachiyoMaskFont.isAvailable {
                FlipbookGlyphView(state: state, size: 64)
            } else {
                Image(uiImage: YachiyoSprites.singImage)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 64, height: 64)
            }
            FlipbookStringView(state: state)
            Image(uiImage: YachiyoSprites.animFrame(0))
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .frame(width: 40, height: 40)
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
            // Temporary flipbook diagnosis (see FlipbookDiagnostic);
            // the lock screen is the only surface with the height
            // for it. Remove once the hack is confirmed.
            FlipbookDiagnostic(state: state)
        }
        .padding(12)
        .activityBackgroundTint(Color.black.opacity(0.6))
        .activitySystemActionForegroundColor(.white)
    }
}
