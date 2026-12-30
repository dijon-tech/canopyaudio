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
    os.environ["STREAMER_RUN"] = str(data / "run")          # CI runs as a normal user: no /run/streamer
    os.environ["STREAMER_OFFLINE_DIR"] = str(data / "offline")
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


# --------------------------------------------------------------------------- GitHub API fakes
def api_release(version, prerelease=False, draft=False, body="notes", assets=("install-canopy.sh", "install-canopy.sh.sha256")):
    base = f"https://github.com/dijon-tech/canopyaudio/releases/download/v{version}/"
    return {"tag_name": f"v{version}", "draft": draft, "prerelease": prerelease,
            "published_at": "2026-12-07T12:00:00Z", "body": body,
            "assets": [{"name": a, "browser_download_url": base + a} for a in assets]}


@pytest.fixture
def api_items():
    return [api_release("3.4.0"), api_release("3.4.1-test.1", prerelease=True), api_release("3.3.9")]


@pytest.fixture
def api_items_broken():
    return [api_release("3.4.0"), api_release("3.4.1", draft=True),
            api_release("3.4.2", assets=("install-canopy.sh",)), api_release("3.4.3", assets=()),
            {**api_release("9.9.9"), "tag_name": "nightly"}]


@pytest.fixture
def api_items_huge_notes():
    return [api_release("3.4.0", body="x" * 10000)]


class FakeResponse:
    def __init__(self, status=200, payload=None, headers=None, content=b""):
        self.status_code, self._payload, self.headers, self.content = status, payload, headers or {}, content

    def json(self):
        if self._payload is None:
            raise ValueError("no json")
        return self._payload

    def iter_content(self, chunk_size=65536):
        for i in range(0, len(self.content), chunk_size):
            yield self.content[i:i + chunk_size]

    def close(self):
        pass


class FakeSession:
    """Answers GETs from a {url: FakeResponse | Exception} table; records the last call."""

    def __init__(self, routes):
        self.routes, self.calls = routes, []
        self.last_url = self.last_headers = None

    def get(self, url, headers=None, timeout=None, stream=False, **kw):
        self.last_url, self.last_headers = url, headers or {}
        self.calls.append(url)
        r = self.routes.get(url)
        if r is None:
            return FakeResponse(404, {"message": "Not Found"})
        if isinstance(r, Exception):
            raise r
        return r


LIST_URL = "https://api.github.com/repos/dijon-tech/canopyaudio/releases?per_page=20"


@pytest.fixture
def fake_session_ok(api_items):
    return FakeSession({LIST_URL: FakeResponse(200, api_items)})


@pytest.fixture
def fake_session_403_ratelimit():
    return FakeSession({LIST_URL: FakeResponse(403, {"message": "API rate limit exceeded"},
                                               {"X-RateLimit-Remaining": "0"})})


# --------------------------------------------------------------------------- engine helpers
@pytest.fixture(scope="session")
def E(app_env):
    import engine
    return engine


@pytest.fixture
def cfg(E):
    """cfg(**overrides) -> deep copy of DEFAULT_CONFIG with top-level overrides."""
    def make(**kw):
        c = E.deepcopy(E.DEFAULT_CONFIG)
        c.update(kw)
        return c
    return make


class FakeClock:
    def __init__(self, t=1000.0):
        self.t = t

    def __call__(self):
        return self.t

    def advance(self, s):
        self.t += s


@pytest.fixture
def clock():
    return FakeClock()


def item(**kw):
    """A default ads_items entry with overrides."""
    d = {"enabled": True, "pos": 0, "trim_db": 0, "plays": 0, "last_played": None, "fails": 0}
    d.update(kw)
    return d
