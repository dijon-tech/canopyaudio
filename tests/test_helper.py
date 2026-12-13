import fcntl
import hashlib
import importlib.util
import json
import subprocess
import sys
from pathlib import Path

import pytest

from conftest import FakeResponse, FakeSession, api_release

ROOT = Path(__file__).resolve().parent.parent
TAG_URL = "https://api.github.com/repos/dijon-tech/canopyaudio/releases/tags/v{v}"
DL = "https://github.com/dijon-tech/canopyaudio/releases/download/v{v}/"


@pytest.fixture(scope="session")
def H(extracted):
    path = extracted["/usr/local/sbin/canopy-update"]
    spec = importlib.util.spec_from_loader("canopy_update", importlib.machinery.SourceFileLoader("canopy_update", str(path)))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class Run:
    def __init__(self, rc=0):
        self.calls, self.rc = [], rc

    def __call__(self, argv, **kw):
        self.calls.append(list(argv))
        return subprocess.CompletedProcess(argv, self.rc, "", "")


def installer_bytes(v):
    return f'#!/bin/bash\nset -e\nCANOPY_VERSION="{v}"\necho hi\n'.encode()


def make_env(H, tmp_path, installed="3.4.0", channel="stable", release=None, body=None, sha=None,
             free=10 * 1024 ** 3, unit=False, routes=None):
    """A sandboxed Env: the box is on `installed`; GitHub serves `release` (version, prerelease)."""
    (tmp_path / "work").mkdir(exist_ok=True)
    (tmp_path / "VERSION").write_text(installed + "\n")
    (tmp_path / "REPO").write_text("dijon-tech/canopyaudio\n")
    (tmp_path / "config.json").write_text(json.dumps({"update_channel": channel}))
    r = {}
    if release:
        v, pre = release
        data = body if body is not None else installer_bytes(v)
        digest = sha if sha is not None else hashlib.sha256(data).hexdigest()
        r[TAG_URL.format(v=v)] = FakeResponse(200, api_release(v, prerelease=pre))
        r[DL.format(v=v) + "install-canopy.sh"] = FakeResponse(200, content=data)
        r[DL.format(v=v) + "install-canopy.sh.sha256"] = FakeResponse(200, content=f"{digest}  install-canopy.sh\n".encode())
    r.update(routes or {})
    return H.Env(work=tmp_path / "work", status_file=tmp_path / "update-status.json", lock=tmp_path / "lock",
                 version_file=tmp_path / "VERSION", repo_file=tmp_path / "REPO", config_file=tmp_path / "config.json",
                 log=tmp_path / "update.log", session=FakeSession(r), run=Run(), free_bytes=lambda p: free,
                 unit_active=lambda prefix: unit)


def call(H, argv, env, capsys):
    rc = H.main(argv, env)
    line = capsys.readouterr().out.strip().splitlines()[-1]
    return rc, json.loads(line)


def status(env):
    return json.loads(env.status_file.read_text())


@pytest.fixture
def env_good(H, tmp_path):
    return make_env(H, tmp_path, release=("3.4.1", False))


def test_rejects_bad_version(H, env_good, capsys):
    rc, j = call(H, ["apply", "3.4.0;id"], env_good, capsys)
    assert rc != 0 and j == {"ok": False, "error": "that isn't a valid version"}


@pytest.mark.parametrize("v", ["3.3.9", "3.4.0", "3.4.0-test.5"])
def test_rejects_downgrade_and_same(H, tmp_path, capsys, v):
    env = make_env(H, tmp_path, release=(v, False))
    assert call(H, ["apply", v], env, capsys)[1]["error"] == "already on 3.4.0 — nothing newer to install"


def test_rejects_prerelease_on_stable(H, tmp_path, capsys):
    env = make_env(H, tmp_path, release=("3.4.1-test.1", True))
    assert call(H, ["apply", "3.4.1-test.1"], env, capsys)[1]["error"] == "beta releases are off on this box"
    assert not env.run.calls


def test_prerelease_allowed_on_test_channel(H, tmp_path, capsys):
    env = make_env(H, tmp_path, channel="test", release=("3.4.1-test.1", True))
    assert call(H, ["apply", "3.4.1-test.1"], env, capsys)[1]["ok"] is True


