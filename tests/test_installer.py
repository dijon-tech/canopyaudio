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
