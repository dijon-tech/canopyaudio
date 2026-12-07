import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "tools" / "release-check.sh"


@pytest.fixture
def repo_with(tmp_path):
    def make(version):
        (tmp_path / "tools").mkdir(exist_ok=True)
        shutil.copy(SCRIPT, tmp_path / "tools" / "release-check.sh")
        (tmp_path / "install-canopy.sh").write_text(f'#!/bin/bash\nSVC_USER=streamer\nCANOPY_VERSION="{version}"\n')
        return tmp_path
    return make


def run(repo, tag):
    return subprocess.run(["bash", "tools/release-check.sh", tag], cwd=repo, capture_output=True, text=True)


def test_tag_matches_test_build(repo_with):
    r = run(repo_with("3.4.0-test.1"), "v3.4.0-test.1")
    assert r.returncode == 0 and r.stdout.strip() == "prerelease"


def test_final_tag_is_release(repo_with):
    r = run(repo_with("3.4.0"), "v3.4.0")
    assert r.returncode == 0 and r.stdout.strip() == "release"


def test_tag_mismatch_fails(repo_with):
    r = run(repo_with("3.4.0"), "v3.4.1")
    assert r.returncode == 1 and "tag v3.4.1 does not match CANOPY_VERSION 3.4.0" in r.stderr


@pytest.mark.parametrize("tag", ["3.4.0", "v3.4", "v3.4.0-beta", "v3.4.0;id"])
def test_bad_tag_fails(repo_with, tag):
    assert run(repo_with("3.4.0"), tag).returncode == 1


def test_real_installer_version_is_valid():
    r = subprocess.run(["bash", "tools/release-check.sh", "--print-version"], cwd=ROOT, capture_output=True, text=True)
    assert r.returncode == 0 and r.stdout.strip().startswith("3.4.0")


def test_workflow_requires_license_for_final():
    wf = (ROOT / ".github/workflows/release.yml").read_text()
    assert "LICENSE" in wf and "--prerelease" in wf and "release-check.sh" in wf
    assert "sha256sum install-canopy.sh > install-canopy.sh.sha256" in wf


def test_release_notes_exist():
    assert (ROOT / "docs/releases/3.4.0.md").read_text().strip()


def test_readme_has_updates_section():
    t = (ROOT / "README.md").read_text()
    assert "## Updates" in t and "installer-previous.sh" in t and "Include test builds" in t
