"""Media Server source: the Subsonic adapter (against a fake Subsonic server on localhost), the engine
source (playlist building, random top-up, Previous/Next, play reports, LAN detection, art) and the
engine commands behind the Sources tab."""
import hashlib
import json
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from test_source_hooks import Ipc, Spawned, FakeProc, eng  # noqa: F401  (eng is a fixture)

PW = "s3cret-pw"


# --------------------------------------------------------------------------- fake Subsonic server
class FakeServer:
    def __init__(self):
        self.calls = []                       # (method, params)
        self.token_ok = True                  # False: answers error 41 to token auth (LDAP users)
        self.html = False                     # True: answers like a web page, not a Subsonic server
        self.folders = [{"id": 1, "name": "Music"}, {"id": 2, "name": "ipod"}]
        self.playlists = [{"id": "pl1", "name": "Shop mix", "songCount": 3}]
        self.genres = [{"value": "Rock", "songCount": 50}, {"value": "Jazz", "songCount": 7},
                       {"value": "Empty", "songCount": 0}]
        self.next_id = 0

    def song(self, sid=None):
        self.next_id += 1
        sid = sid or f"s{self.next_id}"
        return {"id": sid, "title": f"Title {sid}", "artist": "Band", "album": "LP", "duration": 200,
                "coverArt": f"al-{sid}", "isDir": False}

    def answer(self, method, q):
        u = q.get("u")
        if "t" in q:
            if not self.token_ok:
                return {"status": "failed", "error": {"code": 41, "message": "Token auth not supported"}}
            good = u == "canopy" and q["t"] == hashlib.md5((PW + q.get("s", "")).encode()).hexdigest()
        else:
            good = u == "canopy" and q.get("p") == "enc:" + PW.encode().hex()
        if not good:
            return {"status": "failed", "error": {"code": 40, "message": "Wrong username or password"}}
        ok = {"status": "ok", "version": "1.16.1", "type": "navidrome", "serverVersion": "0.53.3",
              "openSubsonic": True}
        if method == "ping":
            return ok
        if method == "getMusicFolders":
            return {**ok, "musicFolders": {"musicFolder": self.folders}}
        if method == "getPlaylists":
            return {**ok, "playlists": {"playlist": self.playlists}}
        if method == "getGenres":
            return {**ok, "genres": {"genre": self.genres}}
        if method == "getPlaylist":
            if q.get("id") != "pl1":
                return {"status": "failed", "error": {"code": 70, "message": "not found"}}
            return {**ok, "playlist": {"entry": [self.song("p1"), self.song("p2"), self.song("p3")]}}
        if method == "getStarred2":
            return {**ok, "starred2": {"song": [self.song("st1")]}}
        if method == "getRandomSongs":
            n = int(q.get("size", 10))
            return {**ok, "randomSongs": {"song": [self.song() for _ in range(min(n, 30))]}}
        if method == "scrobble":
            return ok
        return {"status": "failed", "error": {"code": 0, "message": "unknown"}}


@pytest.fixture
def server():
    fs = FakeServer()

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_GET(self):
            p = urllib.parse.urlsplit(self.path)
            q = dict(urllib.parse.parse_qsl(p.query))
            method = p.path.rsplit("/", 1)[-1]
            fs.calls.append((method, q))
            if fs.html or not p.path.startswith("/rest/"):
                body, ctype = b"<html>hello</html>", "text/html"
            else:
                body, ctype = json.dumps({"subsonic-response": fs.answer(method, q)}).encode(), "application/json"
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()
    fs.url = f"http://127.0.0.1:{srv.server_address[1]}"
    yield fs
    srv.shutdown()
    srv.server_close()


@pytest.fixture
def M(E):
    import mediaserver
    return mediaserver


@pytest.fixture
def ad(M, server):
    return M.SubsonicAdapter(server.url, "canopy", PW)


