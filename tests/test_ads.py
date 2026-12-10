"""Store ads: the interval timer, the trigger and the break, driven through the real Engine.tick()
by the simulation harness (simharness.py)."""
from types import SimpleNamespace

import pytest

from conftest import item
from test_source_hooks import eng as _real_eng  # noqa: F401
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
    sim.run(3); assert sim.eng.ads.phase in ("fading_down", "gap_in", "playing_ad") and sim.vol("pandora") < 100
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
    sim.eng.ads.music_seconds = 1000.0                   # stale time counted before it was switched on
    cmd(sim, "ads_settings", settings={"enabled": True, "timing": "interval"})
    assert sim.eng.ads.music_seconds == 0.0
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
    assert it["plays"] == 8 and it["last_played"] == pytest.approx(sim.clock.t - 0.1) and it["fails"] == 0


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
    sim.run(2)                                           # 2 s of "silent" ad (3 s would fail it)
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
    for _ in range(800):                                 # no break starts for an ad that can't play
        sim.run(0.1)
        assert sim.eng.ads.phase == "idle" and sim.eng.fade is None and sim.vol("pandora") == 100
    assert sim.adp.played == [] and not sim.src("pandora").paused


# =========================================================================== Task 5: interruptions, failures
def in_phase(sim, phase, key="pandora", limit=80, **ads):
    """Play `key`, turn ads on (interval timing) and run until the break reaches `phase`."""
    sim.play(key)
    sim.ads(**{"timing": "interval", **ads})
    run_until(sim, lambda: sim.eng.ads.phase == phase, limit=limit)


def settled(sim):
    """Whatever is current is playing, unpaused, at volume 100, with no fade and no break running."""
    e = sim.eng
    if not (e.playing and e.current and not e.paused and e.fade is None and e.ads.phase == "idle"):
        return False
    s = sim.src(e.current)
    return s.running and not s.paused and s.volume == 100


def abort_skip_in_ad(sim):
    in_phase(sim, "playing_ad"); cmd(sim, "next")


def abort_stop(sim):
    in_phase(sim, "playing_ad"); cmd(sim, "stop"); sim.run(5); cmd(sim, "play")


def abort_pause_resume(sim):
    in_phase(sim, "playing_ad"); cmd(sim, "pause"); sim.run(10); cmd(sim, "resume")


def abort_cast_start_end(sim):
    in_phase(sim, "playing_ad"); sim.eng.cast_started("airplay", "phone"); sim.run(20)
    sim.eng.cast_ended("airplay"); sim.run(10)                    # 10 s grace


def abort_ads_off(sim):
    in_phase(sim, "playing_ad"); sim.eng.config.data["ads_enabled"] = False
    sim.run(5); sim.adp.finish()


def abort_outage_on_local_return(sim):
    sim.offline_on_local(); sim.local_song(remaining=500)
    sim.ads(timing="interval")
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=80)
    sim.net_up(); sim.run(65)                                     # stable: spotify pre-started mid-ad
    assert sim.eng.outage.phase == "returning"
    sim.local_song(remaining=1.0)                                 # local song ends mid-ad
    sim.run(5); sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=30)


def abort_source_dies(sim):
    in_phase(sim, "playing_ad"); sim.src("pandora").running = False
    sim.run(5); sim.adp.finish()                                  # the ad plays out, then failover


def abort_ad_fails(sim):
    in_phase(sim, "playing_ad"); sim.adp.finish("failed")


def abort_skip_in_fade_down(sim):
    in_phase(sim, "fading_down"); sim.run(1); cmd(sim, "next")


ABORTS = {"skip_in_ad": abort_skip_in_ad, "stop": abort_stop, "pause_resume": abort_pause_resume,
          "cast_start_end": abort_cast_start_end, "ads_off": abort_ads_off,
          "outage_on_local_return": abort_outage_on_local_return, "source_dies": abort_source_dies,
          "ad_fails": abort_ad_fails, "skip_in_fade_down": abort_skip_in_fade_down}


@pytest.mark.parametrize("abort", list(ABORTS))
def test_no_path_leaves_source_muted(sim, abort):
    ABORTS[abort](sim)
    run_until(sim, lambda: settled(sim), limit=10)
    sim.run(10)                                                   # and it stays that way
    assert settled(sim) and not sim.adp.alive() and sim.volume_jumps() == 0
    for k, s in sim.sources.items():                              # nothing else left running muted
        if k != sim.eng.current and s.running:
            assert s.paused or s.volume == 100, k


def test_skip_ends_ad_and_fades_back(E, sim):
    in_phase(sim, "playing_ad")
    n = len(E.EVENTS)
    r = cmd(sim, "next")
    assert r["ok"] and not sim.adp.alive() and sim.eng.ads.phase == "gap_out"
    assert "ad skipped — a.mp3" in events(E, n)
    assert not any(m.startswith("ad failed") for m in events(E, n))
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=10)
    p = sim.src("pandora")
    assert not p.paused and p.volume == 100 and p.nexts == 0
    assert sim.eng.config.data["ads_items"]["a.mp3"]["fails"] == 0


