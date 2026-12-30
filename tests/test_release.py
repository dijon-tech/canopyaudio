import re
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
    assert r.returncode == 0 and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(-beta\.[0-9]+)?", r.stdout.strip())


def test_workflow_requires_license_for_final():
    wf = (ROOT / ".github/workflows/release.yml").read_text()
    assert "LICENSE" in wf and "--prerelease" in wf and "release-check.sh" in wf
    assert "sha256sum install-canopy.sh > install-canopy.sh.sha256" in wf


def test_release_notes_exist():
    assert (ROOT / "docs/releases/3.4.0.md").read_text().strip()


def test_readme_has_updates_section():
    t = (ROOT / "README.md").read_text()
    assert "## Updates" in t and "installer-previous.sh" in t and "Include beta releases" in t


def test_license_present_and_names_dijontech():
    t = (ROOT / "LICENSE").read_text()
    assert "DijonTech" in t and "THIRD-PARTY.md" in t


def _build_zip(tmp_path, with_song):
    repo = tmp_path / "repo"
    shutil.copytree(ROOT, repo, ignore=shutil.ignore_patterns(".git", ".superpowers", "dist", "__pycache__", ".pytest_cache"))
    if with_song:
        (repo / "Music Offline" / "a.mp3").write_bytes(b"x")
    wf = (ROOT / ".github/workflows/release.yml").read_text()
    script = wf.split("- name: Build release files")[1].split("run: |")[1].split("- name:")[0]
    script = "\n".join(l[10:] if l.startswith(" " * 10) else l for l in script.splitlines())
    r = subprocess.run(["bash", "-euo", "pipefail", "-c", script], cwd=repo, env={"V": "9.9.9", "PATH": "/usr/bin:/bin"},
                       capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    import zipfile
    return zipfile.ZipFile(repo / "dist" / "canopy-audio-9.9.9-usb.zip").namelist()


@pytest.mark.skipif(shutil.which("zip") is None, reason="zip not installed")
def test_usb_zip_leaves_out_empty_music_folder(tmp_path):
    names = _build_zip(tmp_path, with_song=False)
    assert "install-canopy.sh" in names and not any(n.startswith("Music Offline") for n in names)


@pytest.mark.skipif(shutil.which("zip") is None, reason="zip not installed")
def test_usb_zip_includes_music_when_songs_exist(tmp_path):
    assert "Music Offline/a.mp3" in _build_zip(tmp_path, with_song=True)


def test_release_can_be_started_from_the_actions_tab():
    wf = (ROOT / ".github/workflows/release.yml").read_text()
    assert "workflow_dispatch:" in wf
    assert '--target "$GITHUB_SHA"' in wf                    # gh creates the tag at this commit
    assert "refs/heads/main" in wf                           # button only publishes from main
    assert 'docs/releases/${V%%-*}.md' in wf                 # beta releases reuse the X.Y.Z notes


# --------------------------------------------------------------------------- Run workflow from a branch (test builds only)
def _tag_step(repo, ref, event="workflow_dispatch"):
    wf = (ROOT / ".github/workflows/release.yml").read_text()
    script = wf.split("- name: Tag matches CANOPY_VERSION")[1].split("run: |")[1].split("- name:")[0]
    script = "\n".join(l[10:] if l.startswith(" " * 10) else l for l in script.splitlines())
    out = repo / "gh_output"
    out.write_text("")
    r = subprocess.run(["bash", "-e", "-c", script], cwd=repo, capture_output=True, text=True,
                       env={"PATH": "/usr/bin:/bin", "GITHUB_EVENT_NAME": event, "GITHUB_REF": ref,
                            "GITHUB_REF_NAME": ref.rsplit("/", 1)[-1], "GITHUB_OUTPUT": str(out)})
    return r, out.read_text()


def test_test_build_can_run_from_a_branch(repo_with):
    r, out = _tag_step(repo_with("3.4.1-test.1"), "refs/heads/feature/3.4.1-web-port")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "tag=v3.4.1-test.1" in out and "kind=prerelease" in out


def test_beta_release_can_run_from_a_branch(repo_with):
    r, out = _tag_step(repo_with("26.12.1301-beta.1"), "refs/heads/feature/media-server")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "tag=v26.12.1301-beta.1" in out and "kind=prerelease" in out


def test_finished_release_still_needs_main(repo_with):
    r, out = _tag_step(repo_with("3.4.1"), "refs/heads/feature/3.4.1-web-port")
    assert r.returncode == 1 and "main" in r.stdout
    assert "tag=" not in out


def test_finished_release_from_main(repo_with):
    r, out = _tag_step(repo_with("3.4.1"), "refs/heads/main")
    assert r.returncode == 0 and "kind=release" in out