@pytest.fixture
def e2(eng, E):
    """The engine with a fresh config (the engine fixture shares one config file across tests) and
    stand-ins for the audio monitor and sink, so status() works without PipeWire."""
    import types
    eng.config.data = E.deepcopy(E.DEFAULT_CONFIG)
    eng.config.save()
    eng.monitor = types.SimpleNamespace(available=False, level=0, last_sound=None, error="")
    eng.sink_state = lambda max_age=2.0: (50, False)
    return eng


# --------------------------------------------------------------------------- adapter: auth and errors
def test_token_auth_fresh_salt_every_request(ad, server):
    info = ad.ping()
    ad.ping()
    (_, q1), (_, q2) = server.calls
    assert q1["s"] != q2["s"] and "p" not in q1
    assert q1["t"] == hashlib.md5((PW + q1["s"]).encode()).hexdigest()
    assert q1["c"] == "CanopyAudio" and q1["f"] == "json"
    assert (info.name, info.version) == ("Navidrome", "0.53.3")


def test_error_41_falls_back_to_password_and_remembers(ad, server):
    server.token_ok = False
    ad.ping()
    assert ad.auth == "enc"
    ad.libraries()
    methods = [m for m, _ in server.calls]
    assert methods == ["ping", "ping", "getMusicFolders"]          # one retry, then straight to "enc"
    assert server.calls[-1][1]["p"] == "enc:" + PW.encode().hex()


def test_wrong_password(M, server):
    with pytest.raises(M.MediaServerError) as e:
        M.SubsonicAdapter(server.url, "canopy", "nope").ping()
    assert e.value.kind == "auth" and e.value.message == "Wrong username or password"


def test_unreachable(M):
    with pytest.raises(M.MediaServerError) as e:
        M.SubsonicAdapter("http://127.0.0.1:9", "canopy", PW, timeout=2).ping()
    assert e.value.kind == "unreachable" and "Can't reach" in e.value.message


def test_not_a_subsonic_server(ad, server):
    server.html = True
    with pytest.raises(Exception) as e:
        ad.ping()
    assert e.value.kind == "not_server"


@pytest.mark.parametrize("given,want", [
    ("http://nas:4533/", "http://nas:4533"),
    ("http://nas:4533/rest", "http://nas:4533"),
    ("http://nas:4533/rest/", "http://nas:4533"),
    ("https://music.example.com/navidrome/", "https://music.example.com/navidrome"),
    ("192.168.1.100:4533", "http://192.168.1.100:4533"),
])
def test_normalize_url(M, given, want):
    assert M.normalize_url(given) == want


@pytest.mark.parametrize("bad", ["", "ftp://nas", "http://", "http://u:p@nas", "http://nas/?x=1"])
def test_normalize_url_rejects(M, bad):
    with pytest.raises(M.MediaServerError):
        M.normalize_url(bad)


# --------------------------------------------------------------------------- adapter: what it plays
def test_items_list(ad):
    items = ad.items()
    refs = [i.ref for i in items]
    assert refs[:2] == ["random", "starred"]
    assert "playlist:pl1" in refs and "random:genre:Rock" in refs and "random:genre:Jazz" in refs
    assert "random:genre:Empty" not in refs
    assert refs.index("random:genre:Rock") < refs.index("random:genre:Jazz")     # biggest first


@pytest.mark.parametrize("ref,method,params", [
    ("playlist:pl1", "getPlaylist", {"id": "pl1"}),
    ("starred", "getStarred2", {"musicFolderId": "2"}),
    ("random", "getRandomSongs", {"size": "200", "musicFolderId": "2"}),
    ("random:genre:Rock", "getRandomSongs", {"genre": "Rock", "musicFolderId": "2"}),
])
def test_songs_calls(ad, server, ref, method, params):
    songs = ad.songs(ref, library="2")
    m, q = server.calls[-1]
    assert m == method and songs
    for k, v in params.items():
        assert q[k] == v