def test_double_skip(sim):
    in_phase(sim, "playing_ad")
    cmd(sim, "next")
    run_until(sim, lambda: sim.eng.ads.phase == "fading_up", limit=5)
    sim.run(1)
    assert 0 < sim.vol("pandora") < 100
    r = cmd(sim, "next")
    assert r["ok"] and sim.src("pandora").nexts == 1 and sim.eng.ads.phase == "fading_up"
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=5)
    assert sim.vol("pandora") == 100 and not sim.src("pandora").paused and sim.src("pandora").nexts == 1


def test_skip_in_gap_out_is_a_song_skip(sim):
    in_phase(sim, "playing_ad"); sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "gap_out", limit=5)
    cmd(sim, "next")
    assert sim.src("pandora").nexts == 1 and sim.eng.ads.phase == "gap_out"
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=10)
    assert sim.vol("pandora") == 100 and not sim.src("pandora").paused


def test_skip_in_gap_in_skips_song_and_restores(sim):
    in_phase(sim, "gap_in")
    assert sim.src("pandora").paused
    cmd(sim, "next")
    assert sim.src("pandora").nexts == 1 and sim.eng.ads.music_seconds == 0
    sim.run(5)
    assert sim.adp.played == [] and settled(sim)


def test_stop_mid_ad_then_play_is_audible(sim):
    in_phase(sim, "playing_ad")
    cmd(sim, "stop")
    assert not sim.adp.alive() and sim.eng.ads.phase == "idle"
    sim.run(3)
    assert not sim.src("pandora").running and sim.eng.current is None
    assert sim.vol("pandora") == 100                              # stored volume back up for the next start
    sim.run(30)
    assert sim.adp.played == [("a.mp3", 0)] and sim.eng.ads.phase == "idle"
    cmd(sim, "play"); sim.run(2)
    assert settled(sim)


def test_stop_mid_fade_down_does_not_pause_into_break(sim):
    in_phase(sim, "fading_down")
    cmd(sim, "stop"); sim.run(10)
    assert sim.eng.ads.phase == "idle" and sim.adp.played == [] and sim.eng.current is None


def test_pause_mid_ad_resume_fades_up(sim):
    in_phase(sim, "playing_ad")
    r = cmd(sim, "pause")
    assert r["ok"] and r["state"] == "paused" and not sim.adp.alive() and sim.eng.paused
    assert sim.eng.ads.music_seconds == 0
    sim.run(30)
    assert sim.src("pandora").paused and sim.vol("pandora") == 0 and sim.eng.ads.phase == "restore"
    assert len(sim.adp.played) == 1
    cmd(sim, "resume")
    assert not sim.src("pandora").paused
    t0 = sim.clock.t
    sim.run(1.5)
    assert 0 < sim.vol("pandora") < 100
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=5)
    assert 2.9 <= sim.eng.ads.t - t0 <= 3.2 and sim.src("pandora").resumes == 1
    run_until(sim, lambda: settled(sim), limit=2)


def test_pause_mid_fade_down_then_resume(sim):
    in_phase(sim, "fading_down"); sim.run(1)
    level = sim.vol("pandora")
    assert 0 < level < 100
    cmd(sim, "pause"); sim.run(10)
    assert sim.src("pandora").paused and sim.vol("pandora") == level and sim.adp.played == []
    cmd(sim, "resume")
    run_until(sim, lambda: settled(sim), limit=5)


def test_cast_mid_ad_stops_ad(sim):
    in_phase(sim, "playing_ad")
    sim.eng.cast_started("airplay", "phone")
    assert not sim.adp.alive() and sim.eng.ads.music_seconds == 0
    assert sim.src("pandora").paused and sim.vol("pandora") == 0
    sim.run(60)
    assert sim.src("pandora").paused and len(sim.adp.played) == 1
    sim.eng.cast_ended("airplay")
    run_until(sim, lambda: not sim.src("pandora").paused, limit=15)
    assert sim.vol("pandora") <= 5
    t0 = sim.clock.t
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=5)
    assert 2.5 <= sim.eng.ads.t - t0 <= 3.2 and sim.vol("pandora") == 100


def test_ads_off_mid_break_finishes_ad(sim):
    in_phase(sim, "playing_ad")
    sim.eng.config.data["ads_enabled"] = False
    sim.run(20)
    assert sim.adp.alive() and sim.eng.ads.phase == "playing_ad"
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=10)
    assert sim.vol("pandora") == 100
    sim.run(600)
    assert len(sim.adp.played) == 1 and sim.eng.ads.phase == "idle"


