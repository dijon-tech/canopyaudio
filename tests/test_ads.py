"""Store ads: the interval timer, the trigger and the break, driven through the real Engine.tick()
by the simulation harness (simharness.py)."""
import pytest

from conftest import item
from simharness import cmd, eng, events, sim  # noqa: F401  (eng/sim are fixtures)


def run_until(sim, pred, limit=600):
    """Run the loop until pred() holds; returns the seconds it took. Fails after `limit` seconds."""
    t0 = sim.clock.t
    while not pred():
        assert sim.clock.t - t0 < limit, f"timed out waiting (phase {sim.eng.ads.phase})"
        sim.run(0.1)
    return sim.clock.t - t0


def due(sim):
    """Run until the break is due (the timer reached the interval)."""
    run_until(sim, sim.eng.ads_due, limit=4000)


def one_break(sim, result="done"):
    """Run until the ad plays, finish it, run until the break is over."""
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad")
    sim.adp.finish(result)
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)


# --------------------------------------------------------------------------- the break
def test_break_on_exact_interval(sim):
    sim.play("pandora"); sim.ads(on=True, interval=1, timing="interval", items=["a.mp3"])
    sim.run(59); assert sim.eng.ads.phase == "idle"
    sim.run(3); assert sim.eng.ads.phase in ("fading_down", "gap_in") and sim.vol("pandora") < 100
    sim.run(3); assert sim.adp.played == [("a.mp3", 0)] and sim.src("pandora").paused
    sim.adp.finish(); sim.run(5)
    assert sim.eng.ads.phase == "idle" and not sim.src("pandora").paused and sim.vol("pandora") == 100
    assert sim.max_ad_overlap() == 0


def test_break_fades_down_then_up_over_configured_seconds(sim):
    sim.play("pandora"); sim.ads(timing="interval")
    run_until(sim, lambda: sim.eng.ads.phase == "fading_down", limit=70)
    t0 = sim.eng.ads.t                                   # t: when the phase began
    run_until(sim, lambda: sim.eng.ads.phase != "fading_down", limit=10)
    assert sim.eng.ads.phase == "gap_in" and 2.0 <= sim.eng.ads.t - t0 <= 2.1 and sim.vol("pandora") == 0
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=5)
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "fading_up", limit=5)
    assert sim.vol("pandora") == 0 and not sim.src("pandora").paused
    t0 = sim.eng.ads.t
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=10)
    assert 3.0 <= sim.eng.ads.t - t0 <= 3.1 and sim.vol("pandora") == 100


def test_break_logs_event(E, sim):
    sim.play("pandora"); sim.ads(timing="interval", items=["sale.mp3"])
    n = len(E.EVENTS)
    one_break(sim)
    assert "ad break — sale.mp3" in events(E, n)


# --------------------------------------------------------------------------- the interval timer
def test_interval_counts_music_only(sim):
    sim.play("pandora"); sim.ads(timing="interval")
    sim.run(40)
    assert 39 <= sim.eng.ads.music_seconds <= 41
    cmd(sim, "stop"); sim.run(600)                 # stopped: no music
    cmd(sim, "play"); sim.run(1)                   # the loop picks and starts a source
    assert sim.eng.current and sim.eng.ads.phase == "idle"
    cmd(sim, "pause"); sim.run(600)                # paused: no music
    assert sim.eng.ads.phase == "idle" and sim.eng.ads.music_seconds < 45
    cmd(sim, "resume")
    m = sim.eng.ads.music_seconds
    t = run_until(sim, lambda: sim.eng.ads.phase != "idle", limit=60)
    assert 60 - m - 1 <= t <= 60 - m + 1           # due only after the rest of the minute of music
    assert 40 <= m + t <= 62


def test_interval_counts_nothing_while_nothing_plays(sim):
    sim.ads(timing="interval")
    sim.eng.playing = False
    sim.run(300)
    assert sim.eng.ads.music_seconds == 0 and sim.adp.played == []


def test_long_tick_gap_counts_at_most_two_seconds(sim):
    sim.play("pandora"); sim.ads(timing="interval")
    sim.run(1)
    m = sim.eng.ads.music_seconds
    sim.clock.advance(50)                          # the loop stalled
    sim.eng.tick()
    assert sim.eng.ads.music_seconds == pytest.approx(m + 2)


