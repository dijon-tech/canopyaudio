def test_footer_shows_version(admin_client, version_file):
    assert 'class="ver">3.4.0<' in admin_client.get("/settings").text


def test_garbled_version_file_shows_unknown(admin_client_with_version_text):   # Review Focus 4
    c = admin_client_with_version_text("3.4\x00junk")
    assert 'class="ver">unknown<' in c.get("/settings").text


def test_missing_version_file_is_unknown(ui_mod, tmp_path):
    assert ui_mod.read_version(str(tmp_path / "nope")) == "unknown"


# --------------------------------------------------------------------------- System -> Updates
import pytest

from conftest import api_release

FETCH = {"X-Requested-With": "fetch"}


@pytest.fixture(autouse=True)
def _fresh(request, monkeypatch):
    if "ui_mod" not in request.fixturenames and not any(f.endswith("client") for f in request.fixturenames):
        return
    ui = request.getfixturevalue("ui_mod")
    ui._UPD.update(checked=None, result=None, until=0.0)
    monkeypatch.setattr(ui, "APP_VERSION", "3.4.0")
    monkeypatch.setattr(ui, "update_channel", lambda: "stable")


def _releases(monkeypatch, ui, items, counter=None):
    def fake(repo, version, session=None, timeout=8.0):
        if counter is not None:
            counter.append(1)
        assert repo == ui.APP_REPO and version == "3.4.0"
        return ui.updates.releases_from_api(items)
    monkeypatch.setattr(ui.updates, "fetch_releases", fake)


@pytest.fixture
def releases_none_newer(ui_mod, monkeypatch):
    _releases(monkeypatch, ui_mod, [api_release("3.4.0"), api_release("3.4.1-test.1", prerelease=True)])


@pytest.fixture
def releases_341(ui_mod, monkeypatch):
    _releases(monkeypatch, ui_mod, [api_release("3.4.1", body="Fixes:\n- radio art")])


@pytest.fixture
def releases_341_with_script_notes(ui_mod, monkeypatch):
    _releases(monkeypatch, ui_mod, [api_release("3.4.1", body="<script>alert(1)</script>\nline two")])


@pytest.fixture
def fetch_raises(ui_mod, monkeypatch):
    def boom(*a, **k):
        raise ui_mod.updates.UpdateCheckError("down")
    monkeypatch.setattr(ui_mod.updates, "fetch_releases", boom)


class Spy:
    def __init__(self, result):
        self.calls, self.result = [], result

    def __call__(self, action, *args, timeout=120):
        self.calls.append((action, *args))
        return dict(self.result)


@pytest.fixture
def upd_spy(ui_mod, monkeypatch):
    s = Spy({"ok": True, "status": "installing", "version": "3.4.1"})
    monkeypatch.setattr(ui_mod, "upd", s)
    return s


def test_user_cannot_see_or_post(user_client):
    assert user_client.get("/updates").status_code in (302, 403)
    for path in ("/system/update/check", "/system/update/channel", "/system/update/apply"):
        assert user_client.post(path, json={}).status_code == 403
    assert user_client.get("/system/update/status", headers=FETCH).status_code == 403


def test_post_without_csrf_is_400(admin_client_nocsrf):
    for path in ("/system/update/check", "/system/update/channel", "/system/update/apply"):
        assert admin_client_nocsrf.post(path, json={}).status_code == 400


def test_current(admin_client, releases_none_newer):
    j = admin_client.post("/system/update/check").json
    assert j["ok"] is True and j["available"] is None and j["installed"] == "3.4.0"
    import html
    assert "You're running the current version, 3.4.0." in html.unescape(admin_client.get("/updates").text)


def test_available_shows_version_and_escaped_notes(admin_client, releases_341_with_script_notes):  # Review Focus 5
    j = admin_client.post("/system/update/check").json
    assert j["available"]["version"] == "3.4.1"
    t = admin_client.get("/updates").text
    assert "3.4.1 is available" in t and "<script>alert" not in t and "&lt;script&gt;alert" in t


def test_github_down_message(admin_client, fetch_raises):
    j = admin_client.post("/system/update/check").json
    assert j["ok"] is False and j["error"] == "Couldn't reach GitHub. Check the internet connection and try again."
    import html
    assert "Couldn't reach GitHub" in html.unescape(admin_client.get("/updates").text)


def test_cache_10_minutes(ui_mod, monkeypatch):
    calls = []
    _releases(monkeypatch, ui_mod, [api_release("3.4.1")], counter=calls)
    now = [1000.0]
    monkeypatch.setattr(ui_mod.time, "time", lambda: now[0])
    ui_mod.check_updates(force=False)
    now[0] += 9 * 60
    ui_mod.check_updates(force=False)
    assert len(calls) == 1
    now[0] += 2 * 60
    ui_mod.check_updates(force=False)
    assert len(calls) == 2
    ui_mod.check_updates(force=True)
    assert len(calls) == 3


def test_test_channel_offers_prerelease(ui_mod, monkeypatch):
    _releases(monkeypatch, ui_mod, [api_release("3.4.1-test.1", prerelease=True)])
    assert ui_mod.check_updates(force=True)["available"] is None
    monkeypatch.setattr(ui_mod, "update_channel", lambda: "test")
    assert ui_mod.check_updates(force=True)["available"]["version"] == "3.4.1-test.1"


