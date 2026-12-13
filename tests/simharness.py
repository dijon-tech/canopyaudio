"""Simulation harness: the real Engine.tick() driven by a fake clock, fake sources, a fake NetWatch, a
fake audio monitor and a fake ad player. Shared by test_outage.py and test_ads.py (import the names,
fixtures included, into the test module)."""
import pytest

from conftest import item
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
        self.nexts = 0                   # next() calls (song skips)
        self.resumes = 0                 # resume() calls
        self.jumps = 0                   # set_volume steps from <=5 to >=50 while running unpaused
        self.remaining = None            # song_remaining(): seconds left in the song (None = unknown)
        self.marker = None               # track_marker(): changes when the song changes (None = unknown)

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
        if self.running and not self.paused and self.volume is not None and self.volume <= 5 and pct >= 50:
            self.jumps += 1              # an audible source cut in near full volume in one step
        self.volume = pct

    def buffer_seconds(self):
        return self.buffer

    def song_remaining(self):
        return self.remaining

    def track_marker(self):
        return self.marker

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
        self.resumes += 1
        self.paused = False

    def next(self):
        self.nexts += 1
        return "skipped"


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

    def track_pos(self):
        return self.pos

    def track_marker(self):
        return f"{self.pos}|{self.marker}"


class FakeRadio(FakeSource):
    """Radio whose next()/prev() run the real RadioSource.step: the player restarts on a new station at
    the volume step passes to _launch (100 by default). A restart louder than the player was is a jump."""

    def __init__(self, E, key, net):
        super().__init__(E, key, net)
        self.E = E
        self.cfg = {"playlists": [{"name": f"st{i}", "ref": f"http://st{i}"} for i in range(3)], "active": 0}
        self.station = None
        self.proc = None
        self.launches = []               # the volume of each station change

    def start(self, volume=100, paused=False):
        super().start(volume, paused)
        self.station = self.cfg["playlists"][0]

    @staticmethod
    def probe(url, timeout=8):
        return True, "ok"

    def mpv_prop(self, name):
        return self.volume if name == "volume" and self.running else None

    def _launch(self, st, volume=100, paused=False):
        if self.running and not self.paused and volume > (self.volume or 0) + 10:
            self.jumps += 1              # the new station cut in louder than the old one was playing
        self.launches.append(volume)
        self.station, self.running, self.volume, self.paused = st, True, volume, paused

    def next(self):
        self.nexts += 1
        return self.E.RadioSource.step(self, 1)

    def prev(self):
        return self.E.RadioSource.step(self, -1)


class FakeAdPlayer:
    """Stands in for AdPlayer: records play(name, trim_db); the test ends the ad with finish()."""

    def __init__(self):
        self.played = []
        self.running = False
        self.res = None
        self.stops = 0
        self.raise_on_play = None        # set to an exception to make play() fail
        self.dur = None                  # duration(): the ad's length in seconds (None = unknown)

    def play(self, name, trim_db):
        if self.raise_on_play is not None:
            raise self.raise_on_play
        self.played.append((name, trim_db))
        self.running, self.res = True, None

    def finish(self, result="done"):
        self.running, self.res = False, result

    def stop(self):
        self.stops += 1
        if self.running:                 # like mpv killed by a signal
            self.running, self.res = False, "failed"

    def alive(self):
        return self.running

    def duration(self):
        return self.dur if self.running else None

    def result(self):
        if self.running:
            return None
        return self.res or "failed"


class Sim:
    def __init__(self, E, eng, clock):
        self.E, self.eng, self.clock = E, eng, clock
        self.net = FakeNet()
        kinds = {"local": FakeLocal, "radio": FakeRadio}
        self.sources = {k: kinds.get(k, FakeSource)(E, k, self.net) for k in STREAMS + ["local"]}
        eng.sources = self.sources
        self.sources["local"].enabled = lambda: eng.config.src("local").get("enabled", True)
        eng.net = self.net
        eng.monitor = FakeMon(clock.t)
        eng.config.data = E.deepcopy(E.DEFAULT_CONFIG)
        eng.config.data["priority"] = [k for k in eng.config.data["priority"] if k in self.sources]
        eng.playing = True
        eng.volume_applied = True
        eng.last_promote = clock.t
        eng.update_art = lambda src, np, sync=False: None
        self.adp = eng.ad_player = FakeAdPlayer()
        self.deaf = False                # True: the audio monitor hears nothing at all
        self.silent_run = 0.0
        self.longest_silence = 0.0
        self.overlap_run = 0.0
        self.longest_overlap = 0.0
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

    def ads(self, on=True, interval=1, order="in_order", timing="song_end", items=("a.mp3",)):
        """Ads settings. items: names (all enabled, in this order) or a full {name: item} dict.
        Turning ads on restarts the interval timer, like the ads_settings command."""
        d = self.eng.config.data
        if on and not d["ads_enabled"]:
            self.eng.ads.music_seconds = 0.0
        if not isinstance(items, dict):
            items = {n: item(pos=i) for i, n in enumerate(items)}
        d.update(ads_enabled=on, ads_interval_minutes=interval, ads_order=order, ads_timing=timing,
                 ads_items=items)

    def music_audible(self):
        return any(s.sounding() and (s.volume or 0) > 0 for s in self.sources.values())

    def max_ad_overlap(self):
        """Longest time the ad played while a music source was audible (volume above 0)."""
        return self.longest_overlap

    def start_attempts(self, keys):
        return sum(self.sources[k].starts for k in keys)

    def prechecks(self, keys):
        return sum(self.sources[k].prechecks for k in keys)

    def audible(self):
        return self.music_audible() or self.adp.alive()

    def run(self, seconds):
        end = self.clock.t + seconds - 1e-6
        while self.clock.t < end:
            self.eng.tick()
            dt = self.eng.loop_delay()
            heard = self.audible() and not self.deaf
            overlap = self.adp.alive() and self.music_audible()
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
            if overlap:
                self.overlap_run += dt
                self.longest_overlap = max(self.longest_overlap, self.overlap_run)
            else:
                self.overlap_run = 0.0

    def volume_jumps(self):
        return sum(s.jumps for s in self.sources.values())

    def max_silence(self):
        return self.longest_silence


@pytest.fixture
def sim(E, eng, clock, monkeypatch):
    monkeypatch.setattr(E.time, "time", clock)
    monkeypatch.setattr(E.time, "sleep", lambda *_: None)
    E.EVENTS.clear()            # a bounded deque: events(E, n) indexes would shift once it is full
    return Sim(E, eng, clock)


def events(E, since=0):
    return [e["msg"] for e in list(E.EVENTS)[since:]]


def cmd(sim, action, **kw):
    return sim.eng._handle(dict(action=action, **kw))
