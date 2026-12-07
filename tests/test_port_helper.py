"""canopy-port: the root helper that moves the web page to another port (System -> Theme)."""
import importlib.machinery
import importlib.util
import subprocess

import pytest


@pytest.fixture(scope="session")
def P(extracted):
    path = extracted["/usr/local/sbin/canopy-port"]
    loader = importlib.machinery.SourceFileLoader("canopy_port", str(path))
    spec = importlib.util.spec_from_loader("canopy_port", loader)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@pytest.fixture(scope="session")
def ui_unit_text(extracted):
    """The streamer-ui unit exactly as the installer writes it, on port 27."""
    text = extracted["/etc/systemd/system/streamer-ui.service"].read_text()
    return text.replace("__PORT__", "27").replace("__MDNS__", "jakemusic")


MDNS_UNIT = """[Unit]
Description=Canopy Audio - announce the friendly .local name on the LAN

[Service]
ExecStart=/usr/local/sbin/streamer-mdns-alias jakemusic 27
Restart=always
"""

AVAHI = """<?xml version="1.0" standalone='no'?>
<service-group>
  <name replace-wildcards="yes">Canopy Audio on %h</name>
  <service><type>_http._tcp</type><port>27</port><txt-record>path=/</txt-record></service>
</service-group>
"""


def ss(stdout):
    def run(argv, **kw):
        return subprocess.CompletedProcess(argv, 0, stdout, "")
    return run


# --------------------------------------------------------------------------- parse_port
@pytest.mark.parametrize("bad", ["0", "65536", "abc", "", "80; rm -rf /", "-5", "8.0"])
def test_parse_port_rejects_junk(P, bad):
    with pytest.raises(P.Fail, match="1 to 65535"):
        P.parse_port(bad)


@pytest.mark.parametrize("port,who", [(8701, "engine"), (7000, "AirPlay"), (3678, "Spotify")])
def test_parse_port_rejects_reserved(P, port, who):
    with pytest.raises(P.Fail, match=who):
        P.parse_port(str(port))


def test_parse_port_ok(P):
    assert P.parse_port("80") == 80
    assert P.parse_port(" 8090 ") == 8090


# --------------------------------------------------------------------------- port_owner
def test_owner_free(P):
    assert P.port_owner(80, ss("")) == ""


def test_owner_detects_ipv6_listener(P):                          # Review Focus 4
    line = 'LISTEN 0 511 [::]:80 [::]:* users:(("nginx",pid=812,fd=6))\n'
    assert P.port_owner(80, ss(line)) == "nginx"


def test_owner_unnamed_listener(P):
    assert P.port_owner(80, ss("LISTEN 0 511 0.0.0.0:80 0.0.0.0:*\n")) == "another program"


def test_owner_asks_ss_for_that_port(P):
    seen = []

    def run(argv, **kw):
        seen.append(argv)
        return subprocess.CompletedProcess(argv, 0, "", "")
    P.port_owner(8090, run)
    assert seen == [["ss", "-Hltnp", "sport = :8090"]]


# --------------------------------------------------------------------------- rewrites
def test_set_ui_port(P, ui_unit_text):
    out = P.set_ui_port(ui_unit_text, 80)
    assert "Environment=STREAMER_UI_PORT=80\n" in out
    assert out.replace("STREAMER_UI_PORT=80", "STREAMER_UI_PORT=27") == ui_unit_text
    assert P.read_ui_port(out) == 80
    assert P.read_ui_port(ui_unit_text) == 27


def test_set_mdns_port(P):
    out = P.set_mdns_port(MDNS_UNIT, 80)
    assert "ExecStart=/usr/local/sbin/streamer-mdns-alias jakemusic 80\n" in out
    assert out.replace("jakemusic 80", "jakemusic 27") == MDNS_UNIT


def test_set_avahi_port(P):
    out = P.set_avahi_port(AVAHI, 80)
    assert "<port>80</port>" in out and "<port>27</port>" not in out


@pytest.mark.parametrize("fn", ["set_ui_port", "set_mdns_port", "set_avahi_port"])
def test_set_raises_when_pattern_missing(P, fn):
    with pytest.raises(P.Fail):
        getattr(P, fn)("nothing here", 80)


