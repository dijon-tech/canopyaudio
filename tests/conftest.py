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
