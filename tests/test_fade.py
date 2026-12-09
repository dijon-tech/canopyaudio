import pytest

from test_source_hooks import eng  # noqa: F401  (Engine with stubbed hardware helpers)


@pytest.fixture
def vol(eng):
    class Vol:
        last = {}

    v = Vol()
    v.last = {}
    for key, src in eng.sources.items():
        setattr(src, "set_volume", lambda pct, key=key: v.last.__setitem__(key, pct))
    return v


def test_fade_level_endpoints(E):
    assert E.fade_level(100, 0, 0) == 100 and E.fade_level(100, 0, 1) == 0 and E.fade_level(0, 100, 1.7) == 100


def test_fade_level_monotonic(E):
    up = [E.fade_level(0, 100, i / 20) for i in range(21)]
    down = [E.fade_level(100, 0, i / 20) for i in range(21)]
    assert up == sorted(up) and down == sorted(down, reverse=True)


def test_fade_step_ends_with_exact_levels(E, eng, vol):
    eng.start_fade([("pandora", 100, 0), ("local", 0, 100)], 5, now=0)
    assert not eng.fade_step(2.5)
    assert 0 < vol.last["pandora"] < 100 and 0 < vol.last["local"] < 100
    assert eng.fade_step(5.0)
    assert vol.last == {"pandora": 0, "local": 100} and eng.fade is None


def test_start_fade_applies_start_levels(E, eng, vol):
    eng.start_fade([("local", 0, 100)], 8, now=0)
    assert vol.last["local"] == 0


def test_new_engine_has_no_fade(eng):
    assert eng.fade is None


def test_fade_step_without_fade_is_done(eng, vol):
    assert eng.fade_step(10.0) is True and vol.last == {}
