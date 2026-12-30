import pytest
import requests


@pytest.fixture
def eng(E, monkeypatch):
    class Stub:
        def __init__(self, *a, **k):
            pass

        def __getattr__(self, name):
            return lambda *a, **k: None

    for name in ("AirPlay", "BluetoothManager", "AudioMonitor"):
        monkeypatch.setattr(E, name, Stub)
    return E.Engine()


class Ipc:
    def __init__(self):
        self.sent = []
        self.props = {}

    def __call__(self, path, command, timeout=2.0):
        self.sent.append(command)
        if command[0] == "get_property":
            return {"error": "success", "data": self.props.get(command[1])}
        return {"error": "success"}


@pytest.fixture
def ipc(E, monkeypatch):
    f = Ipc()
    monkeypatch.setattr(E, "mpv_ipc", f)
    return f


def _alive(monkeypatch, src):
    monkeypatch.setattr(type(src), "alive", lambda self: True)
    return src


@pytest.fixture
def pandora(eng, monkeypatch):
    return _alive(monkeypatch, eng.sources["pandora"])


@pytest.fixture
def radio(eng, monkeypatch):
    return _alive(monkeypatch, eng.sources["radio"])


class FakeProc:
    def poll(self):
        return None


class Spawned:
    args = None


@pytest.fixture
def spawned(E, monkeypatch):
    s = Spawned()

    def fake_spawn(args, logname, env=None):
        s.args = list(args)
        return FakeProc()

    monkeypatch.setattr(E, "spawn", fake_spawn)
    monkeypatch.setattr(E.time, "sleep", lambda *_: None)
    return s


@pytest.fixture
def local(eng, monkeypatch, tmp_path):
    (tmp_path / "a.mp3").write_bytes(b"x")
    src = eng.sources["local"]
    monkeypatch.setattr(src, "mpv", lambda: "/usr/bin/mpv")
    monkeypatch.setattr(src, "active_playlist", lambda: {"name": "t", "ref": str(tmp_path)})
    return src


class GoLib:
    def __init__(self):
        self.calls = []
        self.status = {}
        self.status_code = 200


@pytest.fixture
def golib(E, monkeypatch):
    g = GoLib()

    class Resp:
        status_code = 200

        def json(self):
            return g.status if self_url[0].endswith("/status") else {}

    self_url = [""]

    def fake_request(method, url, timeout=None, json=None, **kw):
        self_url[0] = url
        g.calls.append((method, url[url.index("/player"):] if "/player" in url else url, json))
        return Resp()

    monkeypatch.setattr(E.requests, "request", fake_request)
    return g


@pytest.fixture
def spotify(eng, monkeypatch):
    src = eng.sources["spotify"]
    monkeypatch.setattr(src, "stop_pairing", lambda: None)
    monkeypatch.setattr(src, "spawn_daemon", lambda key: FakeProc())
    monkeypatch.setattr(src, "wait_ready", lambda proc: None)
    monkeypatch.setattr(src, "active_playlist", lambda: {"name": "t", "ref": "spotify:playlist:x"})
    monkeypatch.setattr(src, "username", lambda: "u")
    return src


@pytest.fixture
def rec_source(eng):
    class Rec:
        label = "Rec"

        def __init__(self):
            self.start_kw = None

        def start(self, **kw):
            self.start_kw = kw

        def stop(self):
            pass

    r = Rec()
    eng.sources["local"] = r
    return r


def test_local_is_the_only_offline_source(E, eng):
    assert [k for k, s in eng.sources.items() if not s.needs_internet] == ["local"]


def test_mpv_set_volume_sends_ipc(E, ipc, pandora):
    pandora.set_volume(40)
    assert ["set_property", "volume", 40] in ipc.sent


def test_mpv_set_volume_ignores_oserror(E, monkeypatch, pandora):
    def boom(*a, **k):
        raise OSError("gone")
    monkeypatch.setattr(E, "mpv_ipc", boom)
    pandora.set_volume(40)


