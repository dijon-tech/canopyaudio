import io
import json
import os
import subprocess
from pathlib import Path

import pytest

from test_ui_outage import engine_calls  # noqa: F401  (fixture)

MP3_HEAD = b"ID3\x03\x00\x00\x00\x00\x00\x00" + b"\x00" * 64
ROOT = Path(__file__).resolve().parent.parent


@pytest.fixture
def ads_dir(ui_mod, tmp_path, monkeypatch):
    d = tmp_path / "ads"
    d.mkdir()
    monkeypatch.setattr(ui_mod, "ADS_DIR", str(d))
    return d


@pytest.fixture
def offline_dir(ui_mod, tmp_path, monkeypatch):
    d = tmp_path / "offline"
    d.mkdir()
    monkeypatch.setattr(ui_mod, "OFFLINE_DIR", str(d))
    return d


@pytest.fixture
def data_dir(ui_mod, tmp_path, monkeypatch):
    d = tmp_path / "data"
    d.mkdir()
    monkeypatch.setattr(ui_mod, "DATA", str(d))
    return d


@pytest.fixture
def stub_status(ui_mod, monkeypatch):
    box = {"ads": {"enabled": False, "phase": "idle", "ad": None, "next_in": None, "enabled_count": 0}}
    monkeypatch.setattr(ui_mod, "eng_status", lambda: {"settings": {}, "ads": box["ads"]})
    return box


def upload(client, path, name, data):
    return client.post(path, data={"files": (io.BytesIO(data), name)}, content_type="multipart/form-data")


def test_ads_page_admin_only(user_client, admin_client):
    r = user_client.get("/ads")
    assert r.status_code in (302, 403)
    assert admin_client.get("/ads").status_code == 200


def test_ads_nav_hidden_for_users(user_client, admin_client):
    assert 'href="/ads"' not in user_client.get("/").data.decode()
    assert 'href="/ads"' in admin_client.get("/").data.decode()


def test_ads_upload_saves_and_rescans(admin_client, ads_dir, engine_calls):
    r = upload(admin_client, "/ads/upload", "sale.mp3", MP3_HEAD)
    assert r.json["saved"] == ["sale.mp3"] and r.json["ok"] is True
    assert (ads_dir / "sale.mp3").exists() and engine_calls.last("ads_rescan") is not None


def test_ads_upload_renames_duplicates(admin_client, ads_dir):
    upload(admin_client, "/ads/upload", "sale.mp3", MP3_HEAD)
    assert upload(admin_client, "/ads/upload", "sale.mp3", MP3_HEAD).json["saved"] == ["sale (2).mp3"]


def test_ads_upload_rejects_non_audio(admin_client, ads_dir):
    assert upload(admin_client, "/ads/upload", "x.mp3", b"hello").json["ok"] is False
    assert upload(admin_client, "/ads/upload", "x.txt", MP3_HEAD).json["ok"] is False
    assert list(ads_dir.iterdir()) == []


def test_ads_upload_user_forbidden(user_client, ads_dir, engine_calls):
    r = upload(user_client, "/ads/upload", "sale.mp3", MP3_HEAD)
    assert r.status_code == 403 and list(ads_dir.iterdir()) == []
    assert not [a for a, _ in engine_calls if a == "ads_rescan"]


def test_music_upload_unchanged(user_client, offline_dir, engine_calls):
    r = upload(user_client, "/music/upload", "song.mp3", MP3_HEAD)
    assert r.json["saved"] == ["song.mp3"]
    assert (offline_dir / "Uploaded" / "song.mp3").exists()
    assert engine_calls.last("local_added")["paths"] == [str(offline_dir / "Uploaded" / "song.mp3")]


def test_save_uploads_helper(ui_mod, tmp_path):
    class F:
        def __init__(self, n, b):
            self.filename, self.stream = n, io.BytesIO(b)

        def save(self, p):
            open(p, "wb").write(self.stream.read())
    saved, errors, paths = ui_mod.save_uploads(str(tmp_path / "d"), [F("a.mp3", MP3_HEAD), F("b.mp3", b"nope")])
    assert saved == ["a.mp3"] and len(errors) == 1 and paths == [str(tmp_path / "d" / "a.mp3")]


