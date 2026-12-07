# Canopy Audio 3.4 — GitHub Releases and "Check for updates" Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Publish Canopy Audio to `github.com/dijon-tech/canopyaudio` with tag-driven releases, and add a System → Updates page that checks GitHub and installs a newer release with one click.

**Architecture:**
- The single `install-canopy.sh` (3.3) stays the source of truth.
- New embedded files, each written by a heredoc in the installer:
  - `/opt/streamer/updates.py`: pure version and release logic, shared by the UI and the helper.
  - `/usr/local/sbin/canopy-update`: a root helper behind one sudoers rule, built the same way as `canopy-net`.
- `ui.py` gains the Updates tab and its routes.
- A GitHub Actions workflow builds the release files from a tag.
- Tests pull the heredocs out of the installer into a temp dir and import them.

**Tech Stack:** Bash installer; Python 3.11 (Flask, requests, both already installed); pytest; GitHub Actions with `gh`; shellcheck.

**Spec:** `docs/superpowers/specs/2026-12-06-github-updates-design.md`

**Input:** the 3.3 installer (`b51732a3-install-canopy3.3.sh`, 11,302 lines). Line numbers below refer to that file.

## Global Constraints

- Repo: `dijon-tech/canopyaudio`, public. `CANOPY_REPO` defaults to `dijon-tech/canopyaudio`.
- Version format: `^[0-9]+\.[0-9]+\.[0-9]+(-test\.[0-9]+)?$`. `X.Y.Z-test.N` sorts before `X.Y.Z`. No zero-padding.
- First release: `3.4.0`; first test build: `3.4.0-test.1`.
- Releases API: `GET https://api.github.com/repos/<CANOPY_REPO>/releases?per_page=20`, with header `User-Agent: CanopyAudio/<version>`.
- Check result cache: 10 minutes. Daily check: once per 24 h at a random minute; never installs anything.
- Config key `update_channel`: `"stable"` (default) or `"test"`. Config key `update_daily_check`: `true` (default).
- Files on the box:
  - `/opt/streamer/VERSION`
  - `/var/lib/canopy-update/` (root 0755): `install-canopy.sh`, `install-canopy.sh.sha256`, `installer-current.sh`, `installer-previous.sh`
  - `/run/canopy-update.lock`
  - `/var/lib/streamer/update-status.json` (owned by `streamer`, 0644)
  - `/var/log/canopy-update.log`
- Sudoers line: `streamer ALL=(root) NOPASSWD: /usr/local/sbin/canopy-update apply *, /usr/local/sbin/canopy-update status`. The helper also rejects extra arguments and anything not matching the version regex.
- UI copy, exactly:
  - "You're running the current version, {v}."
  - "{v} is available"
  - "Couldn't reach GitHub. Check the internet connection and try again."
  - "Updating to {v}… this can take up to 30 minutes on small boxes"
  - "Updated to {v}"
- No new Python packages. Outbound HTTPS only.
- Admin-only and CSRF on every new POST, using the existing `admin_required` and the global `check_csrf`.
- Never `rsync --delete` the offline library during an update. Never change the network during an update.

## Review Focus

1. **A release with a missing file** (published by hand with no `install-canopy.sh` or no `.sha256`). The check must not offer it, and `apply` fails with "this release is missing its installer" without touching the box.
2. **Power cut or reboot mid-update.** The status file says `installing`, but no `canopy-update-*` unit is running. `status` reports `failed` / "update was interrupted, try again", so the page doesn't spin forever.
3. **Low disk on the 16 GB Chromebox.** With less than 200 MB free under `/var/lib`, `apply` fails up front with "not enough disk space for the update".
4. **`/opt/streamer/VERSION` missing or garbled** (a box upgraded from 3.3 before the UI reads it, or a hand edit). The page shows "unknown", treats the box as `0.0.0` so any release is offered, and never crashes.
5. **Release notes containing HTML or `<script>`, or huge notes.** They render as escaped text, cut to 4,000 characters.

Each has a named test in the task that owns the code.

---

## File structure

