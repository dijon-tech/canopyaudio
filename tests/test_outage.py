"""Outage layer: the real Engine.tick() driven by a fake clock, fake sources, a fake NetWatch and a
fake audio monitor (the 2026-12-09 simulation, as fixtures)."""
import pytest

from test_source_hooks import eng  # noqa: F401  (Engine with stubbed hardware helpers)

STREAMS = ["spotify", "pandora", "radio", "ytmusic"]


class FakeNet:
    def __init__(self):
        self.online = True
        self.up_since = 0.0


class FakeMon:
    available = True

    def __init__(self, t):
        self.last_sound = t


class FakeSource:
    needs_internet = True

    def __init__(self, E, key, net):
        self.key, self.net, self.label = key, net, E.SOURCE_LABELS[key]
        self.running = False
        self.volume = None
        self.paused = False
        self.buffer = None
        self.starts = 0
        self.prechecks = 0

    def eligible(self):
        return True, ""

    def precheck(self):
        self.prechecks += 1
        return (True, "") if self.net.online or not self.needs_internet else (False, "no internet")

    def start(self, volume=100, paused=False):
        self.starts += 1
        if self.needs_internet and not self.net.online:
            raise RuntimeError("no internet")
        self.running, self.volume, self.paused = True, volume, paused

    def stop(self):
        self.running = False

    def alive(self):
        return self.running

    def set_volume(self, pct):
        self.volume = pct

    def buffer_seconds(self):
        return self.buffer

    def sounding(self):
        """Producing sound right now (before the source's own volume)."""
        if not self.running or self.paused:
            return False
        if not self.needs_internet or self.net.online:
            return True
        return self.buffer is not None and self.buffer > 0

    def now_playing(self):
        return None

    def art(self):
        return None

    def tick(self):
        pass

    def last_error(self):
        return "fake"

    def pause(self):
        self.paused = True

    def resume(self, paused_for=0):
        self.paused = False


class FakeLocal(FakeSource):
    needs_internet = False

    def __init__(self, *a):
        super().__init__(*a)
        self.has_tracks = True
        self.enabled = lambda: True
        self.remaining = 200.0
        self.pos = 0

    def eligible(self):
        if not self.enabled():
            return False, "disabled"
        return (True, "") if self.has_tracks else (False, "no audio files found")

    def precheck(self):
        self.prechecks += 1
        return self.eligible()

    def playable(self):
        return self.eligible()[0]

    def song_remaining(self):
        return self.remaining

    def track_pos(self):
        return self.pos


class Sim:
    def __init__(self, E, eng, clock):
        self.E, self.eng, self.clock = E, eng, clock
        self.net = FakeNet()
        self.sources = {k: (FakeLocal if k == "local" else FakeSource)(E, k, self.net)
                        for k in STREAMS + ["local"]}
        eng.sources = self.sources
        self.sources["local"].enabled = lambda: eng.config.src("local").get("enabled", True)
        eng.net = self.net
        eng.monitor = FakeMon(clock.t)
        eng.config.data = E.deepcopy(E.DEFAULT_CONFIG)
        eng.playing = True
        eng.volume_applied = True
        eng.last_promote = clock.t
        eng.update_art = lambda src, np, sync=False: None
        self.silent_run = 0.0
        self.longest_silence = 0.0
        self.start_attempts_before_outage = None

    def src(self, key):
        return self.sources[key]

    def vol(self, key):
        return self.sources[key].volume

    def play(self, key):
        assert self.eng.switch_to(key, "test")
        self.eng.monitor.last_sound = self.clock.t
        self.run(3)

    def net_down(self):
        self.start_attempts_before_outage = self.start_attempts(STREAMS)
        self.net.online, self.net.up_since = False, None

    def net_up(self):
        self.net.online, self.net.up_since = True, self.clock.t

    def offline_on_local(self, key="spotify"):
        self.play(key)
        self.net_down(); self.run(6)
        assert self.eng.outage.phase == "on_local" and self.eng.current == "local"

    def local_song(self, remaining=None, pos=None):
        if remaining is not None:
            self.sources["local"].remaining = remaining
        if pos is not None:
            self.sources["local"].pos = pos

    def returning_to(self, key="spotify"):
        """Offline on local, then the internet back long enough to pre-start `key`."""
        self.offline_on_local(); self.local_song(remaining=500)
        self.net_up(); self.run(61)
        assert self.eng.outage.phase == "returning" and self.eng.outage.ret_key == key

    def start_attempts(self, keys):
        return sum(self.sources[k].starts for k in keys)

    def prechecks(self, keys):
        return sum(self.sources[k].prechecks for k in keys)

    def audible(self):
        return any(s.sounding() and (s.volume or 0) > 0 for s in self.sources.values())

    def run(self, seconds):
        end = self.clock.t + seconds - 1e-6
        while self.clock.t < end:
            self.eng.tick()
            dt = self.eng.loop_delay()
            heard = self.audible()
            for s in self.sources.values():
                if s.running and not s.paused and s.needs_internet and not self.net.online and s.buffer:
                    s.buffer = max(0.0, s.buffer - dt)
            self.clock.advance(dt)
            if heard:
                self.eng.monitor.last_sound = self.clock.t
                self.silent_run = 0.0
            else:
                self.silent_run += dt
                self.longest_silence = max(self.longest_silence, self.silent_run)

    def max_silence(self):
        return self.longest_silence