def test_playlist_ignores_library(ad, server):
    ad.songs("playlist:pl1", library="2")
    assert "musicFolderId" not in server.calls[-1][1]


def test_exclude_keeps_repeats_when_library_is_tiny(ad):
    songs = ad.songs("playlist:pl1", exclude={"p1"})
    assert [s.id for s in songs] == ["p2", "p3"]
    assert len(ad.songs("playlist:pl1", exclude={"p1", "p2", "p3"})) == 3


def test_bad_ref_rejected(M, ad):
    with pytest.raises(M.MediaServerError):
        ad.songs("../etc")


@pytest.mark.parametrize("ref,ok", [("playlist:abc", True), ("starred", True), ("random", True),
                                    ("random:genre:Hip Hop", True), ("album:1", False), ("", False),
                                    ("playlist:", False), (None, False)])
def test_valid_ref(M, ref, ok):
    assert M.valid_ref(ref) is ok


def test_stream_url_quality(M, ad):
    s = M.Song("x1", "t", "a", "al", 100, "c1")
    orig = urllib.parse.parse_qs(urllib.parse.urlsplit(ad.stream_url(s)).query)
    low = urllib.parse.parse_qs(urllib.parse.urlsplit(ad.stream_url(s, "128")).query)
    assert "maxBitRate" not in orig and orig["id"] == ["x1"]
    assert low["maxBitRate"] == ["128"] and low["format"] == ["mp3"]


def test_cover_key_is_stable(M, ad):
    s = M.Song("x1", "t", "a", "al", 100, "c1")
    (u1, k1), (u2, k2) = ad.cover(s), ad.cover(s)
    assert u1 != u2 and k1 == k2 == "ms:127.0.0.1:c1"
    assert ad.cover(M.Song("x2", "t", "a", "al", 100, "")) is None


def test_redact(M):
    line = "Failed to open http://h/rest/stream?u=canopy&t=abc123&s=salt99&v=1&id=7 p=enc:6869 end"
    out = M.redact(line)
    for secret in ("canopy", "abc123", "salt99", "enc:6869"):
        assert secret not in out
    assert "id=7" in out and "v=1" in out


@pytest.mark.parametrize("host,lan", [
    ("192.168.1.100", True), ("10.0.0.5", True), ("172.20.1.1", True), ("127.0.0.1", True),
    ("169.254.3.3", True), ("100.101.102.103", True), ("nas.local", True), ("nas", True),
    ("8.8.8.8", False), ("1.1.1.1", False), ("::1", True), ("fd00::1", True), ("2606:4700::1", False),
])
def test_host_is_lan_literals(M, host, lan):
    assert M.host_is_lan(host, resolve=False) is lan


def test_host_is_lan_resolves_names(M, monkeypatch):
    table = {"music.trside.com": ["104.21.1.1"], "nas.home.arpa": ["192.168.1.150"],
             "mixed.example": ["192.168.1.1", "8.8.8.8"]}

    def fake(host, *a, **k):
        if host not in table:
            raise OSError("no such host")
        return [(2, 1, 6, "", (ip, 0)) for ip in table[host]]
    monkeypatch.setattr(M.socket, "getaddrinfo", fake)
    assert M.host_is_lan("music.trside.com") is False
    assert M.host_is_lan("nas.home.arpa") is True
    assert M.host_is_lan("mixed.example") is False
    assert M.host_is_lan("unknown.example") is None


# --------------------------------------------------------------------------- engine source
@pytest.fixture
def ms(e2, server, monkeypatch):
    src = e2.sources["mediaserver"]
    src.cfg.update(url=server.url, username="canopy", password=PW, library="",
                   playlists=[{"name": "Random mix", "ref": "random"}, {"name": "Shop mix", "ref": "playlist:pl1"}],
                   active=0)
    monkeypatch.setattr(src, "mpv", lambda: "/usr/bin/mpv")
    return src


