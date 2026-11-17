# MusicApp (native iOS) — YouTube Music player for iPhone via Music Assistant

A native SwiftUI iOS app that plays YouTube Music **on the iPhone itself**
through Music Assistant (MA) on the home server:

- **Audio plane:** Sendspin protocol via [SendspinKit](https://github.com/Sendspin/SendspinKit)
  (the app registers as a Sendspin player; MA streams to it).
- **Control plane:** the MA WebSocket API directly (`ws://<host>:8095/ws`),
  authenticated with a long-lived token that the **user types into the app**
  (Settings tab) and that is stored **only in the iOS Keychain**.
  The token is never hardcoded, never in this repository.

Echo / TV keep using MA exactly as before; this app only ever controls its
own player registration.

## Features (mapped to live-verified MA API calls)

All of these were exercised against the real server (MA 2.10.12) on
2026-11-17 using a throwaway Sendspin probe player — Echo/TV were not touched:

| Feature | MA command(s) | Verified |
|---|---|---|
| Play / pause / stop / next / previous | `players/cmd/*` | ✅ (play/stop on probe) |
| Volume | `players/cmd/volume_set` | ✅ (pattern from existing relays) |
| Play a specified track from a playlist | `music/playlists/playlist_tracks` via the **provider instance** + `player_queues/play_media` | ✅ state became `playing` with the chosen track |
| Playlist list | `music/playlists/library_items` | ✅ |
| Track search | `music/search` | ✅ |
| Queue view / delete / clear | `player_queues/items`, `delete_item`, `clear` | ✅ (items/clear) |
| **Queue reorder** | `player_queues/move_item` `{queue_item_id, pos_shift}` | ✅ item actually moved |
| Shuffle | `player_queues/shuffle` `{shuffle_enabled}` | ✅ read back `true` |
| Repeat (off/all/one) | `player_queues/repeat` `{repeat_mode}` | ✅ read back `one` |
| EQ preset apply | `config/players/dsp/get` + `config/players/dsp/save` | ✅ (same pattern as existing tooling; "perfect" bands, output −11 dB on iPhone players) |
| Add track to playlist | `music/playlists/add_playlist_tracks` | ⚠️ API exists, but **YouTube Music provider does not support editing playlists** — the server-side task fails with `Provider YouTube Music does not support editing playlists` (seen in the MA server log). Works only for editable (e.g. builtin/library) playlists. |
| Download tracks to iPhone | — | ❌ Not possible: MA has no offline saving. Not implemented, by design. |

Playlist *reordering inside a stored playlist* (as opposed to the queue)
has no MA API at all — only queue reorder exists. The app therefore offers
reordering in the Queue tab, which is where playback order is decided.

## SendspinKit compatibility (researched 2026-11-17)

- SendspinKit: latest release **v1.0.1**; requires **iOS 17+ / Swift 6.2+**
  (swift-tools 6.2, Xcode 26+). SPM: `.package(url: ..., from: "1.0.0")`.
  Dependencies include FLAC/ogg xcframeworks and swift-sodium (pairing crypto).
- MA 2.10.12's Sendspin server speaks **protocol version 1** and accepted a
  plain, unpaired `client/hello` from a test client, registering it as a
  player (`connection_reason: discovery`, no pairing demanded) — verified live.
- SendspinKit implements the newer spec revision including the CPace/Noise
  **pairing layer** (device identity + PSK in Keychain, pairing codes/tokens).
  It explicitly offers `access: .allowUnpaired` for servers that permit guest
  access, which is the mode this app uses. MA's own current docs likewise
  describe both "Connect unpaired" (guest) and "Pair device" flows, and
  aiosendspin ≥ 7 requires PSK pairing for *reconnects of known clients* —
  a known failure mode of legacy clients (first connect OK, reconnect
  rejected). SendspinKit's persistent device identity is designed for
  exactly that world.
- Existence proof: **Xonora for iOS** (a SwiftUI MA client, now retired)
  shipped on-device Sendspin playback using a SendspinKit fork against
  MA 2.7/2.8 — the same architecture as this app.
- **Verdict: realistic, with one unverified link.** The base protocol and
  access mode line up, and a comparable app has shipped. What has NOT been
  verified is SendspinKit 1.0.x's session *activation* flow completing
  against MA 2.10.12 specifically (the library's changelog shows ongoing
  "spec alignment" churn). First device/simulator run must confirm:
  connect → player appears in MA → audio plays → reconnect after app
  restart still works. Fallbacks if activation fails: (1) pin an older
  SendspinKit tag, (2) wait for / upgrade MA's Sendspin to spec 1.0,
  (3) implement a minimal in-app Sendspin client speaking the preview
  protocol (the probe in this session proves that protocol works).

## Project layout

- `project.yml` — XcodeGen definition (generates `MusicApp.xcodeproj`).
- `Sources/MusicApp/` — SwiftUI app:
  - `MusicApp.swift`, `Views/ContentView.swift` — tab shell
  - `Views/NowPlayingView.swift` — artwork, transport, shuffle/repeat, volume
  - `Views/SearchView.swift` — track search, tap-to-play
  - `Views/PlaylistsView.swift` — playlists + tracks, tap a track to play it
    (and the rest of the playlist queues behind it)
  - `Views/QueueView.swift` — queue with drag reorder + delete + clear
  - `Views/SettingsView.swift` — server/token entry, Sendspin status, EQ apply
  - `MAClient.swift` — MA WebSocket API client (auth envelope, typed helpers)
  - `SendspinService.swift` — SendspinKit device/client lifecycle
  - `AppState.swift` — shared state, polling, own-player discovery
  - `EQPreset.swift` — the "perfect" preset (bands verbatim from
    `~/workspace/echo-home/eq-presets/perfect.json`, iPhone output gain −11 dB)
  - `KeychainStore.swift`, `Models.swift`
- `.github/workflows/build.yml` — macOS runner → unsigned IPA artifact.

## Building

```sh
brew install xcodegen
xcodegen generate
open MusicApp.xcodeproj   # Xcode 26+
```

Or push to GitHub and run the **Build unsigned IPA** workflow; it produces
`MusicApp-unsigned.ipa` as an artifact. Unsigned means it cannot be
installed as-is — see below.

## Installing on the iPhone (not yet done — needs the user)

One of:
- **SideStore / AltStore** with a free Apple ID (re-signs on device/Wi-Fi;
  free provisioning expires after 7 days, SideStore refreshes automatically).
- **Paid Apple Developer account** ($99/yr): sign in Xcode or via CI with a
  certificate; 1-year provisioning.
- A Mac with Xcode + the iPhone in developer mode can also install a
  development build directly (free account, 7-day profile).

## Known unverified items

- No Swift compiler exists in this environment: **the code has not been
  compiled**. Expect small fix-ups on first Xcode build (SendspinKit event
  case names and `PlayerConfiguration` argument labels follow the README's
  Quick Start as of v1.0.1).
- SendspinKit ↔ MA 2.10.12 activation/reconnect behavior (see verdict above).
- The GitHub Actions runner image must ship Xcode 26+ (Swift 6.2); the
  workflow selects the newest Xcode on the runner and may need a newer
  `runs-on` image.
- The app finds its own MA player by matching the announced name
  ("MusicApp iPhone") in `players/all`; the exact player_id that
  SendspinKit's device identity receives is assigned by the server.
- Background/lock-screen playback: `UIBackgroundModes: audio` is declared;
  actual behavior depends on SendspinKit's audio session handling.
