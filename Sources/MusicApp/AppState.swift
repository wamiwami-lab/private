import Foundation
import SwiftUI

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
    /// On return to the foreground, verify both planes cheaply and rebuild
    /// the connections if either is gone.
    func reconnectIfNeeded() async {
        if await ma.isAuthed, sendspin.isConnected,
           (try? await ma.players()) != nil {
            return
        }
        await connect()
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
        try? await ma.setShuffle(queueID: pid, enabled: !queue.shuffleEnabled)
        await refresh()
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