@pytest.fixture
def ipc(E, monkeypatch):
    f = Ipc()
    monkeypatch.setattr(E, "mpv_ipc", f)
    return f


@pytest.fixture
def spawned(E, monkeypatch):
    s = Spawned()

    def fake_spawn(args, logname, env=None):
        s.args = list(args)
        return FakeProc()
    monkeypatch.setattr(E, "spawn", fake_spawn)
    monkeypatch.setattr(E.time, "sleep", lambda *_: None)
    return s


def m3u(E):
    import os
    with open(os.path.join(E.RUN, "mediaserver.m3u")) as f:
        return [l for l in f.read().splitlines() if l and not l.startswith("#")]


def test_source_registered_above_local(E, e2):
    assert "mediaserver" in e2.sources
    order = e2.order()
    assert order.index("mediaserver") == order.index("local") - 1
    assert E.full_priority(["spotify", "pandora", "radio", "ytmusic", "local"])[-2:] == ["mediaserver", "local"]


def test_not_configured_until_login(e2, monkeypatch):
    src = e2.sources["mediaserver"]
    monkeypatch.setattr(src, "mpv", lambda: "/usr/bin/mpv")
    ok, why = src.eligible()
    assert not ok and "log in to your media server" in why


def test_random_start(E, ms, ipc, spawned):
    ms.start()
    urls = m3u(E)
    assert len(urls) == 30 and all("/rest/stream?" in u for u in urls)
    assert spawned.args[-1] == "--loop-playlist=no" and "--loop-playlist=inf" in spawned.args
    assert "--prefetch-playlist=yes" in spawned.args


def test_playlist_start_loops_and_shuffles_per_setting(E, ms, ipc, spawned):
    ms.cfg.update(active=1, shuffle=False)
    ms.start()
    ids = [urllib.parse.parse_qs(urllib.parse.urlsplit(u).query)["id"][0] for u in m3u(E)]
    assert ids == ["p1", "p2", "p3"]
    assert "--loop-playlist=no" not in spawned.args


def test_start_error_is_readable(ms, ipc, spawned):
    ms.cfg["password"] = "wrong"
    with pytest.raises(RuntimeError, match="Wrong username or password"):
        ms.start()
    assert ms.err == "Wrong username or password"


def test_now_playing_and_art(E, ms, ipc, spawned, monkeypatch):
    monkeypatch.setattr(type(ms), "alive", lambda self: True)
    ms.start()
    ipc.props["path"] = m3u(E)[0]
    assert ms.now_playing().startswith("Band – Title ")
    spec = ms.art()
    assert spec["key"].startswith("ms:127.0.0.1:al-") and "getCoverArt" in spec["url"] and spec["square"]


def test_art_cache_uses_key(E, tmp_path, monkeypatch):
    c = E.ArtCache(str(tmp_path))
    got = []
    monkeypatch.setattr(c, "_download", lambda url: got.append(url) or None)
    assert c.fetch("http://h/a?t=1", key="ms:h:c1") is None
    assert c.fetch("http://h/a?t=2", key="ms:h:c1") is None          # remembered as failed under the key
    assert got == ["http://h/a?t=1"]


def test_log_tail_redacted(ms, monkeypatch):
    monkeypatch.setattr(type(ms).__mro__[1], "log_tail", lambda self: "Failed to open http://h/rest/stream?u=canopy&t=abc&s=xyz")
    assert "abc" not in ms.log_tail() and "xyz" not in ms.log_tail()


# ---- random top-up and trim
def test_topup_appends_without_recent_repeats(ms, ipc, spawned, monkeypatch):
    monkeypatch.setattr(type(ms), "alive", lambda self: True)
    ms.start()
    ms.recent.extend(["s5", "s6"])
    ipc.sent.clear()
    ms.start_topup(block=True)
    adds = [c for c in ipc.sent if c[0] == "loadfile"]
    assert adds and all(c[2] == "append" for c in adds)
    assert not ms.topping