def test_read_ui_port_missing(P):
    with pytest.raises(P.Fail):
        P.read_ui_port("nothing here")


# =========================================================================== actions (Task 2)
import json  # noqa: E402


class Run:
    """Fake subprocess.run: records argv; answers `ss` and `ufw status`."""

    def __init__(self, listeners=None, ufw="inactive"):
        self.calls, self.listeners, self.ufw = [], listeners or {}, ufw

    def __call__(self, argv, **kw):
        argv = list(argv)
        self.calls.append(argv)
        out = ""
        if argv[:2] == ["ss", "-Hltnp"]:
            port = int(argv[2].split(":")[1])
            if port in self.listeners:
                out = f'LISTEN 0 511 0.0.0.0:{port} 0.0.0.0:* users:(("{self.listeners[port]}",pid=1,fd=3))\n'
        elif argv[:2] == ["ufw", "status"]:
            out = f"Status: {self.ufw}\n"
        return subprocess.CompletedProcess(argv, 0, out, "")

    def has(self, *argv):
        return list(argv) in self.calls


@pytest.fixture
def box(P, tmp_path, ui_unit_text):
    """A box on port 27, files in tmp_path."""
    def make(listeners=None, ufw="inactive", now=1000.0):
        (tmp_path / "ui.service").write_text(ui_unit_text)
        (tmp_path / "mdns.service").write_text(MDNS_UNIT)
        (tmp_path / "avahi.service").write_text(AVAHI)
        run = Run(listeners, ufw)
        clock = {"t": now}
        env = P.Env(ui_unit=tmp_path / "ui.service", mdns_unit=tmp_path / "mdns.service",
                    avahi=tmp_path / "avahi.service", pending=tmp_path / "state" / "pending.json",
                    run=run, now=lambda: clock["t"])
        return env, run, clock
    return make


def ports(P, env):
    return (P.read_ui_port(env.ui_unit.read_text()),
            env.mdns_unit.read_text().split("streamer-mdns-alias jakemusic ")[1].split()[0],
            env.avahi.read_text().split("<port>")[1].split("<")[0])


def test_check_current_port_is_free_and_current(P, box):
    env, run, _ = box(listeners={27: "python"})
    r = P.check("27", env)
    assert r == {"ok": True, "port": 27, "current": True, "free": True, "owner": ""}


def test_check_reports_owner(P, box):
    env, _, _ = box(listeners={80: "nginx"})
    r = P.check("80", env)
    assert r["ok"] and not r["free"] and r["owner"] == "nginx" and not r["current"]


def test_apply_rewrites_all_three_files(P, box):
    env, _, _ = box()
    r = P.apply("80", env)
    assert r == {"ok": True, "port": 80, "old_port": 27, "seconds": 180}
    assert ports(P, env) == (80, "80", "80")
    assert json.loads(env.pending.read_text())["old_port"] == 27


def test_apply_schedules_rollback_and_ui_restart(P, box):
    env, run, _ = box()
    P.apply("80", env)
    assert run.has("systemctl", "daemon-reload")
    assert run.has("systemctl", "restart", "streamer-mdns")
    assert run.has("systemd-run", "--unit=canopy-port-rollback", "--on-active=185s",
                   "/usr/local/sbin/canopy-port", "_revert")
    last = run.calls[-1]
    assert last[0] == "systemd-run" and "--on-active=2s" in last and last[-3:] == ["systemctl", "restart", "streamer-ui"]


def test_apply_refused_while_pending(P, box):                      # Review Focus 2
    env, _, _ = box()
    P.apply("80", env)
    with pytest.raises(P.Fail, match="waiting for Keep"):
        P.apply("8090", env)
    assert ports(P, env) == (80, "80", "80")


def test_apply_same_port_refused(P, box):
    env, _, _ = box()
    with pytest.raises(P.Fail, match="Already on port 27"):
        P.apply("27", env)


