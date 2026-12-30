"""Media Server in the engine loop (simulation harness): a server on the LAN keeps playing through an
internet outage; one reached over the internet fades to offline music like the streaming services;
an ad break pauses and resumes it like other mpv sources."""
import pytest

from test_source_hooks import eng as _real_eng  # noqa: F401
from simharness import FakeSource, eng, sim  # noqa: F401  (eng/sim are fixtures)


def add_media_server(sim, lan):
    src = FakeSource(sim.E, "mediaserver", sim.net)
    src.needs_internet = not lan
    sim.sources["mediaserver"] = src
    sim.eng.config.data["priority"] = ["mediaserver"] + [k for k in sim.eng.config.data["priority"]
                                                           if k != "mediaserver"]
    return src


def test_lan_server_plays_through_an_outage(sim):
    ms = add_media_server(sim, lan=True)
    sim.play("mediaserver")
    sim.net_down(); sim.run(120)
    assert sim.eng.current == "mediaserver" and ms.running and not ms.paused
    assert sim.eng.outage.phase == "none" and sim.vol("mediaserver") == 100
    assert sim.src("local").starts == 0


def test_internet_server_fades_to_local(sim):
    ms = add_media_server(sim, lan=False)
    ms.buffer = 3.0
    sim.play("mediaserver")
    sim.net_down(); sim.run(30)
    assert sim.eng.current == "local" and sim.eng.outage.phase in ("on_local", "fading")
    assert sim.volume_jumps() == 0


def test_ad_break_pauses_and_resumes(sim):
    ms = add_media_server(sim, lan=True)
    sim.play("mediaserver"); sim.ads(on=True, interval=1, timing="interval", items=["a.mp3"])
    sim.run(65)
    assert ms.paused and sim.adp.played == [("a.mp3", 0)]
    sim.adp.finish(); sim.run(6)
    assert not ms.paused and ms.resumes == 1 and sim.vol("mediaserver") == 100 and ms.starts == 1