def test_internet_drops_mid_ad(sim):
    in_phase(sim, "playing_ad", key="spotify")
    sp = sim.src("spotify")
    resumes = sp.resumes
    sim.net_down(); sim.run(10)
    assert sim.adp.alive() and sim.eng.ads.phase == "playing_ad"     # the ad is a local file: it plays on
    assert sim.eng.fade is None and sp.paused and sim.vol("local") is None
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.current == "local" and settled(sim), limit=20)
    assert sp.resumes == resumes and not sp.running and sim.max_ad_overlap() == 0


def test_internet_drops_mid_ad_no_local_waits(sim):
    sim.src("local").has_tracks = False
    in_phase(sim, "playing_ad", key="spotify")
    sim.net_down(); sim.run(5); sim.adp.finish()
    sim.run(20)
    assert sim.eng.outage.phase == "waiting" and sim.src("spotify").resumes == 0
    assert sim.eng.ads.phase == "idle"


def test_outage_return_waits_for_break(sim):
    sim.offline_on_local(); sim.local_song(remaining=500)
    sim.ads(timing="interval")
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=80)
    sim.net_up(); sim.run(65)
    assert sim.eng.outage.phase == "returning"
    sim.local_song(remaining=1.0)
    sim.run(10)
    assert sim.eng.current == "local" and sim.eng.outage.phase == "returning" and sim.adp.alive()
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "idle", limit=10)
    run_until(sim, lambda: sim.eng.current == "spotify" and settled(sim), limit=10)
    assert sim.max_ad_overlap() == 0


def test_failed_ad_is_skipped(E, sim):
    in_phase(sim, "playing_ad")
    n = len(E.EVENTS)
    sim.adp.finish("failed"); sim.run(0.1)
    assert sim.eng.ads.phase == "gap_out"
    assert [m for m in events(E, n) if m.startswith("ad failed — a.mp3 (")]
    run_until(sim, lambda: settled(sim), limit=10)
    it = sim.eng.config.data["ads_items"]["a.mp3"]
    assert it["fails"] == 1 and it["plays"] == 0 and it["enabled"]


def test_silent_ad_fails_after_3s(E, sim):
    in_phase(sim, "gap_in")
    sim.deaf = True                                               # the ad makes no sound
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=5)
    t0 = sim.eng.ads.t
    n = len(E.EVENTS)
    run_until(sim, lambda: sim.eng.ads.phase != "playing_ad", limit=10)
    assert 3 < sim.clock.t - t0 <= 4.1 and sim.eng.ads.phase == "gap_out" and not sim.adp.alive()
    assert any(m.startswith("ad failed — a.mp3 (") for m in events(E, n))
    assert sim.eng.config.data["ads_items"]["a.mp3"]["fails"] == 1


def test_audible_ad_does_not_fail(sim):
    in_phase(sim, "playing_ad")
    sim.run(30)
    assert sim.adp.alive() and sim.eng.ads.phase == "playing_ad"


def test_ad_disabled_after_3_failed_breaks(E, sim):
    sim.play("pandora"); sim.ads(timing="interval", items=["a.mp3", "b.mp3"])
    one_break(sim, "failed")                                      # a fails
    one_break(sim, "failed")                                      # a again (in order after the last good one)
    one_break(sim)                                                # a plays: the count starts over
    assert sim.eng.config.data["ads_items"]["a.mp3"]["fails"] == 0
    for _ in range(3):
        one_break(sim, "failed")                                  # b, b, b
    items = sim.eng.config.data["ads_items"]
    assert not items["b.mp3"]["enabled"] and items["b.mp3"]["fails"] == 3 and items["a.mp3"]["enabled"]
    assert "ad disabled after 3 failures — b.mp3" in events(E)
    assert E.Config(E.CONFIG_PATH).data["ads_items"]["b.mp3"]["enabled"] is False
    assert sim.vol("pandora") == 100
    one_break(sim)
    assert sim.adp.played[-1] == ("a.mp3", 0)


def test_missing_ad_file_emits_failed_event(E, sim):
    sim.play("pandora"); sim.ads(timing="interval")
    sim.adp.raise_on_play = RuntimeError("ad file missing: a.mp3")
    run_until(sim, lambda: sim.eng.ads.phase == "gap_out", limit=80)
    assert "ad failed — a.mp3 (ad file missing: a.mp3)" in events(E)
    assert sim.eng.config.data["ads_items"]["a.mp3"]["fails"] == 1