def test_apply_in_use_refused_and_nothing_written(P, box):
    env, run, _ = box(listeners={80: "nginx"})
    before = [f.read_text() for f in (env.ui_unit, env.mdns_unit, env.avahi)]
    with pytest.raises(P.Fail, match="in use by nginx"):
        P.apply("80", env)
    assert [f.read_text() for f in (env.ui_unit, env.mdns_unit, env.avahi)] == before
    assert not env.pending.exists()
    assert not any(c[0] in ("systemctl", "systemd-run") for c in run.calls)


def test_ufw_rules_only_when_active(P, box):
    env, run, _ = box(ufw="inactive")
    P.apply("80", env)
    P.keep(env)
    assert not any(c[0] == "ufw" and c[1] != "status" for c in run.calls)


def test_ufw_allows_new_port_when_active(P, box):
    env, run, _ = box(ufw="active")
    P.apply("80", env)
    assert run.has("ufw", "allow", "80/tcp", "comment", "Canopy Audio web page")


def test_keep_stops_timer_and_drops_old_rule(P, box):
    env, run, _ = box(ufw="active")
    P.apply("80", env)
    assert P.keep(env) == {"ok": True, "port": 80}
    assert run.has("systemctl", "stop", "canopy-port-rollback.timer")
    assert run.has("ufw", "delete", "allow", "27/tcp")
    assert not env.pending.exists()
    assert ports(P, env) == (80, "80", "80")


def test_keep_without_pending_is_harmless(P, box):
    env, _, _ = box()
    assert P.keep(env)["ok"]


def test_revert_restores_old_port(P, box):
    env, run, _ = box(ufw="active")
    P.apply("80", env)
    r = P.revert(env)
    assert r == {"ok": True, "port": 27, "reverted": True}
    assert ports(P, env) == (27, "27", "27")
    assert not env.pending.exists()
    assert run.has("ufw", "delete", "allow", "80/tcp")
    assert run.calls[-1][-3:] == ["systemctl", "restart", "streamer-ui"]


def test_status_seconds_left(P, box):
    env, _, clock = box(now=1000.0)
    assert P.status(env) == {"ok": True, "port": 27, "pending": False, "old_port": None, "seconds_left": 0}
    P.apply("80", env)
    clock["t"] = 1100.0
    assert P.status(env) == {"ok": True, "port": 80, "pending": True, "old_port": 27, "seconds_left": 80}
    clock["t"] = 9999.0
    assert P.status(env)["seconds_left"] == 0


def test_boot_reverts_unconfirmed_change(P, box):                  # Review Focus 1
    env, _, _ = box()
    P.apply("80", env)
    assert P.boot(env)["reverted"]
    assert ports(P, env) == (27, "27", "27")


def test_boot_without_pending_does_nothing(P, box):
    env, run, _ = box()
    assert P.boot(env) == {"ok": True, "reverted": False}
    assert run.calls == []


def test_main_prints_one_json_line_on_fail(P, box, capsys):
    env, _, _ = box()
    assert P.main(["apply", "abc"], env) == 0
    lines = capsys.readouterr().out.strip().splitlines()
    assert len(lines) == 1
    out = json.loads(lines[0])
    assert out["ok"] is False and "1 to 65535" in out["error"]


@pytest.mark.parametrize("argv", [[], ["bogus"], ["apply"], ["keep", "x"]])
def test_main_rejects_bad_usage(P, box, capsys, argv):
    env, run, _ = box()
    P.main(argv, env)
    assert json.loads(capsys.readouterr().out)["ok"] is False
    assert run.calls == []


def test_boot_revert_never_waits_on_units_ordered_after_it(P, box):
    """canopy-port-boot runs Before= streamer-ui/streamer-mdns: restarting them from inside it would deadlock boot."""
    env, run, _ = box()
    P.apply("80", env)
    run.calls.clear()
    P.boot(env)
    assert run.has("systemctl", "daemon-reload")
    blocking = [c for c in run.calls if "--no-block" not in c and
                any(u in c for u in ("streamer-ui", "streamer-mdns", "avahi-daemon"))]
    assert blocking == []
    assert not any(c[0] == "systemd-run" for c in run.calls)
    assert ports(P, env) == (27, "27", "27")
