import Foundation
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
final class AppState: ObservableObject {
    let ma = MAClient()
    let sendspin = SendspinService()

    @Published var isReady = false
    @Published var errorText: String?
    /// Selected tab in ContentView (0 = Now Playing, 3 = Queue) so views
    /// can jump between tabs, e.g. Now Playing -> Queue.
    @Published var selectedTab = 0
    @Published var ownPlayer: MAPlayer?
    @Published var queue = MAQueueInfo(JSONValue.null)
    @Published var queueItems: [MAQueueItem] = []
    @Published var volume: Double = 30

    private var pollTask: Task<Void, Never>?
    private var remoteCommandsSetUp = false
    private var artworkURL: String?
    private var artworkImage: UIImage?

    // MARK: - Search history (queries + tracks played from search)

    @Published var searchHistory: [String] = []
    @Published var recentTracks: [RecentTrack] = []

    private static let searchHistoryKey = "musicapp.searchHistory"
    private static let recentTracksKey = "musicapp.recentTracks"

    // MARK: - Active playlist (what the current queue was built from)

    /// The playlist the current queue was started from, persisted so
    /// the Now Playing shuffle toggle can rebuild the queue from the
    /// WHOLE playlist even after an app relaunch.
    struct ActivePlaylist: Codable {
        let providerItemID: String
        let providerInstance: String
        let name: String
    }

    private static let activePlaylistKey = "musicapp.activePlaylist"

    func rememberActivePlaylist(_ playlist: MAPlaylist) {
        guard let pid = playlist.providerItemID, let inst = playlist.providerInstance else { return }
        let active = ActivePlaylist(providerItemID: pid, providerInstance: inst, name: playlist.name)
        if let data = try? JSONEncoder().encode(active) {
            UserDefaults.standard.set(data, forKey: Self.activePlaylistKey)
        }
    }

    func clearActivePlaylist() {
        UserDefaults.standard.removeObject(forKey: Self.activePlaylistKey)
    }

    func storedActivePlaylist() -> ActivePlaylist? {
        guard let data = UserDefaults.standard.data(forKey: Self.activePlaylistKey) else { return nil }
        return try? JSONDecoder().decode(ActivePlaylist.self, from: data)
    }

    init() {
        if let arr = UserDefaults.standard.array(forKey: Self.searchHistoryKey) as? [String] {
            searchHistory = arr
        }
        if let data = UserDefaults.standard.data(forKey: Self.recentTracksKey),
           let decoded = try? JSONDecoder().decode([RecentTrack].self, from: data) {
            recentTracks = decoded
        }
    }

    func recordSearchQuery(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchHistory.removeAll { $0 == q }
        searchHistory.insert(q, at: 0)
        searchHistory = Array(searchHistory.prefix(10))
        UserDefaults.standard.set(searchHistory, forKey: Self.searchHistoryKey)
    }

    func clearSearchHistory() {
        searchHistory = []
        UserDefaults.standard.removeObject(forKey: Self.searchHistoryKey)
    }

    private func persistRecentTracks() {
        if let data = try? JSONEncoder().encode(recentTracks) {
            UserDefaults.standard.set(data, forKey: Self.recentTracksKey)
        }
    }

    func recordRecentTrack(_ track: MATrack) {
        let rec = RecentTrack(uri: track.uri, name: track.name,
                              artists: track.artists, imageURL: track.imageURL)
        recentTracks.removeAll { $0.uri == rec.uri }
        recentTracks.insert(rec, at: 0)
        recentTracks = Array(recentTracks.prefix(12))
        persistRecentTracks()
    }

    /// Play a track chosen from search results: remember it in the
    /// recents row, then play it.
    func playFromSearch(_ track: MATrack) async {
        guard let pid = ownPlayer?.id else { return }
        recordRecentTrack(track)
        clearActivePlaylist()
        try? await ma.playMedia(queueID: pid, mediaURI: track.uri)
        await refresh()
    }

