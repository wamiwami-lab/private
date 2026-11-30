import Foundation
import os

/// Client for the K70 music relay (~/server/relay on K70, port 55225).
/// The relay resolves YouTube audio with yt-dlp and serves it as a plain
/// file; search runs on ytmusicapi without account auth. The relay lives
/// on the same host as Music Assistant, so it reuses the host setting.
final class RelayClient: Sendable {
    /// Lock-guarded so the class can stay Sendable under Swift 6
    /// (a plain mutable stored property is rejected).
    private let storage = OSAllocatedUnfairLock(initialState: "")

    var baseURL: String { storage.withLock { $0 } }

    func configure(host: String) {
        storage.withLock { $0 = "http://\(host):55225" }
    }

    var isConfigured: Bool { !baseURL.isEmpty }

    func health() async -> Bool {
        guard let url = URL(string: baseURL + "/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return (obj["ok"] as? Bool) == true
    }

    func search(query: String) async throws -> [DirectTrack] {
        var comps = URLComponents(string: baseURL + "/search")
        comps?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps?.url else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let raw = try JSONSerialization.jsonObject(with: data)
        let root = JSONValue.from(raw)
        return (root["results"]?.array ?? []).compactMap { DirectTrack(relayJSON: $0) }
    }

    /// The relay URL the player downloads this track's audio file from.
    func trackURL(videoId: String) -> URL? {
        URL(string: "\(baseURL)/track?v=\(videoId)")
    }

    /// Whole-track waveform peaks from the relay (240 values,
    /// 0...255), for the Live Activity's Dynamic Island waveform.
    /// The first call for an uncached track makes the relay download
    /// and decode it, which can take a while — hence the long
    /// timeout. Returns nil on any failure; the island then shows a
    /// flat line and the next sync retries.
    func waveform(videoId: String) async -> [Int]? {
        var comps = URLComponents(string: baseURL + "/waveform")
        comps?.queryItems = [URLQueryItem(name: "v", value: videoId)]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["peaks"] as? [Any]
        else { return nil }
        let peaks = raw.compactMap { ($0 as? NSNumber)?.intValue }
        return peaks.isEmpty ? nil : peaks
    }
}