def test_tick_tops_up_when_few_left(ms, ipc, spawned, monkeypatch):
    monkeypatch.setattr(type(ms), "alive", lambda self: True)
    ms.start()
    called = []
    monkeypatch.setattr(ms, "start_topup", lambda block=False: called.append(block))
    ipc.props.update({"playlist-pos": 19, "playlist-count": 30})
    ms.tick()
    assert called == [False]


def test_tick_trims_old_entries(ms, ipc, spawned, monkeypatch):
    monkeypatch.setattr(type(ms), "alive", lambda self: True)
    ms.start()
    ipc.props.update({"playlist-pos": 300, "playlist-count": ms.MAX_ENTRIES + 25})
    ms.tick()
    assert [c for c in ipc.sent if c[0] == "playlist-remove"] == [["playlist-remove", 0]] * 25


def test_playlist_never_tops_up(ms, ipc, spawned, monkeypatch):
    monkeypatch.setattr(type(ms), "alive", lambda self: True)
    ms.cfg["active"] = 1
    ms.start()
    called = []
    monkeypatch.setattr(ms, "start_topup", lambda block=False: called.append(block))
    ipc.props.update({"playlist-pos": 2, "playlist-count": 3})
    ms.tick()
    assert called == []


# ---- Next and Previous
def test_next_on_last_random_song_tops_up_first(ms, ipc, spawned, monkeypatch):
    monkeypatch.setattr(type(ms), "alive", lambda self: True)
    ms.start()
    calls = []
    monkeypatch.setattr(ms, "start_topup", lambda block=False: calls.append(block))
    ipc.props.update({"playlist-pos": 29, "playlist-count": 30})
    assert ms.next() == "skipped"
    assert calls == [True] and ipc.sent[-1] == ["playlist-next", "force"]


@pytest.mark.parametrize("active,tp,pos,count,want", [
    (1, 12.0, 1, 3, ["seek", 0, "absolute"]),            # into the song: back to its start
    (1, 1.0, 1, 3, ["playlist-play-index", 0]),          # first seconds: the song before
    (1, 1.0, 0, 3, ["playlist-play-index", 2]),          # first song of a looping playlist: wraps
    (0, 1.0, 5, 30, ["playlist-play-index", 4]),         # random mix: back through played songs
    (0, 1.0, 0, 30, ["seek", 0, "absolute"]),            # first song of a random mix: restart
    (1, None, 0, 1, ["seek", 0, "absolute"]),            # a one-song playlist: restart
])
def test_prev(ms, ipc, spawned, monkeypatch, active, tp, pos, count, want):
    monkeypatch.setattr(type(ms), "alive", lambda self: True)
    ms.cfg["active"] = active
    ms.start()
    ipc.props.update({"time-pos": tp, "playlist-pos": pos, "playlist-count": count})
    ipc.sent.clear()
    msg = ms.prev()
    assert ipc.sent[-1] == want
    assert msg == ("back to the start of the song" if want[0] == "seek" else "previous song")


def test_prev_when_not_running(ms):
    with pytest.raises(RuntimeError):
        ms.prev()


def test_engine_prev_reaches_media_server(e2, ms, ipc, spawned, monkeypatch):
    monkeypatch.setattr(type(ms), "alive", lambda self: True)
    ms.cfg["active"] = 1
    ms.start()
    e2.current, e2.playing = "mediaserver", True
    ipc.props.update({"time-pos": 30.0, "playlist-pos": 1, "playlist-count": 3})
    assert e2.status()["can_prev"] is True
    r = e2._handle({"action": "prev"})
    assert r == {"ok": True, "msg": "back to the start of the song"}


def test_can_prev_false_for_spotify(e2):
    e2.current = "spotify"
    assert e2.status()["can_prev"] is False