def test_malformed_ad_emits_failed_event(E, sim):
    sim.play("pandora")
    sim.ads(timing="interval", items={"a.mp3": {"enabled": True}})
    run_until(sim, lambda: sim.eng.config.data["ads_items"]["a.mp3"].get("fails") == 1, limit=80)
    assert [m for m in events(E) if m.startswith("ad failed — a.mp3 (")]
    assert sim.eng.ads.music_seconds < 2                 # the empty break restarts the timer
    sim.run(200)                                         # breaks 2 and 3 come due: disabled
    it = sim.eng.config.data["ads_items"]["a.mp3"]
    assert it["fails"] == 3 and it["enabled"] is False
    assert "ad disabled after 3 failures — a.mp3" in events(E)
    n = len(E.EVENTS)
    sim.run(600)
    assert not any(m.startswith("ad ") for m in events(E, n))
    assert sim.eng.fade is None and sim.vol("pandora") == 100 and sim.adp.played == []


def test_malformed_ad_skipped_next_to_good_one(E, sim):
    sim.play("pandora")
    sim.ads(timing="interval", items={"a.mp3": {"enabled": True}, "b.mp3": item(pos=1)})
    one_break(sim)
    assert sim.adp.played == [("b.mp3", 0)]
    assert sim.eng.config.data["ads_items"]["a.mp3"]["fails"] == 1
    assert not any("ads list" in m for m in events(E))


@pytest.mark.parametrize("how", ["skip", "pause", "cast", "stop"])
def test_self_stopped_ad_never_counts_as_failure(E, sim, how):
    in_phase(sim, "playing_ad")
    if how == "skip":
        cmd(sim, "next")
    elif how == "pause":
        cmd(sim, "pause"); sim.run(2); cmd(sim, "resume")
    elif how == "cast":
        sim.eng.cast_started("airplay", "phone"); sim.run(2); sim.eng.cast_ended("airplay"); sim.run(11)
    else:
        cmd(sim, "stop"); sim.run(2); cmd(sim, "play")
    run_until(sim, lambda: settled(sim), limit=10)
    assert sim.eng.config.data["ads_items"]["a.mp3"]["fails"] == 0
    assert not any(m.startswith("ad failed") for m in events(E))


def test_source_restarted_mid_ad_stops_ad(sim):
    in_phase(sim, "playing_ad")
    cmd(sim, "restart_if_current", source="pandora")              # e.g. its settings changed mid-ad
    assert sim.vol("pandora") == 100 and not sim.src("pandora").paused
    sim.run(1)
    assert not sim.adp.alive() and sim.eng.ads.phase == "idle" and settled(sim)


def test_resume_failure_restarts_and_still_fades_up(sim):
    in_phase(sim, "playing_ad")

    def bad_resume(paused_for=0):
        raise RuntimeError("player gone")
    sim.src("pandora").resume = bad_resume
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "fading_up", limit=5)
    assert sim.vol("pandora") == 0
    run_until(sim, lambda: settled(sim), limit=5)


# --------------------------------------------------------------------------- gaps and song-end re-arming
def test_gaps_last_half_a_second(sim):
    in_phase(sim, "gap_in")
    t0 = sim.eng.ads.t
    run_until(sim, lambda: sim.eng.ads.phase != "gap_in", limit=5)
    assert 0.5 <= sim.eng.ads.t - t0 <= 0.61
    sim.adp.finish()
    run_until(sim, lambda: sim.eng.ads.phase == "gap_out", limit=5)
    t0 = sim.eng.ads.t
    run_until(sim, lambda: sim.eng.ads.phase != "gap_out", limit=5)
    assert 0.5 <= sim.eng.ads.t - t0 <= 0.61


def test_song_end_due_rearms_after_pause(sim):
    sim.play("pandora"); p = sim.src("pandora"); p.remaining = 600.0; p.marker = "1|a"
    sim.ads(timing="song_end")
    due(sim); sim.run(100)
    cmd(sim, "pause"); sim.run(300)
    assert sim.eng.ads.due_since is None and sim.eng.ads.marker is None
    p.marker = "2|b"                                              # the song changed while paused
    cmd(sim, "resume"); sim.run(5)
    assert sim.eng.ads.phase == "idle" and sim.eng.ads.marker == "2|b"
    since = sim.eng.ads.due_since
    run_until(sim, lambda: sim.eng.ads.phase != "idle", limit=200)
    assert sim.eng.fade.start - since == pytest.approx(180)


def test_song_end_source_change_while_due_rearms(sim):
    sim.play("pandora"); sim.src("pandora").remaining = 600.0; sim.src("pandora").marker = "1|a"
    sim.src("spotify").remaining = 600.0; sim.src("spotify").marker = "9|z"
    sim.ads(timing="song_end")
    due(sim); sim.run(20)
    sim.eng.switch_to("spotify", "test"); sim.run(5)
    assert sim.eng.ads.phase == "idle" and sim.eng.ads.marker == "9|z"
    assert sim.clock.t - sim.eng.ads.due_since <= 6
    sim.src("spotify").marker = "10|y"
    sim.run(1)
    assert sim.eng.ads.phase == "fading_down"


