"""Media Server on the Sources page: the login form, options, Add from server, and the Previous button."""
import pytest

from test_ui_outage import engine_calls  # noqa: F401  (fixture)

MS = {"configured": True, "type": "subsonic", "type_label": "Subsonic / Navidrome",
      "types": {"subsonic": "Subsonic / Navidrome"}, "url": "http://192.168.1.100:4533", "username": "canopy",
      "has_password": True, "server_name": "Navidrome", "server_version": "0.53.3",
      "libraries": [{"id": "1", "name": "Music"}, {"id": "2", "name": "ipod"}], "library": "2",
      "quality": "original", "report_plays": True, "lan": True, "password_sent": False, "error": ""}


def status(ms=None):
    src = {"key": "mediaserver", "label": "Media Server", "enabled": True, "ready": True, "reason": "",
           "shuffle": True, "shuffle_locked": False, "shuffle_na": False, "cooling": 0, "playlist": None,
           "active": 0, "playlists": []}
    return {"priority": ["mediaserver", "local"], "sources": [src], "current": None, "settings": {},
            "mediaserver": ms if ms is not None else MS, "cast": {}, "airplay": {}, "bluetooth": {}}


@pytest.fixture
def st(ui_mod, monkeypatch):
    box = {"st": status()}
    monkeypatch.setattr(ui_mod, "eng_status", lambda: box["st"])
    return box


def test_sources_tab_for_admin(admin_client, st):
    html = admin_client.get("/sources").data.decode()
    assert 'id="p-mediaserver"' in html and "connected to Navidrome 0.53.3" in html
    assert 'action="/accounts/mediaserver"' in html and "on this network" in html
    assert '<option value="2" selected>ipod</option>' in html
    assert 'href="/playlists/mediaserver-import"' in html
    assert 'name="ref"' not in html.split('id="p-mediaserver"')[1].split("</section>")[0]   # no manual add


def test_sources_tab_for_user(user_client, st):
    html = user_client.get("/sources").data.decode()
    part = html.split('id="p-mediaserver"')[1].split("</section>")[0]
    assert "An admin sets up the media server login" in part
    assert "/accounts/mediaserver" not in part and "192.168.1.100" not in part


def test_not_set_up(admin_client, st):
    st["st"] = status({**MS, "configured": False, "has_password": False, "url": "", "username": "",
                       "server_name": "", "libraries": []})
    html = admin_client.get("/sources").data.decode()
    assert "not set up" in html and "/accounts/mediaserver/options" not in html
    assert "Log in to the server above" in html


def test_login_posts_to_engine(admin_client, engine_calls, st, monkeypatch, ui_mod):
    monkeypatch.setattr(ui_mod, "read_config", lambda: {"mediaserver": [{"name": "x", "ref": "random"}]})
    r = admin_client.post("/accounts/mediaserver", data={"type": "subsonic", "url": "http://nas:4533",
                                                         "username": "canopy", "password": "pw"})
    assert r.status_code == 302 and r.headers["Location"].endswith("/sources#mediaserver")
    assert engine_calls[-1] == ("mediaserver_set_account", {"type": "subsonic", "url": "http://nas:4533",
                                                            "username": "canopy", "password": "pw"})


def test_first_login_goes_to_import(admin_client, engine_calls, st, monkeypatch, ui_mod):
    monkeypatch.setattr(ui_mod, "read_config", lambda: {"mediaserver": []})
    r = admin_client.post("/accounts/mediaserver", data={"url": "http://nas:4533", "username": "u", "password": "p"})
    assert r.headers["Location"].endswith("/playlists/mediaserver-import")


@pytest.mark.parametrize("path", ["/accounts/mediaserver", "/accounts/mediaserver/forget",
                                  "/accounts/mediaserver/options", "/playlists/mediaserver-import"])
def test_admin_only(user_client, engine_calls, path):
    r = user_client.post(path, data={"url": "http://x", "username": "u", "password": "p"})
    assert r.status_code in (302, 403) and not engine_calls


def test_csrf_required(admin_client_nocsrf, engine_calls):
    r = admin_client_nocsrf.post("/accounts/mediaserver", data={"url": "http://x", "username": "u", "password": "p"})
    assert r.status_code in (400, 403) and not engine_calls


def test_options(admin_client, engine_calls):
    admin_client.post("/accounts/mediaserver/options", data={"library": "2", "quality": "192", "report_plays": "on"})
    assert engine_calls[-1] == ("mediaserver_set_options", {"library": "2", "quality": "192", "report_plays": True})
    admin_client.post("/accounts/mediaserver/options", data={"library": "", "quality": "original"})
    assert engine_calls[-1][1]["report_plays"] is False


def test_import_page_lists_and_adds(admin_client, ui_mod, monkeypatch):
    calls = []

    def fake(action, timeout=30, **kw):
        calls.append((action, kw))
        if action == "mediaserver_items":
            return {"ok": True, "items": [
                {"ref": "random", "name": "Random mix", "count": None, "kind": "random"},
                {"ref": "playlist:pl1", "name": "Shop <mix>", "count": 3, "kind": "playlist"}]}
        return {"ok": True}
    monkeypatch.setattr(ui_mod, "eng", fake)
    monkeypatch.setattr(ui_mod, "read_config", lambda: {"mediaserver": [{"name": "Random mix", "ref": "random"}]})
    html = admin_client.get("/playlists/mediaserver-import").data.decode()
    assert "Shop &lt;mix&gt;" in html and 'value="Shop &lt;mix&gt;&#9;playlist:pl1"' in html
    assert html.count('<span class="pill">added</span>') == 1          # random mix already on the box
    r = admin_client.post("/playlists/mediaserver-import", data={"pick": ["Shop mix\tplaylist:pl1"]})
    assert r.status_code == 302
    assert ("add_playlist", {"source": "mediaserver", "name": "Shop mix", "ref": "playlist:pl1"}) in calls


def test_import_page_error_goes_back(admin_client, ui_mod, monkeypatch):
    monkeypatch.setattr(ui_mod, "eng", lambda action, timeout=30, **kw: {"ok": False, "error": "Can't reach the server"})
    r = admin_client.get("/playlists/mediaserver-import")
    assert r.status_code == 302 and r.headers["Location"].endswith("/sources#mediaserver")


def test_dashboard_previous_button_follows_can_prev(admin_client):
    html = admin_client.get("/").data.decode()
    assert "PREV=!!st.can_prev&&!live" in html and "if(PREV) cmd('prev')" in html
    assert "mediaserver:'i-server'" in html and 'id="i-server"' in html


def test_updates_page_says_beta(admin_client, ui_mod, monkeypatch):
    monkeypatch.setattr(ui_mod, "check_updates", lambda force=False: None)
    monkeypatch.setattr(ui_mod, "update_channel", lambda: "beta")
    html = admin_client.get("/updates").data.decode()
    assert "Include beta releases" in html and 'id="upd-beta" checked' in html and "test build" not in html.lower()
