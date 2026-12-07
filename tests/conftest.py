import os
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
INSTALLER = ROOT / "install-canopy.sh"
sys.path.insert(0, str(ROOT / "tools"))


@pytest.fixture(scope="session")
def extracted(tmp_path_factory):
    from extract import extract
    out = tmp_path_factory.mktemp("extracted")
    files = extract(INSTALLER, out)
    app_dir = str(out / "opt" / "streamer")
    if app_dir not in sys.path:
        sys.path.insert(0, app_dir)
    return files


@pytest.fixture(scope="session")
def app_env(extracted, tmp_path_factory):
    data = tmp_path_factory.mktemp("data")
    os.environ["STREAMER_DATA"] = str(data)
    os.environ.setdefault("CANOPY_NET_HELPER", str(data / "no-net-helper"))
    return data


# --------------------------------------------------------------------------- web UI clients
@pytest.fixture(scope="session")
def ui_mod(app_env):
    import ui
    from werkzeug.security import generate_password_hash
    u = ui.load_ui()
    u["users"] = {
        "admin": {"hash": generate_password_hash("adminpass1"), "admin": True, "v": "a1", "created": 0},
        "bob": {"hash": generate_password_hash("bobpass12"), "admin": False, "v": "b1", "created": 0},
    }
    ui.save_ui(u)
    ui.app.config["TESTING"] = True
    return ui


@pytest.fixture(autouse=True)
def _stub_engine(request, monkeypatch):
    if "ui_mod" not in request.fixturenames:
        return
    ui = request.getfixturevalue("ui_mod")
    monkeypatch.setattr(ui, "eng_status", lambda: {})
    monkeypatch.setattr(ui, "eng", lambda action, timeout=30, **kw: {"ok": True, "sinks": [], "settings": {}})


class _Client:
    """Flask test client that logs in and sends the CSRF header on every POST."""

    def __init__(self, ui, user, pw, csrf=True):
        self.c = ui.app.test_client()
        r = self.c.post("/login", data={"username": user, "password": pw})
        assert r.status_code == 302, r.data[:300]
        self.csrf = csrf

    def _token(self):
        with self.c.session_transaction() as s:
            if "csrf" not in s:
                s["csrf"] = "t0ken"
            return s["csrf"]

    def get(self, path, **kw):
        return self.c.get(path, **kw)

    def post(self, path, headers=None, **kw):
        h = dict(headers or {})
        h.setdefault("X-Requested-With", "fetch")
        if self.csrf:
            h["X-CSRF"] = self._token()
        return self.c.post(path, headers=h, **kw)


@pytest.fixture
def admin_client(ui_mod):
    return _Client(ui_mod, "admin", "adminpass1")


@pytest.fixture
def admin_client_nocsrf(ui_mod):
    return _Client(ui_mod, "admin", "adminpass1", csrf=False)


@pytest.fixture
def user_client(ui_mod):
    return _Client(ui_mod, "bob", "bobpass12")


@pytest.fixture
def version_file(ui_mod, tmp_path, monkeypatch):
    p = tmp_path / "VERSION"
    p.write_text("3.4.0\n")
    monkeypatch.setattr(ui_mod, "APP_VERSION", ui_mod.read_version(str(p)))
    return p


@pytest.fixture
def admin_client_with_version_text(ui_mod, tmp_path, monkeypatch):
    def make(text):
        p = tmp_path / "VERSION"
        p.write_text(text)
        monkeypatch.setattr(ui_mod, "APP_VERSION", ui_mod.read_version(str(p)))
        return _Client(ui_mod, "admin", "adminpass1")
    return make
