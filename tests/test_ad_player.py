import types

import pytest


class FakeProc:
    def __init__(self):
        self.returncode = None
        self.pid = 4242

    def poll(self):
        return self.returncode


@pytest.fixture
def spawned(E, monkeypatch):
    rec = types.SimpleNamespace(args=None, logname=None, procs=[], proc=None, killed=[])

    def fake_spawn(args, logname, env=None):
        rec.args, rec.logname = list(args), logname
        rec.proc = FakeProc()
        rec.procs.append(rec.proc)
        return rec.proc

    monkeypatch.setattr(E, "spawn", fake_spawn)
    monkeypatch.setattr(E, "kill", lambda p, timeout=5: rec.killed.append(p))
    monkeypatch.setattr(E, "which", lambda name, *extra: "/usr/bin/" + name)
    return rec


@pytest.fixture
def ads_dir(tmp_path):
    (tmp_path / "sale.mp3").write_bytes(b"x")
    return tmp_path


def test_play_args_include_loudnorm_and_trim(E, cfg, spawned, ads_dir):
    E.AdPlayer(lambda: cfg(), str(ads_dir)).play("sale.mp3", -3)
    af = [a for a in spawned.args if a.startswith("--af=")][0]
    assert af == "--af=lavfi=[loudnorm=I=-16:TP=-1.5:LRA=11,volume=-3dB]"
    assert spawned.args[-1].endswith("/sale.mp3")
    assert spawned.logname == "ads"
    for a in E.MPV_AUDIO_ARGS + ["--volume=100", "--no-video", "--idle=no", "--keep-open=no"]:
        assert a in spawned.args
    assert any(a.startswith("--input-ipc-server=") and a.endswith("/ads.sock") for a in spawned.args)


def test_play_uses_configured_loudness(E, cfg, spawned, ads_dir):
    E.AdPlayer(lambda: cfg(ads_loudness_lufs=-14), str(ads_dir)).play("sale.mp3", 0)
    assert any("loudnorm=I=-14:" in a for a in spawned.args)


def test_play_missing_file_raises(E, cfg, spawned, tmp_path):
    with pytest.raises(RuntimeError):
        E.AdPlayer(lambda: cfg(), str(tmp_path)).play("nope.mp3", 0)
    assert spawned.args is None


def test_play_spawn_failure_raises(E, cfg, monkeypatch, ads_dir):
    def boom(*a, **k):
        raise OSError("no mpv")
    monkeypatch.setattr(E, "spawn", boom)
    monkeypatch.setattr(E, "which", lambda name, *extra: "/usr/bin/" + name)
    p = E.AdPlayer(lambda: cfg(), str(ads_dir))
    with pytest.raises(RuntimeError):
        p.play("sale.mp3", 0)
    assert p.result() == "failed" and not p.alive()


def test_result_states(E, cfg, spawned, ads_dir):
    p = E.AdPlayer(lambda: cfg(), str(ads_dir))
    assert p.result() == "failed" and not p.alive()      # never started
    p.play("sale.mp3", 0)
    assert p.result() is None and p.alive()
    spawned.proc.returncode = 0
    assert p.result() == "done" and not p.alive()
    p.play("sale.mp3", 0)
    spawned.proc.returncode = 2
    assert p.result() == "failed"
    p.play("sale.mp3", 0)
    spawned.proc.returncode = -15
    assert p.result() == "failed"


def test_play_kills_previous(E, cfg, spawned, ads_dir):
    p = E.AdPlayer(lambda: cfg(), str(ads_dir))
    p.play("sale.mp3", 0)
    first = spawned.proc
    p.play("sale.mp3", 0)
    assert first in spawned.killed and spawned.proc is not first


def test_stop_kills_and_is_idempotent(E, cfg, spawned, ads_dir):
    p = E.AdPlayer(lambda: cfg(), str(ads_dir))
    p.play("sale.mp3", 0)
    p.stop()
    assert spawned.proc in spawned.killed
    p.stop()


def test_rejects_path_traversal(E, cfg, spawned, ads_dir):
    with pytest.raises(RuntimeError):
        E.AdPlayer(lambda: cfg(), str(ads_dir)).play("../sale.mp3", 0)


@pytest.mark.parametrize("v, want", [(-100, "-40"), (0, "-5"), ("loud", "-16"), (True, "-16"), (-20.5, "-20.5")])
def test_play_clamps_loudness(E, cfg, spawned, ads_dir, v, want):
    E.AdPlayer(lambda: cfg(ads_loudness_lufs=v), str(ads_dir)).play("sale.mp3", 0)
    assert any(f"loudnorm=I={want}:" in a for a in spawned.args)


def test_duration_reads_mpv_property(E, cfg, spawned, ads_dir, monkeypatch):
    calls = []

    def ipc(sock, command):
        calls.append(command)
        return {"data": 31.5}
    monkeypatch.setattr(E, "mpv_ipc", ipc)
    p = E.AdPlayer(lambda: cfg(), str(ads_dir))
    assert p.duration() is None                       # nothing playing
    p.play("sale.mp3", 0)
    assert p.duration() == 31.5 and calls == [["get_property", "duration"]]
    monkeypatch.setattr(E, "mpv_ipc", lambda *a: (_ for _ in ()).throw(OSError("gone")))
    assert p.duration() is None
