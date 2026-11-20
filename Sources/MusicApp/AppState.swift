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
        if queue.shuffleEnabled {
            // Turning shuffle OFF (YouTube Music behavior): restore
            // the source playlist's original order around the playing
            // track. Falls back to a plain toggle, queue order
            // untouched, when the source playlist is unknown.
            if !(await restoreOriginalOrder(queueID: pid)) {
                try? await ma.setShuffle(queueID: pid, enabled: false)
            }
        } else {
            // Turning shuffle ON (user request): re-shuffle the WHOLE
            // source playlist, already-played tracks included, while
            // the playing track keeps playing. When the source
            // playlist is unknown, fall back to pulling the played
            // prefix of the queue back into the upcoming pool.
            if !(await reshuffleWholePlaylist(queueID: pid)) {
                await reshuffleQueuePlayedBack(queueID: pid)
            }
        }
        await refresh()
    }

    /// Rebuild the queue from the active playlist: append every
    /// playlist track except the playing one, delete the old copies,
    /// then turn shuffle on so MA randomizes everything after the
    /// playing track. Returns false (queue left untouched) when the
    /// playlist is unknown or the playing track is not in it.
    private func reshuffleWholePlaylist(queueID pid: String) async -> Bool {
        guard let active = storedActivePlaylist(),
              let info = try? await ma.queueInfo(queueID: pid),
              let items = try? await ma.queueItems(queueID: pid, limit: 500),
              info.currentIndex >= 0, info.currentIndex < items.count else { return false }
        let current = items[info.currentIndex]
        guard let currentURI = current.uri,
              let tracks = try? await ma.playlistTracks(itemID: active.providerItemID,
                                                         providerInstance: active.providerInstance,
                                                         limit: 500),
              tracks.contains(where: { $0.uri == currentURI }) else { return false }
        var addURIs = tracks.map { $0.uri }
        if let i = addURIs.firstIndex(of: currentURI) { addURIs.remove(at: i) }
        // Append FIRST: if this fails, the existing queue is untouched.
        do {
            try await ma.enqueueTracks(queueID: pid, uris: addURIs)
        } catch {
            return false
        }
        // Delete the old copies (everything queued before, except the
        // playing item itself).
        let oldIDs = Set(items.map { $0.queueItemID })
        guard let now = try? await ma.queueItems(queueID: pid, limit: 500) else { return false }
        for item in now where oldIDs.contains(item.queueItemID) && item.queueItemID != current.queueItemID {
            try? await ma.deleteQueueItem(queueID: pid, queueItemID: item.queueItemID)
        }
        // Verify the old copies are really gone. If deletion failed,
        // remove the copies appended above instead, so the queue is
        // restored rather than bloated, and let the fallback run.
        if let after = try? await ma.queueItems(queueID: pid, limit: 500),
           after.contains(where: { oldIDs.contains($0.queueItemID) && $0.queueItemID != current.queueItemID }) {
            for item in after where !oldIDs.contains(item.queueItemID) && item.queueItemID != current.queueItemID {
                try? await ma.deleteQueueItem(queueID: pid, queueItemID: item.queueItemID)
            }
            return false
        }
        try? await ma.setShuffle(queueID: pid, enabled: true)
        return true
    }

    /// Rebuild the queue in the source playlist's original order
    /// (YouTube Music's shuffle-off behavior): append the playlist
    /// tracks rotated around the playing track — the tracks after
    /// it in the playlist first, then the ones before it — delete
    /// the old copies, and turn shuffle off. The playing item is
    /// never deleted or re-appended, so playback never stops.
    /// Returns false when the playlist is unknown or the playing
    /// track is not in it; the caller then just turns shuffle off.
    private func restoreOriginalOrder(queueID pid: String) async -> Bool {
        guard let active = storedActivePlaylist(),
              let info = try? await ma.queueInfo(queueID: pid),
              let items = try? await ma.queueItems(queueID: pid, limit: 500),
              info.currentIndex >= 0, info.currentIndex < items.count else { return false }
        let current = items[info.currentIndex]
        guard let currentURI = current.uri,
              let tracks = try? await ma.playlistTracks(itemID: active.providerItemID,
                                                         providerInstance: active.providerInstance,
                                                         limit: 500),
              let curPos = tracks.firstIndex(where: { $0.uri == currentURI }) else { return false }
        // Original order rotated around the playing track.
        let ordered = Array(tracks[(curPos + 1)...]) + Array(tracks[..<curPos])
        // Shuffle off FIRST, so the appended items keep this order
        // instead of being folded into the shuffled tail.
        try? await ma.setShuffle(queueID: pid, enabled: false)
        if ordered.isEmpty { return true }
        // Append FIRST: if this fails, only the shuffle flag changed.
        do {
            try await ma.enqueueTracks(queueID: pid, uris: ordered.map { $0.uri })
        } catch {
            return false
        }
        // Delete the old copies (everything queued before, except
        // the playing item itself).
        let oldIDs = Set(items.map { $0.queueItemID })
        guard let now = try? await ma.queueItems(queueID: pid, limit: 500) else { return false }
        for item in now where oldIDs.contains(item.queueItemID) && item.queueItemID != current.queueItemID {
            try? await ma.deleteQueueItem(queueID: pid, queueItemID: item.queueItemID)
        }
        // Verify the old copies are really gone. If deletion failed,
        // remove the copies appended above instead, so the queue is
        // not left bloated, and report failure.
        if let after = try? await ma.queueItems(queueID: pid, limit: 500),
           after.contains(where: { oldIDs.contains($0.queueItemID) && $0.queueItemID != current.queueItemID }) {
            for item in after where !oldIDs.contains(item.queueItemID) && item.queueItemID != current.queueItemID {
                try? await ma.deleteQueueItem(queueID: pid, queueItemID: item.queueItemID)
            }
            return false
        }
        return true
    }

    /// Fallback reshuffle for queues not built from a known playlist:
    /// move the already-played prefix, item by item, to the end of
    /// the queue, then turn shuffle on. MA only shuffles items after
    /// the current position, so this puts the played tracks back in
    /// play; the playing track itself is never moved.
    private func reshuffleQueuePlayedBack(queueID pid: String) async {
        if let info = try? await ma.queueInfo(queueID: pid),
           let items = try? await ma.queueItems(queueID: pid, limit: 500),
           info.currentIndex > 0, info.currentIndex < items.count {
            let playedIDs = items.prefix(info.currentIndex).map { $0.queueItemID }
            let shift = items.count - 1
            for qid in playedIDs {
                // Each moved item lands at the end; the next played
                // item is again at the head of the queue.
                try? await ma.moveQueueItem(queueID: pid, queueItemID: qid, posShift: shift)
            }
        }
        try? await ma.setShuffle(queueID: pid, enabled: true)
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