def test_ads_delete(admin_client, ads_dir, engine_calls):
    (ads_dir / "sale.mp3").write_bytes(MP3_HEAD)
    admin_client.post("/ads/delete", data={"name": "sale.mp3"})
    assert not (ads_dir / "sale.mp3").exists() and engine_calls.last("ads_rescan") is not None


def test_ads_delete_rejects_traversal(admin_client, ads_dir, offline_dir, engine_calls):
    (offline_dir / "x.mp3").write_bytes(MP3_HEAD)
    (ads_dir / "sub").mkdir()
    (ads_dir / "sub" / "y.mp3").write_bytes(MP3_HEAD)
    for bad in ("../offline/x.mp3", str(offline_dir / "x.mp3"), "sub/y.mp3", "sub", "..", ""):
        admin_client.post("/ads/delete", data={"name": bad})
    assert (offline_dir / "x.mp3").exists() and (ads_dir / "sub" / "y.mp3").exists()


def test_ads_delete_user_forbidden(user_client, ads_dir):
    (ads_dir / "sale.mp3").write_bytes(MP3_HEAD)
    assert user_client.post("/ads/delete", data={"name": "sale.mp3"}).status_code == 403
    assert (ads_dir / "sale.mp3").exists()


def test_ads_settings_post(admin_client, engine_calls):
    admin_client.post("/ads/settings", data={"ads_enabled": "on", "ads_interval_minutes": "30",
                                             "ads_order": "shuffle", "ads_timing": "interval"})
    assert engine_calls.last("ads_settings")["settings"] == {
        "enabled": True, "interval_minutes": 30, "order": "shuffle", "timing": "interval"}
    admin_client.post("/ads/settings", data={"ads_interval_minutes": "15", "ads_order": "in_order",
                                             "ads_timing": "song_end"})
    assert engine_calls.last("ads_settings")["settings"]["enabled"] is False


def test_ads_settings_bad_interval_not_sent(admin_client, engine_calls):
    admin_client.post("/ads/settings", data={"ads_interval_minutes": "abc", "ads_order": "shuffle",
                                             "ads_timing": "interval"})
    assert not [a for a, _ in engine_calls if a == "ads_settings"]


def test_ads_settings_user_forbidden(user_client, engine_calls):
    assert user_client.post("/ads/settings", data={"ads_interval_minutes": "5"}).status_code == 403
    assert not engine_calls


def test_ads_update_forwarded(admin_client, engine_calls):
    admin_client.post("/ads/update", data={"name": "a.mp3", "enabled": "0"})
    assert engine_calls.last("ads_update") == {"name": "a.mp3", "enabled": False}
    admin_client.post("/ads/update", data={"name": "a.mp3", "trim_db": "-3"})
    assert engine_calls.last("ads_update") == {"name": "a.mp3", "trim_db": -3}
    admin_client.post("/ads/update", data={"name": "a.mp3", "move": "up"})
    assert engine_calls.last("ads_update") == {"name": "a.mp3", "move": "up"}


def test_ads_update_user_forbidden(user_client, engine_calls):
    assert user_client.post("/ads/update", data={"name": "a.mp3", "enabled": "0"}).status_code == 403
    assert not engine_calls


def test_ads_page_lists_ads_and_settings(admin_client, data_dir, stub_status):
    (data_dir / "config.json").write_text(json.dumps({
        "ads_enabled": True, "ads_interval_minutes": 20, "ads_order": "in_order", "ads_timing": "interval",
        "ads_items": {"b.mp3": {"enabled": True, "pos": 1, "trim_db": 2, "plays": 7, "last_played": 1765000000.0},
                      "a.mp3": {"enabled": False, "pos": 0, "trim_db": 0, "plays": 0, "last_played": None}}}))
    html = admin_client.get("/ads").data.decode()
    assert html.index("a.mp3") < html.index("b.mp3")
    for label in ("Play ads", "Play an ad every (minutes)", "Order", "When", "In order", "Shuffle",
                  "At the end of a song", "Exactly on time"):
        assert label in html
    assert 'name="ads_interval_minutes" value="20"' in html
    assert 'action="/ads/upload"' in html or "'/ads/upload'" in html
    assert "Move a.mp3 up" in html          # in-order mode shows the arrows


