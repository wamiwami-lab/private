import Foundation
import SendspinKit

/// Wraps SendspinKit: this app registers itself as a Sendspin *player*
/// (plus controller/metadata roles) against the Music Assistant server, so
/// audio plays on the iPhone itself.
///
/// Compatibility notes (researched 2026-11-17, see README):
///  - MA 2.10.12's Sendspin server speaks protocol version 1 and accepts
///    connections without pairing (guest / legacy access). A plain
///    client/hello from a test client was accepted and registered as a
///    player — verified live from a script, not yet from this app.
///  - SendspinKit implements the newer spec revision including the
///    CPace/Noise pairing layer. We therefore connect with
///    `access: .allowUnpaired`, which the library explicitly provides for
///    unpaired servers. The device identity + pairing secret are still
///    created and kept in the Keychain (via KeychainSendspinDeviceStorage),
///    so a future pairing flow against a newer MA remains possible.
///  - UNVERIFIED: whether SendspinKit 1.0.x's activation flow completes
///    against MA 2.10.12. First real test must happen on a device/simulator
///    build. If activation fails, fallbacks are listed in the README.
@MainActor
final class SendspinService: ObservableObject {
    @Published var isConnected = false
    @Published var statusText = "未接続"
    @Published var nowPlayingTitle: String?
    @Published var nowPlayingArtist: String?

    private var device: SendspinDevice?
    private var client: SendspinClient?
    private var eventTask: Task<Void, Never>?

    /// The name this app announces; Music Assistant shows it as the player
    /// name, and AppState matches the MA player by this name.
    static let clientName = "MusicApp iPhone"

    func connect(host: String) async {
        do {
            if device == nil {
                device = try await SendspinDevice.open(
                    storage: try KeychainSendspinDeviceStorage(
                        service: "com.yachiyo.musicapp.sendspin",
                        account: "sendspin-device"
                    )
                )
            }
            guard let device else { return }
            let playerConfig = try PlayerConfiguration(
                bufferCapacity: 1_048_576,
                supportedFormats: [
                    try AudioFormatSpec(codec: .pcm, channels: 2, sampleRate: 48_000, bitDepth: 16),
                    try AudioFormatSpec(codec: .flac, channels: 2, sampleRate: 48_000, bitDepth: 16),
                    try AudioFormatSpec(codec: .opus, channels: 2, sampleRate: 48_000, bitDepth: 16),
                ],
                requiredLeadTimeMs: 100,
                minBufferMs: 500
            )
            let client = try SendspinClient(
                device: device,
                name: Self.clientName,
                roles: [.playerV1, .controllerV1, .metadataV1],
                playerConfig: playerConfig,
                access: .allowUnpaired
            )
            self.client = client
            startEventLoop(client)
            // MA's Sendspin server for external clients listens on 8927.
            // (The /sendspin path on 8095 is reserved for MA's built-in
            // web player and rejects other clients.)
            let url = URL(string: "ws://\(host):8927/sendspin")!
            try await client.connect(to: url)
            isConnected = true
            statusText = "接続済み"
        } catch {
            statusText = "接続エラー: \(error.localizedDescription)"
            isConnected = false
        }
    }

    func disconnect() {
        eventTask?.cancel()
        eventTask = nil
        client = nil
        isConnected = false
        statusText = "未接続"
    }

    private func startEventLoop(_ client: SendspinClient) {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            for await event in client.events() {
                guard let self else { return }
                switch event {
                case .serverConnected(let info):
                    self.statusText = "接続済み: \(info.name)"
                    self.isConnected = true
                case .streamStarted(let format):
                    self.statusText = "再生中 (\(format.codec) \(format.sampleRate)Hz)"
                case .metadataReceived(let metadata):
                    self.nowPlayingTitle = metadata.title
                    self.nowPlayingArtist = metadata.artist
                case .disconnected(let reason):
                    self.isConnected = false
                    self.statusText = "切断: \(reason)"
                default:
                    break
                }
            }
        }
    }
}
