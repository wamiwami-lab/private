#!/usr/bin/env python3
"""Music relay for the direct-play iPhone app.

Serves YouTube audio as plain files over HTTP so the app can decode and
play locally (AVAudioEngine + EQ) instead of going through Music
Assistant / Sendspin.

Endpoints:
  GET /health
  GET /track?v=<videoId>   -> FLAC audio when the Opus source can be
                              transcoded (ffmpeg in ./bin), else m4a;
                              cached on disk, Range supported
  GET /search?q=<query>    -> JSON song results (ytmusicapi, no auth);
                              duplicate videoIds collapsed (first wins)
  GET /suggest?q=<query>   -> JSON {suggestions: [str]} typing-time
                              search suggestions (ytmusicapi, no auth)
  GET /playlist?id=<id>    -> JSON playlist + tracks (ytmusicapi, no auth)
  GET /waveform?v=<videoId> -> JSON {videoId, duration, peaks[240]}
                              whole-track waveform peaks for the app's
                              Live Activity (Dynamic Island); computed
                              once with ffmpeg and cached on disk
  GET /home                -> JSON {authed, shelves[{title, items[]}]}
                              YouTube Music home shelves; personalized
                              when the cookies.txt login works (client
                              built from the cookies, SAPISIDHASH auth),
                              generic shelves otherwise (authed=false)
  GET /radio?videoId=<id>  -> JSON {seed, trackCount, tracks[]}
                              radio continuation for one seed track
                              (get_watch_playlist radio=True, the
                              "start radio" mix), tracks in the
                              /playlist song shape; the seed itself
                              is removed from the response
  POST /remix              -> {videoId,title,artist} enqueue a
                              ドパガキRemix generation job (idempotent;
                              a failed job is re-queued)
  GET /remix/status?v=<id> -> {state: queued|running|done|failed|none,
                              stage, error, warning, queuedAt,
                              finishedAt, ...} (warning: measurement
                              check failures on a done job, else null;
                              the job stays done and playable)
  GET /remix/list          -> {jobs:[status, ...]} (all known jobs)
  GET /remix/file?v=<id>   -> generated mp3, Range supported
  POST /remix/retry        -> {videoId} re-queue a failed job

Remix generation runs one track at a time on a background worker
thread, so playback endpoints are never blocked by it. Jobs persist
in remix/jobs.json; a job left "running" by a restart returns to
"queued". The actual audio work is delegated to an external
pipeline command (see _remix_plan): REMIX_COMMAND template, or
~/server/remix-pipeline/run.sh when present. Without a pipeline the
job fails with 生成パイプラインが未配置です and can be retried later.

Access is limited to the home LAN and the tailnet by source IP.
Run: .venv/bin/python relay.py   (port 55225)
"""

import glob
import hashlib
import ipaddress
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import threading
import time
from array import array
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

BASE = os.path.dirname(os.path.abspath(__file__))
CACHE = os.path.join(BASE, "cache")
YTDLP = os.path.join(BASE, ".venv", "bin", "yt-dlp")
FFMPEG = os.path.join(BASE, "bin", "ffmpeg")
DENO = os.path.join(BASE, "bin", "deno")
COOKIES = os.path.join(BASE, "cookies.txt")
PORT = int(os.environ.get("RELAY_PORT", "55225"))

ALLOWED_NETS = [
    ipaddress.ip_network("127.0.0.0/8"),
    ipaddress.ip_network("192.168.11.0/24"),
    ipaddress.ip_network("100.64.0.0/10"),  # tailnet (CGNAT range)
]

_locks: dict[str, threading.Lock] = {}
_locks_guard = threading.Lock()
_ytm = None
_ytm_guard = threading.Lock()


def allowed(ip):
    try:
        addr = ipaddress.ip_address(ip)
    except ValueError:
        return False
    return any(addr in net for net in ALLOWED_NETS)


def lock_for(key):
    with _locks_guard:
        return _locks.setdefault(key, threading.Lock())


def ytmusic():
    global _ytm
    with _ytm_guard:
        if _ytm is None:
            from ytmusicapi import YTMusic

            _ytm = YTMusic()
        return _ytm


YTM_ORIGIN = "https://music.youtube.com"
_ytm_auth = None
_ytm_auth_mtime = None
_ytm_auth_guard = threading.Lock()


def _parse_cookies_txt(path):
    """Parse a Netscape cookies.txt into {name: value} (YouTube only)."""
    cookies = {}
    try:
        with open(path, encoding="utf-8", errors="ignore") as fh:
            for line in fh:
                if line.startswith("#") or not line.strip():
                    continue
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 7 and "youtube.com" in parts[0]:
                    cookies[parts[5]] = parts[6]
    except OSError:
        pass
    return cookies


def ytmusic_authed():
    """Authenticated ytmusicapi client built from cookies.txt.

    Returns the cached client, or None when the cookies are missing
    or carry no SAPISID. The client is rebuilt whenever cookies.txt
    changes (the weekly cookie check replaces the file) and after
    _drop_authed(). Auth is the SAPISIDHASH scheme the web client
    uses; the recipe was verified live on 2026-11-30, when the
    personalized home shelves came back with it.
    """
    global _ytm_auth, _ytm_auth_mtime
    if not os.path.exists(COOKIES):
        return None
    try:
        mtime = os.path.getmtime(COOKIES)
    except OSError:
        return None
    with _ytm_auth_guard:
        if _ytm_auth is not None and _ytm_auth_mtime == mtime:
            return _ytm_auth
        cookies = _parse_cookies_txt(COOKIES)
        sapisid = cookies.get("SAPISID") or cookies.get("__Secure-3PAPISID")
        if not sapisid or not cookies:
            _ytm_auth = None
            _ytm_auth_mtime = mtime
            return None
        ts = int(time.time())
        digest = hashlib.sha1(
            ("%d %s %s" % (ts, sapisid, YTM_ORIGIN)).encode("utf-8")
        ).hexdigest()
        headers = {
            "User-Agent": (
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                "AppleWebKit/537.36 (KHTML, like Gecko) "
                "Chrome/131.0.0.0 Safari/537.36"
            ),
            "Accept": "*/*",
            "Accept-Language": "ja-JP,ja;q=0.9",
            "Content-Type": "application/json",
            "X-Goog-AuthUser": "0",
            "x-origin": YTM_ORIGIN,
            "origin": YTM_ORIGIN,
            "Cookie": "; ".join("%s=%s" % kv for kv in cookies.items()),
            "Authorization": "SAPISIDHASH %d_%s" % (ts, digest),
        }
        from ytmusicapi import YTMusic

        _ytm_auth = YTMusic(auth=headers, language="ja", location="JP")
        _ytm_auth_mtime = mtime
        return _ytm_auth