# --------------------------------------------------------------------------- no cut-in at full volume
def test_radio_net_drop_mid_ad_no_full_volume_jump(sim):
    sim.src("radio").buffer = 30.0
    in_phase(sim, "playing_ad", key="radio")
    assert sim.src("radio").running and not sim.src("radio").paused and sim.vol("radio") == 0
    sim.net_down(); sim.run(5); sim.adp.finish()
    run_until(sim, lambda: sim.eng.current == "local" and settled(sim), limit=30)
    assert sim.volume_jumps() == 0 and not sim.src("radio").running and sim.max_ad_overlap() == 0


def test_pause_net_drop_resume_no_full_volume_jump(sim):
    in_phase(sim, "playing_ad", key="spotify")
    cmd(sim, "pause"); sim.run(5)
    sim.net_down(); sim.run(5)
    cmd(sim, "resume")
    run_until(sim, lambda: sim.eng.current == "local" and settled(sim), limit=30)
    assert sim.volume_jumps() == 0 and not sim.src("spotify").running


def test_restore_offline_with_buffer_no_jump(sim):
    sim.src("pandora").buffer = 60.0
    in_phase(sim, "playing_ad")
    cmd(sim, "pause"); sim.run(5)
    sim.net_down(); sim.run(5)
    cmd(sim, "resume"); sim.run(40)
    assert sim.volume_jumps() == 0
    run_until(sim, lambda: sim.eng.current == "local" and settled(sim), limit=60)
    assert sim.volume_jumps() == 0


# --------------------------------------------------------------------------- engine commands and status
@pytest.fixture
def ads_dir(sim, tmp_path, monkeypatch):
    d = tmp_path / "ads"
    d.mkdir()
    monkeypatch.setattr(sim.E, "ADS_DIR", str(d))
    return d


def order(sim):
    return [n for n, _ in sorted(sim.eng.config.data["ads_items"].items(), key=lambda kv: kv[1]["pos"])]


def test_save_ads_settings_rejects_garbage(sim):
    r = cmd(sim, "ads_settings", settings={"interval_minutes": "abc", "order": "loud", "timing": "interval"})
    d = sim.eng.config.data
    assert r["ok"] and d["ads_interval_minutes"] == 15 and d["ads_order"] == "in_order" and d["ads_timing"] == "interval"


def test_interval_clamped(sim):
    d = sim.eng.config.data
    cmd(sim, "ads_settings", settings={"interval_minutes": 0}); assert d["ads_interval_minutes"] == 1
    cmd(sim, "ads_settings", settings={"interval_minutes": 999}); assert d["ads_interval_minutes"] == 240
    cmd(sim, "ads_settings", settings={"interval_minutes": "30"}); assert d["ads_interval_minutes"] == 30


def test_settings_saved_and_partial(sim, monkeypatch):
    saved = []
    monkeypatch.setattr(sim.eng.config, "save", lambda: saved.append(1))
    cmd(sim, "ads_settings", settings={"order": "shuffle"})
    d = sim.eng.config.data
    assert d["ads_order"] == "shuffle" and d["ads_enabled"] is False and saved


def test_enable_resets_timer_only_on_off_to_on(sim):
    sim.eng.ads.music_seconds = 500.0
    cmd(sim, "ads_settings", settings={"enabled": True}); assert sim.eng.ads.music_seconds == 0.0
    sim.eng.ads.music_seconds = 500.0
    cmd(sim, "ads_settings", settings={"enabled": True, "order": "shuffle"}); assert sim.eng.ads.music_seconds == 500.0
    cmd(sim, "ads_settings", settings={"enabled": False}); assert sim.eng.config.data["ads_enabled"] is False


def test_update_move_up_down(sim):
    sim.ads(on=False, items=["a.mp3", "b.mp3", "c.mp3"])
    cmd(sim, "ads_update", name="c.mp3", move="up"); assert order(sim) == ["a.mp3", "c.mp3", "b.mp3"]
    cmd(sim, "ads_update", name="a.mp3", move="down"); assert order(sim) == ["c.mp3", "a.mp3", "b.mp3"]
    cmd(sim, "ads_update", name="c.mp3", move="up"); assert order(sim) == ["c.mp3", "a.mp3", "b.mp3"]   # edge: no-op
    cmd(sim, "ads_update", name="b.mp3", move="down"); assert order(sim) == ["c.mp3", "a.mp3", "b.mp3"]


def test_update_trim_clamped(sim):
    sim.ads(on=False, items=["a.mp3"])
    cmd(sim, "ads_update", name="a.mp3", trim_db=40); assert sim.eng.config.data["ads_items"]["a.mp3"]["trim_db"] == 6
    cmd(sim, "ads_update", name="a.mp3", trim_db=-40); assert sim.eng.config.data["ads_items"]["a.mp3"]["trim_db"] == -6


