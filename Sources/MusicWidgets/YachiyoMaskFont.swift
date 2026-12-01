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
/// How the font reaches the bundle: the canonical copy is the
/// base64 text file `Fonts/YachiyoMask.b64` in the repo (the push
/// pipeline is text-only, so no .ttf binary is committed). CI
/// decodes it to `Sources/MusicWidgets/YachiyoMask.ttf` before
/// running XcodeGen, the project bundles that file as a resource
/// of this extension, and the extension's Info.plist lists it
/// under UIAppFonts - the supported route, resolved by name with
/// no runtime registration. The base64 copy embedded below is kept
/// only as a fallback: on the first device test the font was
/// registered in-process at runtime only, and the Live Activity
/// rendered no glyphs at all, i.e. the runtime registration did
/// not reach the system's rendering. If no route resolves the
/// font, `Font.custom` falls back to a default font and
/// AnimMaskView is bypassed in favour of the static singing
/// sprite (see `isAvailable`).
enum YachiyoMaskFont {
    /// PostScript name of the font; use with Font.custom.
    static let name = "YachiyoMask"

    /// Resolves the font (once, lazily) and reports whether it can
    /// be resolved by name in this process afterwards. Resolution
    /// order: (1) already visible - the bundled font activated via
    /// UIAppFonts; (2) explicit registration of the bundled .ttf
    /// file (some extension hosts need this even with UIAppFonts);
    /// (3) the embedded base64 copy registered in-process, kept as
    /// a last resort from the previous build.
    static let isAvailable: Bool = {
        resolve()
        return UIFont(name: name, size: 12) != nil
    }()

    private static func resolvable() -> Bool {
        UIFont(name: name, size: 12) != nil
    }

    private static func resolve() {
        if resolvable() { return }
        if let url = Bundle.main.url(forResource: "YachiyoMask",
                                     withExtension: "ttf") {
            var error: Unmanaged<CFError>?
            // Already-registered also surfaces an error; either
            // way the font is usable afterwards, so the result is
            // intentionally ignored.
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            if resolvable() { return }
        }
        registerEmbedded()
    }

    private static func registerEmbedded() {
        guard let data = Data(base64Encoded: FONT_B64),
              let provider = CGDataProvider(data: data as CFData),
              let cgFont = CGFont(provider) else { return }
        var error: Unmanaged<CFError>?
        CTFontManagerRegisterGraphicsFont(cgFont, &error)
    }

    // YachiyoMask.ttf (892 bytes, generated with fonttools:
    // unitsPerEm 1000, ascent 800 / descent -200, advance 1000 for
    // every glyph, '0' = solid rectangle exactly covering the line
    // box, (0,-200)-(1000,800), '1'-'9' / ':' / ' ' = empty
    // outlines. Keep in sync with Fonts/YachiyoMask.b64.)
    private static let FONT_B64 =
        "AAEAAAAKAIAAAwAgT1MvMkggRb4AAAEoAAAAYGNtYXAAZwBsAAABpAAAADxnbHlm95Lk9wAAAfwA" +
        "AAAaaGVhZDFn8wsAAACsAAAANmhoZWEHCgMiAAAA5AAAACRobXR4A+gAAAAAAYgAAAAcbG9jYQBO" +
        "AE4AAAHgAAAAHG1heHAADwAGAAABCAAAACBuYW1lCAF9uAAAAhgAAAEmcG9zdACfAHsAAANAAAAA" +
        "PAABAAAAAQAAmrVal18PPPUAAwPoAAAAAOc0VvkAAAAA5zRY2gAA/zgD6AMgAAAAAwACAAAAAAAA" +
        "AAEAAAMg/zgAAAPoAAAAAAPoAAEAAAAAAAAAAAAAAAAAAAABAAEAAAANAAQAAQAAAAAAAgAAAAAA" +
        "AAAAAAAAAAAAAAAAAwPoAZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB" +
        "AAAAAAAAAAAAAAAAPz8/PwAAACAAOgMg/zgAAAMgAMgAAAAAAAAAAAAAAyAAAAAgAAAD6AAAAAAA" +
        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAAMAAAAUAAMAAQAAABQABAAoAAAABgAEAAEAAgAg" +
        "ADr//wAAACAAMP///+z/0QABAAAAAAAAAAAAAAANAA0ADQANAA0ADQANAA0ADQANAA0ADQABAAD/" +
        "OAPoAyAAAwAAFSERIQPo/BjIA+gAAAAAAAAMAJYAAQAAAAAAAQALAAAAAQAAAAAAAgAHAAsAAQAA" +
        "AAAAAwARABIAAQAAAAAABAALAAAAAQAAAAAABQANACMAAQAAAAAABgALAAAAAwABBAkAAQAWADAA" +
        "AwABBAkAAgAOAEYAAwABBAkAAwAiAFQAAwABBAkABAAWADAAAwABBAkABQAaAHYAAwABBAkABgAW" +
        "ADBZYWNoaXlvTWFza1JlZ3VsYXJZYWNoaXlvTWFzayAxLjAwMFZlcnNpb24gMS4wMDAAWQBhAGMA" +
        "aABpAHkAbwBNAGEAcwBrAFIAZQBnAHUAbABhAHIAWQBhAGMAaABpAHkAbwBNAGEAcwBrACAAMQAu" +
        "ADAAMAAwAFYAZQByAHMAaQBvAG4AIAAxAC4AMAAwADAAAAACAAAAAAAAAAAAAAAAAAAAAAAAAAAA" +
        "AAAAAAAAAAAAAA0AAAATABQAFQAWABcAGAAZABoAGwAcAB0AAw=="
}