def _drop_authed():
    """Forget the authenticated client (stale auth); the next
    ytmusic_authed() call rebuilds it with a fresh SAPISIDHASH."""
    global _ytm_auth, _ytm_auth_mtime
    with _ytm_auth_guard:
        _ytm_auth = None
        _ytm_auth_mtime = None


def home_item_json(item):
    """Normalize one ytmusicapi home-shelf item.

    Shelf contents mix shapes: songs/videos carry a videoId,
    playlists/albums a browseId, and the metadata keys differ per
    kind. Returns None for items with nothing displayable.
    """
    if not isinstance(item, dict):
        return None
    title = item.get("title")
    if not title:
        return None
    artists = item.get("artists") or []
    artist = ", ".join(
        a.get("name", "")
        for a in artists
        if isinstance(a, dict) and a.get("name")
    )
    if not artist and isinstance(item.get("artist"), str):
        artist = item["artist"]
    thumbs = item.get("thumbnails") or []
    thumbnail = None
    if thumbs and isinstance(thumbs[-1], dict):
        thumbnail = thumbs[-1].get("url")
    video_id = item.get("videoId")
    browse_id = item.get("browseId") or item.get("playlistId")
    if video_id:
        kind = "song" if isinstance(item.get("album"), dict) else "video"
    elif browse_id:
        if browse_id.startswith("MPRE") or item.get("type") in (
            "Album",
            "Single",
            "EP",
        ):
            kind = "album"
        elif browse_id.startswith("VL") or item.get("playlistId"):
            kind = "playlist"
        else:
            kind = "other"
    else:
        kind = "other"
    subtitle = artist
    if kind == "album" and item.get("year"):
        subtitle = (
            "%s • %s" % (artist, item["year"]) if artist else str(item["year"])
        )
    if kind == "playlist" and not subtitle:
        subtitle = item.get("description") or ""
    return {
        "videoId": video_id,
        "browseId": browse_id,
        "title": title,
        "artist": artist,
        "subtitle": subtitle,
        "thumbnail": thumbnail,
        "kind": kind,
    }


def _shelves_json(shelves):
    out = []
    for shelf in shelves or []:
        if not isinstance(shelf, dict):
            continue
        items = [home_item_json(i) for i in shelf.get("contents") or []]
        items = [i for i in items if i]
        if shelf.get("title") and items:
            out.append({"title": shelf["title"], "items": items})
    return out


def home_data():
    """YouTube Music home shelves, personalized when possible.

    Uses the authenticated client so the shelves are the user's own
    (もう一度聴く etc.). Any auth failure falls back to the
    unauthenticated home feed and reports authed=False.
    """
    try:
        client = ytmusic_authed()
    except Exception:  # noqa: BLE001 - fall back to unauthenticated
        client = None
    if client is not None:
        try:
            return {
                "authed": True,
                "shelves": _shelves_json(client.get_home(limit=10)),
            }
        except Exception:  # noqa: BLE001 - stale auth; drop and fall back
            _drop_authed()
    return {"authed": False, "shelves": _shelves_json(ytmusic().get_home(limit=10))}


def _cookies_args():
    """yt-dlp args for the user's YouTube Music Premium login.

    The cookies file is optional: without it the relay works for
    regular tracks; with it, Premium-only tracks open up and the
    256kbps AAC (itag 141) becomes available. Added 2026-11-30 at
    the user's decision after Premium-only tracks failed.
    """
    return ["--cookies", COOKIES] if os.path.exists(COOKIES) else []


def _jsruntime_args():
    """yt-dlp needs a JS runtime to solve YouTube's EJS challenges
    once cookies are used (authenticated clients); without one the
    format list comes back empty. deno is the supported runtime;
    the yt-dlp-ejs solver package is installed in the venv.
    """
    return ["--js-runtimes", "deno:" + DENO] if os.path.exists(DENO) else []


def _ytdlp_download(video_id, fmt, stem=None):
    """Download one audio format for video_id into the cache.

    Returns the path of the file this call actually downloaded
    (cache contents are snapshotted first, so a pre-existing file
    with the same prefix is never mistaken for the new download),
    or None on failure. `stem` overrides the output file stem
    (default: the video id) so parallel quality variants do not
    collide.
    """
    stem = stem or video_id

    def _files():
        hits = glob.glob(os.path.join(CACHE, stem + ".*"))
        return {h for h in hits if not h.endswith(".part")}

    before = _files()
    out_tmpl = os.path.join(CACHE, stem + ".%(ext)s")
    cmd = [
        YTDLP,
        "-f", fmt,
        "--no-playlist",
        "--no-warnings",
    ] + _cookies_args() + _jsruntime_args() + [
        "-o", out_tmpl,
        "--",
        "https://www.youtube.com/watch?v=" + video_id,
    ]
    proc = subprocess.run(cmd, check=False, capture_output=True,
                          text=True, timeout=300)
    if proc.returncode != 0:
        return None
    new = sorted(_files() - before)
    return new[0] if new else None