    /// Play a track from the recents row (moves it back to the front).
    func playRecentTrack(_ rec: RecentTrack) async {
        guard let pid = ownPlayer?.id else { return }
        recentTracks.removeAll { $0.uri == rec.uri }
        recentTracks.insert(rec, at: 0)
        persistRecentTracks()
        clearActivePlaylist()
        try? await ma.playMedia(queueID: pid, mediaURI: rec.uri)
        await refresh()
    }

    /// Start a whole playlist in shuffle mode (the playlist screen's
    /// shuffle button).
    func playPlaylistShuffled(_ playlist: MAPlaylist) async {
        rememberActivePlaylist(playlist)
        try? await ma.playPlaylistShuffled(playlist: playlist)
        await refresh()
    }

    /// Play one track out of a playlist (the playlist screen's rows):
    /// remember the playlist so the shuffle toggle can later rebuild
    /// the queue from all of it.
    func playPlaylist(_ playlist: MAPlaylist, trackIndex: Int) async {
        rememberActivePlaylist(playlist)
        try? await ma.playPlaylistTrack(playlist: playlist, trackIndex: trackIndex)
        await refresh()
    }

    var host: String {
        KeychainStore.load(key: SettingsKeys.maHost) ?? ""
    }

    /// Connect both planes: Sendspin (audio) and the MA API (control).
    func connect() async {
        errorText = nil
        let host = self.host
        guard !host.isEmpty, let token = KeychainStore.load(key: SettingsKeys.maToken), !token.isEmpty else {
            errorText = "設定タブでサーバーのアドレスとトークンを入力してください。"
            return
        }
        setupRemoteCommands()
        await sendspin.connect(host: host)
        do {
            try await ma.connect(host: host, token: token)
            await discoverOwnPlayer()
            isReady = true
            startPolling()
        } catch {
            errorText = "Music Assistant への接続に失敗しました: \(error.localizedDescription)"
        }
    }

    /// Our own MA player is the Sendspin registration whose name matches the
    /// name the Sendspin client announces. UNVERIFIED detail: the exact
    /// player_id SendspinKit's device identity maps to is assigned by the
    /// server, so we match by display name instead of assuming an id.
    func discoverOwnPlayer() async {
        guard let players = try? await ma.players() else { return }
        if let mine = players.first(where: { $0.name.contains("MusicApp") }) {
            ownPlayer = mine
            await ma.setOwnQueueID(mine.id)
            if let v = mine.volume { volume = Double(v) }
        }
    }