def test_update_reenable_resets_fails(sim):
    sim.ads(on=False, items={"a.mp3": item(enabled=False, fails=3)})
    cmd(sim, "ads_update", name="a.mp3", enabled=True)
    it = sim.eng.config.data["ads_items"]["a.mp3"]
    assert it["enabled"] is True and it["fails"] == 0


def test_update_unknown_name(sim):
    assert cmd(sim, "ads_update", name="x.mp3", enabled=False) == {"ok": False, "error": "no such ad"}


def test_rescan_picks_up_new_files(sim, ads_dir):
    sim.ads(on=False, items=["gone.mp3"])
    (ads_dir / "new.mp3").write_bytes(b"x")
    r = cmd(sim, "ads_rescan")
    assert r["ok"] and list(sim.eng.config.data["ads_items"]) == ["new.mp3"]
    assert sim.eng.config.data["ads_items"]["new.mp3"]["enabled"] is True


@pytest.fixture
def real_eng(_real_eng):
    """An Engine with real sources, for status() (the sim's fake sources are too thin for it)."""
    _real_eng.monitor = SimpleNamespace(available=False, level=0, last_sound=None, error=None)
    _real_eng.config.data["ads_items"] = {}      # the shared on-disk config may carry items from earlier tests
    return _real_eng


def test_status_ads_block(real_eng):
    st = real_eng.status()["ads"]
    assert set(st) == {"enabled", "phase", "ad", "next_in", "enabled_count"}
    assert st == {"enabled": False, "phase": "idle", "ad": None, "next_in": None, "enabled_count": 0}


def test_status_next_in_and_count(real_eng):
    real_eng.config.data.update(ads_enabled=True, ads_interval_minutes=1,
                                ads_items={"a.mp3": item(), "b.mp3": item(enabled=False, pos=1)})
    real_eng.ads.music_seconds = 20.0
    st = real_eng.status()["ads"]
    assert st["next_in"] == 40 and st["enabled_count"] == 1 and st["ad"] is None


def test_status_ad_name_during_break(real_eng):
    real_eng.config.data.update(ads_enabled=True, ads_items={"sale.mp3": item()})
    real_eng.ads.phase, real_eng.ads.ad = "playing_ad", "sale.mp3"
    st = real_eng.status()["ads"]
    assert st["phase"] == "playing_ad" and st["ad"] == "sale" and st["next_in"] is None
    real_eng.ads.phase = "restore"
    assert real_eng.status()["ads"]["ad"] is None


def test_rescan_with_missing_folder_keeps_items(sim, tmp_path, monkeypatch):
    sim.ads(on=False, items=["keep.mp3"])
    monkeypatch.setattr(sim.E, "ADS_DIR", str(tmp_path / "not-mounted"))
    before = dict(sim.eng.config.data["ads_items"])
    r = cmd(sim, "ads_rescan")
    assert r["ok"] and sim.eng.config.data["ads_items"] == before


def test_update_accepts_numeric_string_trim(sim):
    sim.ads(on=False, items=["a.mp3"])
    cmd(sim, "ads_update", name="a.mp3", trim_db="3")
    assert sim.eng.config.data["ads_items"]["a.mp3"]["trim_db"] == 3
    cmd(sim, "ads_update", name="a.mp3", trim_db=" -4 ")
    assert sim.eng.config.data["ads_items"]["a.mp3"]["trim_db"] == -4
    cmd(sim, "ads_update", name="a.mp3", trim_db="loud")
    assert sim.eng.config.data["ads_items"]["a.mp3"]["trim_db"] == -4


# =========================================================================== final review fixes
# --- 1. Radio Skip / Previous during a break never cuts the music in at full volume
def radio_in(sim, phase, pause=False):
    """Radio playing; run until the break reaches `phase` (fading phases: 1 s in). pause: then press
    Pause and run on, so the break is left paused in `restore`."""
    in_phase(sim, phase, key="radio")
    if phase in ("fading_down", "fading_up"):
        sim.run(1)
        assert 0 < sim.vol("radio") < 100
    if pause:
        cmd(sim, "pause"); sim.run(3)
        assert sim.eng.ads.phase == "restore" and sim.eng.paused


def to_phase(sim, phase):
    if phase in ("gap_out", "fading_up"):
        in_phase(sim, "playing_ad", key="radio"); sim.adp.finish()
        run_until(sim, lambda: sim.eng.ads.phase == phase, limit=5)
        if phase == "fading_up":
            sim.run(1)
            assert 0 < sim.vol("radio") < 100
    else:
        radio_in(sim, phase)