def _transcode_to_flac(src, video_id):
    """Transcode a downloaded source (Opus/webm) to cached FLAC.

    Returns the FLAC path, or None if ffmpeg is missing or fails.
    The transcode is lossless: it preserves the decoded source
    exactly, adding no second lossy step.
    """
    if not os.path.exists(FFMPEG):
        return None
    dst = os.path.join(CACHE, video_id + ".flac")
    tmp = dst + ".part"
    # -f flac is required: ffmpeg picks the output format from the
    # file extension, and ".flac.part" is not one it knows.
    # -sample_fmt s16: the Opus source is lossy (~140kbps); decoding
    # it to 24/32-bit only inflates the FLAC (~27MB per 2-minute
    # track) with no audible gain. 16-bit halves the cache size on
    # both the server and the phone.
    proc = subprocess.run(
        [FFMPEG, "-y", "-v", "error", "-i", src,
         "-c:a", "flac", "-sample_fmt", "s16", "-f", "flac", tmp],
        check=False, capture_output=True, text=True, timeout=300,
    )
    if proc.returncode != 0 or not os.path.exists(tmp):
        try:
            os.remove(tmp)
        except OSError:
            pass
        return None
    os.replace(tmp, dst)
    return dst


def track_file(video_id):
    """Return path of the cached audio file, downloading it if needed.

    Quality / availability policy (2026-11-30):
      1. A cached FLAC (Opus source, lossless wrap) is served as-is.
      2. With Premium cookies present, itag 141 (AAC 256kbps — the
         best YouTube Music offers, and the key that opens
         Premium-only tracks) is tried once per track; success is
         remembered with a ".hq" marker, failure with ".nohq"
         (retried automatically when cookies.txt is refreshed,
         i.e. newer than the marker).
      3. A cached m4a is served as-is.
      4. Best Opus (webm) transcoded to FLAC via ffmpeg.
      5. AAC itag 140 m4a.
    """
    if not video_id.replace("-", "").replace("_", "").isalnum():
        raise ValueError("bad video id")
    with lock_for(video_id):
        flac = os.path.join(CACHE, video_id + ".flac")
        if os.path.exists(flac):
            return flac
        m4a = os.path.join(CACHE, video_id + ".m4a")
        hq_marker = os.path.join(CACHE, video_id + ".hq")
        nohq_marker = os.path.join(CACHE, video_id + ".nohq")
        if os.path.exists(COOKIES) and not os.path.exists(hq_marker):
            retry = True
            if os.path.exists(nohq_marker):
                try:
                    retry = os.path.getmtime(COOKIES) > os.path.getmtime(nohq_marker)
                except OSError:
                    retry = True
            if retry:
                got = _ytdlp_download(video_id, "141", stem=video_id + ".hq")
                if got and got.endswith(".m4a"):
                    os.replace(got, m4a)
                    open(hq_marker, "w").close()
                    return m4a
                if got:
                    return got
                open(nohq_marker, "w").close()
        if os.path.exists(m4a):
            return m4a
        # Opus -> FLAC path.
        src = _ytdlp_download(video_id, "bestaudio[ext=webm]")
        if src:
            out = _transcode_to_flac(src, video_id)
            if out:
                try:
                    os.remove(src)
                except OSError:
                    pass
                return out
            # Transcode failed: a webm source is useless to the app
            # (AVAudioFile cannot read it); drop it and fall through
            # to the m4a path.
            try:
                os.remove(src)
            except OSError:
                pass
        got = _ytdlp_download(video_id, "140/bestaudio[ext=m4a]")
        if got:
            return got
        hits = sorted(glob.glob(os.path.join(CACHE, video_id + ".*")))
        hits = [
            h for h in hits
            if not h.endswith(".part") and h.endswith((".flac", ".m4a", ".mp4"))
        ]
        if hits:
            return hits[0]
        raise RuntimeError("yt-dlp failed for " + video_id)


PEAKS_COUNT = 240
PEAKS_RATE = 8000