@pytest.mark.parametrize("ch", ["beta", "test"])        # "test" = saved by boxes before beta releases
def test_beta_allowed_on_beta_channel(H, tmp_path, capsys, ch):
    env = make_env(H, tmp_path, channel=ch, release=("3.4.1-beta.1", True))
    assert call(H, ["apply", "3.4.1-beta.1"], env, capsys)[1]["ok"] is True


def test_beta_rejected_on_stable(H, tmp_path, capsys):
    env = make_env(H, tmp_path, release=("3.4.1-beta.1", True))
    assert call(H, ["apply", "3.4.1-beta.1"], env, capsys)[1]["error"] == "beta releases are off on this box"


def test_checksum_mismatch_installs_nothing(H, tmp_path, capsys):
    env = make_env(H, tmp_path, release=("3.4.1", False), sha="0" * 64)
    j = call(H, ["apply", "3.4.1"], env, capsys)[1]
    assert j["error"] == "download didn't match its checksum" and not env.run.calls
    assert status(env)["state"] == "failed"


def test_version_mismatch(H, tmp_path, capsys):
    env = make_env(H, tmp_path, release=("3.4.1", False), body=installer_bytes("3.4.2"))
    j = call(H, ["apply", "3.4.1"], env, capsys)[1]
    assert j["error"] == "the downloaded installer is for 3.4.2, not 3.4.1"
    assert not [c for c in env.run.calls if c[0] == "systemd-run"]


def test_second_run_while_locked(H, env_good, capsys):
    with open(env_good.lock, "w") as f:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        assert call(H, ["apply", "3.4.1"], env_good, capsys)[1]["error"] == "an update is already running"


def test_second_run_while_installer_running(H, tmp_path, capsys):
    env = make_env(H, tmp_path, release=("3.4.1", False), unit=True)
    env.status_file.write_text(json.dumps({"state": "installing", "version": "3.4.1"}))
    assert call(H, ["apply", "3.4.1"], env, capsys)[1]["error"] == "an update is already running"


def test_missing_asset(H, tmp_path, capsys):                      # Review Focus 1
    url = TAG_URL.format(v="3.4.1")
    env = make_env(H, tmp_path, routes={url: FakeResponse(200, api_release("3.4.1", assets=("install-canopy.sh",)))})
    assert call(H, ["apply", "3.4.1"], env, capsys)[1]["error"] == "this release is missing its installer"


def test_github_unreachable(H, tmp_path, capsys):
    import requests
    env = make_env(H, tmp_path, routes={TAG_URL.format(v="3.4.1"): requests.ConnectionError("down")})
    assert call(H, ["apply", "3.4.1"], env, capsys)[1]["error"] == "couldn't reach GitHub — try again"


def test_low_disk(H, tmp_path, capsys):                           # Review Focus 3
    env = make_env(H, tmp_path, release=("3.4.1", False), free=100 * 1024 ** 2)
    assert call(H, ["apply", "3.4.1"], env, capsys)[1]["error"] == "not enough disk space for the update"


def test_interrupted_update_reported(H, tmp_path, capsys):          # Review Focus 2
    env = make_env(H, tmp_path, unit=False)
    env.status_file.write_text(json.dumps({"state": "installing", "version": "3.4.1"}))
    j = call(H, ["status"], env, capsys)[1]
    assert j["state"] == "failed" and j["error"] == "update was interrupted, try again"


def test_status_idle_when_never_run(H, tmp_path, capsys):
    assert call(H, ["status"], make_env(H, tmp_path), capsys)[1]["state"] == "idle"


def test_runs_detached_with_music_guard(H, env_good, capsys):
    j = call(H, ["apply", "3.4.1"], env_good, capsys)[1]
    assert j == {"ok": True, "status": "installing", "version": "3.4.1"}
    argv = env_good.run.calls[-1]
    assert argv[0] == "systemd-run" and "--collect" in argv
    assert "--setenv=MUSIC_SRC=/var/lib/canopy-update/no-music-folder" in argv
    assert "--setenv=CANOPY_UPDATE=1" in argv and "--setenv=ASSUME_YES=1" in argv
    assert any(a.startswith("--unit=canopy-update-") for a in argv)
    assert status(env_good)["state"] == "installing" and status(env_good)["version"] == "3.4.1"
    assert (env_good.work / "install-canopy.sh").read_bytes() == installer_bytes("3.4.1")