@pytest.mark.parametrize("action", ["next", "prev"])
@pytest.mark.parametrize("phase", ["fading_down", "gap_in", "gap_out", "fading_up"])
def test_radio_step_mid_break_no_full_volume(sim, phase, action):
    to_phase(sim, phase)
    r = cmd(sim, action)
    assert r["ok"] and sim.src("radio").launches                   # the station changed
    run_until(sim, lambda: settled(sim), limit=10)
    assert sim.volume_jumps() == 0 and sim.max_ad_overlap() == 0


@pytest.mark.parametrize("action", ["next", "prev"])
def test_radio_step_while_paused_in_restore_no_full_volume(sim, action):
    radio_in(sim, "playing_ad", pause=True)
    r = cmd(sim, action)
    assert r["ok"] and sim.src("radio").launches
    run_until(sim, lambda: settled(sim), limit=10)
    assert sim.volume_jumps() == 0


def test_radio_prev_during_ad_ends_the_ad(E, sim):
    radio_in(sim, "playing_ad")
    n = len(E.EVENTS)
    r = cmd(sim, "prev")
    assert r["ok"] and not sim.adp.alive() and sim.eng.ads.phase == "gap_out"
    assert "ad skipped — a.mp3" in events(E, n)
    assert sim.src("radio").launches == []                        # the station stays
    run_until(sim, lambda: settled(sim), limit=10)
    assert sim.volume_jumps() == 0 and sim.max_ad_overlap() == 0


def test_radio_step_keeps_current_volume(E, sim):
    sim.play("radio")
    sim.src("radio").volume = 37
    E.RadioSource.step(sim.src("radio"), 1)
    assert sim.src("radio").launches == [37]


def test_radio_step_unknown_volume_launches_at_100(E, sim):
    sim.play("radio")
    sim.src("radio").mpv_prop = lambda name: None
    E.RadioSource.step(sim.src("radio"), 1)
    assert sim.src("radio").launches == [100]


# --- 2. Turning the outage layer off mid-fade-down leaves the ads fade alone
def test_outage_off_during_ads_fade_down_keeps_fading(sim):
    sim.offline_on_local(); sim.local_song(remaining=500)
    sim.ads(timing="interval")
    run_until(sim, lambda: sim.eng.ads.phase == "fading_down", limit=80)
    sim.run(1)
    levels = [sim.vol("local")]
    sim.eng.config.data["outage_enabled"] = False
    while sim.eng.ads.phase == "fading_down":
        sim.run(0.1)
        levels.append(sim.vol("local"))
    assert levels == sorted(levels, reverse=True) and levels[-1] == 0
    assert sim.eng.ads.phase == "gap_in" and sim.eng.outage.phase == "none"
    one_break(sim)
    assert settled(sim) and sim.eng.current == "local" and sim.volume_jumps() == 0


# --- 3. No outage hand-back while a paused break is waiting to fade back up
def test_pause_mid_ad_while_returning_no_jump(sim):
    sim.offline_on_local(); sim.local_song(remaining=500)
    sim.eng.config.data["outage_return_max_wait"] = 30
    sim.ads(timing="interval")
    run_until(sim, lambda: sim.eng.ads.phase == "playing_ad", limit=80)
    sim.net_up(); sim.run(65)                                     # spotify pre-started mid-ad
    assert sim.eng.outage.phase == "returning"
    sim.run(35)                                                   # the max wait runs out mid-ad
    assert sim.eng.outage.phase == "returning" and sim.adp.alive()
    cmd(sim, "pause"); sim.run(3)
    cmd(sim, "resume")
    run_until(sim, lambda: sim.eng.current == "spotify" and settled(sim) and sim.eng.outage.phase == "none",
              limit=30)
    assert sim.volume_jumps() == 0


# --- 4. Source dies during an ad: the ad plays out, then normal failover
def test_source_dies_mid_ad_ad_finishes_then_failover(E, sim):
    in_phase(sim, "playing_ad")
    sim.src("pandora").running = False
    sim.run(5)
    assert sim.adp.alive() and sim.eng.ads.phase == "playing_ad" and sim.eng.current == "pandora"
    assert not any("Pandora failed" in m for m in events(E))
    sim.adp.finish(); sim.run(0.2)
    assert sim.eng.ads.phase == "idle" and sim.eng.ads.music_seconds < 2
    assert any("Pandora failed" in m for m in events(E))
    run_until(sim, lambda: settled(sim), limit=5)
    assert sim.eng.current != "pandora"
    it = sim.eng.config.data["ads_items"]["a.mp3"]
    assert it["plays"] == 1 and it["fails"] == 0


@pytest.mark.parametrize("phase", ["fading_down", "gap_in"])
def test_source_dies_outside_ad_ends_break_at_once(E, sim, phase):
    in_phase(sim, phase)
    sim.src("pandora").running = False
    sim.run(0.2)
    assert sim.eng.ads.phase == "idle" and not sim.adp.alive() and sim.adp.played == []
    assert any("Pandora failed" in m for m in events(E))


