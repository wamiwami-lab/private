import Foundation

/// Relay endpoints and the shared app token.
///
/// The relay runs on the home server (K70). The tailnet address works from
/// anywhere (home, library) while the iPhone's Tailscale is on; the LAN
/// address is the at-home fallback. Both are plain http, scoped by the ATS
/// exceptions in project.yml.
enum Config {
    static let relayBaseURLs: [URL] = [
        URL(string: "http://100.100.226.11:55226")!,  // K70 via Tailscale
        URL(string: "http://192.168.11.100:55226")!,  // K70 via home LAN
    ]

    /// Shared token for the camera-app intake (also stored server-side).
    static let appToken = "77b7d6c3d2522c10fed5c83bb50fe1b63d054196b7a6c7dd"
}