# ---- play reports
def test_reports_now_playing_then_played(E, ms, ipc, spawned, monkeypatch):
    monkeypatch.setattr(type(ms), "alive", lambda self: True)
    ms.cfg["active"] = 1
    ms.start()
    got = []
    monkeypatch.setattr(ms, "report", lambda s, done: got.append((s.id, done)))
    first = m3u(E)[0]
    sid = urllib.parse.parse_qs(urllib.parse.urlsplit(first).query)["id"][0]
    ipc.props.update({"path": first, "time-pos": 2.0})
    ms.tick()
    assert got == [(sid, False)] and sid in ms.recent
    ipc.props["time-pos"] = 99.0
    ms.tick()
    assert got == [(sid, False)]                         # 50% of 200 s not reached yet
    ipc.props["time-pos"] = 101.0
    ms.tick()
    ms.tick()
    assert got == [(sid, False), (sid, True)]            # reported once


def test_report_plays_off(ms):
    ms.cfg["report_plays"] = False
    ms.report(object(), True)
    assert ms.reportq.empty()


def test_report_reaches_server(M, ms, server):
    import time
    ms.cfg["report_plays"] = True
    ms.report(M.Song("s9", "t", "a", "al", 100, ""), True)
    for _ in range(50):
        if any(m == "scrobble" for m, _ in server.calls):
            break
        time.sleep(0.05)
    m, q = [c for c in server.calls if c[0] == "scrobble"][0]
    assert q["id"] == "s9" and q["submission"] == "true"


# ---- internet or LAN
@pytest.mark.parametrize("url,needs", [("http://192.168.1.100:4533", False), ("http://nas.local:4533", False),
                                       ("http://8.8.8.8", True)])
def test_needs_internet_by_address(ms, url, needs):
    ms.cfg["url"] = url
    assert ms.needs_internet is needs


def test_needs_internet_by_name(M, ms, monkeypatch):
    monkeypatch.setattr(M.socket, "getaddrinfo", lambda h, *a, **k: [(2, 1, 6, "", ("192.168.1.100", 0))])
    ms.cfg["url"] = "https://music.home.example"
    ms.refresh_lan(ms.cfg["url"], block=True)
    assert ms.needs_internet is False


def test_needs_internet_unknown_name_counts_as_internet(M, ms, monkeypatch):
    def boom(*a, **k):
        raise OSError("dns down")
    monkeypatch.setattr(M.socket, "getaddrinfo", boom)
    ms.cfg["url"] = "https://music.trside.example"
    ms.refresh_lan(ms.cfg["url"], block=True)
    assert ms.needs_internet is True


@pytest.mark.parametrize("mode,needs", [("yes", True), ("no", False)])
def test_needs_internet_override(e2, ms, mode, needs):
    ms.cfg["url"] = "http://192.168.1.100:4533" if mode == "yes" else "http://8.8.8.8"
    e2.config.data["mediaserver_internet"] = mode
    assert ms.needs_internet is needs


# ---- health
def test_precheck(ms):
    ms.cfg["active"] = 1
    ok, msg = ms.precheck()
    assert ok and "Navidrome answered" in msg and "3 songs" in msg


def test_precheck_unreachable(ms):
    ms.cfg["url"] = "http://127.0.0.1:9"
    ok, msg = ms.precheck()
    assert not ok and "Can't reach" in msg


# --------------------------------------------------------------------------- engine commands
def test_set_account_saves_after_test(e2, server):
    r = e2.command({"action": "mediaserver_set_account", "type": "subsonic", "url": server.url + "/rest/",
                     "username": "canopy", "password": PW})
    assert r["ok"] and "Navidrome 0.53.3" in r["msg"] and "2 libraries" in r["msg"]
    c = e2.config.src("mediaserver")
    assert c["url"] == server.url and c["password"] == PW and c["server_name"] == "Navidrome"
    assert c["libraries"] == [{"id": "1", "name": "Music"}, {"id": "2", "name": "ipod"}]