def test_keeps_previous_installer(H, env_good, capsys):
    (env_good.work / "installer-current.sh").write_text("old")
    call(H, ["apply", "3.4.1"], env_good, capsys)
    assert (env_good.work / "installer-previous.sh").read_text() == "old"


def test_never_uses_url_from_argv(H, env_good, capsys):
    assert call(H, ["apply", "3.4.1", "https://evil/x.sh"], env_good, capsys)[1]["ok"] is False
    assert not env_good.run.calls


def test_download_must_come_from_the_repo(H, tmp_path, capsys):
    item = api_release("3.4.1")
    for a in item["assets"]:
        a["browser_download_url"] = "https://evil.example/" + a["name"]
    env = make_env(H, tmp_path, routes={TAG_URL.format(v="3.4.1"): FakeResponse(200, item)})
    assert call(H, ["apply", "3.4.1"], env, capsys)[1]["error"] == "this release is missing its installer"


def test_finish_ok_and_fail(H, env_good, capsys, monkeypatch):
    monkeypatch.delenv("SUDO_USER", raising=False)
    call(H, ["apply", "3.4.1"], env_good, capsys)
    env_good.log.write_text("\n".join(f"line {i}" for i in range(30)))
    H.main(["_finish", "fail"], env_good)
    s = status(env_good)
    assert s["state"] == "failed" and s["log_tail"] == [f"line {i}" for i in range(10, 30)]
    H.main(["_finish", "ok"], env_good)
    assert status(env_good)["state"] == "done" and status(env_good)["version"] == "3.4.1"


def test_finish_refused_via_sudo(H, env_good, monkeypatch, capsys):
    monkeypatch.setenv("SUDO_USER", "streamer")
    assert H.main(["_finish", "ok"], env_good) != 0


def test_sudoers_line_in_installer():
    assert ("NOPASSWD: /usr/local/sbin/canopy-update apply *, /usr/local/sbin/canopy-update status"
            in (ROOT / "install-canopy.sh").read_text())


# --------------------------------------------------------------------------- final-review fixes
def test_status_lives_in_root_owned_dir(H):                       # Critical 1
    e = H.Env()
    assert e.status_file.parent == e.work == Path("/var/lib/canopy-update")


def test_write_status_never_follows_a_symlink(H, env_good, tmp_path):   # Critical 1
    target = tmp_path / "victim"
    target.write_text("precious")
    Path(str(env_good.status_file) + ".tmp").symlink_to(target)
    H.write_status(env_good, "downloading", version="3.4.1")
    assert target.read_text() == "precious"
    assert json.loads(env_good.status_file.read_text())["state"] == "downloading"


def test_read_status_ignores_non_regular_file(H, env_good):
    import os
    os.mkfifo(env_good.status_file)
    assert H.read_status(env_good) == {"state": "idle"}


def test_helper_runs_without_requests(extracted):                  # Critical 2
    helper = extracted["/usr/local/sbin/canopy-update"]
    app = helper.parents[3] / "opt" / "streamer"
    code = (f"import sys; sys.path.insert(0, {str(app)!r}); import runpy; "
            f"m = runpy.run_path({str(helper)!r}); "
            "assert isinstance(m['Env']().session, m['UrllibSession']); "
            "assert 'requests' not in sys.modules; print('ok')")
    r = subprocess.run([sys.executable, "-I", "-S", "-c", code], capture_output=True, text=True)
    assert r.returncode == 0 and r.stdout.strip() == "ok", r.stderr


def test_urllib_session_against_local_server(H):
    import http.server
    import threading

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/ok":
                body = b'{"a": 1}'
                self.send_response(200)
                self.send_header("X-Test", "yes")
                self.end_headers()
                self.wfile.write(body)
            else:
                self.send_response(404)
                self.end_headers()

        def log_message(self, *a):
            pass

    srv = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{srv.server_port}"
    s = H.UrllibSession()
    r = s.get(base + "/ok", headers={"User-Agent": "t"}, timeout=5)
    assert r.status_code == 200 and r.json() == {"a": 1} and r.headers.get("X-Test") == "yes"
    assert b"".join(s.get(base + "/ok", timeout=5, stream=True).iter_content(2)) == b'{"a": 1}'
    assert s.get(base + "/missing", timeout=5).status_code == 404
    srv.shutdown()