def test_ads_page_shuffle_hides_arrows(admin_client, data_dir, stub_status):
    (data_dir / "config.json").write_text(json.dumps({"ads_order": "shuffle", "ads_items": {
        "a.mp3": {"enabled": True, "pos": 0, "trim_db": 0, "plays": 0, "last_played": None}}}))
    html = admin_client.get("/ads").data.decode()
    assert "a.mp3" in html and "Move a.mp3 up" not in html


def test_dashboard_has_ad_note(user_client):
    html = user_client.get("/").data.decode()
    assert 'id="ad-note"' in html and "Next ad in ~" in html
    assert html.index('id="outage-note"') < html.index('id="ad-note"') < html.index('class="np"')


def test_no_enabled_notice(admin_client, stub_status, data_dir):
    stub_status["ads"] = {"enabled": True, "phase": "idle", "ad": None, "next_in": 100, "enabled_count": 0}
    assert "Ads are on, but no ads are enabled." in admin_client.get("/ads").data.decode()
    stub_status["ads"]["enabled_count"] = 2
    assert "Ads are on, but no ads are enabled." not in admin_client.get("/ads").data.decode()


def test_ext_sets_match(E, ui_mod):
    assert E.ADS_EXT == ui_mod.MUSIC_EXT


def test_installer_creates_ads_dir_like_offline(tmp_path):
    s = (ROOT / "install-canopy.sh").read_text()
    start = s.index('MUSIC_SRC="${MUSIC_SRC:-')
    end = s.index('chown -R "$SVC_USER:$SVC_USER" "$MUSIC_DIR"', start)
    script = (f'set -euo pipefail\nlog(){{ :; }}\nwarn(){{ :; }}\nSRC_DIR="{tmp_path}"\n'
              f'MUSIC_DIR="{tmp_path / "srv"}"\nAPP_DIR=/nonexistent\n' + s[start:end])
    r = subprocess.run(["bash", "-c", script], env={"MUSIC_SRC": str(tmp_path / "none"), "PATH": "/usr/bin:/bin"},
                       capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    off, ads = tmp_path / "srv" / "offline", tmp_path / "srv" / "ads"
    assert ads.is_dir() and os.stat(ads).st_mode == os.stat(off).st_mode
    assert os.stat(ads).st_uid == os.stat(off).st_uid


# --------------------------------------------------------------------------- stored XSS via names in confirm dialogs
EVIL = "x');alert(1);('"


def _assert_safe_confirm(html, text):
    assert "onsubmit=\"return confirm(" + "'" + text.split("'")[0] not in html
    import re
    for m in re.finditer(r'on(?:submit|click)="[^"]*"', html):
        assert EVIL.split("'")[0] + "&#39;" not in m.group(0) and "alert(1)" not in m.group(0)
    assert 'data-confirm="' + text.replace("'", "&#39;") + '"' in html


def test_ads_page_confirm_is_not_inline_js(admin_client, data_dir, stub_status):
    (data_dir / "config.json").write_text(json.dumps({"ads_items": {
        EVIL + ".mp3": {"enabled": True, "pos": 0, "trim_db": 0, "plays": 0, "last_played": None}}}))
    html = admin_client.get("/ads").data.decode()
    _assert_safe_confirm(html, f"Delete {EVIL}.mp3 from the box?")


def test_playlist_confirm_is_not_inline_js(admin_client, ui_mod, monkeypatch):
    monkeypatch.setattr(ui_mod, "read_config", lambda: {"radio": [{"name": EVIL, "ref": "http://x"}]})
    html = admin_client.get("/sources").data.decode()
    _assert_safe_confirm(html, f"Remove {EVIL}?")


def test_user_confirm_is_not_inline_js(admin_client, ui_mod):
    from werkzeug.security import generate_password_hash
    u = ui_mod.load_ui()
    u["users"][EVIL] = {"hash": generate_password_hash("xxxxxxxx12"), "admin": False, "v": "z", "created": 0}
    ui_mod.save_ui(u)
    try:
        html = admin_client.get("/users").data.decode()
    finally:
        u["users"].pop(EVIL)
        ui_mod.save_ui(u)
    _assert_safe_confirm(html, f"Delete {EVIL}? They lose access right away.")


def test_base_has_data_confirm_listener(admin_client):
    assert "dataset.confirm" in admin_client.get("/users").data.decode()
