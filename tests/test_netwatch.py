import socket
import time
from test_source_hooks import eng  # noqa: F401  (Engine with stubbed hardware helpers)


def test_up_if_any_target_answers(E, cfg):
    nw = E.NetWatch(lambda: cfg(), connect=lambda h, p, t: h == "8.8.8.8")
    assert nw.check_once() is True and nw.online is True


def test_down_after_fail_count(E, cfg, clock):
    ok = {"v": True}
    nw = E.NetWatch(lambda: cfg(), connect=lambda h, p, t: ok["v"], clock=clock)
    nw.check_once()
    ok["v"] = False
    nw.check_once()
    assert nw.online is True            # 1 failure: still online
    nw.check_once()
    assert nw.online is False and nw.up_since is None


def test_up_since_set_on_first_success_after_outage(E, cfg, clock):
    ok = {"v": False}
    nw = E.NetWatch(lambda: cfg(), connect=lambda h, p, t: ok["v"], clock=clock)
    nw.check_once()
    nw.check_once()
    assert nw.online is False and nw.up_since is None
    clock.advance(30)
    ok["v"] = True
    nw.check_once()
    assert nw.online is True and nw.up_since == clock()
    t0 = nw.up_since
    clock.advance(10)
    nw.check_once()
    assert nw.up_since == t0


def test_failure_during_stable_window_resets_up_since(E, cfg, clock):
    ok = {"v": False}
    nw = E.NetWatch(lambda: cfg(), connect=lambda h, p, t: ok["v"], clock=clock)
    nw.check_once()
    nw.check_once()
    clock.advance(30)
    ok["v"] = True
    nw.check_once()
    assert nw.up_since == clock()
    clock.advance(10)
    ok["v"] = False
    nw.check_once()
    assert nw.online is True and nw.up_since is None
    clock.advance(10)
    ok["v"] = True
    nw.check_once()
    assert nw.online is True and nw.up_since == clock()


def test_start_first_check_all_fail_is_offline_immediately(E, cfg):
    nw = E.NetWatch(lambda: cfg(), connect=lambda *a: False)
    nw._loop = lambda: None
    nw.start()
    assert nw.online is False


def test_dns_failure_counts_as_failed_target(E, cfg, monkeypatch):
    def boom(addr, timeout=None):
        raise socket.gaierror("no dns")
    monkeypatch.setattr(E.socket, "create_connection", boom)
    nw = E.NetWatch(lambda: cfg())
    assert nw.check_once() is False


def test_default_connect_closes_socket(E, cfg, monkeypatch):
    closed = []

    class S:
        def close(self):
            closed.append(1)
    monkeypatch.setattr(E.socket, "create_connection", lambda addr, timeout=None: S())
    nw = E.NetWatch(lambda: cfg(outage_targets=["a.example:443"]))
    assert nw.check_once() is True and closed == [1]


def test_state_dict(E, cfg, clock):
    nw = E.NetWatch(lambda: cfg(), connect=lambda *a: True, clock=clock)
    nw.check_once()
    assert nw.state() == {"online": True, "up_since": clock(), "last_check": clock()}


def test_targets_parsed_host_port(E, cfg):
    seen = []
    nw = E.NetWatch(lambda: cfg(outage_targets=["a.example:443", "1.2.3.4:53"]),
                    connect=lambda h, p, t: seen.append((h, p, t)) or False)
    nw.check_once()
    assert sorted(seen) == [("1.2.3.4", 53, 3.0), ("a.example", 443, 3.0)]


def test_round_is_bounded_when_a_target_hangs(E, cfg, monkeypatch):
    monkeypatch.setattr(E.NetWatch, "WAIT_BOUND", 0.2)

    def connect(h, p, t):
        if h == "slow.example":
            time.sleep(1.5)     # e.g. a blocked DNS lookup
            return True
        return False
    nw = E.NetWatch(lambda: cfg(outage_targets=["slow.example:443", "1.2.3.4:53"]), connect=connect)
    t0 = time.monotonic()
    assert nw.check_once() is False
    assert time.monotonic() - t0 < 1.0
    assert nw.online is False


def test_extra_targets_are_probed_and_deduped(E, cfg):
    seen = []
    nw = E.NetWatch(lambda: cfg(outage_targets=["1.1.1.1:443"]),
                    connect=lambda h, p, t: seen.append((h, p)) or False,
                    extra_targets_fn=lambda: [("radio.example", 8000), ("1.1.1.1", 443), ("radio.example", 8000)])
    nw.check_once()
    assert sorted(seen) == [("1.1.1.1", 443), ("radio.example", 8000)]


def test_only_stream_host_answering_counts_as_online(E, cfg):
    """A firewalled network that blocks the well-known targets but allows the radio station."""
    nw = E.NetWatch(lambda: cfg(), connect=lambda h, p, t: h == "radio.example",
                    extra_targets_fn=lambda: [("radio.example", 8000)])
    nw._loop = lambda: None
    nw.start()
    assert nw.online is True and nw.check_once() is True


def test_extra_targets_failure_still_probes_config_targets(E, cfg):
    def boom():
        raise RuntimeError("bad config")
    seen = []
    nw = E.NetWatch(lambda: cfg(outage_targets=["1.1.1.1:443"]),
                    connect=lambda h, p, t: seen.append(h) or True, extra_targets_fn=boom)
    assert nw.check_once() is True and seen == ["1.1.1.1"]


def _stations(eng, ref):
    radio = eng.config.data["sources"]["radio"]
    radio["playlists"] = [{"name": "Other", "ref": "http://other.example/x.mp3"}, {"name": "Mine", "ref": ref}]
    radio["active"] = 1


def test_engine_extra_targets_from_enabled_sources(eng):
    _stations(eng, "http://radio.example:8000/stream")
    srcs = eng.config.data["sources"]
    srcs["pandora"]["enabled"], srcs["ytmusic"]["enabled"] = True, True
    assert eng.outage_extra_targets() == [("radio.example", 8000), ("tuner.pandora.com", 443),
                                          ("music.youtube.com", 443)]
    srcs["pandora"]["enabled"], srcs["ytmusic"]["enabled"], srcs["radio"]["enabled"] = False, False, False
    assert eng.outage_extra_targets() == []


def test_engine_radio_target_default_ports(eng):
    srcs = eng.config.data["sources"]
    srcs["pandora"]["enabled"], srcs["ytmusic"]["enabled"] = False, False
    _stations(eng, "https://secure.example/live")
    assert eng.outage_extra_targets() == [("secure.example", 443)]
    _stations(eng, "http://plain.example/live.pls")
    assert eng.outage_extra_targets() == [("plain.example", 80)]
    _stations(eng, "not a url")
    assert eng.outage_extra_targets() == []


def test_engine_netwatch_probes_stream_hosts(eng):
    _stations(eng, "http://radio.example:8000/stream")
    seen = []
    eng.net.connect = lambda h, p, t: seen.append((h, p)) or False
    eng.net.check_once()
    assert ("radio.example", 8000) in seen and ("tuner.pandora.com", 443) in seen
    assert ("apresolve.spotify.com", 443) in seen