def test_spotify_set_volume_ignores_request_errors(E, monkeypatch, eng):
    def boom(*a, **k):
        raise requests.ConnectionError("down")
    monkeypatch.setattr(E.requests, "request", boom)
    eng.sources["spotify"].set_volume(40)


def test_buffer_is_min_of_cache_and_remaining(E, ipc, pandora):
    ipc.props = {"demuxer-cache-duration": 200.0, "time-remaining": 74.0}
    assert pandora.buffer_seconds() == 74.0


def test_buffer_live_radio_uses_cache(E, ipc, radio):
    ipc.props = {"demuxer-cache-duration": 14.0, "time-remaining": None}
    assert radio.buffer_seconds() == 14.0


def test_buffer_unknown_is_none(E, ipc, pandora):
    ipc.props = {}
    assert pandora.buffer_seconds() is None


def test_spotify_buffer_is_none(E, eng):
    assert eng.sources["spotify"].buffer_seconds() is None


def test_local_song_remaining_pos_and_playable(E, ipc, local, monkeypatch):
    monkeypatch.setattr(type(local), "alive", lambda self: True)
    ipc.props = {"time-remaining": 3.5, "playlist-pos": 4}
    assert local.song_remaining() == 3.5
    assert local.track_pos() == 4
    assert local.playable() is True


def test_mpv_start_volume_and_paused_args(E, spawned, local):
    local.start(volume=0, paused=True)
    assert "--volume=0" in spawned.args and "--pause" in spawned.args


def test_mpv_start_default_args_unchanged(E, spawned, local):
    local.start()
    assert "--volume=100" in spawned.args and "--pause" not in spawned.args


def test_radio_launch_volume_and_paused(E, spawned, eng, monkeypatch):
    radio = eng.sources["radio"]
    monkeypatch.setattr(radio, "mpv", lambda: "/usr/bin/mpv")
    monkeypatch.setattr(radio, "_tuned", lambda st: None)
    radio._launch({"name": "s", "ref": "http://x/y"})
    assert "--volume=100" in spawned.args and "--pause" not in spawned.args
    radio._launch({"name": "s", "ref": "http://x/y"}, volume=7, paused=True)
    assert "--volume=7" in spawned.args and "--pause" in spawned.args


def test_radio_start_passes_hooks_to_launch(E, eng, monkeypatch):
    radio = eng.sources["radio"]
    seen = {}
    monkeypatch.setattr(radio, "candidates", lambda: [{"name": "s", "ref": "http://x"}])
    monkeypatch.setattr(radio, "probe", lambda ref: (True, ""), raising=False)
    monkeypatch.setattr(radio, "_launch", lambda st, **kw: seen.update(kw))
    radio.start(volume=3, paused=True)
    assert seen == {"volume": 3, "paused": True}


def test_pandora_start_volume_and_paused_args(E, spawned, eng, monkeypatch):
    p = eng.sources["pandora"]
    monkeypatch.setattr(p, "mpv", lambda: "/usr/bin/mpv")
    monkeypatch.setattr(p, "active_playlist", lambda: {"name": "t", "ref": "tok"})
    monkeypatch.setattr(E, "pandora_station_ref", lambda r: r)
    monkeypatch.setattr(p, "fetch_tracks", lambda tok: [{"x": 1}])
    monkeypatch.setattr(p, "enqueue", lambda tracks: None)
    monkeypatch.setattr(p, "account", lambda: ("acct", None))
    monkeypatch.setattr(p, "feed_loop", lambda *a: None)
    p.start(volume=0, paused=True)
    assert "--volume=0" in spawned.args and "--pause" in spawned.args


def test_spotify_start_paused_pauses_after_play(E, golib, spotify):
    spotify.start(volume=0, paused=True)
    assert golib.calls[-1] == ("POST", "/player/pause", {})


def test_spotify_start_low_volume_set_before_play(E, golib, spotify):
    spotify.start(volume=0, paused=True)
    paths = [c[1] for c in golib.calls]
    assert ("POST", "/player/volume", {"volume": 0}) in golib.calls
    assert paths.index("/player/volume") < paths.index("/player/play")
    assert paths.count("/player/volume") == 1


