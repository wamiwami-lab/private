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
  GET /search?q=<query>    -> JSON song results (ytmusicapi, no auth)
  GET /playlist?id=<id>    -> JSON playlist + tracks (ytmusicapi, no auth)

Access is limited to the home LAN and the tailnet by source IP.
Run: .venv/bin/python relay.py   (port 55225)
"""

import glob
import ipaddress
import json
import os
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

BASE = os.path.dirname(os.path.abspath(__file__))
CACHE = os.path.join(BASE, "cache")
YTDLP = os.path.join(BASE, ".venv", "bin", "yt-dlp")
FFMPEG = os.path.join(BASE, "bin", "ffmpeg")
DENO = os.path.join(BASE, "bin", "deno")
COOKIES = os.path.join(BASE, "cookies.txt")
PORT = 55225

ALLOWED_NETS = [
    ipaddress.ip_network("127.0.0.0/8"),
    ipaddress.ip_network("192.168.11.0/24"),
    ipaddress.ip_network("100.64.0.0/10"),  # tailnet (CGNAT range)
]

_locks = {}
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
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=300)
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
        capture_output=True, text=True, timeout=300,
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
            if parsed.path == "/playlist":
                return self._playlist((qs.get("id") or [""])[0])
            return self._error(404, "not found")
        except Exception as exc:  # noqa: BLE001 - surface as 502 JSON
            return self._error(502, str(exc))

    def _track(self, video_id):
        if not video_id:
            return self._error(400, "missing v")
        path = track_file(video_id)
        size = os.path.getsize(path)
        ext = os.path.splitext(path)[1].lower()
        ctype = {
            ".m4a": "audio/mp4",
            ".mp4": "audio/mp4",
            ".flac": "audio/flac",
            ".webm": "audio/webm",
            ".opus": "audio/opus",
        }.get(ext, "application/octet-stream")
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

    def _search(self, query):
        if not query:
            return self._error(400, "missing q")
        results = ytmusic().search(query, filter="songs", limit=30)
        songs = [song_json(r) for r in results if r.get("videoId")]
        return self._json({"results": songs})

    def _playlist(self, playlist_id):
        if not playlist_id:
            return self._error(400, "missing id")
        data = ytmusic().get_playlist(playlist_id, limit=250)
        tracks = [song_json(t) for t in data.get("tracks", []) if t.get("videoId")]
        return self._json(
            {
                "title": data.get("title"),
                "trackCount": data.get("trackCount"),
                "tracks": tracks,
            }
        )


if __name__ == "__main__":
    os.makedirs(CACHE, exist_ok=True)
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    print("relay listening on port %d" % PORT, flush=True)
    server.serve_forever()
