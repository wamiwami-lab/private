import SwiftUI
import UIKit

/// Pixel-art Yachiyo sprites for the Live Activity, embedded as
/// base64 PNG data (64x64, on black — the island's own background
/// color, so the square edges vanish there). Embedded as data
/// instead of an asset catalog so the files travel through the
/// text-based push pipeline unchanged.
enum YachiyoSprites {
    static let singImage = decode(SING_B64)
    static let idleImage = decode(IDLE_B64)
    static let blinkImage = decode(BLINK_B64)

    private static func decode(_ b64: String) -> UIImage {
        guard let data = Data(base64Encoded: b64), let img = UIImage(data: data) else {
            return UIImage()
        }
        return img
    }

    private static let SING_B64 =
        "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"

    private static let IDLE_B64 =
        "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" +
        "RK5CYII="

    private static let BLINK_B64 =
        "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"
}
