"""Search / suggest tests with a fake ytmusicapi client.

Covers the two behaviours the app relies on:
- /search collapses duplicate videoIds (YouTube Music's songs
  catalogue repeats a track across single/album/compilation
  releases; verified live 2026-12-20) keeping first occurrence
  and catalogue order.
- /suggest normalizes ytmusicapi suggestions (plain strings or
  detailed-run dicts) to a clean, capped string list.

Run: pytest tests -q   (from Tools/relay/)
"""
import sys
from pathlib import Path

import pytest

RELAY_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(RELAY_DIR))

import relay  # noqa: E402


def _song(video_id, title):
    return {
        "videoId": video_id,
        "title": title,
        "artists": [{"name": "Artist"}],
        "album": {"name": "Album"},
        "duration_seconds": 200,
        "thumbnails": [{"url": "http://img/60"}, {"url": "http://img/540"}],
        "resultType": "song",
    }


class FakeYT:
    def __init__(self, results, suggestions):
        self._results = results
        self._suggestions = suggestions

    def search(self, query, filter=None, limit=None):
        assert filter == "songs"
        return list(self._results)

    def get_search_suggestions(self, query):
        return list(self._suggestions)


@pytest.fixture
def fake(monkeypatch):
    def install(results=(), suggestions=()):
        client = FakeYT(results, suggestions)
        monkeypatch.setattr(relay, "ytmusic", lambda: client)
        return client

    return install


def test_search_collapses_duplicate_video_ids(fake):
    fake(results=[
        _song("aaa", "Song A"),
        _song("bbb", "Song B"),
        _song("aaa", "Song A (album ver)"),
        _song("ccc", "Song C"),
        _song("bbb", "Song B"),
    ])
    out = relay.search_data("q")
    assert [s["videoId"] for s in out["results"]] == ["aaa", "bbb", "ccc"]
    # First occurrence wins.
    assert out["results"][0]["title"] == "Song A"


def test_search_drops_missing_video_id(fake):
    bad = _song("x", "No ID")
    bad["videoId"] = None
    fake(results=[bad, _song("ok", "OK")])
    out = relay.search_data("q")
    assert [s["videoId"] for s in out["results"]] == ["ok"]


def test_suggest_accepts_plain_strings(fake):
    fake(suggestions=["米津玄師", "米津玄師 lemon", "米津玄師"])
    out = relay.suggest_data("米津")
    assert out == {"suggestions": ["米津玄師", "米津玄師 lemon"]}


def test_suggest_accepts_detailed_dicts_and_caps(fake):
    fake(suggestions=[{"text": f"候補{i}"} for i in range(15)]
         + [{"text": "  "}, {"nope": 1}, 42])
    out = relay.suggest_data("q")
    assert out["suggestions"] == [f"候補{i}" for i in range(10)]
