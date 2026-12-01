import ActivityKit
import Foundation

/// Owns the MusicApp Live Activity for direct-route playback.
///
/// AppState calls sync() next to its Now Playing updates (the 2 s
/// poll) and immediately on track / play-state changes; the
/// controller dedupes against the last pushed state, so the chatty
/// call sites cost nothing. Waveform peaks are fetched from the
/// relay once per track and cached; until they land, the island
/// shows a flat line and the next poll fills them in.
///
/// The animfx Yachiyo animation itself needs no updates at all:
/// the widget flipbooks it from timer text and a mask font (see
/// AnimMaskView / YachiyoMaskFont in the widget target), so this
/// controller only pushes on track, play-state and peaks changes,
/// like it did before the animation existed.
@MainActor
final class LiveActivityController {
    /// Live Activity is enabled (2026-12-01, user decision: test
    /// build with the animfx frames). History: disabled on
    /// 2026-11-30 after the first trial - on the direct route the
    /// system Now Playing owns the Dynamic Island, and when both
    /// were active iOS split the island and demoted this activity
    /// to its minimal view (no waveform), while the sub-second
    /// TimelineView animation froze once the Live Activity update
    /// budget ran out. The next build drove the animation from
    /// pushed content updates (frameIndex, throttled to 1 update/s);
    /// the current build accepts the minimal-view demotion as a
    /// given and animates entirely on the widget side via the
    /// timer-text mask hack, so updates are back to state changes
    /// only.
    static let isEnabled = true

    /// Set by AppState (same instance the DirectPlayer uses).
    var relay: RelayClient?

    private var activity: Activity<MusicActivityAttributes>?
    private var cleanedLeftovers = false
    private var peaksCache: [String: [Int]] = [:]
    private var peaksInFlight: Set<String> = []

    // Last pushed state signature, for dedupe.
    private var lastVideoId: String?
    private var lastIsPlaying: Bool?
    private var lastStartedAt: Date?
    private var lastPeaksCount = -1

    func sync(track: DirectTrack?, isPlaying: Bool, elapsed: Double, duration: Double) {
        guard Self.isEnabled else {
            // Disabled: make sure nothing from an earlier build is
            // still on the island, then stay out of the way.
            endAllActivities()
            return
        }
        guard let track else {
            end()
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if !cleanedLeftovers {
            cleanedLeftovers = true
            // A previous app run may have left an activity behind
            // (the app was killed mid-playback); clear those before
            // starting ours.
            for leftover in Activity<MusicActivityAttributes>.activities {
                Task { await leftover.end(nil, dismissalPolicy: .immediate) }
            }
        }

        fetchPeaksIfNeeded(for: track.videoId)
        let peaks = peaksCache[track.videoId] ?? []
        let dur = duration > 0 ? duration : Double(track.duration)
        // While paused the position is frozen; pin startedAt to a
        // fixed epoch so repeated syncs dedupe instead of pushing a
        // "new" startedAt every poll.
        let startedAt = isPlaying
            ? Date().addingTimeInterval(-elapsed)
            : Date(timeIntervalSince1970: 0)
        let state = MusicActivityAttributes.ContentState(
            title: track.title,
            artist: track.artist,
            isPlaying: isPlaying,
            startedAt: startedAt,
            frozenElapsed: elapsed,
            duration: dur,
            peaks: peaks,
            frameIndex: 0
        )
        let stale = (isPlaying ? startedAt : Date()).addingTimeInterval(dur + 300)

        if let activity {
            let drift = lastStartedAt.map { abs($0.timeIntervalSince(startedAt)) } ?? 999
            if lastVideoId == track.videoId, lastIsPlaying == isPlaying,
               lastPeaksCount == peaks.count, drift < 3 {
                return
            }
            remember(videoId: track.videoId, isPlaying: isPlaying,
                     startedAt: startedAt, peaksCount: peaks.count)
            Task { await activity.update(ActivityContent(state: state, staleDate: stale)) }
        } else {
            do {
                activity = try Activity.request(
                    attributes: MusicActivityAttributes(),
                    content: ActivityContent(state: state, staleDate: stale),
                    pushType: nil
                )
                remember(videoId: track.videoId, isPlaying: isPlaying,
                         startedAt: startedAt, peaksCount: peaks.count)
            } catch {
                // Live Activities unavailable (disabled by the user
                // or unsupported): stay silent, playback is unaffected.
                activity = nil
            }
        }
    }

    func end() {
        lastVideoId = nil
        lastIsPlaying = nil
        lastStartedAt = nil
        lastPeaksCount = -1
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// Ends our activity plus any leftover from an earlier run or
    /// build. Used while the feature is disabled so an activity
    /// started by a previous build does not linger on the island.
    private func endAllActivities() {
        end()
        for act in Activity<MusicActivityAttributes>.activities {
            Task { await act.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func remember(videoId: String, isPlaying: Bool, startedAt: Date, peaksCount: Int) {
        lastVideoId = videoId
        lastIsPlaying = isPlaying
        lastStartedAt = startedAt
        lastPeaksCount = peaksCount
    }

    private func fetchPeaksIfNeeded(for videoId: String) {
        guard peaksCache[videoId] == nil, !peaksInFlight.contains(videoId),
              let relay else { return }
        peaksInFlight.insert(videoId)
        Task {
            let peaks = await relay.waveform(videoId: videoId)
            peaksInFlight.remove(videoId)
            if let peaks {
                peaksCache[videoId] = peaks
            }
        }
    }
}