@pytest.fixture
def sim(E, eng, clock, monkeypatch):
    monkeypatch.setattr(E.time, "time", clock)
    monkeypatch.setattr(E.time, "sleep", lambda *_: None)
    return Sim(E, eng, clock)


def events(E, since=0):
    return [e["msg"] for e in list(E.EVENTS)[since:]]


# --------------------------------------------------------------------------- riding the buffer
def test_pandora_rides_full_song_then_crossfades(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    sim.net_down(); sim.run(12)
    assert sim.eng.outage.phase == "riding" and sim.eng.current == "pandora"
    sim.src("pandora").buffer = 9.0; sim.run(6)
    assert sim.eng.current == "local" and sim.vol("local") == 100 and not sim.src("pandora").running
    assert sim.eng.outage.phase == "on_local"
    assert sim.max_silence() < 1.0


def test_riding_event_names_source_and_buffer(E, sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    n = len(E.EVENTS)
    sim.net_down(); sim.run(1)
    assert "internet down — riding buffer (Pandora, 74 s left)" in events(E, n)


def test_radio_fades_within_margin(sim):
    sim.play("radio"); sim.src("radio").buffer = 14.0
    sim.net_down(); sim.run(3)
    assert sim.eng.outage.phase == "riding" and sim.vol("radio") == 100
    sim.run(2)                                    # buffer reaches the 10 s margin
    assert sim.eng.outage.phase == "fading"
    sim.run(6)
    assert sim.eng.current == "local" and sim.vol("local") == 100 and not sim.src("radio").running
    assert sim.max_silence() < 1.0


def test_spotify_fades_immediately(E, sim):
    sim.play("spotify")                           # buffer None: unknown
    n = len(E.EVENTS)
    sim.net_down(); sim.eng.tick()
    assert sim.eng.outage.phase == "fading" and sim.src("local").running and sim.vol("local") == 0
    assert sim.src("spotify").running             # the stream keeps playing under the crossfade
    assert "fading to offline music" in events(E, n)
    sim.run(6)
    assert sim.eng.current == "local" and sim.vol("local") == 100 and not sim.src("spotify").running


def test_crossfade_uses_fade_seconds(sim):
    sim.play("spotify"); sim.eng.config.data["outage_fade_seconds"] = 3
    sim.net_down(); sim.run(2.5)
    assert sim.eng.outage.phase == "fading" and 0 < sim.vol("local") < 100
    sim.run(0.45)
    assert sim.eng.outage.phase == "fading" and sim.eng.fade is not None
    sim.run(0.5)
    assert sim.eng.outage.phase == "on_local"


def test_empty_library_fades_to_silence_and_waits(E, sim):
    sim.play("pandora"); sim.src("local").has_tracks = False; sim.src("pandora").buffer = None
    n = len(E.EVENTS)
    sim.net_down(); sim.run(20)
    assert sim.eng.outage.phase == "waiting" and sim.eng.current is None and sim.vol("pandora") == 0
    assert not sim.src("pandora").running and not sim.src("local").running
    assert sim.start_attempts(["spotify", "pandora", "radio", "ytmusic"]) == sim.start_attempts_before_outage
    assert any(m.startswith("internet down — waiting (no offline music)") for m in events(E, n))


def test_waiting_survives_long_silence(sim):
    sim.play("pandora"); sim.src("local").has_tracks = False
    sim.net_down(); sim.run(300)                  # far past silence_timeout + startup_grace
    assert sim.eng.outage.phase == "waiting" and sim.eng.current is None and not sim.eng.cooldown
    assert sim.start_attempts(STREAMS) == sim.start_attempts_before_outage


def test_no_stream_starts_while_offline(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 30.0
    sim.net_down(); sim.run(600)
    assert sim.eng.current == "local" and sim.eng.outage.phase == "on_local"
    assert sim.start_attempts(STREAMS) == sim.start_attempts_before_outage
    assert not sim.eng.cooldown


def test_blip_while_riding_keeps_stream(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    starts = sim.src("pandora").starts
    sim.net_down(); sim.run(4)
    assert sim.eng.outage.phase == "riding"
    sim.net_up(); sim.run(2)
    assert sim.eng.outage.phase == "none" and sim.eng.current == "pandora"
    assert sim.src("pandora").running and sim.vol("pandora") == 100 and sim.src("pandora").starts == starts
    assert not sim.src("local").running


def test_silence_while_riding_fades_now(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 60.0
    sim.src("pandora").sounding = lambda: False   # the buffer ran dry sooner than reported
    sim.net_down(); sim.run(2)
    assert sim.eng.outage.phase == "riding"
    sim.run(1.5)
    assert sim.eng.outage.phase == "fading"


def test_dead_stream_while_riding_fades_instead_of_failing(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 60.0
    sim.net_down(); sim.run(2)
    sim.src("pandora").running = False
    sim.run(1)
    assert sim.eng.outage.phase == "fading" and "pandora" not in sim.eng.cooldown


def test_promotion_skipped_while_offline(sim):
    sim.play("pandora"); sim.src("pandora").buffer = None
    sim.eng.config.data["retry_minutes"] = 1
    before = sim.prechecks(["spotify"])
    sim.net_down(); sim.run(300)
    assert sim.eng.outage.phase == "on_local"
    assert sim.prechecks(["spotify"]) == before


def test_local_primary_untouched(sim):
    sim.eng.config.data["priority"] = ["local", "spotify", "pandora", "radio", "ytmusic"]
    sim.play("local")
    sim.net_down(); sim.run(60)
    assert sim.eng.outage.phase == "none" and sim.eng.current == "local" and sim.vol("local") == 100
    assert sim.eng.fade is None


def test_paused_when_outage_hits_stays_paused(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    sim.eng._pause()
    sim.net_down(); sim.run(30)
    assert sim.eng.current == "pandora" and sim.eng.paused and sim.eng.outage.phase == "none"
    assert not sim.src("local").running


def test_outage_disabled_changes_nothing(sim):
    sim.eng.config.data["outage_enabled"] = False
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    sim.net_down(); sim.run(10)
    assert not sim.eng.net_down() and sim.eng.outage.phase == "none" and sim.eng.current == "pandora"


# --------------------------------------------------------------------------- nothing playing
def test_offline_with_nothing_playing_fades_local_in(sim):
    sim.net_down(); sim.eng.tick()
    assert sim.eng.outage.phase == "fading" and sim.eng.current == "local" and sim.vol("local") == 0
    assert sim.eng.outage.stream is None
    sim.run(4)
    assert 0 < sim.vol("local") < 100             # the 8 s fade-in is still running
    sim.run(5)
    assert sim.eng.outage.phase == "on_local" and sim.eng.current == "local" and sim.vol("local") == 100
    assert sim.src("local").running and sim.start_attempts(STREAMS) == 0


def test_offline_with_nothing_playing_and_no_library_waits(E, sim):
    sim.src("local").has_tracks = False
    n = len(E.EVENTS)
    sim.net_down(); sim.run(30)
    assert sim.eng.outage.phase == "waiting" and sim.eng.current is None
    assert sim.start_attempts(STREAMS + ["local"]) == 0
    assert any(m.startswith("internet down — waiting (no offline music)") for m in events(E, n))


def test_stopped_while_offline_does_nothing(sim):
    sim.eng.playing = False
    sim.net_down(); sim.run(30)
    assert sim.eng.outage.phase == "none" and sim.eng.current is None
    assert sim.start_attempts(STREAMS + ["local"]) == 0


# --------------------------------------------------------------------------- engine helpers
def test_pick_skips_internet_sources_while_down(sim):
    assert sim.eng.pick() == "spotify"
    sim.net_down()
    assert sim.eng.pick() == "local"


def test_net_restored_needs_stable_window(sim):
    sim.net_down()
    assert not sim.eng.net_restored(sim.clock.t)
    sim.net_up()
    assert not sim.eng.net_restored(sim.clock.t + 59)
    assert sim.eng.net_restored(sim.clock.t + 60)


def test_engine_builds_netwatch_and_outage_state(E, eng):
    assert isinstance(eng.net, E.NetWatch) and eng.outage == E.OutageState()
    assert eng.outage.phase == "none" and eng.outage.stream is None


# --------------------------------------------------------------------------- coming back
def failing_start(src):
    def start(volume=100, paused=False):
        src.starts += 1
        raise RuntimeError("boom")
    return start


def test_returns_at_end_of_local_song_after_stable(E, sim):
    sim.offline_on_local(); sim.local_song(remaining=200)
    n = len(E.EVENTS)
    sim.net_up(); sim.run(59); assert sim.eng.outage.phase == "on_local"
    sim.run(2)
    assert sim.eng.outage.phase == "returning" and sim.src("spotify").paused and sim.vol("spotify") == 0
    assert sim.eng.current == "local" and sim.src("local").running and sim.vol("local") == 100
    assert "internet back, stable 60 s — returning to Spotify at end of song" in events(E, n)
    sim.local_song(remaining=0.5); sim.run(4)
    assert sim.eng.current == "spotify" and sim.vol("spotify") == 100 and not sim.src("local").running
    assert sim.eng.outage.phase == "none" and not sim.src("spotify").paused
    assert "back on Spotify" in events(E, n)


def test_return_fades_in_over_return_fade_seconds(sim):
    sim.returning_to("spotify")
    sim.local_song(remaining=1.0); sim.run(1.5)
    assert sim.eng.outage.phase == "fade_back" and not sim.src("local").running
    assert 0 < sim.vol("spotify") < 100
    sim.run(2)
    assert sim.eng.outage.phase == "none" and sim.vol("spotify") == 100


def test_returning_keeps_local_now_playing(sim):
    sim.returning_to("spotify")
    sim.src("local").now_playing = lambda: "Local Song"
    sim.run(6)
    assert sim.eng.np == "Local Song" and sim.eng.current == "local"


def test_return_on_track_change(sim):
    sim.returning_to("spotify")
    sim.run(30); assert sim.eng.outage.phase == "returning"
    sim.local_song(pos=1); sim.run(4)
    assert sim.eng.current == "spotify" and sim.vol("spotify") == 100 and not sim.src("local").running
    assert sim.eng.outage.phase == "none"


def test_return_cap_crossfades_after_max_wait(sim):
    sim.returning_to("spotify")
    ready = sim.eng.outage.ret_ready_at
    sim.run(ready + 359 - sim.clock.t)
    assert sim.eng.outage.phase == "returning" and sim.eng.current == "local"
    sim.run(2)
    assert sim.eng.outage.phase == "fade_back" and sim.eng.current == "spotify"
    assert sim.src("local").running and 0 < sim.vol("local") < 100 and 0 < sim.vol("spotify") < 100
    sim.run(5)
    assert sim.eng.outage.phase == "none" and sim.vol("spotify") == 100 and not sim.src("local").running
    assert sim.max_silence() < 1.0


def test_waiting_fades_primary_in(E, sim):
    sim.src("local").has_tracks = False
    sim.play("spotify")
    sim.net_down(); sim.run(20)
    assert sim.eng.outage.phase == "waiting"
    spotify = sim.src("spotify")
    real_start, start_vols = spotify.start, []

    def start(volume=100, paused=False):
        start_vols.append(volume)
        real_start(volume=volume, paused=paused)
    spotify.start = start
    n = len(E.EVENTS)
    sim.net_up(); sim.run(59)
    assert sim.eng.outage.phase == "waiting" and not spotify.running and start_vols == []
    sim.run(2)
    assert start_vols == [0] and sim.eng.current == "spotify" and sim.eng.outage.phase == "fade_back"
    sim.run(3)
    assert 0 < sim.vol("spotify") < 100
    sim.run(6)
    assert sim.eng.outage.phase == "none" and sim.vol("spotify") == 100 and sim.eng.current == "spotify"
    assert "back on Spotify" in events(E, n)


def test_waiting_start_failure_stays_waiting(sim):
    sim.src("local").has_tracks = False
    sim.play("spotify")
    sim.net_down(); sim.run(20)
    for k in STREAMS:
        sim.src(k).start = failing_start(sim.src(k))
    sim.net_up(); sim.run(70)
    assert sim.eng.outage.phase == "waiting" and sim.eng.current is None and sim.eng.fade is None
    assert all(k in sim.eng.cooldown for k in STREAMS)


def test_flapping_link_returns_once_after_stable(E, sim):
    n = len(E.EVENTS)
    sim.play("spotify")
    starts = sim.src("spotify").starts
    for _ in range(5):
        sim.net_down(); sim.run(15)
        sim.net_up(); sim.run(15)
    assert sum(m == "fading to offline music" for m in events(E, n)) == 1
    assert sim.eng.outage.phase == "on_local" and sim.eng.current == "local"
    assert sim.start_attempts(STREAMS) == starts
    sim.run(44)
    assert sim.eng.outage.phase == "on_local"
    sim.run(2)
    assert sim.eng.outage.phase == "returning"
    assert sum(m == "fading to offline music" for m in events(E, n)) == 1


def test_prestart_failure_falls_to_next(sim):
    sim.offline_on_local(); sim.local_song(remaining=500)
    sim.src("spotify").start = failing_start(sim.src("spotify"))
    sim.net_up(); sim.run(62)
    assert "spotify" in sim.eng.cooldown
    assert sim.eng.outage.phase == "returning" and sim.eng.outage.ret_key == "pandora"
    assert sim.src("pandora").paused and sim.vol("pandora") == 0
    assert sim.eng.current == "local" and sim.src("local").running and sim.vol("local") == 100


def test_prestarted_source_dies_falls_to_next(sim):
    sim.returning_to("spotify")
    sim.src("spotify").running = False
    sim.run(2)
    assert "spotify" in sim.eng.cooldown
    assert sim.eng.outage.phase == "returning" and sim.eng.outage.ret_key == "pandora"
    assert sim.eng.current == "local" and sim.src("local").running and sim.vol("local") == 100


def test_outage_during_returning_cancels(sim):
    sim.returning_to("spotify")
    sim.net_down(); sim.run(1)
    assert sim.eng.outage.phase == "on_local" and sim.eng.outage.ret_key is None
    assert not sim.src("spotify").running and "spotify" not in sim.eng.cooldown
    assert sim.eng.current == "local" and sim.src("local").running and sim.vol("local") == 100


def test_failed_promotion_retries_after_cooldown_not_15_min(sim):
    sim.offline_on_local(); sim.local_song(remaining=5000)
    real = {k: sim.src(k).start for k in STREAMS}
    for k in STREAMS:
        sim.src(k).start = failing_start(sim.src(k))
    sim.net_up(); sim.run(65)
    assert all(k in sim.eng.cooldown for k in STREAMS)
    assert sim.eng.outage.phase == "on_local" and sim.eng.current == "local"
    tries = sim.start_attempts(STREAMS)
    for k in STREAMS:
        sim.src(k).start = real[k]
    sim.run(110)
    assert sim.start_attempts(STREAMS) == tries            # still cooling down
    sim.run(15)                                            # 120 s cooldown runs out; retry_minutes is 15
    assert sim.eng.outage.phase == "returning" and sim.eng.outage.ret_key == "spotify"


def test_local_primary_back_online_ends_outage(sim):
    sim.eng.config.data["priority"] = ["local", "spotify", "pandora", "radio", "ytmusic"]
    sim.net_down(); sim.run(10)
    assert sim.eng.outage.phase == "on_local"
    sim.net_up(); sim.run(61)
    assert sim.eng.outage.phase == "none" and sim.eng.current == "local"
    assert sim.start_attempts(STREAMS) == 0


def test_local_dies_while_returning_hands_back(sim):
    sim.returning_to("spotify")
    sim.src("local").running = False
    sim.run(4)
    assert sim.eng.current == "spotify" and sim.vol("spotify") == 100 and sim.eng.outage.phase == "none"
    assert "local" not in sim.eng.cooldown


def test_hand_back_resumes_with_paused_for(sim):
    sim.eng.config.data["priority"] = ["radio", "spotify", "pandora", "ytmusic", "local"]
    sim.offline_on_local("radio"); sim.local_song(remaining=500)
    sim.net_up(); sim.run(61)
    assert sim.eng.outage.phase == "returning" and sim.eng.outage.ret_key == "radio"
    radio, got = sim.src("radio"), []
    real_resume = radio.resume

    def resume(paused_for=0):
        got.append(paused_for)
        real_resume(paused_for)
    radio.resume = resume
    sim.run(200); sim.local_song(remaining=0.5); sim.run(4)
    assert sim.eng.current == "radio" and sim.eng.outage.phase == "none"
    assert len(got) == 1 and 199 <= got[0] <= 202


# --------------------------------------------------------------------------- edge cases (Task 6)
def cmd(sim, action, **kw):
    return sim.eng._handle(dict(action=action, **kw))


def fading_from(sim, key="spotify", secs=2):
    """`key` playing, then the internet drops; `secs` into the 5 s crossfade to local."""
    sim.play(key)
    sim.net_down(); sim.run(secs)
    assert sim.eng.outage.phase == "fading" and sim.eng.fade is not None
    assert 0 < sim.vol("local") < 100


def test_paused_stream_stays_paused_then_fades_on_resume(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    cmd(sim, "pause")
    sim.net_down(); sim.run(30)
    assert sim.eng.current == "pandora" and sim.eng.paused and sim.eng.outage.phase == "none"
    assert not sim.src("local").running
    cmd(sim, "resume")
    sim.eng.tick()
    assert sim.eng.outage.phase == "fading" and sim.src("local").running and sim.vol("local") == 0
    sim.run(6)
    assert sim.eng.outage.phase == "on_local" and sim.eng.current == "local" and sim.vol("local") == 100
    assert not sim.src("pandora").running


def test_paused_while_riding_fades_on_resume(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    sim.net_down(); sim.run(3)
    assert sim.eng.outage.phase == "riding"
    cmd(sim, "pause"); sim.run(20)
    assert sim.eng.outage.phase == "riding" and sim.eng.paused and not sim.src("local").running
    cmd(sim, "resume"); sim.eng.tick()
    assert sim.eng.outage.phase == "fading"


def test_no_buffer_resets_when_back_to_none(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    cmd(sim, "pause"); sim.net_down(); sim.run(3)
    sim.net_up(); cmd(sim, "resume"); sim.run(2)
    assert sim.eng.outage.phase == "none" and not sim.eng.outage.no_buffer
    sim.net_down(); sim.run(3)                    # a later outage rides the buffer again
    assert sim.eng.outage.phase == "riding"


def test_resume_failure_offline_does_not_restart_stream(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    cmd(sim, "pause"); sim.net_down(); sim.run(3)

    def boom(paused_for=0):
        raise RuntimeError("gone")
    sim.src("pandora").resume = boom
    starts = sim.src("pandora").starts
    cmd(sim, "resume"); sim.run(10)
    assert sim.src("pandora").starts == starts and "pandora" not in sim.eng.cooldown
    assert sim.eng.current == "local" and sim.vol("local") == 100


def test_play_pressed_during_outage_starts_local_with_fade_in(sim):
    sim.eng.playing = False
    sim.net_down(); sim.run(10)
    assert sim.eng.current is None and not sim.src("local").running
    cmd(sim, "play"); sim.eng.tick()
    assert sim.eng.outage.phase == "fading" and sim.eng.current == "local" and sim.vol("local") == 0
    sim.run(4)
    assert 0 < sim.vol("local") < 100
    sim.run(5)
    assert sim.eng.outage.phase == "on_local" and sim.vol("local") == 100
    assert sim.start_attempts(STREAMS) == 0


def test_stop_during_outage_resets_layer(sim):
    fading_from(sim, "spotify")
    cmd(sim, "stop"); sim.eng.tick()
    assert sim.eng.outage == sim.E.OutageState() and sim.eng.fade is None
    assert sim.eng.current is None
    assert not sim.src("spotify").running and not sim.src("local").running
    sim.run(30)
    assert not sim.audible() and sim.start_attempts(STREAMS) == sim.start_attempts_before_outage


def test_stop_during_waiting_resets_layer(sim):
    sim.src("local").has_tracks = False
    sim.play("spotify"); sim.net_down(); sim.run(10)
    assert sim.eng.outage.phase == "waiting"
    cmd(sim, "stop"); sim.run(2)
    assert sim.eng.outage.phase == "none" and sim.eng.current is None
    sim.net_up(); sim.run(70)
    assert sim.eng.current is None and not sim.audible()


def test_stop_during_returning_does_not_hand_back(sim):
    sim.returning_to("spotify")
    cmd(sim, "stop"); sim.run(5)
    assert sim.eng.outage.phase == "none" and sim.eng.current is None and sim.eng.fade is None
    assert not sim.src("spotify").running and not sim.src("local").running
    assert not sim.audible()


def test_play_after_stop_offline_fades_local_in(sim):
    fading_from(sim, "spotify")
    cmd(sim, "stop"); sim.run(5)
    cmd(sim, "play"); sim.eng.tick()
    assert sim.eng.current == "local" and sim.vol("local") == 0 and sim.eng.outage.phase == "fading"


def test_pause_during_crossfade_lands_on_local_paused(sim):
    fading_from(sim, "spotify")
    r = cmd(sim, "pause")
    assert r["ok"]
    assert sim.eng.fade is None and sim.eng.paused and sim.eng.current == "local"
    assert sim.src("local").paused and sim.vol("local") == 100
    assert not sim.src("spotify").running and not sim.audible()
    sim.run(30)
    assert sim.eng.paused and sim.eng.current == "local" and sim.eng.outage.phase == "on_local"
    assert not sim.audible()
    cmd(sim, "resume"); sim.run(2)
    assert sim.src("local").running and not sim.src("local").paused and sim.vol("local") == 100


def test_pause_during_fade_in_from_nothing(sim):
    sim.net_down(); sim.run(3)
    assert sim.eng.outage.phase == "fading" and sim.eng.current == "local"
    cmd(sim, "pause"); sim.run(20)
    assert sim.eng.paused and sim.src("local").paused and sim.vol("local") == 100
    assert sim.eng.outage.phase == "on_local" and not sim.audible()


def test_pause_during_fade_to_silence_keeps_stream_paused(sim):
    sim.src("local").has_tracks = False
    sim.play("spotify"); sim.net_down(); sim.run(2)
    assert sim.eng.outage.phase == "fading"
    cmd(sim, "pause"); sim.run(30)
    assert sim.eng.current == "spotify" and sim.eng.paused and sim.src("spotify").paused
    assert sim.eng.fade is None and sim.eng.outage.phase == "none" and not sim.audible()
    cmd(sim, "resume"); sim.eng.tick()
    assert sim.eng.outage.phase == "fading" and sim.vol("spotify") == 100
    sim.run(6)
    assert sim.eng.outage.phase == "waiting" and sim.eng.current is None


def test_pause_during_fade_back_pauses_incoming(sim):
    sim.returning_to("spotify")
    sim.local_song(remaining=0.5); sim.run(1.5)
    assert sim.eng.outage.phase == "fade_back"
    cmd(sim, "pause")
    assert sim.eng.paused and sim.eng.current == "spotify" and sim.eng.fade is None
    assert sim.src("spotify").paused and sim.vol("spotify") == 100 and not sim.src("local").running
    sim.run(30)
    assert sim.eng.paused and sim.eng.outage.phase == "none" and not sim.audible()


def test_pause_during_returning_holds_hand_back(sim):
    sim.returning_to("spotify")
    cmd(sim, "pause"); sim.run(400)                # longer than the 360 s max wait
    assert sim.eng.outage.phase == "returning" and sim.eng.current == "local" and sim.eng.paused
    assert sim.src("spotify").paused and not sim.audible()
    cmd(sim, "resume"); sim.run(4)                 # paused time doesn't count toward the max wait
    assert sim.eng.outage.phase == "returning" and sim.eng.current == "local" and not sim.eng.paused
    assert sim.vol("local") == 100 and sim.src("spotify").paused
    sim.local_song(remaining=0.5); sim.run(4)      # the song-end trigger still applies
    assert sim.eng.current == "spotify" and sim.eng.outage.phase == "none" and sim.vol("spotify") == 100


def test_pause_during_returning_holds_song_end_until_resume(sim):
    sim.returning_to("spotify")
    cmd(sim, "pause")
    sim.local_song(remaining=0.5); sim.run(30)
    assert sim.eng.outage.phase == "returning" and sim.eng.paused and not sim.audible()
    cmd(sim, "resume"); sim.run(4)
    assert sim.eng.current == "spotify" and sim.eng.outage.phase == "none" and sim.vol("spotify") == 100


def test_max_wait_excludes_paused_time(sim):
    sim.returning_to("spotify")
    ready = sim.eng.outage.ret_ready_at
    sim.run(100)
    cmd(sim, "pause"); sim.run(400); cmd(sim, "resume")
    sim.run(ready + 400 + 359 - sim.clock.t)        # 359 s of playing time since ready
    assert sim.eng.outage.phase == "returning" and sim.eng.current == "local"
    sim.run(3)
    assert sim.eng.outage.phase == "fade_back" and sim.eng.current == "spotify"


def test_cast_during_returning_does_not_count_toward_max_wait(sim):
    sim.returning_to("spotify")
    sim.eng.cast_started("airplay", "phone"); sim.run(400)
    sim.eng.cast_ended("airplay"); sim.run(10)     # grace
    sim.run(4)
    assert sim.eng.outage.phase == "returning" and sim.eng.current == "local" and not sim.eng.paused
    assert sim.src("local").running and not sim.src("local").paused and sim.src("spotify").paused


def test_cast_ending_during_outage_goes_to_local(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    starts = sim.src("pandora").starts
    sim.eng.cast_started("airplay", "phone")
    assert sim.eng.cast_resume["key"] == "pandora" and sim.src("pandora").paused
    sim.net_down(); sim.run(20)
    sim.eng.cast_ended("airplay"); sim.run(10)    # 10 s grace
    sim.eng.tick()
    assert not sim.src("pandora").running and sim.src("pandora").starts == starts
    assert sim.eng.current == "local" and sim.eng.outage.phase == "fading" and sim.vol("local") < 100
    sim.run(9)
    assert sim.eng.outage.phase == "on_local" and sim.vol("local") == 100
    assert "pandora" not in sim.eng.cooldown


def test_cast_starting_mid_crossfade_releases_the_fade(sim):
    fading_from(sim, "spotify")
    sim.eng.cast_started("airplay", "phone")
    assert sim.eng.fade is None and not sim.src("local").running and sim.src("spotify").paused
    sim.eng.cast_ended("airplay"); sim.run(12)
    assert not sim.src("spotify").running and sim.eng.current == "local"
    sim.run(9)
    assert sim.eng.outage.phase == "on_local" and sim.vol("local") == 100


def test_boot_offline_plays_local(sim):
    sim.net.online, sim.net.up_since = False, None
    sim.run(10)
    assert sim.eng.current == "local" and sim.vol("local") == 100 and sim.eng.outage.phase == "on_local"
    assert sim.start_attempts(STREAMS) == 0
    sim.net_up(); sim.run(62)
    assert sim.eng.outage.phase == "returning" and sim.eng.outage.ret_key == "spotify"


def test_local_dies_during_outage_never_tries_streams(sim):
    sim.offline_on_local()
    sim.src("local").running = False
    sim.run(5)
    assert "local" in sim.eng.cooldown and sim.eng.current is None
    assert sim.eng.outage.phase == "waiting"
    assert sim.start_attempts(STREAMS) == sim.start_attempts_before_outage
    local_starts = sim.src("local").starts
    sim.run(100)
    assert sim.src("local").starts == local_starts        # cooling down
    sim.run(20)                                           # 120 s cooldown over: fade local in
    assert sim.eng.current == "local" and sim.src("local").running and sim.vol("local") < 100
    sim.run(9)
    assert sim.eng.outage.phase == "on_local" and sim.vol("local") == 100
    assert sim.start_attempts(STREAMS) == sim.start_attempts_before_outage


def test_local_dies_with_internet_unstable_waits_then_fades_in(sim):
    sim.offline_on_local()
    sim.net_up(); sim.run(10)
    sim.src("local").running = False
    sim.run(5)
    assert sim.eng.outage.phase == "waiting" and sim.eng.current is None
    assert sim.start_attempts(STREAMS) == sim.start_attempts_before_outage
    sim.run(47)                                           # 62 s up: stable, fade the primary in
    assert sim.eng.current == "spotify" and sim.eng.outage.phase == "fade_back"
    assert sim.vol("spotify") < 100
    sim.run(9)
    assert sim.eng.outage.phase == "none" and sim.vol("spotify") == 100


def test_fade_in_from_nothing_respects_local_cooldown(sim):
    sim.eng.cooldown["local"] = sim.clock.t + 30
    sim.net_down(); sim.run(10)
    assert sim.eng.outage.phase == "waiting" and sim.src("local").starts == 0
    sim.run(25)
    assert sim.eng.current == "local" and sim.src("local").starts == 1


def test_disable_mid_outage_releases(sim):
    sim.returning_to("spotify")
    sim.eng.config.data["outage_enabled"] = False
    sim.run(1)
    assert sim.eng.outage.phase == "none" and not sim.src("spotify").running
    assert sim.eng.current == "local" and sim.src("local").running and sim.vol("local") == 100


def test_disable_mid_crossfade_fades_current_back_up(sim):
    fading_from(sim, "spotify", secs=3)
    level = sim.vol("spotify")
    sim.eng.config.data["outage_enabled"] = False
    sim.eng.tick()
    assert sim.eng.outage.phase == "none" and not sim.src("local").running
    assert sim.eng.current == "spotify" and sim.vol("spotify") <= level   # no jump up
    sim.run(2)
    assert level < sim.vol("spotify") < 100
    sim.run(4)
    assert sim.vol("spotify") == 100 and sim.eng.fade is None


def test_local_disabled_treated_as_empty(E, sim):
    sim.eng.config.data["sources"]["local"]["enabled"] = False
    sim.play("pandora")
    n = len(E.EVENTS)
    sim.net_down(); sim.run(10)
    assert sim.eng.outage.phase == "waiting" and sim.eng.current is None
    assert sim.src("local").starts == 0 and sim.vol("pandora") == 0
    assert any(m.startswith("internet down — waiting (no offline music)") for m in events(E, n))


def test_reconcile_priority_ignored_during_outage(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    sim.net_down(); sim.run(3)
    assert sim.eng.outage.phase == "riding"
    starts = sim.src("pandora").starts
    cmd(sim, "reconcile_priority"); cmd(sim, "restart_if_current", source="pandora")
    sim.run(1)
    assert sim.eng.outage.phase == "riding" and sim.eng.current == "pandora"
    assert sim.src("pandora").starts == starts and sim.vol("pandora") == 100 and not sim.eng.cooldown
    assert not sim.src("local").running


def test_reconcile_priority_ignored_during_crossfade(sim):
    fading_from(sim, "spotify")
    cmd(sim, "reconcile_priority"); cmd(sim, "restart_if_current", source="spotify")
    assert sim.eng.current == "spotify" and sim.src("spotify").starts == 1 and not sim.eng.cooldown
    sim.run(5)
    assert sim.eng.outage.phase == "on_local" and sim.vol("local") == 100


def test_cast_during_riding_then_ending_offline_goes_to_local(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    sim.net_down(); sim.run(3)
    assert sim.eng.outage.phase == "riding"
    sim.eng.cast_started("airplay", "phone"); sim.run(20)
    sim.eng.cast_ended("airplay"); sim.run(10)
    sim.eng.tick()
    assert not sim.src("pandora").running and sim.eng.current == "local"
    assert sim.eng.outage.phase == "fading" and sim.vol("local") < 100


# --------------------------------------------------------------------------- final-review fixes
def test_unknown_track_pos_at_prestart_is_not_a_track_change(sim):
    sim.offline_on_local(); sim.local_song(remaining=500)
    sim.src("local").pos = None                    # position not known yet when the pre-start runs
    sim.net_up(); sim.run(61)
    assert sim.eng.outage.phase == "returning"
    sim.src("local").pos = 3; sim.run(5)           # first good read: the same song, not a change
    assert sim.eng.outage.phase == "returning" and sim.eng.current == "local"
    assert sim.src("local").running and sim.vol("local") == 100
    sim.local_song(pos=4); sim.run(4)              # a real track change hands back
    assert sim.eng.current == "spotify" and sim.eng.outage.phase == "none"


def test_track_pos_read_before_prestart(sim):
    sim.offline_on_local(); sim.local_song(remaining=500, pos=0)
    spotify = sim.src("spotify")
    real_start = spotify.start

    def slow_start(volume=100, paused=False):
        sim.local_song(pos=1)                      # local moved on to the next song during the start
        real_start(volume=volume, paused=paused)
    spotify.start = slow_start
    sim.net_up(); sim.run(65)
    assert sim.eng.current == "spotify" and sim.eng.outage.phase == "none"
    assert not sim.src("local").running


def test_cast_mid_crossfade_pauses_stream_before_full_volume(sim):
    fading_from(sim, "spotify")
    sp, log = sim.src("spotify"), []
    real_set, real_pause = sp.set_volume, sp.pause
    sp.set_volume = lambda pct: (log.append(("volume", pct)), real_set(pct))
    sp.pause = lambda: (log.append(("pause",)), real_pause())
    sim.eng.cast_started("airplay", "phone")
    assert ("volume", 100) in log and ("pause",) in log
    assert log.index(("pause",)) < log.index(("volume", 100))
    assert sp.paused and sp.volume == 100


@pytest.mark.parametrize("remaining, handed_back", [(1.4, True), (1.5, True), (1.6, False)])
def test_song_end_threshold(sim, remaining, handed_back):
    sim.returning_to("spotify")
    sim.local_song(remaining=remaining); sim.eng.tick()
    assert (sim.eng.current == "spotify") is handed_back
    assert sim.eng.outage.phase == ("fade_back" if handed_back else "returning")


def test_loop_ticks_fast_while_returning(sim):
    sim.offline_on_local(); sim.local_song(remaining=500)
    assert sim.eng.outage.phase == "on_local" and sim.eng.loop_delay() == 1
    sim.net_up(); sim.run(61)
    assert sim.eng.outage.phase == "returning" and sim.eng.fade is None
    assert sim.eng.loop_delay() == 0.1


def test_disabled_return_source_is_not_handed_back(E, sim):
    sim.returning_to("spotify")
    sim.src("spotify").eligible = lambda: (False, "disabled")
    n = len(E.EVENTS)
    sim.local_song(remaining=0.5); sim.eng.tick()
    assert sim.eng.current == "local" and sim.eng.outage.phase == "on_local"
    assert not sim.src("spotify").running and sim.vol("local") == 100
    assert "Spotify failed: disabled" in events(E, n)
    sim.run(5)
    assert sim.eng.current == "pandora" and not sim.src("spotify").running