def test_channel_switch_clears_cache_and_saves(admin_client, ui_mod, monkeypatch, releases_341):
    saved = []
    monkeypatch.setattr(ui_mod, "eng", lambda action, timeout=30, **kw: saved.append((action, kw)) or {"ok": True})
    admin_client.post("/system/update/check")
    assert ui_mod._UPD["result"] is not None
    r = admin_client.post("/system/update/channel", json={"beta": True})
    assert r.json["ok"] is True
    assert saved == [("save_settings", {"settings": {"update_channel": "beta"}})]
    assert ui_mod._UPD["result"] is None


def test_apply_requires_prior_check(admin_client, upd_spy):
    r = admin_client.post("/system/update/apply", json={"version": "9.9.9"})
    assert r.status_code == 409 and r.json["error"] == "check for updates first" and not upd_spy.calls


def test_apply_calls_helper_with_version_only(admin_client, releases_341, upd_spy):
    admin_client.post("/system/update/check")
    r = admin_client.post("/system/update/apply", json={"version": "3.4.1"})
    assert r.json["ok"] is True and upd_spy.calls == [("apply", "3.4.1")]


def test_status_adds_installed_version(admin_client, ui_mod, monkeypatch):
    monkeypatch.setattr(ui_mod, "upd", Spy({"ok": True, "state": "installing", "version": "3.4.1"}))
    j = admin_client.get("/system/update/status", headers=FETCH).json
    assert j["state"] == "installing" and j["installed"] == "3.4.0"


def test_status_logged_out_is_401_json(ui_mod):
    r = ui_mod.app.test_client().get("/system/update/status", headers=FETCH)
    assert r.status_code == 401 and r.json["ok"] is False


def test_upd_uses_sudo_and_parses_json(ui_mod, monkeypatch):
    import subprocess
    seen = {}

    def fake_run(cmd, **kw):
        seen["cmd"] = cmd
        return subprocess.CompletedProcess(cmd, 0, '{"ok": true, "state": "idle"}\n', "")
    monkeypatch.setattr(ui_mod.subprocess, "run", fake_run)
    monkeypatch.setattr(ui_mod.os, "geteuid", lambda: 1000)
    assert ui_mod.upd("status") == {"ok": True, "state": "idle"}
    assert seen["cmd"] == ["sudo", "-n", ui_mod.UPDATE_HELPER, "status"]


def test_updates_tab_in_system_nav(admin_client):
    t = admin_client.get("/settings").text
    assert 'href="/updates"' in t


def test_dot_when_available(admin_client, ui_mod, releases_341):
    assert 'class="dot upd-dot"' not in admin_client.get("/settings").text
    ui_mod.check_updates(force=True)
    assert 'class="dot upd-dot"' in admin_client.get("/settings").text


def test_dot_never_for_regular_user(user_client, ui_mod, releases_341):
    ui_mod.check_updates(force=True)
    assert 'class="dot upd-dot"' not in user_client.get("/").text


def test_engine_accepts_update_settings(extracted):
    src = extracted["/opt/streamer/engine.py"].read_text()
    assert '"update_channel": "stable"' in src and '"update_daily_check": True' in src
    assert '"update_channel": str' in src and '"update_daily_check": bool' in src


def test_daily_check_started_by_server_only(extracted):
    src = extracted["/opt/streamer/ui.py"].read_text()
    main = src[src.index('if __name__ == "__main__":'):]
    assert "start_daily_check()" in main


def test_daily_loop_respects_setting(ui_mod, monkeypatch):
    calls, sleeps = [], []
    monkeypatch.setattr(ui_mod, "check_updates", lambda force: calls.append(force))
    monkeypatch.setattr(ui_mod, "eng_status", lambda: {"settings": {"update_daily_check": False}})

    def fake_sleep(s):
        sleeps.append(s)
        if len(sleeps) > 2:
            raise SystemExit
    monkeypatch.setattr(ui_mod.time, "sleep", fake_sleep)
    with pytest.raises(SystemExit):
        ui_mod._daily_loop()
    assert calls == [] and sleeps[1] == 86400 and 0 <= sleeps[0] < 86400


# --------------------------------------------------------------------------- back to stable from a beta
def _on_beta(monkeypatch, ui, channel, items):
    monkeypatch.setattr(ui, "APP_VERSION", "26.12.1301-beta.1")
    monkeypatch.setattr(ui, "update_channel", lambda: channel)
    monkeypatch.setattr(ui.updates, "fetch_releases", lambda repo, version, session=None, timeout=8.0:
                        ui.updates.releases_from_api(items))


def test_beta_box_with_betas_off_is_offered_stable(admin_client, ui_mod, monkeypatch):
    _on_beta(monkeypatch, ui_mod, "stable", [api_release("3.4.1"), api_release("26.12.1301-beta.1", prerelease=True)])
    r = ui_mod.check_updates(force=True)
    assert r["available"]["version"] == "3.4.1" and r["available"]["rollback"] is True
    html = admin_client.get("/updates").text
    assert "You're on a beta release" in html and "Switch to stable 3.4.1" in html and 'data-rollback="1"' in html
    assert admin_client.post("/system/update/apply", json={"version": "3.4.1"}, headers=FETCH).status_code != 409


def test_beta_box_with_betas_on_gets_no_rollback(admin_client, ui_mod, monkeypatch):
    _on_beta(monkeypatch, ui_mod, "beta", [api_release("3.4.1"), api_release("26.12.1301-beta.1", prerelease=True)])
    assert ui_mod.check_updates(force=True)["available"] is None
    assert "Switch to stable" not in admin_client.get("/updates").text


def test_normal_update_is_not_a_rollback(ui_mod, monkeypatch, releases_341):
    assert ui_mod.check_updates(force=True)["available"]["rollback"] is False
