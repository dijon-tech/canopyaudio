import pytest

from types import SimpleNamespace

from test_source_hooks import eng as _eng


@pytest.fixture
def eng(_eng):
    _eng.monitor = SimpleNamespace(available=False, level=0, last_sound=None, error=None)
    return _eng


class Calls(list):
    def last(self, action):
        return [kw for a, kw in self if a == action][-1]


@pytest.fixture
def engine_calls(ui_mod, monkeypatch):
    calls = Calls()

    def fake(action, timeout=30, **kw):
        calls.append((action, kw))
        return {"ok": True, "sinks": [], "settings": {}}

    monkeypatch.setattr(ui_mod, "eng", fake)
    return calls


BASE = {"boot_behavior": "always", "silence_timeout": "30", "silence_threshold": "20",
        "startup_grace": "60", "retry_minutes": "15", "cooldown_seconds": "300"}


def post_settings(client, **over):
    data = {**BASE, "outage_enabled": "on", "outage_check_seconds": "5", "outage_stable_seconds": "60",
            "outage_fade_seconds": "5", "outage_buffer_margin": "10", "outage_fadein_seconds": "8",
            "outage_return_fade_seconds": "3", **over}
    return client.post("/settings", data={k: v for k, v in data.items() if v is not None})


def test_settings_page_shows_outage_fields(admin_client, ui_mod, monkeypatch):
    monkeypatch.setattr(ui_mod, "eng_status", lambda: {"settings": {"outage_enabled": False, "outage_stable_seconds": 90}})
    html = admin_client.get("/settings").data.decode()
    assert 'name="outage_stable_seconds"' in html
    assert "Fade to offline music when the internet drops" in html
    for label in ("Check the internet every (seconds)", "Internet must be back for (seconds) before returning",
                  "Crossfade length (seconds)", "Start the fade with this much buffered audio left (seconds)",
                  "Fade in after silence (seconds)", "Fade in when returning (seconds)"):
        assert label in html
    assert 'name="outage_stable_seconds" value="90"' in html
    assert 'name="outage_enabled" >' in html or 'name="outage_enabled"  >' in html or "checked> Fade to offline" not in html


def test_settings_post_sends_clamped_values(admin_client, engine_calls):
    post_settings(admin_client, outage_fade_seconds="99", outage_check_seconds="1",
                  outage_stable_seconds="5", outage_buffer_margin="500", outage_fadein_seconds="0",
                  outage_return_fade_seconds="-3")
    s = engine_calls.last("save_settings")["settings"]
    assert s["outage_fade_seconds"] == 30 and s["outage_check_seconds"] == 2
    assert s["outage_stable_seconds"] == 10 and s["outage_buffer_margin"] == 60
    assert s["outage_fadein_seconds"] == 1 and s["outage_return_fade_seconds"] == 1
    assert s["outage_enabled"] is True


def test_settings_checkbox_off(admin_client, engine_calls):
    post_settings(admin_client, outage_enabled=None)
    assert engine_calls.last("save_settings")["settings"]["outage_enabled"] is False


def test_settings_post_bad_number_rejected(admin_client, engine_calls):
    post_settings(admin_client, outage_check_seconds="abc")
    assert not [a for a, _ in engine_calls if a == "save_settings"]


def test_engine_save_settings_clamps(E, eng):
    eng.command({"action": "save_settings", "settings": {
        "outage_stable_seconds": 5, "outage_check_seconds": 999, "outage_fade_seconds": 0,
        "outage_buffer_margin": 1, "outage_fadein_seconds": 99, "outage_return_fade_seconds": 0,
        "outage_enabled": False}})
    d = eng.config.data
    assert (d["outage_stable_seconds"], d["outage_check_seconds"], d["outage_fade_seconds"]) == (10, 60, 1)
    assert (d["outage_buffer_margin"], d["outage_fadein_seconds"], d["outage_return_fade_seconds"]) == (3, 30, 1)
    assert d["outage_enabled"] is False


def test_status_has_outage_block(E, eng):
    st = eng.status()
    assert set(st["outage"]) == {"phase", "online", "since", "returning_to", "enabled"}
    assert st["outage"]["phase"] == "none" and st["outage"]["returning_to"] is None
    assert "outage_stable_seconds" in st["settings"] and "outage_enabled" in st["settings"]


def test_status_outage_returning_label(E, eng):
    eng.outage = E.OutageState(phase="returning", since=0, ret_key="spotify")
    assert eng.status()["outage"]["returning_to"] == "Spotify"


def test_dashboard_has_outage_copy(admin_client):
    html = admin_client.get("/").data.decode()
    assert 'id="outage-note"' in html
    for s in ("Internet down — waiting to resume", "Internet down — playing offline music",
              "Internet down — switching to offline music soon", "Internet back — returning to "):
        assert s in html
