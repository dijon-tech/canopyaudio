"""System -> Theme: change the web page port (3.4.1)."""
import re

import pytest

PENDING = {"ok": True, "port": 80, "pending": True, "old_port": 27, "seconds_left": 120}
IDLE = {"ok": True, "port": 27, "pending": False, "old_port": None, "seconds_left": 0}


@pytest.fixture
def helper(ui_mod, monkeypatch):
    """Records portcmd calls; answers status with IDLE unless told otherwise."""
    rec = {"calls": [], "status": dict(IDLE), "answer": {"ok": True}}

    def fake(action, *args, timeout=30):
        rec["calls"].append((action, *args))
        return dict(rec["status"]) if action == "status" else dict(rec["answer"])
    monkeypatch.setattr(ui_mod, "portcmd", fake)
    monkeypatch.setattr(ui_mod, "UI_PORT", 27)
    return rec


def test_port_api_admin_and_csrf_only(helper, user_client, admin_client_nocsrf):      # Review Focus 5
    assert user_client.post("/api/port/apply", json={"port": "80"}).status_code == 403
    assert user_client.post("/api/port/keep").status_code == 403
    assert user_client.get("/api/port/check?p=80").status_code == 403
    assert admin_client_nocsrf.post("/api/port/apply", json={"port": "80"}).status_code == 400
    assert helper["calls"] == []


def test_check_passes_port(helper, admin_client):
    helper["answer"] = {"ok": True, "port": 80, "current": False, "free": False, "owner": "nginx"}
    r = admin_client.get("/api/port/check?p=80").get_json()
    assert r["owner"] == "nginx"
    assert helper["calls"] == [("check", "80")]


def test_apply_passes_port_and_clears_address_cache(helper, admin_client, ui_mod):
    ui_mod._ADDR["v"] = {"cached": True}
    helper["answer"] = {"ok": True, "port": 80, "old_port": 27, "seconds": 180}
    r = admin_client.post("/api/port/apply", json={"port": "80"}).get_json()
    assert r["ok"] and r["port"] == 80
    assert helper["calls"] == [("apply", "80")]
    assert ui_mod._ADDR["v"] is None


def test_apply_failure_keeps_address_cache(helper, admin_client, ui_mod):
    ui_mod._ADDR["v"] = {"cached": True}
    helper["answer"] = {"ok": False, "error": "Port 80 is in use by nginx."}
    assert admin_client.post("/api/port/apply", json={"port": "80"}).get_json()["ok"] is False
    assert ui_mod._ADDR["v"] == {"cached": True}


def test_apply_truncates_long_input(helper, admin_client):
    admin_client.post("/api/port/apply", json={"port": "8" * 50})
    assert helper["calls"] == [("apply", "888888")]


def test_apply_missing_body(helper, admin_client):
    admin_client.post("/api/port/apply")
    assert helper["calls"] == [("apply", "")]


def test_keep_calls_helper(helper, admin_client, ui_mod):
    ui_mod._ADDR["v"] = {"cached": True}
    assert admin_client.post("/api/port/keep").get_json()["ok"]
    assert helper["calls"] == [("keep",)]
    assert ui_mod._ADDR["v"] is None


def test_status_api(helper, admin_client):
    helper["status"] = dict(PENDING)
    assert admin_client.get("/api/port/status").get_json() == PENDING


def test_theme_shows_port_card(helper, admin_client):
    html = admin_client.get("/theme").text
    assert 'id="port"' in html
    assert re.search(r'<input[^>]*name="port"[^>]*value="27"', html)
    assert "Keep port" not in html


def test_theme_shows_keep_banner_when_pending(helper, admin_client):
    helper["status"] = dict(PENDING)
    html = admin_client.get("/theme").text
    assert "Keep port 80?" in html
    assert 'data-left="120"' in html


def test_theme_redirect_uses_same_host(helper, admin_client):                         # Review Focus 3
    html = admin_client.get("/theme").text
    script = html[html.index("// web page port"):]
    script = script[:script.index("</script>")]
    assert "location.hostname" in script
    assert ".local" not in script


def test_portcmd_handles_missing_helper(ui_mod, monkeypatch, tmp_path):
    monkeypatch.setattr(ui_mod, "PORT_HELPER", str(tmp_path / "nope"))
    monkeypatch.setattr(ui_mod.os, "geteuid", lambda: 0)
    r = ui_mod.portcmd("status")
    assert r["ok"] is False and "re-run the installer" in r["error"]


@pytest.mark.parametrize("port,ip_url,name_url", [(80, "http://192.0.2.7/", "http://jakemusic.local/"),
                                                  (27, "http://192.0.2.7:27/", "http://jakemusic.local:27/")])
def test_addresses_follow_port(ui_mod, monkeypatch, port, ip_url, name_url):
    monkeypatch.setattr(ui_mod, "UI_PORT", port)
    monkeypatch.setattr(ui_mod, "mdns_name", lambda: "jakemusic")
    monkeypatch.setattr(ui_mod, "primary_ip", lambda: "192.0.2.7")
    ui_mod._ADDR["v"] = None
    a = ui_mod.box_addresses()
    ui_mod._ADDR["v"] = None
    assert a["ip_url"] == ip_url
    assert name_url in a["names"]


# --------------------------------------------------------------------------- final-review fixes
def test_theme_addresses_show_port(helper, admin_client, ui_mod, monkeypatch):    # review #6
    monkeypatch.setattr(ui_mod, "mdns_name", lambda: "jakemusic")
    html = admin_client.get("/theme").text
    assert re.search(r"<b>http://[a-z0-9-]+\.local:27/</b> always works too", html)
    assert re.search(r"Turn off the extra name\? http://[a-z0-9-]+\.local:27/ keeps working", html)


def test_theme_port_80_has_no_suffix(helper, admin_client, ui_mod, monkeypatch):
    monkeypatch.setattr(ui_mod, "UI_PORT", 80)
    monkeypatch.setattr(ui_mod, "mdns_name", lambda: "jakemusic")
    html = admin_client.get("/theme").text
    assert re.search(r"<b>http://[a-z0-9-]+\.local/</b> always works too", html)


def test_redirect_waits_for_new_address(helper, admin_client):                   # review #5
    html = admin_client.get("/theme").text
    script = html[html.index("// web page port"):]
    assert "mode:'no-cors'" in script


def test_countdown_end_goes_back_to_old_port(helper, admin_client):              # review #5
    helper["status"] = dict(PENDING)
    html = admin_client.get("/theme").text
    assert 'data-old="27"' in html
    script = html[html.index("// web page port"):]
    assert "dataset.old" in script