def test_turning_on_does_not_play_at_once(sim):
    sim.play("pandora"); sim.ads(on=False, timing="interval")
    sim.run(1800)
    assert sim.adp.played == [] and sim.eng.ads.phase == "idle"
    sim.ads(on=True, timing="interval")
    sim.run(59)
    assert sim.eng.ads.phase == "idle" and sim.vol("pandora") == 100
    sim.run(2)
    assert sim.eng.ads.phase == "fading_down"


def test_timer_restarts_after_break(sim):
    sim.play("pandora"); sim.ads(timing="interval")
    one_break(sim)
    assert sim.eng.ads.music_seconds == 0
    sim.run(58)
    assert sim.eng.ads.phase == "idle"
    sim.run(3)
    assert sim.eng.ads.phase == "fading_down" and len(sim.adp.played) == 1


# --------------------------------------------------------------------------- at the end of a song
def test_song_end_waits_for_end_of_song(sim):
    sim.play("pandora"); sim.src("pandora").remaining = 40.0
    sim.ads(timing="song_end")
    due(sim); sim.run(30)
    assert sim.eng.ads.phase == "idle" and sim.vol("pandora") == 100
    sim.src("pandora").remaining = 1.0
    sim.run(1)
    assert sim.eng.ads.phase == "fading_down"


def test_song_end_at_exactly_1_5_s(sim):
    sim.play("pandora"); sim.src("pandora").remaining = 1.6
    sim.ads(timing="song_end")
    due(sim); sim.run(5)
    assert sim.eng.ads.phase == "idle"
    sim.src("pandora").remaining = 1.5
    sim.run(1)
    assert sim.eng.ads.phase == "fading_down"


def test_song_end_on_track_change(sim):
    sim.play("pandora"); sim.src("pandora").marker = "3|Song A"; sim.src("pandora").remaining = 200.0
    sim.ads(timing="song_end")
    due(sim); sim.run(20)
    assert sim.eng.ads.phase == "idle"
    sim.src("pandora").marker = "4|Song B"
    sim.run(1)
    assert sim.eng.ads.phase == "fading_down"


def test_song_end_track_change_before_due_does_not_count(sim):
    sim.play("pandora"); sim.src("pandora").marker = "1|x"; sim.src("pandora").remaining = 200.0
    sim.ads(timing="song_end")
    sim.run(30); sim.src("pandora").marker = "2|y"          # changes while not yet due
    due(sim); sim.run(20)
    assert sim.eng.ads.phase == "idle"


def test_song_end_cap_180s(sim):
    sim.play("pandora"); sim.src("pandora").remaining = 600.0
    sim.ads(timing="song_end")
    due(sim)
    assert sim.eng.ads.due_since == sim.clock.t - 1      # set on the tick that made it due
    since = sim.eng.ads.due_since
    sim.run(since + 180 - sim.clock.t)                   # ticks up to due_since + 179
    assert sim.eng.ads.phase == "idle"
    sim.run(1)
    assert sim.eng.ads.phase == "fading_down"
    assert sim.eng.fade.start - since == pytest.approx(180)


def test_song_end_unknown_remaining_uses_cap(sim):
    sim.play("spotify")                                  # remaining None, marker None: unknown
    sim.ads(timing="song_end")
    due(sim)
    since = sim.eng.ads.due_since
    run_until(sim, lambda: sim.eng.ads.phase != "idle", limit=200)
    assert sim.eng.fade.start - since == pytest.approx(180)


def test_radio_marker_or_cap(sim):
    sim.play("radio")                                    # no ICY title: marker None
    sim.ads(timing="song_end")
    due(sim)
    since = sim.eng.ads.due_since
    run_until(sim, lambda: sim.eng.ads.phase != "idle", limit=200)
    assert sim.eng.fade.start - since == pytest.approx(180)
    one_break(sim)
    sim.src("radio").marker = "Artist - Song"           # the station sends titles
    due(sim); sim.run(30)
    assert sim.eng.ads.phase == "idle"
    sim.src("radio").marker = "Other - Tune"
    sim.run(1)
    assert sim.eng.ads.phase == "fading_down"


