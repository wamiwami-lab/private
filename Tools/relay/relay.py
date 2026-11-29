#!/usr/bin/env python3
"""Music relay for the direct-play iPhone app.

Serves YouTube audio as plain files over HTTP so the app can decode and
play locally (AVAudioEngine + EQ) instead of going through Music
Assistant / Sendspin.

Endpoints:
  GET /health
  GET /track?v=<videoId>   -> m4a audio (cached on disk, Range supported)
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


def track_file(video_id):
    """Return path of the cached audio file, downloading it if needed."""
    if not video_id.replace("-", "").replace("_", "").isalnum():
        raise ValueError("bad video id")
    with lock_for(video_id):
        hits = sorted(glob.glob(os.path.join(CACHE, video_id + ".*")))
        hits = [h for h in hits if not h.endswith(".part")]
        if hits:
            return hits[0]
        out_tmpl = os.path.join(CACHE, video_id + ".%(ext)s")
        cmd = [
            YTDLP,
            "-f", "140/bestaudio[ext=m4a]",
            "--no-playlist",
            "--no-warnings",
            "-o", out_tmpl,
            "--",
            "https://www.youtube.com/watch?v=" + video_id,
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=300)
        hits = sorted(glob.glob(os.path.join(CACHE, video_id + ".*")))
        hits = [h for h in hits if not h.endswith(".part")]
        if proc.returncode != 0 or not hits:
            tail = (proc.stderr or proc.stdout or "")[-500:]
            raise RuntimeError("yt-dlp failed: " + tail)
        return hits[0]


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