@pytest.mark.parametrize("failure", ["http", "error"])
def test_spotify_start_low_volume_failure_is_start_failure(E, golib, spotify, monkeypatch, failure):
    real = E.requests.request

    def fake(method, url, timeout=None, json=None, **kw):
        if url.endswith("/player/volume"):
            if failure == "error":
                raise requests.ConnectionError("down")
            r = real(method, url, timeout=timeout, json=json, **kw)
            r.status_code, r.text = 500, "boom"
            return r
        return real(method, url, timeout=timeout, json=json, **kw)
    monkeypatch.setattr(E.requests, "request", fake)
    with pytest.raises(RuntimeError):
        spotify.start(volume=0, paused=True)
    assert not any(c[1] == "/player/play" for c in golib.calls)


def test_spotify_start_default_sets_no_pause(E, golib, spotify):
    spotify.start()
    assert ("POST", "/player/pause", {}) not in golib.calls
    assert ("POST", "/player/volume", {"volume": 100}) in golib.calls


def test_switch_to_passes_volume_and_paused(E, eng, rec_source):
    eng.switch_to("local", "t", volume=0, paused=True)
    assert rec_source.start_kw == {"volume": 0, "paused": True}


def test_mpv_song_remaining(E, ipc, pandora):
    ipc.props = {"time-remaining": 42.5}
    assert pandora.song_remaining() == 42.5


def test_mpv_song_remaining_unknown(E, ipc, pandora):
    ipc.props = {}
    assert pandora.song_remaining() is None


def test_radio_has_no_song_remaining(E, ipc, radio):
    ipc.props = {"time-remaining": 9.0}
    assert radio.song_remaining() is None


def test_source_defaults_are_none(E, eng):
    class S(E.Source):
        pass
    s = S(eng)
    assert s.song_remaining() is None and s.track_marker() is None


def test_mpv_track_marker_changes_with_track(E, ipc, local, monkeypatch):
    monkeypatch.setattr(type(local), "alive", lambda self: True)
    ipc.props = {"playlist-pos": 3, "media-title": "x"}
    m1 = local.track_marker()
    ipc.props["playlist-pos"] = 4
    assert local.track_marker() != m1


def test_radio_marker_is_icy_title(E, ipc, radio):
    ipc.props = {"media-title": "Artist - Song"}
    assert radio.track_marker() == "Artist - Song"


def test_radio_marker_none_without_title(E, ipc, radio):
    ipc.props = {}
    assert radio.track_marker() is None


def _spot_status(**tr):
    return {"stopped": False, "paused": False,
            "track": dict({"uri": "spotify:track:1", "duration": 200000, "position": 150000}, **tr)}


def test_spotify_song_remaining_and_marker(E, golib, spotify, monkeypatch):
    monkeypatch.setattr(type(spotify), "alive", lambda self: True)
    golib.status = _spot_status()
    assert spotify.song_remaining() == 50
    assert spotify.track_marker() == "spotify:track:1"


def test_spotify_hooks_none_when_stopped(E, golib, spotify, monkeypatch):
    monkeypatch.setattr(type(spotify), "alive", lambda self: True)
    golib.status = dict(_spot_status(), stopped=True)
    assert spotify.song_remaining() is None and spotify.track_marker() is None


def test_spotify_hooks_none_on_bad_status(E, golib, spotify, monkeypatch):
    monkeypatch.setattr(type(spotify), "alive", lambda self: True)
    golib.status = {}
    assert spotify.song_remaining() is None and spotify.track_marker() is None
    golib.status = _spot_status(duration=0)
    assert spotify.song_remaining() is None


def test_spotify_hooks_none_on_request_error(E, monkeypatch, spotify):
    monkeypatch.setattr(type(spotify), "alive", lambda self: True)
    def boom(*a, **k):
        raise requests.ConnectionError("down")
    monkeypatch.setattr(E.requests, "request", boom)
    assert spotify.song_remaining() is None and spotify.track_marker() is None
