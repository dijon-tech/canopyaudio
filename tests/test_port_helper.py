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