```
canopyaudio/
  install-canopy.sh                 # the product (3.3 → 3.4.0)
  README.md  LICENSE  THIRD-PARTY.md  canopy-audio-logo.svg  canopy-audio-logo-light.svg  canopy-mark.svg
  Music Offline/CREDITS.txt         # songs added by Jake
  tools/extract.py                  # heredoc extractor (tests + CI)
  tools/release-check.sh            # tag == CANOPY_VERSION, used by CI
  tests/conftest.py  tests/test_extract.py  tests/test_updates.py
  tests/test_ui_updates.py  tests/test_helper.py  tests/test_installer.py
  .github/workflows/release.yml  .github/workflows/ci.yml
  docs/releases/3.4.0.md  docs/superpowers/{specs,plans}/…
```

---

### Task 1: Import 3.3 into the repo with a heredoc test harness

**Files:**
- Create:
  - `install-canopy.sh` (verbatim copy of the 3.3 upload)
  - `tools/extract.py`
  - `tests/conftest.py`, `tests/test_extract.py`
  - `.gitignore`, `THIRD-PARTY.md`
  - the three logo SVGs (from the project docs `claude/canopy-*.svg`)
  - `Music Offline/CREDITS.txt`
  - `.github/workflows/ci.yml`
- Modify: `README.md` (replace with the project doc `claude/README.md`, updated for 3.3 features in Task 6)

**Interfaces:**
- Produces:
  - `tools/extract.py`: `extract(installer: Path, outdir: Path) -> dict[str, Path]`. Parses every `cat > <target> <<'<TAG>'` … `<TAG>` block and writes the body to `outdir / <target>.lstrip("/")`. Returns `{target: written_path}`.
  - CLI: `python tools/extract.py install-canopy.sh OUTDIR`.
  - Fixture `extracted` (session scope): the dict above for `install-canopy.sh`. It also puts `<outdir>/opt/streamer` on `sys.path`.
  - Fixture `app_env`: sets `STREAMER_DATA=<tmp>` before any import.

- [ ] **Step 1:** Copy the upload to `install-canopy.sh`, check that `sha256sum` matches the upload, and commit it alone as `import: Canopy Audio 3.3 installer`.
- [ ] **Step 2: Write the failing tests**

```python
def test_extracts_known_files(extracted):
    for t in ["/opt/streamer/engine.py", "/opt/streamer/ui.py", "/usr/local/sbin/canopy-net",
              "/opt/streamer/templates/base.html"]:
        assert t in extracted
def test_python_files_compile(extracted):
    for t, p in extracted.items():
        if t.endswith(".py") or t == "/usr/local/sbin/canopy-net":
            compile(p.read_text(), t, "exec")
def test_ui_imports(extracted, app_env):
    import ui; assert ui.app.name
```