    /// iOS suspends the app when it is backgrounded and the sockets die.
    /// On return to the foreground, verify both planes and rebuild what
    /// is gone — silently, with retries. This must never raise the modal
    /// error alert: a transient drop after an app switch is normal, and
    /// the user should not have to tap OK to get reconnected (the alert
    /// on every return was the complaint, 2026-11-19). A Sendspin stream
    /// that is still connected is left alone, because rebuilding it
    /// restarts playback.
    func reconnectIfNeeded() async {
        if await ma.isAuthed, sendspin.isConnected, await ma.ping() {
            return
        }
        let host = self.host
        guard !host.isEmpty, let token = KeychainStore.load(key: SettingsKeys.maToken), !token.isEmpty else {
            return
        }
        setupRemoteCommands()
        let sendspinWasConnected = sendspin.isConnected
        for attempt in 0..<3 {
            if attempt > 0 {
                try? await Task.sleep(for: .seconds(2))
            }
            // Rebuild Sendspin only when it is down (or on a retry, when
            // a stale "connected" flag can no longer be trusted).
            if !sendspinWasConnected || attempt > 0 {
                await sendspin.connect(host: host)
            }
            do {
                try await ma.connect(host: host, token: token)
            } catch {
                continue
            }
            await discoverOwnPlayer()
            isReady = true
            startPolling()
            // A Sendspin socket that died in the background may only
            // report its disconnect after the app resumes; give it a
            // moment, then rebuild it too if it flipped to down.
            if sendspinWasConnected {
                try? await Task.sleep(for: .seconds(1.5))
                if !sendspin.isConnected {
                    await sendspin.connect(host: host)
                }
            }
            return
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func refresh() async {
        guard let pid = ownPlayer?.id else {
            await discoverOwnPlayer()
            return
        }
        if let q = try? await ma.queueInfo(queueID: pid) {
            queue = q
        }
        if let items = try? await ma.queueItems(queueID: pid) {
            queueItems = items
        }
        if let players = try? await ma.players(),
           let me = players.first(where: { $0.id == pid }) {
            ownPlayer = me
            if let v = me.volume { volume = Double(v) }
        }
        updateNowPlayingInfo()
    }

    // MARK: - Lock screen / headset remote controls

    /// Register MPRemoteCommandCenter handlers once. Together with the
    /// .playback audio session (SendspinService) and the Now Playing info
    /// below, this makes iOS treat the app as a music player: controls
    /// appear on the lock screen and wired-headset buttons work.
    private func setupRemoteCommands() {
        guard !remoteCommandsSetUp else { return }
        remoteCommandsSetUp = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.playPause() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.playPause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.playPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.previous() }
            return .success
        }
        center.stopCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.stop() }
            return .success
        }
    }

    /// Build the Now Playing artwork in a nonisolated context. The system
    /// invokes the artwork request handler on its own queue; a handler
    /// closure formed inside this @MainActor class carries MainActor
    /// isolation, and the executor check traps (EXC_BREAKPOINT) when the
    /// system calls it off the main thread — that was the crash seconds
    /// after every track start (crash log 2026-11-19 08:06).
    nonisolated private static func makeArtwork(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }

    private func updateNowPlayingInfo() {
        let center = MPNowPlayingInfoCenter.default()
        guard !queue.currentItemName.isEmpty else {
            center.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: queue.currentItemName,
            MPMediaItemPropertyArtist: queue.currentItemArtist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: queue.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: queue.state == "playing" ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if queue.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = queue.duration
        }
        if let img = artworkImage {
            info[MPMediaItemPropertyArtwork] = Self.makeArtwork(img)
        }
        center.nowPlayingInfo = info

        // Fetch artwork in the background when the track changes.
        if let urlString = queue.currentImageURL, urlString != artworkURL {
            artworkURL = urlString
            artworkImage = nil
            if let url = URL(string: urlString) {
                Task { [weak self] in
                    if let (data, _) = try? await URLSession.shared.data(from: url),
                       let img = UIImage(data: data) {
                        self?.artworkImage = img
                        self?.updateNowPlayingInfo()
                    }
                }
            }
        }
    }

    // MARK: transport shortcuts used by the views

    func playPause() async {
        guard let pid = ownPlayer?.id else { return }
        try? await ma.cmd(queue.state == "playing" ? "pause" : "play", playerID: pid)
        await refresh()
    }

    func stop() async {
        guard let pid = ownPlayer?.id else { return }
        try? await ma.cmd("stop", playerID: pid)
        await refresh()
    }

    func next() async {
        guard let pid = ownPlayer?.id else { return }
        try? await ma.cmd("next", playerID: pid)
        await refresh()
    }

    func previous() async {
        guard let pid = ownPlayer?.id else { return }
        try? await ma.cmd("previous", playerID: pid)
        await refresh()
    }

    func applyVolume() async {
        guard let pid = ownPlayer?.id else { return }
        try? await ma.setVolume(playerID: pid, level: Int(volume))
    }

    func toggleShuffle() async {
        guard let pid = ownPlayer?.id else { return }
        // Rebuild the queue from scratch around the playing track.
        // In-place editing cannot work: MA silently refuses
        // delete_item and move_item for items BEFORE the current
        // index (the played history) — the calls return success but
        // nothing changes (verified live, 2026-11-23). That is why
        // toggling used to leave the played tracks unshuffled and
        // the queue count wrong. Falls back to MA's plain toggle
        // when the rebuild cannot run.
        if !(await rebuildQueue(queueID: pid, shuffled: !queue.shuffleEnabled)) {
            try? await ma.setShuffle(queueID: pid, enabled: !queue.shuffleEnabled)
        }
        await refresh()
    }

    /// Clear the queue and rebuild it with the playing track first:
    /// shuffle-on puts every other track of the source after it and
    /// lets MA randomize the tail (played tracks included, because
    /// the queue is brand new); shuffle-off restores the source
    /// playlist's original order rotated around the playing track.
    /// The playing track restarts at its saved position via seek,
    /// and the play/pause state is restored. Source: the active
    /// playlist when known; for shuffle-on, the queue's own tracks
    /// otherwise. Returns false (queue untouched) when the source
    /// or the playing track cannot be determined.
    private func rebuildQueue(queueID pid: String, shuffled: Bool) async -> Bool {
        guard let info = try? await ma.queueInfo(queueID: pid),
              let items = try? await ma.queueItems(queueID: pid, limit: 500),
              info.currentIndex >= 0, info.currentIndex < items.count,
              let currentURI = items[info.currentIndex].uri else { return false }

        var source: [String] = []
        var fromPlaylist = false
        if let active = storedActivePlaylist(),
           let tracks = try? await ma.playlistTracks(itemID: active.providerItemID,
                                                      providerInstance: active.providerInstance,
                                                      limit: 500),
           tracks.contains(where: { $0.uri == currentURI }) {
            source = tracks.map { $0.uri }
            fromPlaylist = true
        } else if shuffled {
            source = items.compactMap { $0.uri }
        }
        guard !source.isEmpty, source.contains(currentURI) else { return false }
        // Shuffle-off needs the playlist's original order.
        if !shuffled && !fromPlaylist { return false }

        let rest: [String]
        if shuffled {
            var r = source
            if let i = r.firstIndex(of: currentURI) { r.remove(at: i) }
            rest = r
        } else {
            guard let pos = source.firstIndex(of: currentURI) else { return false }
            rest = Array(source[(pos + 1)...]) + Array(source[..<pos])
        }
        let newOrder = [currentURI] + rest
        let elapsed = info.elapsed
        let wasPlaying = info.state == "playing"

        try? await ma.clearQueue(queueID: pid)
        if !shuffled {
            try? await ma.setShuffle(queueID: pid, enabled: false)
        }
        // Enqueue with retries and verification. Right after a
        // clear, the server can briefly refuse play_media with
        // "Queue is not available" while the player re-registers
        // (seen in the server log on 2026-11-23, on the off->on
        // toggle): a single failed enqueue there left the queue
        // EMPTY and playback dead. Retry until the tracks have
        // actually landed.
        var landed = false
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(2)) }
            try? await ma.enqueueTracks(queueID: pid, uris: newOrder)
            if let check = try? await ma.queueInfo(queueID: pid), check.items > 0 {
                landed = true
                break
            }
        }
        guard landed else { return false }
        if shuffled {
            try? await ma.setShuffle(queueID: pid, enabled: true)
        }
        // Starting playback can hit the same transient window;
        // retry once before giving up.
        do {
            try await ma.playQueueIndex(queueID: pid, index: 0)
        } catch {
            try? await Task.sleep(for: .seconds(2))
            try? await ma.playQueueIndex(queueID: pid, index: 0)
        }
        if elapsed > 5 {
            try? await ma.seek(playerID: pid, position: Int(elapsed))
        }
        if !wasPlaying {
            try? await ma.cmd("pause", playerID: pid)
        }
        return true
    }

    func cycleRepeat() async {
        guard let pid = ownPlayer?.id else { return }
        let next = switch queue.repeatMode {
        case "off": "all"
        case "all": "one"
        default: "off"
        }
        try? await ma.setRepeat(queueID: pid, mode: next)
        await refresh()
    }

    /// Apply the "perfect" EQ preset (iPhone output gain -11 dB) to this
    /// app's own player via the DSP config API.
    func applyPerfectEQ() async {
        guard let pid = ownPlayer?.id else { return }
        do {
            let current = try await ma.dspConfig(playerID: pid)
            try await ma.saveDSP(playerID: pid, config: EQPreset.config(current: current))
        } catch {
            errorText = "EQの適用に失敗しました: \(error.localizedDescription)"
        }
    }
}

extension MAClient {
    func setOwnQueueID(_ id: String) { ownQueueID = id }
}

/// A track the user played from search, persisted for the search
/// screen's "recent" row (MATrack itself is not Codable).
struct RecentTrack: Codable, Identifiable, Sendable {
    let uri: String
    let name: String
    let artists: String
    let imageURL: String?

    var id: String { uri }
}