# --------------------------------------------------------------------------- radio
def test_radio_stays_running_muted(sim):
    sim.play("radio"); sim.ads(timing="interval")
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=80)
    r = sim.src("radio")
    assert r.running and not r.paused and sim.vol("radio") == 0
    sim.run(20)
    assert r.running and not r.paused and sim.vol("radio") == 0
    sim.adp.finish(); run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)
    assert r.running and not r.paused and sim.vol("radio") == 100
    assert sim.max_ad_overlap() == 0


def test_pause_failure_treated_as_radio(sim):
    sim.play("ytmusic"); sim.ads(timing="interval")

    def no_pause():
        raise RuntimeError("can't pause")
    sim.src("ytmusic").pause = no_pause
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=80)
    assert sim.src("ytmusic").running and sim.vol("ytmusic") == 0 and not sim.eng.ads.src_paused
    sim.adp.finish(); run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)
    assert sim.vol("ytmusic") == 100 and sim.max_ad_overlap() == 0


# --------------------------------------------------------------------------- which ad
def test_in_order_across_breaks(sim):
    sim.play("pandora"); sim.ads(timing="interval", items=["a.mp3", "b.mp3", "c.mp3"])
    for _ in range(4):
        one_break(sim)
    assert [n for n, _ in sim.adp.played] == ["a.mp3", "b.mp3", "c.mp3", "a.mp3"]
    assert sim.eng.ads.last_ad == "a.mp3"


def test_trim_passed_to_player(sim):
    sim.play("pandora"); sim.ads(timing="interval", items={"a.mp3": item(pos=0, trim_db=-4)})
    one_break(sim)
    assert sim.adp.played == [("a.mp3", -4)]


def test_play_count_and_last_played(sim):
    sim.play("pandora"); sim.ads(timing="interval", items={"a.mp3": item(pos=0, plays=7, fails=2)})
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=80)
    assert sim.eng.config.data["ads_items"]["a.mp3"]["plays"] == 7      # counted when it finishes
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "gap_out", limit=5)
    it = sim.eng.config.data["ads_items"]["a.mp3"]
    assert it["plays"] == 8 and it["last_played"] == sim.clock.t - 1 and it["fails"] == 0


def test_play_count_saved_to_config_file(E, sim):
    sim.play("pandora"); sim.ads(timing="interval")
    one_break(sim)
    assert E.Config(E.CONFIG_PATH).data["ads_items"]["a.mp3"]["plays"] == 1


def test_due_with_no_enabled_ads_never_fades(sim):
    sim.play("pandora")
    sim.ads(timing="interval", items={"a.mp3": item(pos=0, enabled=False), "b.mp3": item(pos=1, enabled=False)})
    sim.run(200)
    assert sim.eng.ads_due() and sim.eng.ads.phase == "idle" and sim.eng.fade is None
    assert sim.vol("pandora") == 100 and not sim.src("pandora").paused and sim.adp.played == []
    assert sim.eng.ads.music_seconds >= 190            # the timer keeps counting
    sim.eng.config.data["ads_items"]["b.mp3"]["enabled"] = True
    sim.run(1)
    assert sim.eng.ads.phase == "fading_down"
    one_break(sim)
    assert sim.adp.played == [("b.mp3", 0)]


def test_no_ads_at_all_never_fades(sim):
    sim.play("pandora"); sim.ads(timing="interval", items=[])
    sim.run(200)
    assert sim.eng.ads.phase == "idle" and sim.eng.fade is None and sim.vol("pandora") == 100


def test_ad_deleted_while_playing(sim):
    sim.play("pandora"); sim.ads(timing="interval", items=["a.mp3", "b.mp3"])
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=80)
    del sim.eng.config.data["ads_items"]["a.mp3"]       # deleted from the Ads page mid-ad
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)
    assert sim.vol("pandora") == 100 and not sim.src("pandora").paused
    assert "a.mp3" not in sim.eng.config.data["ads_items"]
    assert sim.eng.config.data["ads_items"]["b.mp3"]["plays"] == 0
    one_break(sim)                                       # the next break still works
    assert [n for n, _ in sim.adp.played] == ["a.mp3", "b.mp3"]


