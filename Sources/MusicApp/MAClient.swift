import Foundation

enum MAError: Error, LocalizedError {
    case notConnected
    case serverError(code: Int, details: String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notConnected: return "未接続です"
        case .serverError(let code, let details):
            return "サーバーエラー（code \(code)）: \(details)"
        case .badResponse: return "不正な応答です"
        }
    }
}

/// Client for the Music Assistant WebSocket API (ws://<host>:8095/ws).
///
/// Protocol (verified live against MA 2.10.12):
///  - The server sends one initial message after connect.
///  - Auth uses the same CommandMessage envelope as every command:
///    {"message_id": ..., "command": "auth", "args": {"token": ...}}
///  - Commands are answered by a message with the same message_id, carrying
///    either "result" or "error_code"/"details".
actor MAClient {
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var seq = 0
    private var pending: [String: CheckedContinuation<JSONValue, Error>] = [:]
    private(set) var isAuthed = false

    /// host like "10.39.0.50" (LAN) or "100.100.226.11" (Tailscale).
    func connect(host: String, token: String) async throws {
        disconnect()
        guard let url = URL(string: "ws://\(host):8095/ws") else { throw MAError.badResponse }
        let t = URLSession.shared.webSocketTask(with: url)
        task = t
        t.resume()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop()
        }
        // The server greets us with one message; the receive loop buffers
        // unmatched messages, so we can go straight to auth.
        let result = try await call("auth", args: ["token": .string(token)])
        // MA answers a successful auth with {"authenticated": true, "user": {...}}.
        // Accept either signal so a parsing quirk on one field cannot fail
        // an otherwise good login; report the keys when both are missing.
        guard result["authenticated"]?.bool == true || result["user"] != nil else {
            let keys = result.object?.keys.sorted().joined(separator: ",") ?? "?"
            throw MAError.serverError(code: -1, details: "authentication failed (result keys: \(keys))")
        }
        isAuthed = true
    }

    func disconnect() {
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        isAuthed = false
        for (_, cont) in pending { cont.resume(throwing: MAError.notConnected) }
        pending.removeAll()
    }

    private func receiveLoop() async {
        guard let task else { return }
        while !Task.isCancelled {
            do {
                let msg = try await task.receive()
                let data: Data
                switch msg {
                case .data(let d): data = d
                case .string(let s): data = Data(s.utf8)
                @unknown default: continue
                }
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let mid = obj["message_id"] as? String,
                      let cont = pending.removeValue(forKey: mid) else { continue }
                if let code = obj["error_code"] as? Int {
                    cont.resume(throwing: MAError.serverError(
                        code: code, details: (obj["details"] as? String) ?? ""))
                } else if let raw = obj["result"] {
                    cont.resume(returning: JSONValue.from(raw))
                } else {
                    cont.resume(returning: .null)
                }
            } catch {
                isAuthed = false
                for (_, cont) in pending { cont.resume(throwing: MAError.notConnected) }
                pending.removeAll()
                return
            }
        }
    }

    @discardableResult
    func call(_ command: String, args: [String: JSONValue] = [:]) async throws -> JSONValue {
        guard let task else { throw MAError.notConnected }
        seq += 1
        let mid = "app-\(seq)"
        let payload: [String: Any] = [
            "message_id": mid,
            "command": command,
            "args": args.mapValues { $0.foundationObject },
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let text = String(data: data, encoding: .utf8) else { throw MAError.badResponse }
        return try await withCheckedThrowingContinuation { cont in
            pending[mid] = cont
            task.send(.string(text)) { error in
                if error != nil {
                    // resume happens via receive loop failure path; nothing to do here
                }
            }
            // A dead socket (e.g. after iOS suspended the app) can leave a
            // call waiting forever; fail it after a timeout so the app's
            // reconnect path can rebuild the connection.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                await self?.timeoutPending(mid)
            }
        }
    }

    private func timeoutPending(_ mid: String) {
        if let cont = pending.removeValue(forKey: mid) {
            cont.resume(throwing: MAError.notConnected)
        }
    }

    // MARK: - Typed helpers (all verified live against MA 2.10.12)

    func players() async throws -> [MAPlayer] {
        let r = try await call("players/all")
        return (r.array ?? []).compactMap(MAPlayer.init)
    }

    func queueInfo(queueID: String) async throws -> MAQueueInfo {
        MAQueueInfo(try await call("player_queues/get", args: ["queue_id": .string(queueID)]))
    }

    func queueItems(queueID: String, limit: Int = 100) async throws -> [MAQueueItem] {
        let r = try await call("player_queues/items", args: [
            "queue_id": .string(queueID), "limit": .number(Double(limit)), "offset": .number(0),
        ])
        return (r.array ?? []).compactMap(MAQueueItem.init)
    }

    /// Play a single media item (URI string or full media dict) right now.
    func playMedia(queueID: String, mediaURI: String) async throws {
        // A specific track was chosen: with queue shuffle on, MA shuffles
        // the new items and a different track starts (same behaviour the
        // user hit in Mobile MA). Turn shuffle off so the chosen track
        // actually plays; it can be re-enabled from Now Playing.
        try? await setShuffle(queueID: queueID, enabled: false)
        try await call("player_queues/play_media", args: [
            "queue_id": .string(queueID),
            "media": .array([.string(mediaURI)]),
            "option": .string("replace"),
        ])
    }

    /// Play one specific track out of a playlist: fetch the playlist's tracks
    /// through its provider instance (NOT "library" — that route can hang on
    /// YouTube Music playlists) and play from the chosen index onward so the
    /// rest of the playlist follows as the queue.
    func playPlaylistTrack(playlist: MAPlaylist, trackIndex: Int) async throws {
        guard let pid = playlist.providerItemID, let inst = playlist.providerInstance else {
            // Fallback: play the playlist itself.
            try await playMedia(queueID: ownQueueID, mediaURI: playlist.uri)
            return
        }
        let tracks = try await playlistTracks(itemID: pid, providerInstance: inst, limit: 500)
        guard trackIndex < tracks.count else { return }
        // Same shuffle guard as playMedia: the tapped track must come
        // first, not a shuffled neighbour.
        try? await setShuffle(queueID: ownQueueID, enabled: false)
        let uris = tracks[trackIndex...].map { $0.uri }
        try await call("player_queues/play_media", args: [
            "queue_id": .string(ownQueueID),
            "media": .array(uris.map { JSONValue.string($0) }),
            "option": .string("replace"),
        ])
    }

    func cmd(_ action: String, playerID: String) async throws {
        // Next/previous are QUEUE commands in MA 2.10: players/cmd/next_track
        // returns an error for this player and the queue does not move
        // (verified live). The player's own queue_id equals its player_id.
        if action == "next" || action == "previous" {
            try await call("player_queues/\(action)", args: ["queue_id": .string(playerID)])
            return
        }
        let map = [
            "play": "players/cmd/play",
            "pause": "players/cmd/pause",
            "play_pause": "players/cmd/play_pause",
            "stop": "players/cmd/stop",
        ]
        guard let command = map[action] else { return }
        try await call(command, args: ["player_id": .string(playerID)])
    }

    func setVolume(playerID: String, level: Int) async throws {
        try await call("players/cmd/volume_set", args: [
            "player_id": .string(playerID),
            "volume_level": .number(Double(max(0, min(100, level)))),
        ])
    }

    func setShuffle(queueID: String, enabled: Bool) async throws {
        try await call("player_queues/shuffle", args: [
            "queue_id": .string(queueID), "shuffle_enabled": .bool(enabled),
        ])
    }

    /// mode: "off" / "one" / "all"
    func setRepeat(queueID: String, mode: String) async throws {
        try await call("player_queues/repeat", args: [
            "queue_id": .string(queueID), "repeat_mode": .string(mode),
        ])
    }

    /// Reorder the queue. Verified live: posShift -1 moves an item one up.
    func moveQueueItem(queueID: String, queueItemID: String, posShift: Int) async throws {
        try await call("player_queues/move_item", args: [
            "queue_id": .string(queueID),
            "queue_item_id": .string(queueItemID),
            "pos_shift": .number(Double(posShift)),
        ])
    }

    func deleteQueueItem(queueID: String, queueItemID: String) async throws {
        try await call("player_queues/delete_item", args: [
            "queue_id": .string(queueID), "queue_item_id": .string(queueItemID),
        ])
    }

    func clearQueue(queueID: String) async throws {
        try await call("player_queues/clear", args: ["queue_id": .string(queueID)])
    }

    func searchTracks(query: String, limit: Int = 50) async throws -> [MATrack] {
        let r = try await call("music/search", args: [
            "search_query": .string(query),
            "media_types": .array([.string("track")]),
            "limit": .number(Double(limit)),
        ])
        var tracks = (r["tracks"]?.array ?? []).compactMap(MATrack.init)
        // MA search can return the same track more than once (library +
        // provider copies share a URI); collapse duplicates so the result
        // list does not look padded with repeats. Album and single copies
        // of the same recording have different URIs, so also collapse on
        // name + artists.
        var seenURI = Set<String>()
        tracks = tracks.filter { seenURI.insert($0.uri).inserted }
        var seenKey = Set<String>()
        tracks = tracks.filter {
            seenKey.insert(Self.normalize($0.name) + "|" + Self.normalize($0.artists)).inserted
        }
        return Self.rankByRelevance(tracks, query: query)
    }

    /// Lowercase and strip spaces/punctuation for fuzzy comparisons.
    private static func normalize(_ s: String) -> String {
        s.lowercased().filter { !$0.isWhitespace && !"・-—()（）[]「」『』/\\\"'".contains($0) }
    }

    /// MA's own ordering pads the list with same-artist tracks and cover /
    /// karaoke versions, which can bury the track the user actually typed.
    /// Re-rank locally: title and artist token matches first, exact title
    /// matches on top, cover/karaoke arrangements last (unless the query
    /// itself asks for one). Stable for equal scores.
    private static func rankByRelevance(_ tracks: [MATrack], query: String) -> [MATrack] {
        let tokens = query.split(whereSeparator: { $0.isWhitespace || $0 == "、" })
            .map { normalize(String($0)) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return tracks }
        let joinedQuery = normalize(query)
        func score(_ t: MATrack) -> Int {
            let name = normalize(t.name)
            let artists = normalize(t.artists)
            var s = 0
            if name == joinedQuery { s += 100 }
            for tok in tokens {
                if name.contains(tok) { s += 10 }
                if artists.contains(tok) { s += 15 }
                if name == tok { s += 40 }
            }
            let wantsArrangement = tokens.contains {
                ["カラオケ", "オルゴール", "カバー", "cover", "歌ってみた"].contains($0)
            }
            if !wantsArrangement,
               ["カラオケ", "オルゴール", "カバー", "cover"].contains(where: { name.contains($0) }) {
                s -= 25
            }
            return s
        }
        return tracks.enumerated()
            .sorted { a, b in
                let sa = score(a.element), sb = score(b.element)
                return sa != sb ? sa > sb : a.offset < b.offset
            }
            .map { $0.element }
    }

    func playlists(limit: Int = 100) async throws -> [MAPlaylist] {
        let r = try await call("music/playlists/library_items", args: [
            "limit": .number(Double(limit)), "offset": .number(0),
        ])
        return (r.array ?? []).compactMap(MAPlaylist.init)
    }

    /// Always address tracks through the provider instance id (e.g.
    /// "ytmusic--..."), never through "library".
    func playlistTracks(itemID: String, providerInstance: String, limit: Int = 200) async throws -> [MATrack] {
        let r = try await call("music/playlists/playlist_tracks", args: [
            "item_id": .string(itemID),
            "provider_instance_id_or_domain": .string(providerInstance),
            "limit": .number(Double(limit)),
            "offset": .number(0),
        ])
        return (r.array ?? []).compactMap(MATrack.init)
    }

    /// Add tracks to a playlist. NOTE (verified live, MA 2.10.12): this works
    /// at the API level, but the YouTube Music provider does NOT support
    /// editing playlists — the background task fails server-side with
    /// "Provider YouTube Music does not support editing playlists".
    /// The call is kept for providers that do support it.
    func addToPlaylist(dbPlaylistID: String, uris: [String]) async throws {
        try await call("music/playlists/add_playlist_tracks", args: [
            "db_playlist_id": .string(dbPlaylistID),
            "uris": .array(uris.map { .string($0) }),
        ])
    }

    // MARK: - DSP / EQ

    func dspConfig(playerID: String) async throws -> JSONValue {
        try await call("config/players/dsp/get", args: ["player_id": .string(playerID)])
    }

    func saveDSP(playerID: String, config: JSONValue) async throws {
        try await call("config/players/dsp/save", args: [
            "player_id": .string(playerID), "config": config,
        ])
    }

    /// The queue/player this app controls for itself; set by AppState once
    /// the Sendspin player registration is found in players/all.
    var ownQueueID: String = ""
}

extension JSONValue {
    var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n): return n
        case .string(let s): return s
        case .array(let a): return a.map { $0.foundationObject }
        case .object(let o): return o.mapValues { $0.foundationObject }
        }
    }
}