def test_retry_same_version_after_failure(H, tmp_path, capsys):   # Important 1
    env = make_env(H, tmp_path, installed="3.4.1", release=("3.4.1", False))
    env.status_file.write_text(json.dumps({"state": "failed", "version": "3.4.1", "error": "x"}))
    assert call(H, ["apply", "3.4.1"], env, capsys)[1]["ok"] is True


def test_same_version_still_refused_when_last_update_succeeded(H, tmp_path, capsys):
    env = make_env(H, tmp_path, installed="3.4.1", release=("3.4.1", False))
    env.status_file.write_text(json.dumps({"state": "done", "version": "3.4.1"}))
    assert call(H, ["apply", "3.4.1"], env, capsys)[1]["error"] == "already on 3.4.1 — nothing newer to install"


def test_instant_installer_failure_is_not_overwritten(H, env_good, capsys, monkeypatch):   # Important 2
    monkeypatch.delenv("SUDO_USER", raising=False)
    real = env_good.run

    def run(argv, **kw):
        r = real(argv, **kw)
        if argv[0] == "systemd-run":
            H.finish("fail", env_good)          # installer died before systemd-run even returned
        return r
    env_good.run = run
    call(H, ["apply", "3.4.1"], env_good, capsys)
    assert status(env_good)["state"] == "failed"


def test_update_keeps_custom_repo(H, tmp_path, capsys):            # Important 3
    env = make_env(H, tmp_path)
    env.repo_file.write_text("someone/fork\n")
    tag = "https://api.github.com/repos/someone/fork/releases/tags/v3.4.1"
    dl = "https://github.com/someone/fork/releases/download/v3.4.1/"
    data = installer_bytes("3.4.1")
    item = api_release("3.4.1")
    for a in item["assets"]:
        a["browser_download_url"] = dl + a["name"]
    env.session = FakeSession({tag: FakeResponse(200, item), dl + "install-canopy.sh": FakeResponse(200, content=data),
                               dl + "install-canopy.sh.sha256": FakeResponse(200, content=(hashlib.sha256(data).hexdigest() + "  x\n").encode())})
    assert call(H, ["apply", "3.4.1"], env, capsys)[1]["ok"] is True
    assert "--setenv=CANOPY_REPO=someone/fork" in env.run.calls[-1]


# --------------------------------------------------------------------------- back to stable from a beta
LIST = "https://api.github.com/repos/dijon-tech/canopyaudio/releases?per_page=20"


def rollback_env(H, tmp_path, channel="stable", listed=(("3.4.1", False), ("3.4.0", False), ("26.12.1301-beta.1", True)),
                 target=("3.4.1", False)):
    return make_env(H, tmp_path, installed="26.12.1301-beta.1", channel=channel, release=target,
                    routes={LIST: FakeResponse(200, [api_release(v, prerelease=p) for v, p in listed])})


def test_beta_box_can_go_back_to_newest_stable(H, tmp_path, capsys):
    env = rollback_env(H, tmp_path)
    rc, j = call(H, ["apply", "3.4.1"], env, capsys)
    assert rc == 0 and j["ok"] is True and status(env)["state"] == "installing"
    assert "== back to stable 26.12.1301-beta.1 -> 3.4.1" in env.log.read_text()


def test_rollback_only_to_the_newest_stable(H, tmp_path, capsys):
    env = rollback_env(H, tmp_path, target=("3.4.0", False))
    assert call(H, ["apply", "3.4.0"], env, capsys)[1]["error"] == "a beta can only go back to the newest stable release"
    assert not env.run.calls


def test_no_rollback_while_betas_are_on(H, tmp_path, capsys):
    env = rollback_env(H, tmp_path, channel="beta")
    assert "nothing newer" in call(H, ["apply", "3.4.1"], env, capsys)[1]["error"]


def test_no_rollback_to_an_older_beta(H, tmp_path, capsys):
    env = rollback_env(H, tmp_path, target=("26.12.1001-test.1", True))
    assert "nothing newer" in call(H, ["apply", "26.12.1001-test.1"], env, capsys)[1]["error"]


def test_stable_box_still_cannot_downgrade(H, tmp_path, capsys):
    env = make_env(H, tmp_path, installed="3.4.1", release=("3.4.0", False),
                   routes={LIST: FakeResponse(200, [api_release("3.4.0")])})
    assert "nothing newer" in call(H, ["apply", "3.4.0"], env, capsys)[1]["error"]
