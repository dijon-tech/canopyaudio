import re
from pathlib import Path

INST = Path(__file__).resolve().parent.parent / "install-canopy.sh"
VER = re.compile(r'^CANOPY_VERSION="([0-9]+\.[0-9]+\.[0-9]+(-test\.[0-9]+)?)"$', re.M)


def test_installer_has_one_version_line():
    assert len(VER.findall(INST.read_text())) == 1


def test_installer_writes_version_file():
    assert 'printf \'%s\\n\' "$CANOPY_VERSION" > "$APP_DIR/VERSION"' in INST.read_text()


def test_installer_writes_repo_file():
    assert 'printf \'%s\\n\' "$CANOPY_REPO" > "$APP_DIR/REPO"' in INST.read_text()


def test_repo_default():
    assert 'CANOPY_REPO="${CANOPY_REPO:-dijon-tech/canopyaudio}"' in INST.read_text()


def test_header_has_no_hardcoded_version():
    assert "Canopy Audio 3.3" not in INST.read_text()


def test_installer_keeps_a_copy_of_itself():
    assert "/var/lib/canopy-update/installer-current.sh" in INST.read_text()


def test_engine_version_comes_from_version_file(extracted):
    src = extracted["/opt/streamer/engine.py"].read_text()
    assert 'VERSION = "3.3.0"' not in src
    assert "/opt/streamer/VERSION" in src


def _music_block():
    s = INST.read_text()
    start = s.index('MUSIC_SRC="${MUSIC_SRC:-')
    end = s.index('chown -R "$SVC_USER:$SVC_USER" "$MUSIC_DIR"', start)
    return s[start:end]


def test_update_never_mirrors_music(tmp_path):
    import subprocess
    src = tmp_path / "usb"
    (src / "Music Offline").mkdir(parents=True)
    (src / "Music Offline" / "a.mp3").write_bytes(b"x")
    off = tmp_path / "srv" / "offline"
    (off / "Uploaded").mkdir(parents=True)
    (off / "old.mp3").write_bytes(b"o")
    (off / "Uploaded" / "u.mp3").write_bytes(b"u")
    marker = tmp_path / "rsync-called"
    script = (f'set -euo pipefail\nlog(){{ :; }}\nwarn(){{ :; }}\nrsync(){{ touch "{marker}"; }}\n'
              f'SRC_DIR="{src}"\nMUSIC_DIR="{tmp_path / "srv"}"\nAPP_DIR=/nonexistent\n' + _music_block())
    r = subprocess.run(["bash", "-c", script], env={"MUSIC_SRC": "/var/lib/canopy-update/no-music-folder",
                                                    "PATH": "/usr/bin:/bin"}, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    assert (off / "old.mp3").exists() and (off / "Uploaded" / "u.mp3").exists()
    assert not marker.exists()


def test_usb_install_still_mirrors(tmp_path):
    """Control: with no MUSIC_SRC override and a Music Offline folder present, the mirror runs."""
    import subprocess
    src = tmp_path / "usb"
    (src / "Music Offline").mkdir(parents=True)
    (src / "Music Offline" / "a.mp3").write_bytes(b"x")
    marker = tmp_path / "rsync-called"
    script = (f'set -euo pipefail\nlog(){{ :; }}\nwarn(){{ :; }}\nrsync(){{ touch "{marker}"; }}\n'
              f'SRC_DIR="{src}"\nMUSIC_DIR="{tmp_path / "srv"}"\nAPP_DIR=/nonexistent\n'
              + _music_block().replace('"$APP_DIR/venv/bin/python"', "true"))
    r = subprocess.run(["bash", "-c", script], env={"PATH": "/usr/bin:/bin"}, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    assert marker.exists()


def test_version_written_late_just_before_restart():               # Important 1
    s = INST.read_text()
    w = s.index('printf \'%s\\n\' "$CANOPY_VERSION" > "$APP_DIR/VERSION"')
    assert s.index("# keep a copy of this installer") < w
    assert s.index("systemctl enable --now avahi-daemon.service") < w
    assert w < s.index("systemctl restart streamer-engine.service streamer-ui.service")


def test_readme_does_not_promise_usb_logo():
    readme = (INST.parent / "README.md").read_text()
    assert "the theme and logo, and every song" not in readme


def test_engine_status_reports_update_settings(extracted):
    """The web page reads the channel from the engine's /status "settings"; the switch is useless otherwise."""
    import re
    src = extracted["/opt/streamer/engine.py"].read_text()
    m = re.search(r'"settings": \{k: cfg\[k\] for k in \(([^)]*)\)\}', src)
    keys = re.findall(r'"([a-z_]+)"', m.group(1))
    assert "update_channel" in keys and "update_daily_check" in keys
