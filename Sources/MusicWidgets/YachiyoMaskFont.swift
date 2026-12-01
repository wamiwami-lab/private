import CoreGraphics
import CoreText
import Foundation
import UIKit

/// Mask font for the Live Activity flipbook hack (timer text plus a
/// custom font, after Bryce Bostwick's WidgetAnimation and the
/// TV Watch / AniMeteo write-up at grokked.it).
///
/// How it works: `Text(timerInterval:)` keeps advancing once per
/// second even though no widget code runs, so the system re-renders
/// it in place. In this font every glyph has the same advance
/// (exactly 1 em, so the text is monospace by construction), the
/// '0' glyph is a solid rectangle covering the whole line box, and
/// '1'...'9', ':' and ' ' are empty. AnimMaskView stacks the animfx
/// frames and masks each one with such a timer text, trailing-
/// aligned so that only the seconds-units digit cell overlaps the
/// image, and with each layer's timer offset by whole seconds: a
/// layer's mask is solid exactly while its timer's seconds-units
/// digit reads '0'. One layer is therefore visible per second - a
/// 1 fps flipbook with no content updates at all. Apple DTS has
/// called this technique unsupported; it may break in any release.
///
/// The font ships as base64 TTF data inside this source file (the
/// push pipeline is text-only) and is registered in-process at
/// runtime. Whether the system's archived rendering of the Live
/// Activity resolves a process-registered font is not guaranteed;
/// if it does not, `Font.custom` falls back to a default font and
/// AnimMaskView is bypassed in favour of the static singing sprite
/// (see `isAvailable`).
enum YachiyoMaskFont {
    /// PostScript name of the embedded font; use with Font.custom.
    static let name = "YachiyoMask"

    /// Registers the font (once, lazily) and reports whether it can
    /// be resolved by name in this process afterwards.
    static let isAvailable: Bool = {
        register()
        return UIFont(name: name, size: 12) != nil
    }()

    private static func register() {
        guard let data = Data(base64Encoded: FONT_B64),
              let provider = CGDataProvider(data: data as CFData),
              let cgFont = CGFont(provider) else { return }
        var error: Unmanaged<CFError>?
        // Re-registering an already-registered font also surfaces an
        // error; either way the font is usable afterwards, so the
        // result is intentionally ignored.
        CTFontManagerRegisterGraphicsFont(cgFont, &error)
    }

    // YachiyoMask.ttf (892 bytes, generated with fonttools:
    // unitsPerEm 1000, ascent 800 / descent -200, advance 1000 for
    // every glyph, '0' = solid rectangle (0,-250)-(1000,850),
    // '1'-'9' / ':' / ' ' = empty outlines).
    private static let FONT_B64 =
        "AAEAAAAKAIAAAwAgT1MvMkggRb4AAAEoAAAAYGNtYXAAZwBsAAABpAAAADxnbHlmW5MW+AAAAfwAAAAaaGVhZDFn8SoAAACsAAAA" +
        "NmhoZWEHCgMiAAAA5AAAACRobXR4A+gAAAAAAYgAAAAcbG9jYQBOAE4AAAHgAAAAHG1heHAADwAGAAABCAAAACBuYW1lCAF9uAAA" +
        "AhgAAAEmcG9zdACfAHsAAANAAAAAPAABAAAAAQAA0rT6V18PPPUAAwPoAAAAAOc0VvkAAAAA5zRW+QAA/wYD6ANSAAAAAwACAAAA" +
        "AAAAAAEAAAMg/zgAAAPoAAAAAAPoAAEAAAAAAAAAAAAAAAAAAAABAAEAAAANAAQAAQAAAAAAAgAAAAAAAAAAAAAAAAAAAAAAAwPo" +
        "AZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAPz8/PwAAACAAOgMg/zgAAAMgAMgA" +
        "AAAAAAAAAAAAAyAAAAAgAAAD6AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAAMAAAAUAAMAAQAAABQABAAoAAAABgAE" +
        "AAEAAgAgADr//wAAACAAMP///+z/0QABAAAAAAAAAAAAAAANAA0ADQANAA0ADQANAA0ADQANAA0ADQABAAD/BgPoA1IAAwAAFSER" +
        "IQPo/Bj6BEwAAAAAAAAMAJYAAQAAAAAAAQALAAAAAQAAAAAAAgAHAAsAAQAAAAAAAwARABIAAQAAAAAABAALAAAAAQAAAAAABQAN" +
        "ACMAAQAAAAAABgALAAAAAwABBAkAAQAWADAAAwABBAkAAgAOAEYAAwABBAkAAwAiAFQAAwABBAkABAAWADAAAwABBAkABQAaAHYA" +
        "AwABBAkABgAWADBZYWNoaXlvTWFza1JlZ3VsYXJZYWNoaXlvTWFzayAxLjAwMFZlcnNpb24gMS4wMDAAWQBhAGMAaABpAHkAbwBN" +
        "AGEAcwBrAFIAZQBnAHUAbABhAHIAWQBhAGMAaABpAHkAbwBNAGEAcwBrACAAMQAuADAAMAAwAFYAZQByAHMAaQBvAG4AIAAxAC4A" +
        "MAAwADAAAAACAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA0AAAATABQAFQAWABcAGAAZABoAGwAcAB0AAw=="
}