# --- 5. Ad watchdog
def test_ad_watchdog_duration_plus_10(E, sim):
    sim.adp.dur = 30.0
    in_phase(sim, "playing_ad")
    t0, n = sim.eng.ads.t, len(E.EVENTS)
    run_until(sim, lambda: sim.eng.ads.phase != "playing_ad", limit=60)
    assert 40 <= sim.clock.t - t0 <= 41.5 and sim.eng.ads.phase == "gap_out" and not sim.adp.alive()
    assert "ad failed — a.mp3 (timed out)" in events(E, n)
    assert sim.eng.config.data["ads_items"]["a.mp3"]["fails"] == 1
    run_until(sim, lambda: settled(sim), limit=10)


def test_ad_watchdog_unknown_duration_600s(E, sim):
    in_phase(sim, "playing_ad")
    t0 = sim.eng.ads.t
    run_until(sim, lambda: sim.eng.ads.phase != "playing_ad", limit=700)
    assert 600 <= sim.clock.t - t0 <= 601.5
    assert "ad failed — a.mp3 (timed out)" in events(E)


def test_ad_watchdog_leaves_a_normal_ad_alone(sim):
    sim.adp.dur = 30.0
    in_phase(sim, "playing_ad")
    sim.run(35)
    assert sim.adp.alive() and sim.eng.ads.phase == "playing_ad"
    sim.adp.finish()
    run_until(sim, lambda: settled(sim), limit=10)
    assert sim.eng.config.data["ads_items"]["a.mp3"]["plays"] == 1


# --- 6. No stale song-end wait after ads are switched off and on again
def song_end_due(sim):
    sim.play("pandora"); p = sim.src("pandora"); p.remaining = 600.0; p.marker = "1|a"
    sim.ads(timing="song_end")
    due(sim); sim.run(100)
    assert sim.eng.ads.due_since is not None and sim.eng.ads.phase == "idle"


def test_ads_off_clears_song_end_wait(sim):
    song_end_due(sim)
    sim.eng.config.data["ads_enabled"] = False
    sim.run(1)
    a = sim.eng.ads
    assert a.due_since is None and a.marker is None and a.due_src is None


def test_ads_settings_reenable_waits_for_song_end_again(sim):
    song_end_due(sim)
    cmd(sim, "ads_settings", settings={"enabled": False})
    sim.eng.ads.music_seconds = 0.0
    cmd(sim, "ads_settings", settings={"enabled": True})
    a = sim.eng.ads
    assert a.due_since is None and a.marker is None and a.due_src is None
    due(sim); sim.run(30)
    assert sim.eng.ads.phase == "idle"                           # still waiting for the song to end


def test_ads_settings_reenable_after_stale_due(sim):
    song_end_due(sim)
    sim.eng.config.data["ads_enabled"] = False                    # turned off without a tick in between
    cmd(sim, "ads_settings", settings={"enabled": True})
    due(sim); sim.run(30)
    assert sim.eng.ads.phase == "idle"


# --- 7. ads_loudness_lufs is clamped
@pytest.mark.parametrize("v, want", [(-14, -14), (-14.5, -14.5), (-100, -40), (0, -5), ("loud", -16),
                                     (None, -16), (True, -16)])
def test_ads_cfg_loudness_clamped(sim, v, want):
    sim.eng.config.data["ads_loudness_lufs"] = v
    assert sim.eng.ads_cfg()["loudness"] == want


# --- 9. "Next ad in" only while music is really counting
def next_in_eng(E, real_eng):
    real_eng.config.data.update(ads_enabled=True, ads_interval_minutes=1, ads_items={"a.mp3": item()})
    real_eng.ads.music_seconds = 20.0
    real_eng.playing, real_eng.paused, real_eng.cast = True, False, E.CastState()
    return real_eng


def test_status_next_in_while_playing(E, real_eng):
    assert next_in_eng(E, real_eng).status()["ads"]["next_in"] == 40


@pytest.mark.parametrize("how", ["stopped", "paused", "casting", "ads_off", "restore"])
def test_status_next_in_hidden(E, real_eng, how):
    e = next_in_eng(E, real_eng)
    if how == "stopped":
        e.playing = False
    elif how == "paused":
        e.paused = True
    elif how == "casting":
        e.cast = E.CastState(True, "airplay", "phone", 0.0)
    elif how == "ads_off":
        e.config.data["ads_enabled"] = False
    else:
        e.ads.phase = "restore"
    assert e.status()["ads"]["next_in"] is None


# --- 10. shutdown stops the ad player
def test_shutdown_stops_ad_player(E):
    import inspect
    src = inspect.getsource(E.Engine.run)
    body = src[src.index("def shutdown"):src.index("sys.exit(0)")]
    assert "self.ad_player.stop()" in body
