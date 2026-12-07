# Canopy Audio — GitHub releases and "Check for updates"

Status: approved by Jake · 2026-12-06 · repo: `github.com/dijon-tech/canopyaudio` · starting point: Canopy Audio 3.3

## Intent

Put Canopy Audio on GitHub and let boxes update themselves from the web page, so Jake can fix his brother's office box and the liquor store box without SSH or a USB stick.

An admin opens **System → Updates** and clicks **Check for updates**:
- If a newer version has been published, it's shown with its release notes, and **Update** installs it.
- If not, the page says "You're running the current version, 3.4.0".

Later, Jake may sell prebuilt boxes with Canopy preloaded (plug in, log in, listen). Those get updates the same way.

## Boxes today

| Box | Role | Sees |
|---|---|---|
| jonesserver (home lab) | test and development | finished releases **and** test builds |
| Jake's WFH office | daily use | finished releases only |
| Brother's office | daily use | finished releases only |
| Liquor store (Chromebox, not yet deployed) | daily use | finished releases only |

## Goals

- One click to check, one click to update, from the web page, admin only.
- An update keeps everything a manual re-install keeps: port, `.local` name, settings, logins, streaming accounts, theme and songs.
- Finished releases and test builds stay separate. Test builds never reach a box unless an admin turns on **Include test builds**.
- The box's version is shown on System → Updates and in the page footer.
- A release is published by pushing a git tag. No files are uploaded by hand.

## Non-goals

- Automatic installs with no click.
- One-click rollback. The previous installer is kept on the box, so a manual re-install is possible.
- Updating many boxes from one place.
- A Windows version.
- Out-of-box setup for prebuilt boxes. That's a separate project for later.

## Anti-goals

- An update deletes offline songs, uploaded songs, logins or the theme.
- A friend's box installs a test build.
- The web page can be made to run something other than a real Canopy release: a wrong repo, a URL supplied by the browser, or a modified file.
- A streaming login or secret ends up in the public repo.

## Approaches considered

- **A. GitHub Releases plus the existing installer (chosen).**
  - The box asks the GitHub API for releases, downloads the release's single `install-canopy.sh`, verifies it, and re-runs it unattended.
  - Uses the installer's existing upgrade path; GitHub hosts everything.
  - Unauthenticated checks are limited to 60 per hour per IP, which is ample.
- **B. A git clone on each box, then pull and build.** Rejected. Every box would need git and the source, and a half-pushed change could reach a customer box.
- **C. A version file on dijontech.org that points to GitHub.** Not now. It could be layered on A later to pull a release or stage a rollout.

## Design

### Source layout

- 3.3 is one 11,300-line `install-canopy.sh`, and the single installer is the source.
- It's committed as-is at the repo root, with no build step.
- Tests extract the embedded Python files from the installer's heredocs and import them.

### Version numbers

- A line near the top of the installer: `CANOPY_VERSION="3.4.0"`. The header comment drops its hard-coded "3.3".
- Test builds are `3.4.0-test.1`, `3.4.0-test.2`, and so on. They sort before `3.4.0`.
- The installer writes `/opt/streamer/VERSION`, and `ui.py` reads it. The UI shows "Canopy Audio 3.4.0" in the footer and on System → Updates.
- Versions are standard semver and are not zero-padded, so 3.4.10 comes after 3.4.9.
- The first GitHub release is **3.4.0**.

### Repository

- `github.com/dijon-tech/canopyaudio`, public, so boxes need no stored token.
- Contents:
  - `install-canopy.sh`, `README.md`
  - `LICENSE`, `THIRD-PARTY.md`
  - the logo SVGs
  - `Music Offline/` with royalty-free songs and `CREDITS.txt`
  - `docs/`, `tests/`, `tools/`
  - `.github/workflows/release.yml`
- Never included: anything from `/var/lib/streamer`, any `config.json`, cookies, or the J logo unless Jake wants it public.
- Scan for secrets before the first push.

### License

Not decided yet. The license must be in place before the first finished release (`v3.4.0`). Test builds can be published before that.

The recommended starting point is a short source-available license:
- Anyone may read the code.
- Anyone may install and use it on boxes they own or run, including in a business.
- Only DijonTech may sell it, preloaded boxes, or modified copies.
- © 2026 DijonTech.

Opening the license up later (MIT or GPL-3.0) is easy, but it can't be taken back for releases already out. Third-party tools fetched by the installer keep their own licenses, which are listed in `THIRD-PARTY.md`.

### Publishing (GitHub Actions)

Pushing a tag `vX.Y.Z` or `vX.Y.Z-test.N` runs the workflow:

1. Checks: `bash -n` and `shellcheck -S error` on the installer, and `pytest` on `tests/`.
2. The tag must match the installer's `CANOPY_VERSION`.
3. It creates the GitHub Release, marked pre-release when the tag contains `-test`.
4. It attaches:
   - `install-canopy.sh`
   - `install-canopy.sh.sha256`
   - `canopy-audio-X.Y.Z-usb.zip` (installer, README, logos, Music Offline)

Release notes come from `docs/releases/X.Y.Z.md` if that file exists, otherwise from the annotated tag's text.

### Checking (web page)

- **System → Updates** (admin only) shows:
  - the installed version and the time of the last check
  - an **Include test builds** switch (config `update_channel`: `stable` or `test`, default `stable`)
  - a **Check for updates** button
- `POST /system/update/check` (admin, CSRF):
  - calls `GET https://api.github.com/repos/dijon-tech/canopyaudio/releases?per_page=20` with `User-Agent: CanopyAudio/<version>`
  - ignores drafts, and ignores pre-releases unless the channel is `test`
  - picks the highest version above the installed one
  - caches the result for 10 minutes
- What it shows:
  - **Newer version:** "3.4.1 is available", with the date, the notes as escaped plain text, and an **Update** button.
  - **No newer version:** "You're running the current version, 3.4.0."
  - **GitHub unreachable or rate-limited:** "Couldn't reach GitHub. Check the internet connection and try again."
- **Daily check** (can be switched off): once a day at a random minute. If an update is available, admins see a dot on System and on the Updates tab. It never installs anything.
- `CANOPY_REPO` in the installer defaults to `dijon-tech/canopyaudio`.

### Updating

A root helper, `/usr/local/sbin/canopy-update`, follows the `canopy-net` pattern. `/etc/sudoers.d/canopy-update` lets `streamer` run only `canopy-update apply <version>` and `canopy-update status`.

`apply <version>`:

1. Validates the version against `^[0-9]+\.[0-9]+\.[0-9]+(-test\.[0-9]+)?$`. It refuses a version equal to or older than the installed one.
2. Takes a lock on `/run/canopy-update.lock`, and refuses if an update is already running.
3. Looks the tag up itself from `api.github.com/repos/<CANOPY_REPO>`. It never uses a URL from the browser. It refuses a pre-release unless the box's channel is `test`.
4. Downloads `install-canopy.sh` and `.sha256` from that release into an empty `/var/lib/canopy-update/`, then:
   - verifies the checksum
   - runs `bash -n`
   - checks that `CANOPY_VERSION` equals `<version>`
5. Keeps the currently installed installer as `installer-previous.sh`. Every install copies itself to `/var/lib/canopy-update/installer-current.sh`.
6. Starts the installer detached, with `systemd-run --unit=canopy-update-<ts> --collect` and `ASSUME_YES=1 CANOPY_UPDATE=1`. Output goes to `/var/log/canopy-update.log`.
7. Writes `/var/lib/streamer/update-status.json` with one of `downloading`, `verifying`, `installing`, `done <version>` or `failed <reason>`. On failure it includes the last 20 log lines.

During an update, the installer:

- Reuses every existing answer with no prompts. This is the existing `UPGRADE=1` + `ASSUME_YES` behavior.
- Doesn't create or reset the admin login.
- Leaves Music Offline alone. The mirror runs only when a `Music Offline` folder sits next to the installer, and `Uploaded/` is always protected. A test locks this in.
- Uses the built-in logo, while the saved theme stays.
- Never changes the network.

While the update runs, the web page:

- Shows "Updating to 3.4.1… this can take up to 30 minutes on small boxes".
- Polls `GET /system/update/status` every 3 s, quietly riding through the `streamer-ui` restart.
- On the new version, shows "Updated to 3.4.1" and reloads.
- On `failed`, shows the reason, the log lines and **Try again**.

### Moving the existing boxes over

- **jonesserver:** install `3.4.0-test.1` by hand, turn on **Include test builds**, then go from `test.1` to `test.2` through the button.
- **WFH and brother's offices:** run the 3.4.0 installer by hand once, then use the button from then on.
- **Liquor store:** install from the 3.4.0 USB zip.

## Constraints

- Platforms: Debian 12/13, Ubuntu 22.04/24.04, Raspberry Pi OS Bookworm; amd64 and arm64; must run on the 2 GB Chromebox.
- No new Python packages.
- Outbound HTTPS only, to `api.github.com`, `github.com` and `objects.githubusercontent.com`.

## Tests

- semver ordering, including `-test.N`
- `stable` never offers a pre-release
- check route: newer / current / GitHub down / rate-limited
- admin-only and CSRF on every route
- the helper rejects:
  - bad versions
  - downgrades
  - a pre-release on stable
  - a checksum mismatch
  - a version mismatch
  - a second run while locked
- an update leaves the offline songs alone
- hardware: `test.1` → `test.2` on jonesserver while Spotify plays, then a stable box
