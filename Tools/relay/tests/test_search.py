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

# NOTE: relay is imported lazily inside the fixture, never at
# module scope. test_remix_queue's fixture sets REMIX_DIR before
# importing relay and relies on that being the first import; a
# collection-time import here would bind the module to the default
# REMIX_DIR and pollute both suites (jobs persisted in the repo
# tree, later runs seeing stale "done" jobs).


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
def relay():
    import relay as module

    return module


@pytest.fixture
def fake(relay, monkeypatch):
    def install(results=(), suggestions=()):
        client = FakeYT(results, suggestions)
        monkeypatch.setattr(relay, "ytmusic", lambda: client)
        monkeypatch.setattr(relay, "_suggest_client", lambda rebuild=False: client)
        return client

    return install


def test_search_collapses_duplicate_video_ids(relay, fake):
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


def test_search_drops_missing_video_id(relay, fake):
    bad = _song("x", "No ID")
    bad["videoId"] = None
    fake(results=[bad, _song("ok", "OK")])
    out = relay.search_data("q")
    assert [s["videoId"] for s in out["results"]] == ["ok"]


def test_suggest_accepts_plain_strings(relay, fake):
    fake(suggestions=["米津玄師", "米津玄師 lemon", "米津玄師"])
    out = relay.suggest_data("米津")
    assert out == {"suggestions": ["米津玄師", "米津玄師 lemon"]}


def test_suggest_accepts_detailed_dicts_and_caps(relay, fake):
    fake(suggestions=[{"text": f"候補{i}"} for i in range(15)]
         + [{"text": "  "}, {"nope": 1}, 42])
    out = relay.suggest_data("q")
    assert out["suggestions"] == [f"候補{i}" for i in range(10)]


def test_suggest_retries_with_rebuilt_client_on_empty(relay, monkeypatch):
    empty = FakeYT((), [])
    full = FakeYT((), ["yoasobi", "yoasobi idol"])
    clients = {False: empty, True: full}
    monkeypatch.setattr(
        relay, "_suggest_client", lambda rebuild=False: clients[rebuild])
    out = relay.suggest_data("yoa")
    assert out == {"suggestions": ["yoasobi", "yoasobi idol"]}
