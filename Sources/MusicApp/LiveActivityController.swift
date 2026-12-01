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
/// While playing, a 1 s frame timer advances the animfx Yachiyo
/// animation: the frame is derived from the playback position
/// (2 fps phase over 4 poses, direction flips about every 5 s) and
/// pushed via activity.update at most once per second. How much of
/// that iOS actually renders is exactly what this build tests.
@MainActor
final class LiveActivityController {
    /// Live Activity is enabled again (2026-12-01, user decision:
    /// test build with the animfx frames). It was disabled on
    /// 2026-11-30 after the first trial: on the direct route the
    /// system Now Playing owns the Dynamic Island, and when both
    /// were active iOS split the island and demoted this activity
    /// to its minimal view (no waveform), while the sub-second
    /// TimelineView animation froze once the Live Activity update
    /// budget ran out. This build accepts the minimal-view demotion
    /// as a given and drives the animation from pushed content
    /// updates instead (frameIndex, throttled to 1 update/s).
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
    private var lastFrameIndex = -1
    private var lastPushAt = Date.distantPast

    // Latest playback snapshot from sync(). The frame timer uses it
    // to advance the animation between sync() calls (which arrive
    // on the 2 s poll), extrapolating the position from the wall
    // clock while playback runs.
    private var animTrack: DirectTrack?
    private var animIsPlaying = false
    private var animBaseElapsed: Double = 0
    private var animBaseDate = Date()
    private var animDuration: Double = 0
    private var frameTimer: Task<Void, Never>?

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
        let frame = isPlaying ? Self.frameIndex(forElapsed: elapsed) : 0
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
            frameIndex: frame
        )
        let stale = (isPlaying ? startedAt : Date()).addingTimeInterval(dur + 300)

        // Snapshot for the frame timer, which advances the
        // animation between sync() calls while playback runs.
        animTrack = track
        animIsPlaying = isPlaying
        animBaseElapsed = elapsed
        animBaseDate = Date()
        animDuration = dur
        if isPlaying {
            startFrameTimer()
        } else {
            stopFrameTimer()
        }

        if let activity {
            let drift = lastStartedAt.map { abs($0.timeIntervalSince(startedAt)) } ?? 999
            // A frame advance on its own also justifies a push, but
            // at most once per second (the frame timer normally
            // drives those; sync() can beat it to a boundary).
            let framePush = isPlaying && frame != lastFrameIndex
                && Date().timeIntervalSince(lastPushAt) >= 1
            if lastVideoId == track.videoId, lastIsPlaying == isPlaying,
               lastPeaksCount == peaks.count, drift < 3, !framePush {
                return
            }
            remember(videoId: track.videoId, isPlaying: isPlaying,
                     startedAt: startedAt, peaksCount: peaks.count,
                     frameIndex: frame)
            lastPushAt = Date()
            Task { await activity.update(ActivityContent(state: state, staleDate: stale)) }
        } else {
            do {
                activity = try Activity.request(
                    attributes: MusicActivityAttributes(),
                    content: ActivityContent(state: state, staleDate: stale),
                    pushType: nil
                )
                remember(videoId: track.videoId, isPlaying: isPlaying,
                         startedAt: startedAt, peaksCount: peaks.count,
                         frameIndex: frame)
                lastPushAt = Date()
            } catch {
                // Live Activities unavailable (disabled by the user
                // or unsupported): stay silent, playback is unaffected.
                activity = nil
            }
        }
    }

    /// Animation frame for a playback position: a 2 fps phase over
    /// the 4 poses, with the facing direction flipping about every
    /// 5 s. 0...3 right-facing, 4...7 mirrored (see YachiyoSprites).
    private static func frameIndex(forElapsed elapsed: Double) -> Int {
        let t = max(0, elapsed)
        let step = Int(t * 2) % 4
        let flipped = Int(t / 5) % 2 == 1
        return flipped ? step + 4 : step
    }

    private func startFrameTimer() {
        guard frameTimer == nil else { return }
        frameTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.frameTick()
            }
        }
    }

    private func stopFrameTimer() {
        frameTimer?.cancel()
        frameTimer = nil
    }

    /// One frame-timer step: extrapolate the playback position from
    /// the last sync() snapshot and, if the animation frame has
    /// advanced, push it. The 1 s tick is what enforces the
    /// at-most-one-update-per-second cap.
    private func frameTick() {
        guard Self.isEnabled, animIsPlaying, let track = animTrack,
              let activity else { return }
        let elapsedNow = animBaseElapsed + Date().timeIntervalSince(animBaseDate)
        let frame = Self.frameIndex(forElapsed: elapsedNow)
        guard frame != lastFrameIndex else { return }
        let dur = animDuration
        let startedAt = Date().addingTimeInterval(-elapsedNow)
        let peaks = peaksCache[track.videoId] ?? []
        let state = MusicActivityAttributes.ContentState(
            title: track.title,
            artist: track.artist,
            isPlaying: true,
            startedAt: startedAt,
            frozenElapsed: elapsedNow,
            duration: dur,
            peaks: peaks,
            frameIndex: frame
        )
        let stale = startedAt.addingTimeInterval(dur + 300)
        remember(videoId: track.videoId, isPlaying: true,
                 startedAt: startedAt, peaksCount: peaks.count,
                 frameIndex: frame)
        lastPushAt = Date()
        Task { await activity.update(ActivityContent(state: state, staleDate: stale)) }
    }

    func end() {
        stopFrameTimer()
        animTrack = nil
        animIsPlaying = false
        lastVideoId = nil
        lastIsPlaying = nil
        lastStartedAt = nil
        lastPeaksCount = -1
        lastFrameIndex = -1
        lastPushAt = Date.distantPast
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

    private func remember(videoId: String, isPlaying: Bool, startedAt: Date, peaksCount: Int, frameIndex: Int) {
        lastVideoId = videoId
        lastIsPlaying = isPlaying
        lastStartedAt = startedAt
        lastPeaksCount = peaksCount
        lastFrameIndex = frameIndex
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