def test_ad_play_error_skips_to_music(sim):
    sim.play("pandora"); sim.ads(timing="interval")
    sim.adp.raise_on_play = RuntimeError("ad file missing: a.mp3")
    run_until(sim, lambda: sim.eng.ads.phase == "gap_out", limit=80)
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)
    assert sim.vol("pandora") == 100 and not sim.src("pandora").paused
    assert sim.eng.config.data["ads_items"]["a.mp3"]["plays"] == 0


# --------------------------------------------------------------------------- with the other layers
def test_no_break_while_outage_riding(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 400.0
    sim.ads(timing="interval")
    sim.net_down()
    sim.run(120)
    assert sim.eng.outage.phase == "riding" and sim.eng.ads_due()
    assert sim.eng.ads.phase == "idle" and sim.adp.played == [] and sim.vol("pandora") == 100


def test_break_happens_on_local_during_outage(sim):
    sim.ads(timing="interval")
    sim.offline_on_local()
    assert sim.eng.outage.phase == "on_local"
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=80)
    assert sim.src("local").paused and sim.vol("local") == 0
    sim.adp.finish(); run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)
    assert sim.eng.current == "local" and sim.vol("local") == 100 and not sim.src("local").paused
    assert sim.eng.outage.phase == "on_local" and sim.max_ad_overlap() == 0


def test_no_silence_failover_during_and_after_break(sim):
    sim.play("pandora"); sim.ads(timing="interval")
    sim.eng.config.data["silence_timeout"] = 5
    sim.run(50)                                          # past startup_grace and halfway to due
    run_until(sim, lambda: sim.eng.ads.phase == "fading_down", limit=30)
    sim.deaf = True                                      # the monitor hears nothing from here on
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=10)
    sim.run(10)                                          # 10 s of "silent" ad
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)
    assert sim.eng.current == "pandora" and sim.src("pandora").running
    sim.run(4)
    assert sim.eng.current == "pandora" and sim.src("pandora").running
    sim.run(2)
    assert not sim.src("pandora").running and sim.eng.current != "pandora"   # normal failover


def test_promotion_waits_for_break(sim):
    sim.play("pandora")                                  # spotify is higher priority
    sim.ads(timing="interval")
    sim.eng.config.data["retry_minutes"] = 1
    sim.eng.last_promote = sim.clock.t + 10              # promotion due ~70 s from now, mid-break
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=80)
    before = sim.prechecks(["spotify"])
    sim.run(30)
    assert sim.prechecks(["spotify"]) == before and sim.eng.current == "pandora"
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)
    sim.run(1)
    assert sim.prechecks(["spotify"]) == before + 1 and sim.eng.current == "spotify"


def test_ads_tick_owns_the_tick_during_break(E, sim):
    assert E.BREAK_PHASES == {"fading_down", "gap_in", "playing_ad", "gap_out", "fading_up"}
    sim.play("pandora"); sim.ads(timing="interval")
    run_until(sim, lambda: sim.eng.ads.phase == "fading_down", limit=80)
    for phase in ("fading_down", "gap_in", "playing_ad", "gap_out", "fading_up"):
        run_until(sim, lambda: sim.eng.ads.phase == phase, limit=10)
        assert sim.eng.ads_tick(sim.clock.t) is True
        if phase == "playing_ad":
            sim.adp.finish()


# --------------------------------------------------------------------------- hand-edited settings
def test_garbage_settings_do_not_crash_tick(sim):
    sim.play("pandora")
    sim.ads(timing="interval")
    sim.eng.config.data.update(ads_interval_minutes="abc", ads_fade_down_seconds="x", ads_gap_seconds=None,
                               ads_timing="loud", ads_order=7)
    sim.run(120)                                         # "abc" -> the 15 min default: not due yet
    assert sim.eng.ads.phase == "idle" and 115 <= sim.eng.ads.music_seconds <= 125
    sim.eng.config.data["ads_items"] = "junk"
    sim.eng.ads.music_seconds = 10_000
    sim.run(10)
    assert sim.eng.ads.phase == "idle" and sim.vol("pandora") == 100


def test_malformed_item_skips_the_break(sim):
    sim.play("pandora")
    sim.ads(timing="interval", items={"a.mp3": {"enabled": True}})     # no pos / trim_db
    run_until(sim, lambda: sim.eng.ads.phase == "gap_out", limit=80)
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)
    assert sim.adp.played == [] and sim.vol("pandora") == 100 and not sim.src("pandora").paused