- [ ] **Step 3:** Run `pytest tests/test_extract.py -v`. Expected: FAIL (no `tools/extract.py`).
- [ ] **Step 4:** Implement `extract()`. A target counts only when the line matches `^cat > (\S+) <<'([A-Z0-9_]+)'$` and the block ends at a line exactly equal to the tag. Unquoted heredocs (`<<EOF`, `<<EOT`) are skipped. If importing `ui` has side effects at module level that need root paths, set the env vars the code already reads (`STREAMER_DATA`, `CANOPY_NET_HELPER`) in the fixture; don't edit `ui.py`.
- [ ] **Step 5:** Run `pytest -v`, `bash -n install-canopy.sh` and `shellcheck -S error install-canopy.sh`. Expected: PASS. If shellcheck reports errors that already exist in 3.3, fix only those it flags as errors, and record them in the commit message.
- [ ] **Step 6:** Write `ci.yml`: on push and pull_request, Ubuntu 24.04, `pip install flask requests waitress pillow mutagen pytest`, `apt install shellcheck`, then the Step 5 commands. Write `THIRD-PARTY.md` listing each tool the installer downloads (go-librespot, shairport-sync, nqptp, yt-dlp, pydora, deno, mpv, PipeWire) with its upstream URL and license. Write `.gitignore` (`dist/`, `__pycache__/`, `*.pyc`, `config.json`, `*cookies*.txt`, `.env`).
- [ ] **Step 7: Secret scan.** Run `grep -nEi '(client_secret|refresh_token|password *= *["\x27][^"\x27]{4,}|BEGIN [A-Z ]*PRIVATE KEY|ghp_[A-Za-z0-9]{20,})' -r .`. Expected: only placeholder or example lines (README's `'choose-a-good-one'`). Anything else blocks the push and goes to Jake.
- [ ] **Step 8:** Commit `chore: test harness, CI, third-party notices`.

### Task 2: Version number in the installer and the UI

**Files:**
- Modify: `install-canopy.sh`
  - header lines 3–20
  - after `SVC_USER=streamer` (line 30)
  - the file-writing section, next to the `/opt/streamer/ui.py` heredoc
  - the end-of-install summary
  - the footer in `base.html` (around line 4867)
- Test: `tests/test_installer.py`, `tests/test_ui_updates.py` (footer test only)

**Interfaces:**
- Produces:
  - Installer variables `CANOPY_VERSION="3.4.0-test.1"` and `CANOPY_REPO="${CANOPY_REPO:-dijon-tech/canopyaudio}"`, both near the top. They are the only version and repo sources.
  - The installer writes `/opt/streamer/VERSION` (the version plus a newline) and `/opt/streamer/REPO`.
  - It copies itself (`$SRC_DIR/$(basename "${BASH_SOURCE[0]}")`) to `/var/lib/canopy-update/installer-current.sh` (mode 0644, root), unless it's already running from that path.
  - `ui.py`: `APP_VERSION: str` (read once at import from `os.environ.get("CANOPY_VERSION_FILE", "/opt/streamer/VERSION")`; `"unknown"` if the file is missing or doesn't match the version regex). Same pattern for `APP_REPO`.
  - `APP_VERSION` is injected into templates through `inject_user()`.
  - Footer: `Powered by … canopy audio <span class="ver">3.4.0</span>`.
  - The header comment says `Canopy Audio — installer (version: see CANOPY_VERSION below)`.

- [ ] **Step 1: Write the failing tests**

```python
VER = re.compile(r'^CANOPY_VERSION="([0-9]+\.[0-9]+\.[0-9]+(-test\.[0-9]+)?)"$', re.M)
def test_installer_has_one_version_line():
    assert len(VER.findall(Path("install-canopy.sh").read_text())) == 1
def test_installer_writes_version_file():
    assert 'printf \'%s\\n\' "$CANOPY_VERSION" > "$APP_DIR/VERSION"' in Path("install-canopy.sh").read_text()
def test_header_has_no_hardcoded_version():
    assert "Canopy Audio 3.3" not in Path("install-canopy.sh").read_text()
def test_footer_shows_version(admin_client, version_file):      # version_file writes "3.4.0"
    assert 'class="ver">3.4.0<' in admin_client.get("/settings").text
def test_garbled_version_file_shows_unknown(admin_client_with_version_text):   # Review Focus 4
    c = admin_client_with_version_text("3.4\x00junk")
    assert 'class="ver">unknown<' in c.get("/settings").text
```

Add the `admin_client`, `user_client` and `version_file` fixtures to `conftest.py`:
- `ui.json` with an `admin` user (`admin: True`) and a `bob` user (`admin: False`), created with werkzeug `generate_password_hash`
- log in through `/login`
- read `session["csrf"]` and send it as the `X-CSRF` header on every POST
- `requests` to the engine stubbed so `st` is `{}`

- [ ] **Step 2:** Run `pytest tests/test_installer.py tests/test_ui_updates.py -k "version or footer" -v`. Expected: FAIL.
- [ ] **Step 3:** Implement the installer lines and the `ui.py` / `base.html` changes above. In the `ui.py` heredoc, read `APP_VERSION` with a function `read_version(path) -> str` (the `updates.parse_version` regex lives in Task 3, so use a local `re.fullmatch` here; Task 3 changes it to import the regex from `updates`). The end-of-install summary prints `Version: $CANOPY_VERSION`.
- [ ] **Step 4:** Run `pytest -v && bash -n install-canopy.sh`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: CANOPY_VERSION, VERSION file, version in footer`.

### Task 3: `updates.py`: versions and release selection

**Files:**
- Modify: `install-canopy.sh`. Add a heredoc `cat > /opt/streamer/updates.py <<'STREAMER_EOF_UPDATES_PY'` right after the `radio_search.py` heredoc. `ui.py` imports `updates`.
- Test: `tests/test_updates.py`

**Interfaces:**
- Produces, in `updates.py`:
  - `VERSION_RE: re.Pattern`, the Global Constraints regex
  - `parse_version(s: str) -> tuple[int, int, int, int]`: `(major, minor, patch, test_n)`, with `test_n = 10**9` for a final release, so test builds sort first. Raises `ValueError` for anything `VERSION_RE` doesn't fully match. A leading `v` is stripped first.
  - `is_newer(candidate: str, installed: str) -> bool`: an `installed` that doesn't parse counts as `(0, 0, 0, 0)`.
  - `@dataclass Release`: `version: str`, `tag: str`, `prerelease: bool`, `published: str`, `notes: str`, `installer_url: str`, `sha_url: str`
  - `releases_from_api(items: list[dict]) -> list[Release]`:
    - skips drafts, tags that don't parse, and releases missing either asset (`install-canopy.sh`, `install-canopy.sh.sha256`)
    - `notes` is `body[:4000]`
  - `pick_update(releases: list[Release], installed: str, channel: str) -> Release | None`: the highest release newer than `installed`. Prereleases count only when `channel == "test"`.
  - `class UpdateCheckError(Exception)`
  - `fetch_releases(repo: str, version: str, session=None, timeout: float = 8.0) -> list[Release]`:
    - any requests exception, non-200 status, or `X-RateLimit-Remaining: 0` raises `UpdateCheckError`
    - `session` defaults to `requests`
  - `find_release(repo: str, version: str, tag_version: str, session=None) -> Release`: calls `GET /repos/{repo}/releases/tags/v{tag_version}` and raises `UpdateCheckError` if it's missing or incomplete.

- [ ] **Step 1: Write the failing tests**

```python
@pytest.mark.parametrize("a,b", [("3.4.0-test.1","3.4.0-test.2"), ("3.4.0-test.9","3.4.0"),
    ("3.4.0","3.4.1"), ("3.4.9","3.4.10"), ("3.9.0","3.10.0"), ("3.4.0","4.0.0")])
def test_ordering(a, b): assert parse_version(a) < parse_version(b) and is_newer(b, a)
@pytest.mark.parametrize("bad", ["3.4", "3.4.0-beta", "3.04.0x", "", "3.4.0;rm -rf /", "v"])
def test_rejects_bad(bad): pytest.raises(ValueError, parse_version, bad)
def test_unknown_installed_is_oldest(): assert is_newer("3.4.0", "unknown")
def test_stable_never_offers_prerelease(api_items):          # 3.4.0, 3.4.1-test.1 (prerelease)
    rs = releases_from_api(api_items); assert pick_update(rs, "3.4.0", "stable") is None
    assert pick_update(rs, "3.4.0", "test").version == "3.4.1-test.1"
def test_skips_drafts_and_missing_assets(api_items_broken):  # Review Focus 1
    assert [r.version for r in releases_from_api(api_items_broken)] == ["3.4.0"]
def test_notes_truncated(api_items_huge_notes): assert len(releases_from_api(api_items_huge_notes)[0].notes) == 4000
def test_fetch_rate_limited_raises(fake_session_403_ratelimit):
    pytest.raises(UpdateCheckError, fetch_releases, "dijon-tech/canopyaudio", "3.4.0", fake_session_403_ratelimit)
def test_fetch_sends_user_agent(fake_session_ok):
    fetch_releases("dijon-tech/canopyaudio", "3.4.0", fake_session_ok)
    assert fake_session_ok.last_headers["User-Agent"] == "CanopyAudio/3.4.0"
    assert fake_session_ok.last_url == "https://api.github.com/repos/dijon-tech/canopyaudio/releases?per_page=20"
```

Fixtures are API-shaped dicts (`tag_name`, `draft`, `prerelease`, `published_at`, `body`, `assets[{name, browser_download_url}]`) in `tests/conftest.py`.

- [ ] **Step 2:** Run `pytest tests/test_updates.py -v`. Expected: FAIL.
- [ ] **Step 3:** Implement `updates.py` with standard library + `requests` only. Switch Task 2's `read_version` to `updates.VERSION_RE`.
- [ ] **Step 4:** Run `pytest -v`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: updates module — semver, channels, GitHub releases`.

### Task 4: The `canopy-update` root helper and its install

**Files:**
- Modify: `install-canopy.sh`:
  - New heredoc `cat > /usr/local/sbin/canopy-update <<'CANOPY_UPDATE_EOF'`, placed right after the `canopy-net` heredoc and its `chmod` (line ~11008), with `chmod 0755` and root ownership.
  - Sudoers block next to the `canopy-net` one (line ~11147), validated with `visudo -cf`, in the same pattern.
  - `install -d -m 0755 -o root -g root /var/lib/canopy-update`.
  - `updates.py` must also be importable by the helper: the helper does `sys.path.insert(0, "/opt/streamer")`.
- Test: `tests/test_helper.py`

**Interfaces:**
- Consumes: `updates.find_release`, `updates.parse_version`, `updates.is_newer`, `updates.UpdateCheckError`.
- Produces: helper module functions, testable with injected paths and callables.
  - `main(argv: list[str], env: Env | None = None) -> int`
    - Prints one JSON line.
    - `status` prints the status dict.
    - `apply X` prints `{"ok": true, "status": "installing", "version": X}` or `{"ok": false, "error": "…"}`.
  - `@dataclass Env`:
    - `work: Path = /var/lib/canopy-update`
    - `status_file: Path = /var/lib/streamer/update-status.json`
    - `lock: Path = /run/canopy-update.lock`
    - `version_file: Path = /opt/streamer/VERSION`
    - `repo_file: Path = /opt/streamer/REPO`
    - `config_file: Path = /var/lib/streamer/config.json`: the channel is read from here. Confirm the real engine config path and key name in the 3.3 `engine.py` `Config` class, and use that.
    - `log: Path = /var/log/canopy-update.log`
    - `session = requests`
    - `run = subprocess.run`
    - `free_bytes = lambda p: shutil.disk_usage(p).free`
    - `unit_active = lambda prefix: <bool via systemctl list-units 'canopy-update-*' --state=active>`
  - The status file is JSON, shaped like this. It's written atomically, mode 0644, owned by `streamer`.

```json
{"state": "idle|downloading|verifying|installing|done|failed", "version": "...", "error": "...", "log_tail": ["..."], "ts": 0}
```
- Error copy:
  - "that isn't a valid version"
  - "already on {installed} — nothing newer to install"
  - "an update is already running"
  - "test builds are off on this box"
  - "this release is missing its installer"
  - "download didn't match its checksum"
  - "the downloaded installer is for {x}, not {v}"
  - "not enough disk space for the update"
  - "couldn't reach GitHub — try again"
  - "update was interrupted, try again"

`apply` order:

1. Check the version against the regex.
2. Check that it's newer than the installed version.
3. `fcntl.flock(LOCK_EX|LOCK_NB)` on the lock file.
4. Check the channel against the release's prerelease flag.
5. Check for at least 200 MB free.
6. Status → `downloading`. Empty `work/` except `installer-*.sh`, then download both assets, each with a 50 MB cap and a 60 s timeout.
7. Status → `verifying`:
   - the sha256 matches the first field of the `.sha256` file
   - `bash -n` passes
   - the file's `CANOPY_VERSION` equals `v`
8. Copy `installer-current.sh` to `installer-previous.sh`, if the current one exists.
9. Run `systemd-run --unit=canopy-update-<int(time)> --collect --property=StandardOutput=append:/var/log/canopy-update.log --property=StandardError=append:/var/log/canopy-update.log --setenv=ASSUME_YES=1 --setenv=CANOPY_UPDATE=1 --setenv=MUSIC_SRC=/var/lib/canopy-update/no-music-folder /bin/bash -c '<work>/install-canopy.sh && canopy-update _finish ok || canopy-update _finish fail'`. The path `no-music-folder` never exists, so the installer's mirror is skipped no matter what.
10. Status → `installing`.

`_finish ok|fail` is internal and runs only inside the transient unit. Sudoers doesn't allow it, and `main` also refuses it when `SUDO_USER` is set. It writes `done` with the new version, or `failed` with the last 20 log lines.

`status`: when the state is `installing` and `unit_active("canopy-update-")` is False, rewrite it as `failed` with "update was interrupted, try again".

- [ ] **Step 1: Write the failing tests** (each one builds an `Env` on `tmp_path` with a fake session that serves release JSON and asset bytes, and a fake `run` that records argv):

```python
def test_rejects_bad_version(env): assert out(main(["apply","3.4.0;id"], env))["error"] == "that isn't a valid version"
def test_rejects_downgrade_and_same(env_installed_340): ...      # "3.3.9", "3.4.0" → "already on 3.4.0 — nothing newer to install"
def test_rejects_prerelease_on_stable(env_stable_with_test_release): ...
def test_checksum_mismatch_installs_nothing(env_bad_sha): r = ...; assert r["error"].startswith("download didn't match") and not env.run.calls
def test_version_mismatch(env_installer_says_341): ...
def test_second_run_while_locked(env, held_lock): assert out(...)["error"] == "an update is already running"
def test_missing_asset(env_release_without_sha): ...              # Review Focus 1
def test_low_disk(env_free_100mb): ...                            # Review Focus 3
def test_interrupted_update_reported(env_status_installing_no_unit):   # Review Focus 2
    assert out(main(["status"], env))["state"] == "failed"
def test_runs_detached_with_music_guard(env_good):
    main(["apply","3.4.1"], env_good); argv = env_good.run.calls[-1]
    assert argv[0] == "systemd-run" and "--setenv=MUSIC_SRC=/var/lib/canopy-update/no-music-folder" in argv
    assert "--setenv=CANOPY_UPDATE=1" in argv and status(env_good)["state"] == "installing"
def test_never_uses_url_from_argv(env_good): assert out(main(["apply","3.4.1","https://evil/x.sh"], env_good))["ok"] is False
def test_sudoers_line_in_installer():
    assert "NOPASSWD: /usr/local/sbin/canopy-update apply *, /usr/local/sbin/canopy-update status" in Path("install-canopy.sh").read_text()
def test_finish_refused_via_sudo(env, monkeypatch):
    monkeypatch.setenv("SUDO_USER", "streamer"); assert main(["_finish","ok"], env) != 0
```

- [ ] **Step 2:** Run `pytest tests/test_helper.py -v`. Expected: FAIL.
- [ ] **Step 3:** Implement the helper heredoc and the installer lines.
- [ ] **Step 4:** Add the installer test for the offline-songs anti-goal. Extract the installer's music block (from `MUSIC_SRC="${MUSIC_SRC:-` through the matching `fi` before `chown -R "$SVC_USER`) and run it in bash with:
  - `SRC_DIR=<tmp with a Music Offline folder holding a.mp3>`
  - `MUSIC_SRC=/nonexistent`
  - `MUSIC_DIR=<tmp>/srv` pre-filled with `offline/old.mp3` and `offline/Uploaded/u.mp3`
  - stub `log`, `warn`, `rsync`

  Assert both files still exist and `rsync` wasn't called. Name it `test_update_never_mirrors_music`.
- [ ] **Step 5:** Run `pytest -v && bash -n install-canopy.sh && shellcheck -S error install-canopy.sh`. Expected: PASS.
- [ ] **Step 6:** Commit `feat: canopy-update root helper with checksum/version/channel checks`.

### Task 5: System → Updates page

**Files:**
- Modify: `install-canopy.sh`:
  - `ui.py`: routes, check cache, daily thread
  - `base.html`: System tab list at line ~4855, the `section` endpoint list at line ~4836, the dot
  - new heredoc `templates/updates.html`
- Test: `tests/test_ui_updates.py`

**Interfaces:**
- Consumes: `updates.fetch_releases`, `updates.pick_update`, `updates.UpdateCheckError`, `APP_VERSION`, `APP_REPO`, helper JSON (Task 4).
- Produces, in `ui.py`:
  - `UPDATE_HELPER = os.environ.get("CANOPY_UPDATE_HELPER", "/usr/local/sbin/canopy-update")`
  - `upd(action: str, *args, timeout=120) -> dict`: same shape as `net()`, with `sudo -n` unless already root.
  - `_UPD = {"checked": float|None, "result": dict|None, "until": float}`: the 10-minute cache, cleared when the channel changes.
  - `check_updates(force: bool) -> dict`, returning `{ok, installed, available: {version, published, notes}|None, error|None, checked}`.
  - Routes (all `@admin_required`; POSTs get CSRF from the global hook):
    - `GET /updates` (endpoint `updates_page`): renders `updates.html`.
    - `POST /system/update/check`: returns `check_updates(force=True)` as JSON.
    - `POST /system/update/channel`: body `{"test": bool}`. Saves `update_channel` through the engine's existing config-save path (the same one `/settings` uses), then clears the cache.
    - `POST /system/update/apply`: body `{"version": str}`. The version must equal the cached `available.version`, otherwise 409 "check for updates first". Then it returns `upd("apply", v)`.
    - `GET /system/update/status`: `upd("status")` plus `"installed": APP_VERSION`. This route answers with 401 JSON when the session is gone, so the poller can tell "down" from "logged out".
  - Template global `update_dot: bool`: an admin is logged in and the daily check's cached result has `available`.
  - Daily thread: `threading.Thread(daemon=True)` started at import when `update_daily_check` is on. It sleeps `random.randint(0, 86399)`, then calls `check_updates(force=True)` every 86,400 s. It swallows all exceptions.
  - Tabs: `('updates_page','/updates','Updates')` appended after Logs. Add `updates_page` to the `system` endpoint tuple.
- Page behavior (vanilla JS in `updates.html`; 3.0 look: `<section class="sect">`, `<h2>` sentence case, no cards):
  - Notes are inserted with `textContent` and keep their line breaks (`white-space: pre-wrap`).
  - After **Update**, the page polls `/system/update/status` every 3 s:
    - fetch errors and non-JSON responses count as "restarting", keep polling, and are never shown as errors
    - stop when `state == "done"` and `installed == target`, then show "Updated to {v}" and reload after 2 s
    - `failed` shows `error` and `log_tail` in a `<pre>`, plus a **Try again** button that re-runs the check
  - Polling gives up after 45 minutes with "Still working — check System → Logs".

- [ ] **Step 1: Write the failing tests** (`fetch_releases` and `upd` monkeypatched):

```python
def test_user_cannot_see_or_post(user_client):
    assert user_client.get("/updates").status_code in (302, 403)
    assert user_client.post("/system/update/check", headers=fetch_hdr).status_code == 403
def test_post_without_csrf_is_400(admin_client_nocsrf): assert admin_client_nocsrf.post("/system/update/check").status_code == 400
def test_current(admin_client, releases_none_newer):
    assert admin_client.post("/system/update/check").json["available"] is None
    assert "You're running the current version, 3.4.0." in admin_client.get("/updates").text
def test_available_shows_version_and_escaped_notes(admin_client, releases_341_with_script_notes):  # Review Focus 5
    admin_client.post("/system/update/check"); t = admin_client.get("/updates").text
    assert "3.4.1 is available" in t and "<script>alert" not in t
def test_github_down_message(admin_client, fetch_raises):
    j = admin_client.post("/system/update/check").json
    assert j["ok"] is False and j["error"] == "Couldn't reach GitHub. Check the internet connection and try again."
def test_cache_10_minutes(admin_client, counting_fetch, clock): ...   # 2 checks in 9 min → 1 fetch… force=True on the button bypasses; daily+page view use the cache
def test_channel_switch_clears_cache_and_saves(admin_client, engine_config_spy): ...
def test_apply_requires_prior_check(admin_client): assert admin_client.post("/system/update/apply", json={"version":"9.9.9"}).status_code == 409
def test_apply_calls_helper_with_version_only(admin_client, releases_341, upd_spy):
    admin_client.post("/system/update/check"); admin_client.post("/system/update/apply", json={"version":"3.4.1"})
    assert upd_spy.calls == [("apply", "3.4.1")]
def test_updates_tab_in_system_nav(admin_client): assert 'href="/updates"' in admin_client.get("/settings").text
def test_dot_when_available(admin_client, daily_result_available): assert 'class="dot"' in admin_client.get("/").text
```

- [ ] **Step 2:** Run `pytest tests/test_ui_updates.py -v`. Expected: FAIL.
- [ ] **Step 3:** Implement the routes, template, nav, dot and daily thread. Add `update_channel: "stable"` and `update_daily_check: True` to the engine's `DEFAULT_CONFIG` so older configs get them on load. On the Settings page, add the toggle "Check for updates once a day".
- [ ] **Step 4:** Run `pytest -v && bash -n install-canopy.sh`. Expected: PASS.
- [ ] **Step 5:** Screenshot check. With `tools/` not shipped, run the extracted `ui.py` against a fake engine and capture 390×844 and 1280×800 in four states: current, available, updating, failed. Fix anything that breaks the 3.0 look.
- [ ] **Step 6:** Commit `feat(ui): System → Updates — check, test-build switch, one-click update`.

### Task 6: Release workflow, USB zip, README and release notes

**Files:**
- Create: `.github/workflows/release.yml`, `tools/release-check.sh`, `docs/releases/3.4.0.md`
- Modify: `README.md` (new sections "Updates" and "For maintainers: publishing a release"; add the 3.x features missing from the 2.x README: casting, radio search, artwork)
- Test: `tests/test_release.py`

**Interfaces:**
- Produces:
  - `tools/release-check.sh <tag>`:
    - exits 0 when `<tag>` is `v` + `CANOPY_VERSION` and matches the version regex
    - exits 1 with `tag vX does not match CANOPY_VERSION Y` otherwise
    - prints `prerelease` or `release` on stdout
  - `release.yml`:
    - runs on `push: tags: ['v*']`; `permissions: contents: write`
    - reuses the `ci.yml` checks
    - runs `release-check.sh`
    - builds `dist/install-canopy.sh` (a copy), runs `sha256sum install-canopy.sh > dist/install-canopy.sh.sha256` inside `dist/` so the file holds the bare name, and builds `dist/canopy-audio-${V}-usb.zip` (installer, README.md, LICENSE, logos, `Music Offline/`)
    - runs `gh release create "$TAG" dist/* --title "Canopy Audio $V"` with `--notes-file docs/releases/$V.md` if that file exists, otherwise `--notes-from-tag`, plus `--prerelease` when the check printed `prerelease`
    - for a non-test tag, fails if `LICENSE` is missing

- [ ] **Step 1: Write the failing tests**

```python
def test_tag_matches(tmp_installer_with("3.4.0-test.1")): assert run(["tools/release-check.sh","v3.4.0-test.1"]).stdout.strip()=="prerelease"
def test_tag_mismatch_fails(...): assert run([... ,"v3.4.1"]).returncode == 1
def test_final_tag_is_release(...): ... == "release"
def test_workflow_requires_license_for_final(): assert "LICENSE" in Path(".github/workflows/release.yml").read_text()
```

- [ ] **Step 2:** Run `pytest tests/test_release.py -v`. Expected: FAIL.
- [ ] **Step 3:** Implement the script, workflow, release notes and README sections. The README "Updates" section covers:
  - System → Updates
  - the test-build switch
  - what an update keeps
  - "if an update fails: `sudo bash /var/lib/canopy-update/installer-previous.sh`"
  - the outbound hosts
- [ ] **Step 4:** Run `pytest -v`. Expected: PASS. Run `actionlint` if it's available.
- [ ] **Step 5:** Commit `ci: tag-driven releases with checksum and USB zip`.

### Task 7: Publish a test build and run the hardware test (with Jake)

No new code. Each step needs Jake or his machines.

- [ ] **Step 1:** Push `main` to `dijon-tech/canopyaudio`. CI is green.
- [ ] **Step 2:** Jake adds 2–3 songs to `Music Offline/` with `CREDITS.txt` lines, or confirms the zip ships without songs for now.
- [ ] **Step 3:** Tag `v3.4.0-test.1` (`git tag -a v3.4.0-test.1 -m "…" && git push origin v3.4.0-test.1`). The release appears as a pre-release with 3 assets.
- [ ] **Step 4: On jonesserver**
  - Download the release installer, then run `sudo bash install-canopy.sh` over 3.3.
  - Settings, port, `.local` name, logins, Spotify link, theme and song count are unchanged.
  - The footer shows `3.4.0-test.1`.
  - Turn on **Include test builds**.
- [ ] **Step 5:** Bump `CANOPY_VERSION` to `3.4.0-test.2` (one-line commit), tag it and push. On jonesserver, while Spotify plays:
  - Check for updates shows `3.4.0-test.2 is available`.
  - **Update** shows progress and survives the UI restart, then reaches "Updated to 3.4.0-test.2".
  - `/srv/music/offline` file count is unchanged.
  - `journalctl -u 'canopy-update-*'` is clean.
- [ ] **Step 6:** Failure drill on jonesserver: pull the network cable mid-download. Expected: "couldn't reach GitHub — try again", and the box keeps playing.
- [ ] **Step 7:** Jake picks the license, and `LICENSE` is committed. Bump to `3.4.0`, write `docs/releases/3.4.0.md`, tag `v3.4.0`. A stable box (Jake's WFH office) gets 3.4.0 by hand once. Then **Check for updates** says "You're running the current version, 3.4.0."
- [ ] **Step 8:** Write `install-canopy.sh` (3.4.0) and the README back to the claude.ai project as `claude/install-canopy.sh` and `claude/README.md`.
