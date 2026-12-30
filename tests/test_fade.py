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


def test_crossfade_keeps_equal_power(E):
    """mpv's volume is cubic (amplitude = (p/100)^3): summed power through a crossfade stays >= -3 dB."""
    for i in range(21):
        p_out, p_in = E.fade_level(100, 0, i / 20), E.fade_level(0, 100, i / 20)
        assert (p_out / 100) ** 6 + (p_in / 100) ** 6 >= 0.5, (i, p_out, p_in)


def test_fade_level_is_equal_power_in_amplitude(E):
    # halfway: amplitude sin(pi/4) = 0.707, mpv percent = 100 * 0.707^(1/3) = 89
    assert E.fade_level(0, 100, 0.5) == 89 and E.fade_level(100, 0, 0.5) == 89


def test_fade_level_partial_range_endpoints_and_order(E):
    assert E.fade_level(37, 100, 0) == 37 and E.fade_level(37, 100, 1) == 100
    assert E.fade_level(60, 20, 0) == 60 and E.fade_level(60, 20, 1) == 20 and E.fade_level(60, 20, -1) == 60
    up = [E.fade_level(37, 100, i / 20) for i in range(21)]
    down = [E.fade_level(60, 20, i / 20) for i in range(21)]
    assert up == sorted(up) and down == sorted(down, reverse=True)
    assert E.fade_level(50, 50, 0.3) == 50