def test_set_account_failure_saves_nothing(e2, server):
    r = e2.command({"action": "mediaserver_set_account", "url": server.url, "username": "canopy", "password": "bad"})
    assert not r["ok"] and r["error"] == "Wrong username or password"
    assert e2.config.src("mediaserver")["url"] == ""


def test_set_account_blank_password_keeps_saved_one(e2, server):
    e2.command({"action": "mediaserver_set_account", "url": server.url, "username": "canopy", "password": PW})
    r = e2.command({"action": "mediaserver_set_account", "url": server.url, "username": "canopy", "password": ""})
    assert r["ok"] and e2.config.src("mediaserver")["password"] == PW
    r = e2.command({"action": "mediaserver_set_account", "url": server.url, "username": "other", "password": ""})
    assert not r["ok"] and r["error"] == "password is required"


def test_set_account_remembers_password_auth(e2, server):
    server.token_ok = False
    e2.command({"action": "mediaserver_set_account", "url": server.url, "username": "canopy", "password": PW})
    assert e2.config.src("mediaserver")["auth"] == "enc"
    assert e2.status()["mediaserver"]["password_sent"] is True


def test_forget(e2, server):
    e2.command({"action": "mediaserver_set_account", "url": server.url, "username": "canopy", "password": PW})
    e2.command({"action": "add_playlist", "source": "mediaserver", "name": "Random mix", "ref": "random"})
    assert e2.command({"action": "mediaserver_forget"})["ok"]
    c = e2.config.src("mediaserver")
    assert c["url"] == c["username"] == c["password"] == "" and c["playlists"] == []


def test_items_command(e2, server):
    assert not e2.command({"action": "mediaserver_items"})["ok"]
    e2.command({"action": "mediaserver_set_account", "url": server.url, "username": "canopy", "password": PW})
    r = e2.command({"action": "mediaserver_items"})
    assert r["ok"] and {"ref": "playlist:pl1", "name": "Shop mix", "count": 3, "kind": "playlist"} in r["items"]


def test_set_options(e2, server):
    e2.command({"action": "mediaserver_set_account", "url": server.url, "username": "canopy", "password": PW})
    assert not e2.command({"action": "mediaserver_set_options", "library": "99"})["ok"]
    r = e2.command({"action": "mediaserver_set_options", "library": "2", "quality": "192", "report_plays": False})
    c = e2.config.src("mediaserver")
    assert r["ok"] and (c["library"], c["quality"], c["report_plays"]) == ("2", "192", False)
    e2.command({"action": "mediaserver_set_options", "quality": "9000"})
    assert e2.config.src("mediaserver")["quality"] == "original"


def test_add_playlist_checks_ref(e2):
    r = e2.command({"action": "add_playlist", "source": "mediaserver", "name": "x", "ref": "/etc/passwd"})
    assert not r["ok"]
    assert e2.command({"action": "add_playlist", "source": "mediaserver", "name": "Starred", "ref": "starred"})["ok"]


def test_status_never_has_the_password(e2, server):
    e2.command({"action": "mediaserver_set_account", "url": server.url, "username": "canopy", "password": PW})
    st = e2.status()
    assert PW not in repr(st) and PW not in json.dumps(st["mediaserver"])
    ms = st["mediaserver"]
    assert ms["configured"] and ms["has_password"] and ms["server_name"] == "Navidrome"
    assert ms["lan"] is True and ms["types"] == {"subsonic": "Subsonic / Navidrome"}


def test_outage_targets_include_only_an_internet_server(e2, monkeypatch):
    c = e2.config.src("mediaserver")
    c["url"] = "http://192.168.1.100:4533"
    assert not any(h == "192.168.1.100" for h, _ in e2.outage_extra_targets())
    c["url"] = "https://8.8.4.4"
    assert ("8.8.4.4", 443) in e2.outage_extra_targets()
    c["enabled"] = False
    assert ("8.8.4.4", 443) not in e2.outage_extra_targets()