def waveform_data(video_id):
    """Whole-track waveform peaks for the app's Live Activity.

    Returns {"videoId", "duration", "peaks"} where peaks are
    PEAKS_COUNT max-abs buckets over the whole track, normalized to
    0..255. Computed once from the cached audio file (ffmpeg decode
    to mono 8 kHz) and cached as <videoId>.peaks.json; the audio
    itself is fetched through track_file(), so an uncached track is
    downloaded first, exactly like /track.
    """
    if not video_id.replace("-", "").replace("_", "").isalnum():
        raise ValueError("bad video id")
    cache_path = os.path.join(CACHE, video_id + ".peaks.json")

    def _read():
        with open(cache_path, encoding="utf-8") as fh:
            return json.load(fh)

    if os.path.exists(cache_path):
        return _read()
    with lock_for(video_id + ":peaks"):
        if os.path.exists(cache_path):
            return _read()
        src = track_file(video_id)
        if not os.path.exists(FFMPEG):
            raise RuntimeError("ffmpeg missing")
        proc = subprocess.run(
            [FFMPEG, "-v", "error", "-i", src,
             "-ac", "1", "-ar", str(PEAKS_RATE), "-f", "s16le", "-"],
            check=False, capture_output=True, timeout=300,
        )
        if proc.returncode != 0:
            raise RuntimeError("ffmpeg decode failed")
        samples = array("h")
        samples.frombytes(proc.stdout)
        if not samples:
            raise RuntimeError("no audio samples")
        duration = len(samples) / PEAKS_RATE
        bucket = max(1, len(samples) // PEAKS_COUNT)
        raw = []
        for i in range(PEAKS_COUNT):
            chunk = samples[i * bucket:(i + 1) * bucket]
            raw.append(max(-min(chunk), max(chunk)) if chunk else 0)
        top = max(raw) or 1
        data = {
            "videoId": video_id,
            "duration": duration,
            "peaks": [int(round(p * 255 / top)) for p in raw],
        }
        tmp = cache_path + ".part"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(data, fh)
        os.replace(tmp, cache_path)
        return data


def song_json(item):
    artists = item.get("artists") or []
    artist = ", ".join(a.get("name", "") for a in artists if a.get("name"))
    thumbs = item.get("thumbnails") or []
    album = item.get("album") or {}
    return {
        "videoId": item.get("videoId"),
        "title": item.get("title"),
        "artist": artist,
        "album": album.get("name") if isinstance(album, dict) else album,
        "duration": item.get("duration_seconds"),
        "thumbnail": thumbs[-1].get("url") if thumbs else None,
    }


def _length_seconds(item):
    """Duration in seconds for a watch-playlist track.

    Watch tracks carry no duration_seconds; the length is an
    "M:SS" (or "H:MM:SS") string under "length".
    """
    secs = item.get("duration_seconds")
    if isinstance(secs, (int, float)) and secs:
        return int(secs)
    length = item.get("length")
    if isinstance(length, str) and length:
        try:
            total = 0
            for part in length.split(":"):
                total = total * 60 + int(part)
            return total
        except ValueError:
            return None
    return None


def radio_song_json(item):
    """Normalize one get_watch_playlist track to the /playlist
    song shape. Watch tracks differ from playlist tracks: the
    artwork list is under "thumbnail", not "thumbnails", and the
    duration is the "length" string (see _length_seconds)."""
    artists = item.get("artists") or []
    artist = ", ".join(a.get("name", "") for a in artists if a.get("name"))
    thumbs = item.get("thumbnails") or item.get("thumbnail") or []
    album = item.get("album") or {}
    return {
        "videoId": item.get("videoId"),
        "title": item.get("title"),
        "artist": artist,
        "album": album.get("name") if isinstance(album, dict) else album,
        "duration": _length_seconds(item),
        "thumbnail": thumbs[-1].get("url") if thumbs else None,
    }


def search_data(query):
    """Song search results for /search.

    YouTube Music's songs catalogue returns the same videoId more
    than once when a track appears on several releases (single,
    album, compilation...). Verified live 2026-12-20: the query
    "米津玄師" returned 35 rows with 6 duplicated videoIds. The app
    keys rows by videoId, so duplicates both look wrong (the same
    song listed repeatedly) and break row identity. Collapse them
    here, keeping the first (highest-ranked) occurrence and the
    catalogue's ordering otherwise untouched.
    """
    results = ytmusic().search(query, filter="songs", limit=30)
    songs = []
    seen = set()
    for r in results:
        vid = r.get("videoId")
        if not vid or vid in seen:
            continue
        seen.add(vid)
        songs.append(song_json(r))
    return {"results": songs}


_ytm_suggest = None
_ytm_suggest_guard = threading.Lock()


def _suggest_client(rebuild=False):
    """Dedicated ytmusicapi client for suggestions.

    Suggestions do not share the search client: a long-lived client
    can land in a state where YouTube returns an empty suggestions
    section for every query while search keeps working (observed
    live 2026-12-20 in the relay process; a fresh client worked
    immediately). The dedicated client is rebuilt on empty results.
    """
    global _ytm_suggest
    with _ytm_suggest_guard:
        if _ytm_suggest is None or rebuild:
            from ytmusicapi import YTMusic

            _ytm_suggest = YTMusic()
        return _ytm_suggest


def suggest_data(query):
    """Search suggestions for /suggest (typing-time candidates).

    ytmusicapi's get_search_suggestions returns plain strings by
    default, or dicts with a "text" field when detailed runs are
    requested; accept both. Blank and duplicate entries are dropped
    and the list is capped so the app can show it as-is. An empty
    first response triggers one retry on a rebuilt client (see
    _suggest_client).
    """
    raw = _suggest_client().get_search_suggestions(query) or []
    if not raw:
        raw = _suggest_client(rebuild=True).get_search_suggestions(query) or []
    out = []
    seen = set()
    for item in raw:
        text = item.get("text") if isinstance(item, dict) else item
        if not isinstance(text, str):
            continue
        text = text.strip()
        if not text or text in seen:
            continue
        seen.add(text)
        out.append(text)
        if len(out) >= 10:
            break
    return {"suggestions": out}


def radio_data(video_id):
    """Radio continuation for one seed track.

    YouTube Music's "start radio" (get_watch_playlist with
    radio=True): an auto-generated mix of related tracks that
    keeps the shelf-tap playback from ending with the shelf's
    fixed item list. The authenticated client goes first (same
    policy as /playlist and /home); any failure drops it and
    falls back to the unauthenticated client.

    The seed track itself — always the first watch track — is
    removed, and duplicates inside the response are collapsed,
    so the caller can append the result to a queue that already
    holds the seed and the shelf items.
    """
    if not video_id.replace("-", "").replace("_", "").isalnum():
        raise ValueError("bad video id")

    def fetch(client):
        return client.get_watch_playlist(
            videoId=video_id, radio=True, limit=50
        )

    try:
        client = ytmusic_authed()
    except Exception:  # noqa: BLE001
        client = None
    if client is not None:
        try:
            data = fetch(client)
        except Exception:  # noqa: BLE001 - stale auth; fall back
            _drop_authed()
            data = fetch(ytmusic())
    else:
        data = fetch(ytmusic())
    tracks = []
    seen = {video_id}
    for t in data.get("tracks", []):
        vid = t.get("videoId")
        if not vid or vid in seen:
            continue
        seen.add(vid)
        tracks.append(radio_song_json(t))
    return {"seed": video_id, "trackCount": len(tracks), "tracks": tracks}


# ---------------------------------------------------------------------------
# ドパガキRemix generation queue
#
# One background worker thread runs jobs serially (stem separation is
# CPU-heavy on the K70; parallel jobs would starve playback). Jobs are
# persisted to remix/jobs.json on every state change, generated files
# land in remix/files/<videoId>.mp3, and each job gets a scratch dir
# remix/work/<videoId>/.
#
# Worker contract with the external pipeline:
#   command: $REMIX_COMMAND template (placeholders {videoId} {title}
#            {artist} {input} {output} {workdir}; when the template
#            has no placeholders the six values are appended as
#            arguments in that order), else the first existing of
#            ~/server/remix-pipeline/run.sh and
#            <relay dir>/../remix-pipeline/run.sh, called as
#            run.sh <videoId> <title> <artist> <input> <output> <workdir>
#   input:   the cached original audio file (track_file())
#   output:  <workdir>/output.mp3 the pipeline must produce
#   progress: <workdir>/progress.json {"stage": "..."} (optional,
#            polled while the pipeline runs)
#   result:  <workdir>/result.json {"ok": bool, "error": "..."}
#            (optional when the exit code is 0 and output exists)
# The deployed フェーズ2 pipeline (~/server/remix/pipeline/
# pipeline.py, flags CLI, status.json/result.json/error.json under
# ~/server/remix/cache/<videoId>/, output <videoId>-remix.mp3) is
# also recognised directly when no REMIX_COMMAND / run.sh is set,
# so the queue works with it without a wrapper script.
# A missing pipeline fails the job with 生成パイプラインが未配置です;
# the job stays retryable, so installing the pipeline later and
# tapping retry (or re-saving) is enough.

REMIX_DIR = os.environ.get("REMIX_DIR") or os.path.join(BASE, "remix")
REMIX_JOBS = os.path.join(REMIX_DIR, "jobs.json")
REMIX_FILES = os.path.join(REMIX_DIR, "files")
REMIX_WORK = os.path.join(REMIX_DIR, "work")
try:
    REMIX_TIMEOUT = int(os.environ.get("REMIX_TIMEOUT_SEC", "7200"))
except ValueError:
    REMIX_TIMEOUT = 7200
_VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")

_remix_guard = threading.Lock()
_remix_wake = threading.Condition()
_remix_jobs: dict[str, dict] = {}  # videoId -> job dict
_remix_loaded = False


def _valid_video_id(video_id):
    return isinstance(video_id, str) and bool(_VIDEO_ID_RE.match(video_id))


def _remix_file(video_id):
    return os.path.join(REMIX_FILES, video_id + ".mp3")


def _read_json_file(path):
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _warning_from_measurement(*docs):
    """Warning text for a done job whose measurement checks failed.

    A measurement failure (LUFS / true peak / dynamics / clipping /
    silence) does not fail the job: retrying would deterministically
    reproduce the same audio and the track would never be playable.
    Instead the failed checks' reasons ride along as ``warning`` so
    the app can show them next to the playable row. Accepts the
    pipeline result.json and/or measurement.json shapes (checks at
    the top level or nested under "measurement"). Returns None when
    every check passed (or no measurement is available).
    """
    reasons = []
    failed = False
    for doc in docs:
        if not isinstance(doc, dict):
            continue
        warning = doc.get("warning")
        if isinstance(warning, str) and warning.strip():
            return warning.strip()
        if doc.get("all_checks_pass") is False:
            failed = True
        checks = doc.get("checks")
        if not isinstance(checks, list):
            nested = doc.get("measurement")
            checks = nested.get("checks") if isinstance(nested, dict) \
                else None
        for check in checks or []:
            if not isinstance(check, dict) or check.get("pass") is not False:
                continue
            failed = True
            reason = check.get("reason") or check.get("name")
            if reason and str(reason) not in reasons:
                reasons.append(str(reason))
    if reasons:
        return "; ".join(reasons)
    if failed:
        return "音質測定で基準を満たしていない項目があります"
    return None


def _remix_measurement_paths(video_id):
    """Where a finished job's measurement/result JSON may live."""
    remix_home = os.environ.get("REMIX_PIPELINE_HOME") or os.path.expanduser(
        "~/server/remix")
    cache_dir = os.path.join(remix_home, "cache", video_id)
    workdir = os.path.join(REMIX_WORK, video_id)
    return [
        os.path.join(cache_dir, "measurement.json"),
        os.path.join(cache_dir, "result.json"),
        os.path.join(workdir, video_id + "-measurement.json"),
        os.path.join(workdir, "measurement.json"),
        os.path.join(workdir, "result.json"),
    ]


def _remix_warning_for(video_id, *docs):
    found = [_read_json_file(path)
             for path in _remix_measurement_paths(video_id)]
    return _warning_from_measurement(*(docs + tuple(found)))


def _remix_persist_locked():
    """Write jobs.json atomically. Caller holds _remix_guard."""
    os.makedirs(REMIX_DIR, exist_ok=True)
    tmp = REMIX_JOBS + ".part"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump({"jobs": list(_remix_jobs.values())}, fh, ensure_ascii=False)
    os.replace(tmp, REMIX_JOBS)


def _remix_load():
    """Load persisted jobs once; recover interrupted work.

    A job that was "running" when the relay stopped goes back to
    "queued" (the pipeline is expected to be re-runnable). A "done"
    job whose mp3 vanished becomes "failed" so it can be retried
    instead of silently 404ing forever.
    """
    global _remix_loaded
    with _remix_guard:
        if _remix_loaded:
            return
        _remix_loaded = True
        try:
            with open(REMIX_JOBS, encoding="utf-8") as fh:
                data = json.load(fh)
            for job in data.get("jobs", []):
                if isinstance(job, dict) and _valid_video_id(job.get("videoId")):
                    _remix_jobs[job["videoId"]] = job
        except (OSError, ValueError):
            pass
        changed = False
        for job in _remix_jobs.values():
            if job.get("state") == "running":
                job["state"] = "queued"
                job["stage"] = "再起動後に再開待ち"
                job["warning"] = None
                changed = True
            elif job.get("state") == "done" and not os.path.exists(
                _remix_file(job["videoId"])
            ):
                job["state"] = "failed"
                job["error"] = "生成ファイルが見つかりません"
                job["warning"] = None
                changed = True
            elif job.get("state") == "done" and "warning" not in job:
                # Jobs finished before warnings existed: backfill from
                # the measurement files still on disk.
                job["warning"] = _remix_warning_for(job["videoId"])
                changed = True
        if changed:
            try:
                _remix_persist_locked()
            except OSError:
                pass  # in-memory state is recovered; next update retries
        # Recovered queued jobs must wake the worker now, not at its
        # 30 s poll (startup loads before the worker starts, but a
        # load triggered later would otherwise stall the queue).
        with _remix_wake:
            _remix_wake.notify_all()


def _remix_public(job):
    if job is None:
        return {
            "videoId": None, "title": "", "artist": "", "state": "none",
            "stage": "", "error": None, "warning": None,
            "queuedAt": None, "finishedAt": None,
        }
    return {
        "videoId": job.get("videoId"),
        "title": job.get("title", ""),
        "artist": job.get("artist", ""),
        "state": job.get("state", "none"),
        "stage": job.get("stage", ""),
        "error": job.get("error"),
        "warning": job.get("warning"),
        "queuedAt": job.get("queuedAt"),
        "finishedAt": job.get("finishedAt"),
    }


def remix_submit(video_id, title, artist):
    """Idempotent enqueue. Returns the public status dict.

    queued/running/done jobs are returned as-is (metadata is filled
    in when the stored copy lacks it); a failed job is re-queued,
    which is what makes re-saving a track act as a retry.
    """
    _remix_load()
    with _remix_guard:
        job = _remix_jobs.get(video_id)
        if job is not None and job.get("state") in ("queued", "running", "done"):
            if title and not job.get("title"):
                job["title"] = title
            if artist and not job.get("artist"):
                job["artist"] = artist
            _remix_persist_locked()
            return _remix_public(job)
        job = {
            "videoId": video_id,
            "title": title or (job or {}).get("title", ""),
            "artist": artist or (job or {}).get("artist", ""),
            "state": "queued",
            "stage": "生成待ち",
            "error": None,
            "warning": None,
            "queuedAt": time.time(),
            "finishedAt": None,
            "attempts": ((job or {}).get("attempts") or 0) + 1,
        }
        _remix_jobs[video_id] = job
        _remix_persist_locked()
        result = _remix_public(job)
    with _remix_wake:
        _remix_wake.notify_all()
    return result


def remix_status(video_id):
    _remix_load()
    with _remix_guard:
        job = _remix_jobs.get(video_id)
        if job is None:
            out = _remix_public(None)
            out["videoId"] = video_id
            return out
        return _remix_public(job)


def remix_list():
    _remix_load()
    with _remix_guard:
        jobs = sorted(
            _remix_jobs.values(), key=lambda j: j.get("queuedAt") or 0
        )
        return [_remix_public(j) for j in jobs]


def _remix_update(video_id, **fields):
    # warning describes a finished job's measurement only; it must
    # not survive into a re-run or a failure.
    if fields.get("state") in ("queued", "running", "failed"):
        fields.setdefault("warning", None)
    with _remix_guard:
        job = _remix_jobs.get(video_id)
        if job is None:
            return
        job.update(fields)
        _remix_persist_locked()


_REMIX_STAGE_LABELS = {
    "setup": "準備中", "separate": "ステム分離中", "analyze": "解析中",
    "transcribe": "歌詞の文字起こし中", "lyrics_arrange": "構成作成中",
    "stretch": "テンポ調整中", "render": "レンダリング中",
    "master": "マスタリング中", "measure": "測定中", "done": "完了",
}


def _remix_plan(video_id, title, artist, input_path, workdir):
    """Resolve how to run the pipeline, or None when none is installed.

    Returns {argv, cwd, env, output, progress, result, error} where
    progress/result/error are candidate JSON paths (first readable
    wins). Priority: $REMIX_COMMAND template, a run.sh wrapper, then
    the deployed フェーズ2 pipeline CLI.
    """
    output_path = os.path.join(workdir, "output.mp3")
    generic = {
        "cwd": workdir, "env": None, "output": output_path,
        "progress": [os.path.join(workdir, "progress.json"),
                     os.path.join(workdir, "status.json")],
        "result": [os.path.join(workdir, "result.json")],
        "error": [os.path.join(workdir, "error.json")],
        "measurement": [os.path.join(workdir, "measurement.json"),
                        os.path.join(workdir,
                                     video_id + "-measurement.json")],
    }
    values = {
        "videoId": video_id, "title": title, "artist": artist,
        "input": input_path, "output": output_path, "workdir": workdir,
    }
    template = os.environ.get("REMIX_COMMAND", "").strip()
    if template:
        argv = []
        used = False
        for token in shlex.split(template):
            for key, val in values.items():
                if "{" + key + "}" in token:
                    used = True
                    token = token.replace("{" + key + "}", val)
            argv.append(token)
        if not used:
            argv += [video_id, title, artist, input_path, output_path, workdir]
        return dict(generic, argv=argv)
    candidates = [
        os.path.expanduser("~/server/remix-pipeline/run.sh"),
        os.path.join(os.path.dirname(BASE), "remix-pipeline", "run.sh"),
    ]
    for cand in candidates:
        if os.path.isfile(cand):
            return dict(generic, argv=[cand, video_id, title, artist,
                                       input_path, output_path, workdir])
    # フェーズ2 pipeline as deployed on the K70 (see
    # ~/workspace/app-dev/remix-pipeline/README.md): flags CLI,
    # per-track cache with status/result/error JSON, output named
    # <videoId>-remix.mp3 in --out-dir.
    remix_home = os.environ.get("REMIX_PIPELINE_HOME") or os.path.expanduser(
        "~/server/remix")
    pipeline_py = os.path.join(remix_home, "pipeline", "pipeline.py")
    if os.path.isfile(pipeline_py):
        python = os.path.join(remix_home, ".venv", "bin", "python")
        if not os.path.isfile(python):
            python = "python3"
        cache_dir = os.path.join(remix_home, "cache", video_id)
        argv = []
        if shutil.which("nice"):
            argv += ["nice", "-n", "10"]
        argv += [
            python, pipeline_py,
            "--input", input_path,
            "--video-id", video_id,
            "--title", title,
            "--artist", artist,
            "--cache-root", os.path.join(remix_home, "cache"),
            "--out-dir", workdir,
        ]
        env = dict(os.environ, OMP_NUM_THREADS="2")
        return {
            "argv": argv, "cwd": remix_home, "env": env,
            "output": os.path.join(workdir, video_id + "-remix.mp3"),
            "progress": [os.path.join(cache_dir, "status.json")],
            "result": [os.path.join(cache_dir, "result.json")],
            "error": [os.path.join(cache_dir, "error.json")],
            "measurement": [
                os.path.join(cache_dir, "measurement.json"),
                os.path.join(workdir, video_id + "-measurement.json"),
            ],
        }
    return None


def _remix_run_job(job):
    video_id = job["videoId"]
    workdir = os.path.join(REMIX_WORK, video_id)
    os.makedirs(workdir, exist_ok=True)
    os.makedirs(REMIX_FILES, exist_ok=True)
    for name in ("progress.json", "result.json", "output.mp3"):
        try:
            os.remove(os.path.join(workdir, name))
        except OSError:
            pass
    _remix_update(video_id, state="running", stage="音源取得中", error=None)
    try:
        input_path = track_file(video_id)
    except Exception as exc:  # noqa: BLE001
        _remix_update(video_id, state="failed", stage="",
                      error="音源の取得に失敗しました: %s" % exc,
                      finishedAt=time.time())
        return
    plan = _remix_plan(video_id, job.get("title", ""), job.get("artist", ""),
                       input_path, workdir)
    if plan is None:
        _remix_update(video_id, state="failed", stage="",
                      error="生成パイプラインが未配置です",
                      finishedAt=time.time())
        return
    output_path = plan["output"]
    for stale in [output_path] + plan["result"] + plan["error"] \
            + plan["progress"] + plan.get("measurement", []):
        try:
            os.remove(stale)
        except OSError:
            pass
    _remix_update(video_id, stage="生成中")
    log_path = os.path.join(workdir, "pipeline.log")
    started = time.time()
    try:
        with open(log_path, "wb") as log:
            proc = subprocess.Popen(
                plan["argv"], cwd=plan["cwd"], env=plan["env"],
                stdout=log, stderr=subprocess.STDOUT,
                start_new_session=True)
            deadline = started + REMIX_TIMEOUT
            last_stage = None
            while proc.poll() is None:
                if time.time() > deadline:
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except (ProcessLookupError, PermissionError):
                        proc.kill()
                    proc.wait()
                    _remix_update(
                        video_id, state="failed", stage="",
                        error="生成がタイムアウトしました",
                        finishedAt=time.time())
                    return
                for progress_path in plan["progress"]:
                    try:
                        # Ignore a previous run's leftover status.
                        if os.path.getmtime(progress_path) < started - 1:
                            continue
                        with open(progress_path, encoding="utf-8") as fh:
                            stage = json.load(fh).get("stage")
                    except (OSError, ValueError):
                        continue
                    if stage:
                        stage = _REMIX_STAGE_LABELS.get(str(stage), str(stage))
                        if stage != last_stage:
                            last_stage = stage
                            _remix_update(video_id, stage=stage)
                    break
                time.sleep(1)
            returncode = proc.returncode
    except OSError as exc:
        _remix_update(video_id, state="failed", stage="",
                      error="生成パイプラインを起動できません: %s" % exc,
                      finishedAt=time.time())
        return

    def _read_json(paths):
        for path in paths:
            try:
                with open(path, encoding="utf-8") as fh:
                    data = json.load(fh)
                if isinstance(data, dict):
                    return data
            except (OSError, ValueError):
                continue
        return {}

    result = _read_json(plan["result"])
    error_info = _read_json(plan["error"])
    has_output = os.path.isfile(output_path) and os.path.getsize(output_path) > 0
    if returncode == 0 and has_output and result.get("ok") is not False:
        tmp = _remix_file(video_id) + ".part"
        shutil.copyfile(output_path, tmp)
        os.replace(tmp, _remix_file(video_id))
        # Measurement failures keep the job done (playable) and ride
        # along as warning; see _warning_from_measurement.
        warning = _warning_from_measurement(
            result,
            *[_read_json_file(path)
              for path in plan.get("measurement", [])])
        _remix_update(video_id, state="done", stage="完了", error=None,
                      warning=warning, finishedAt=time.time())
    else:
        error = (
            result.get("error")
            or error_info.get("message")
            or error_info.get("error")
            or "生成に失敗しました（終了コード %s）" % returncode
        )
        stage = error_info.get("stage")
        if stage:
            label = _REMIX_STAGE_LABELS.get(str(stage), str(stage))
            error = "%s: %s" % (label, error)
        _remix_update(video_id, state="failed", stage="",
                      error=str(error), finishedAt=time.time())


def _remix_worker():
    """Serial queue: always the oldest queued job, one at a time."""
    _remix_load()
    while True:
        job = None
        with _remix_guard:
            queued = [j for j in _remix_jobs.values()
                      if j.get("state") == "queued"]
            if queued:
                job = dict(min(queued, key=lambda j: j.get("queuedAt") or 0))
        if job is None:
            with _remix_wake:
                _remix_wake.wait(timeout=30)
            continue
        try:
            _remix_run_job(job)
        except Exception as exc:  # noqa: BLE001 - never kill the worker
            try:
                _remix_update(job["videoId"], state="failed", stage="",
                              error="生成中にエラーが発生しました: %s" % exc,
                              finishedAt=time.time())
            except Exception:  # noqa: BLE001 - keep the queue alive
                pass


def start_remix_worker():
    try:
        _remix_load()
    except Exception:  # noqa: BLE001 - playback must start regardless
        pass
    thread = threading.Thread(target=_remix_worker, daemon=True,
                              name="remix-worker")
    thread.start()
    return thread


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print("%s - %s" % (self.address_string(), fmt % args), flush=True)

    def _json(self, obj, status=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _error(self, status, msg):
        self._json({"error": msg}, status=status)

    def do_GET(self):
        if not allowed(self.client_address[0]):
            return self._error(403, "forbidden")
        parsed = urlparse(self.path)
        qs = parse_qs(parsed.query)
        try:
            if parsed.path == "/health":
                return self._json({"ok": True})
            if parsed.path == "/track":
                return self._track((qs.get("v") or [""])[0])
            if parsed.path == "/search":
                return self._search((qs.get("q") or [""])[0])
            if parsed.path == "/suggest":
                return self._suggest((qs.get("q") or [""])[0])
            if parsed.path == "/playlist":
                return self._playlist((qs.get("id") or [""])[0])
            if parsed.path == "/waveform":
                return self._waveform((qs.get("v") or [""])[0])
            if parsed.path == "/home":
                return self._json(home_data())
            if parsed.path == "/radio":
                return self._radio((qs.get("videoId") or [""])[0])
            if parsed.path == "/remix/status":
                video_id = (qs.get("v") or [""])[0]
                if not _valid_video_id(video_id):
                    return self._error(400, "bad v")
                return self._json(remix_status(video_id))
            if parsed.path == "/remix/list":
                return self._json({"jobs": remix_list()})
            if parsed.path == "/remix/file":
                return self._remix_file((qs.get("v") or [""])[0])
            return self._error(404, "not found")
        except Exception as exc:  # noqa: BLE001 - surface as 502 JSON
            return self._error(502, str(exc))

    def do_POST(self):
        if not allowed(self.client_address[0]):
            self.close_connection = True
            return self._error(403, "forbidden")
        parsed = urlparse(self.path)
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = 0
        if length <= 0 or length > 65536:
            self.close_connection = True
            return self._error(400, "bad body")
        try:
            body = json.loads(self.rfile.read(length).decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return self._error(400, "bad json")
        if not isinstance(body, dict):
            return self._error(400, "bad json")
        try:
            if parsed.path == "/remix":
                video_id = body.get("videoId")
                if not _valid_video_id(video_id):
                    return self._error(400, "bad videoId")
                title = str(body.get("title") or "")[:300]
                artist = str(body.get("artist") or "")[:300]
                return self._json(remix_submit(video_id, title, artist))
            if parsed.path == "/remix/retry":
                video_id = body.get("videoId")
                if not _valid_video_id(video_id):
                    return self._error(400, "bad videoId")
                current = remix_status(video_id)
                if current["state"] == "none":
                    return self._error(404, "no such job")
                return self._json(remix_submit(
                    video_id, current.get("title", ""),
                    current.get("artist", "")))
            return self._error(404, "not found")
        except Exception as exc:  # noqa: BLE001 - surface as 502 JSON
            return self._error(502, str(exc))

    def _remix_file(self, video_id):
        if not _valid_video_id(video_id):
            return self._error(400, "bad v")
        path = _remix_file(video_id)
        if remix_status(video_id)["state"] != "done" \
                or not os.path.isfile(path) or os.path.getsize(path) == 0:
            return self._error(404, "remix not ready")
        return self._serve_file(path, "audio/mpeg")

    def _serve_file(self, path, ctype):
        size = os.path.getsize(path)
        start, end = 0, size - 1
        status = 200
        range_hdr = self.headers.get("Range")
        if range_hdr and range_hdr.startswith("bytes="):
            try:
                spec = range_hdr[6:].split(",")[0]
                first, _, last = spec.partition("-")
                if first:
                    start = int(first)
                    if last:
                        end = min(int(last), size - 1)
                else:
                    start = max(0, size - int(last))
                if start > end or start >= size:
                    raise ValueError
                status = 206
            except ValueError:
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % size)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
        length = end - start + 1
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(length))
        if status == 206:
            self.send_header(
                "Content-Range", "bytes %d-%d/%d" % (start, end, size)
            )
        self.end_headers()
        with open(path, "rb") as fh:
            fh.seek(start)
            remaining = length
            while remaining > 0:
                chunk = fh.read(min(256 * 1024, remaining))
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)


    def _track(self, video_id):
        if not video_id:
            return self._error(400, "missing v")
        path = track_file(video_id)
        ext = os.path.splitext(path)[1].lower()
        ctype = {
            ".m4a": "audio/mp4",
            ".mp4": "audio/mp4",
            ".flac": "audio/flac",
            ".webm": "audio/webm",
            ".opus": "audio/opus",
            ".mp3": "audio/mpeg",
        }.get(ext, "application/octet-stream")
        return self._serve_file(path, ctype)

    def _waveform(self, video_id):
        if not video_id:
            return self._error(400, "missing v")
        return self._json(waveform_data(video_id))

    def _radio(self, video_id):
        if not video_id:
            return self._error(400, "missing videoId")
        return self._json(radio_data(video_id))

    def _search(self, query):
        if not query:
            return self._error(400, "missing q")
        return self._json(search_data(query))

    def _suggest(self, query):
        if not query:
            return self._error(400, "missing q")
        return self._json(suggest_data(query))

    def _playlist(self, playlist_id):
        if not playlist_id:
            return self._error(400, "missing id")

        # Album browseIds (MPRE…) resolve through get_album; their
        # tracks come back in the same song shape, so the response
        # format is identical either way. The authenticated client
        # goes first: the user's own library playlists (おきに etc.)
        # are invisible to the unauthenticated one.
        def fetch(client):
            if playlist_id.startswith("MPRE"):
                return client.get_album(playlist_id)
            return client.get_playlist(playlist_id, limit=250)

        try:
            client = ytmusic_authed()
        except Exception:  # noqa: BLE001
            client = None
        if client is not None:
            try:
                data = fetch(client)
            except Exception:  # noqa: BLE001 - stale auth; fall back
                _drop_authed()
                data = fetch(ytmusic())
        else:
            data = fetch(ytmusic())
        tracks = [song_json(t) for t in data.get("tracks", []) if t.get("videoId")]
        return self._json(
            {
                "title": data.get("title"),
                "trackCount": data.get("trackCount") or len(tracks),
                "tracks": tracks,
            }
        )


if __name__ == "__main__":
    os.makedirs(CACHE, exist_ok=True)
    os.makedirs(REMIX_FILES, exist_ok=True)
    start_remix_worker()
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    print("relay listening on port %d" % PORT, flush=True)
    server.serve_forever()
