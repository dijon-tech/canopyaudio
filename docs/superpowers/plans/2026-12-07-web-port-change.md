# Canopy Audio 3.4.1 — Web Page Port Change Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An admin changes the web page port from System → Theme, with a 3-minute Keep-or-revert safety net, and every address the box shows follows the new port.

**Architecture:** A new root helper `/usr/local/sbin/canopy-port` (Python, embedded in `install-canopy.sh` as a quoted heredoc like `canopy-update`) is the only thing that rewrites the port; the web page calls it through one sudoers rule. Pending state lives in `/var/lib/canopy-port/pending.json`; a transient systemd timer reverts it after 185 s unless Keep is pressed, and a boot oneshot reverts an unconfirmed change after a reboot.

**Tech Stack:** Bash installer, Python 3 helper (stdlib only), Flask UI (`ui.py` + Jinja templates in the installer), pytest via `tools/extract.py`.

**Spec:** `docs/superpowers/specs/2026-12-07-web-port-change-design.md`

## Global Constraints

- Version: `CANOPY_VERSION="3.4.1"`; release notes in `docs/releases/3.4.1.md`.
- Valid port: integer 1–65535. Refused: 8701 (Canopy engine), 7000 (AirPlay), 3678 (Spotify / go-librespot), and any port another program listens on. The current port is "ours" (not refused by the in-use check; applying it is a no-op error "already on port N").
- Confirm window: 180 s shown to the admin; rollback timer fires at 185 s.
- Port 80 shows no `:80` suffix anywhere.
- Web page has root only through `/etc/sudoers.d/canopy-port`, allowing exactly: `canopy-port check *`, `canopy-port apply *`, `canopy-port keep`, `canopy-port status`.
- Helper output: one JSON line on stdout, `{"ok": true, ...}` or `{"ok": false, "error": "<plain sentence>"}`, exit 0 either way (same as `canopy-update`).
- Upgrades keep the port (the installer already reads `STREAMER_UI_PORT` back from the unit — must stay true).
- **Plan's call (deviation from spec item 6):** instead of the helper regenerating `/etc/update-motd.d/60-canopy-audio`, the installer writes a motd script that reads the port from the `streamer-ui` unit at login time. Same result, one less file to rewrite.

## Review Focus

1. **Box reboots inside the 3-minute window** → the transient rollback timer is gone; expected: on boot the unconfirmed change is reverted (Task 2 test `test_boot_reverts_unconfirmed_change`).
2. **Apply pressed while a change is already pending** → expected: refused with "A port change is waiting for Keep…" (Task 2 test `test_apply_refused_while_pending`).
3. **Admin opened the page by IP, not `.local`** → expected: redirect keeps the same host, only the port changes (Task 4 test `test_theme_redirect_uses_same_host`).
4. **Port held by another program on IPv6 only (`[::]:80`)** → expected: reported as in use with the program name (Task 1 test `test_owner_detects_ipv6_listener`).
5. **Regular (non-admin) user or a request without CSRF** hits `/api/port/apply` → expected: 403, helper never called (Task 4 test `test_port_api_admin_and_csrf_only`).

---

### Task 1: Helper core — validation and file rewrites (pure functions)

**Files:**
- Modify: `install-canopy.sh` — new heredoc `cat > /usr/local/sbin/canopy-port <<'CANOPY_PORT_EOF'` placed right after the `canopy-update` heredoc (~line 11731), plus `chmod 0755` / `chown root:root`.
- Test: `tests/test_port_helper.py` (new; load the module like `tests/test_helper.py` fixture `H`, name it `P`, from `extracted["/usr/local/sbin/canopy-port"]`).

**Interfaces:**
- Produces (module `canopy-port`):
  - `RESERVED: dict[int, str]` = `{3678: "Spotify (go-librespot)", 7000: "AirPlay", 8701: "the Canopy engine"}`
  - `class Fail(Exception)`
  - `parse_port(s: str) -> int` — raises `Fail("Port must be a number from 1 to 65535.")`; for reserved raises `Fail(f"Port {p} is used by {RESERVED[p]}.")`
  - `port_owner(port: int, run) -> str` — runs `["ss", "-Hltnp", f"sport = :{port}"]`; returns process name from `users:(("name",…` or `"another program"` if listening but unnamed; `""` if free.
  - `set_ui_port(text: str, port: int) -> str` — replaces the value of `Environment=STREAMER_UI_PORT=`
  - `set_mdns_port(text: str, port: int) -> str` — replaces the 2nd argument of `ExecStart=/usr/local/sbin/streamer-mdns-alias NAME PORT`
  - `set_avahi_port(text: str, port: int) -> str` — replaces `<port>N</port>`
  - `read_ui_port(text: str) -> int`
  - Each `set_*` raises `Fail` if its pattern isn't found (never writes a file unchanged silently).

- [ ] **Step 1: Write failing tests** in `tests/test_port_helper.py`:
  - `test_parse_port_rejects_junk`: `"0"`, `"65536"`, `"abc"`, `""`, `"80; rm -rf /"` → `Fail`.
  - `test_parse_port_rejects_reserved`: 8701, 7000, 3678 → `Fail` whose message names the owner.
  - `test_parse_port_ok`: `"80"` → `80`, `" 8090 "` → `8090`.
  - `test_owner_free`: fake run returning empty stdout → `""`.
  - `test_owner_detects_ipv6_listener` *(Review Focus 4)*: stdout `LISTEN 0 511 [::]:80 [::]:* users:(("nginx",pid=812,fd=6))` → `"nginx"`.
  - `test_set_ui_port`: unit text containing `Environment=STREAMER_UI_PORT=27` → contains `Environment=STREAMER_UI_PORT=80` and nothing else changed; `read_ui_port` of result == 80.
  - `test_set_mdns_port`: `ExecStart=/usr/local/sbin/streamer-mdns-alias jakemusic 27` → `... jakemusic 80`.
  - `test_set_avahi_port`: `<port>27</port>` → `<port>80</port>`.
  - `test_set_raises_when_pattern_missing`: each `set_*` on `"nothing here"` → `Fail`.
  - Use the real installer text for the unit/service fixtures: build them by extracting the `streamer-ui.service` heredoc and substituting `__PORT__` → `27`, so the regexes are tested against what boxes actually have.

- [ ] **Step 2:** Run `python3 -m pytest tests/test_port_helper.py -q` — expected: FAIL (no `/usr/local/sbin/canopy-port` in extracted files).
- [ ] **Step 3:** Add the heredoc with the functions above (stdlib only: `re`, `json`, `subprocess`, `sys`, `time`, `dataclasses`, `pathlib`).
- [ ] **Step 4:** Run `python3 -m pytest -q` — expected: all pass (112 existing + new).
- [ ] **Step 5:** Commit: `git commit -m "canopy-port: port validation and config rewrite helpers"`

---

### Task 2: Helper actions — check / apply / keep / revert / status / boot

**Files:**
- Modify: `install-canopy.sh` (same heredoc)
- Test: `tests/test_port_helper.py`

**Interfaces:**
- Consumes: Task 1 functions.
- Produces:
  - `@dataclass Env`: `ui_unit=Path("/etc/systemd/system/streamer-ui.service")`, `mdns_unit=Path("/etc/systemd/system/streamer-mdns.service")`, `avahi=Path("/etc/avahi/services/canopy-audio.service")`, `pending=Path("/var/lib/canopy-port/pending.json")`, `run: Callable = subprocess.run`, `now: Callable = time.time`, `confirm_seconds: int = 180`
  - `check(port_s: str, env) -> dict` → `{"ok": True, "port": p, "current": bool, "free": bool, "owner": str}` (`free` is True when `current`)
  - `apply(port_s: str, env) -> dict` → `{"ok": True, "port": new, "old_port": old, "seconds": 180}`
  - `keep(env) -> dict`, `revert(env) -> dict`, `status(env) -> dict` → `{"ok": True, "port": int, "pending": bool, "old_port": int|None, "seconds_left": int}`
  - `boot(env) -> dict` — if `pending` exists: `revert`; else no-op.
  - `main(argv, env) -> int` dispatching `check <p>`, `apply <p>`, `keep`, `status`, `_revert`, `_boot`; prints one JSON line; refuses unless `os.geteuid()==0` (skip the check when `env` is injected by tests).

Behavior of `apply` (in this order): `parse_port`; refuse if pending exists (*Review Focus 2*: `Fail("A port change is waiting for Keep. Press Keep or wait for it to undo itself first.")`); refuse if new == current (`"Already on port N."`); refuse if `port_owner` non-empty (`f"Port {p} is in use by {owner}."`); write `pending.json` `{"old_port", "new_port", "since"}`; rewrite all three files via a shared `_write_port(port, env)`; run `systemctl daemon-reload`, `systemctl restart streamer-mdns`, `systemctl reload-or-restart avahi-daemon`; if `ufw status` contains `Status: active` → `ufw allow <new>/tcp comment 'Canopy Audio web page'`; start rollback `systemd-run --unit=canopy-port-rollback --on-active=185s /usr/local/sbin/canopy-port _revert`; schedule `systemd-run --unit=canopy-port-ui-<int(now)> --on-active=2s systemctl restart streamer-ui`.
`keep`: `systemctl stop canopy-port-rollback.timer`; if ufw active `ufw delete allow <old>/tcp`; delete `pending.json`.
`revert`: `_write_port(old)`, same reload/restart calls, ufw delete new rule if active, delete `pending.json`, restart UI via the same 2 s `systemd-run`.

- [ ] **Step 1: Write failing tests** (fake `run` recording argv like `tests/test_helper.py::Run`; files copied into `tmp_path`):
  - `test_check_current_port_is_free_and_current`
  - `test_check_reports_owner`
  - `test_apply_rewrites_all_three_files` — after apply, `read_ui_port(ui)==80`, mdns ExecStart ends `jakemusic 80`, avahi has `<port>80</port>`, `pending.json` has `old_port: 27`.
  - `test_apply_schedules_rollback_and_ui_restart` — recorded argv contains the `canopy-port-rollback --on-active=185s` call and a `--on-active=2s systemctl restart streamer-ui` call, and the UI restart is the last call.
  - `test_apply_refused_while_pending` *(Review Focus 2)*
  - `test_apply_same_port_refused`
  - `test_apply_in_use_refused_and_nothing_written` — files byte-identical afterward, no `pending.json`.
  - `test_ufw_rules_only_when_active` — `ufw status` returning `Status: inactive` → no `ufw allow`/`delete` calls.
  - `test_keep_stops_timer_and_drops_old_rule`
  - `test_revert_restores_old_port`
  - `test_status_seconds_left` — `now` fixed: `since=1000`, `now=1100` → `seconds_left == 80`; never negative.
  - `test_boot_reverts_unconfirmed_change` *(Review Focus 1)*
  - `test_main_prints_one_json_line_on_fail` — `main(["apply","abc"], env)` prints `{"ok": false, "error": ...}` and returns 0.
- [ ] **Step 2:** Run `python3 -m pytest tests/test_port_helper.py -q` — expected: new tests FAIL.
- [ ] **Step 3:** Implement the functions above.
- [ ] **Step 4:** Run `python3 -m pytest -q` — expected: all pass.
- [ ] **Step 5:** Commit: `git commit -m "canopy-port: apply/keep/revert with rollback timer and boot revert"`

---

### Task 3: Installer wiring — sudoers, boot unit, motd reads the live port

**Files:**
- Modify: `install-canopy.sh` — sudoers block next to `canopy-update.sudoers` (~line 11878); new unit `canopy-port-boot.service` (Type=oneshot, `ExecStart=/usr/local/sbin/canopy-port _boot`, `Before=streamer-ui.service`, `WantedBy=multi-user.target`) enabled with the other units; `install -d -m 0755 -o root -g root /var/lib/canopy-port`; motd heredoc (~line 11913).
- Test: `tests/test_installer.py`

**Interfaces:**
- Consumes: helper CLI from Task 2.
- Produces: sudoers rule text exactly as in Global Constraints; motd script that computes the suffix at login.

Motd change: replace the baked `${PORT_SFX}` in `/etc/update-motd.d/60-canopy-audio` with a runtime read: `p=$(sed -n 's/^Environment=STREAMER_UI_PORT=//p' /etc/systemd/system/streamer-ui.service | head -1)`; `sfx=""; [ -n "$p" ] && [ "$p" != 80 ] && sfx=":$p"`. (Keep the heredoc unquoted-with-escapes style it already uses, or switch it to a quoted heredoc — implementer's choice.)

- [ ] **Step 1: Write failing tests** in `tests/test_installer.py`:
  - `test_port_sudoers_rule_is_exact` — installer text contains the `canopy-port check *, … canopy-port status` line and validates it with `visudo -cf` the same way as the others.
  - `test_port_boot_unit_enabled` — installer contains `canopy-port-boot.service` with `ExecStart=/usr/local/sbin/canopy-port _boot` and it appears in the `systemctl enable` list.
  - `test_motd_reads_port_at_login` — extract the motd script text from the installer, run it with `bash` against a temp root where the unit says `STREAMER_UI_PORT=80` (inject path via a `UNIT=${CANOPY_UI_UNIT:-/etc/systemd/system/streamer-ui.service}` variable) → output has no `:80`; with `27` → output has `:27/`.
  - `test_upgrade_still_reads_port_from_unit` — the `CUR_PORT=$(sed -n 's/^Environment=STREAMER_UI_PORT=//p' …)` line is still present.
- [ ] **Step 2:** Run `python3 -m pytest tests/test_installer.py -q` — expected: new tests FAIL.
- [ ] **Step 3:** Make the installer changes.
- [ ] **Step 4:** Run `python3 -m pytest -q` and `bash -n install-canopy.sh` — expected: pass, no syntax errors.
- [ ] **Step 5:** Commit: `git commit -m "installer: canopy-port sudoers, boot revert unit, live-port login banner"`

---

### Task 4: Web page — Theme port card, live check, Keep banner

**Files:**
- Modify: `install-canopy.sh` — `ui.py` heredoc (new section after the updates section, ~line 4740); `branding.html` template (new card after the `#address` form, ~line 5915).
- Test: `tests/test_ui_port.py` (new)

**Interfaces:**
- Consumes: helper CLI JSON from Task 2.
- Produces (in `ui.py`):
  - `PORT_HELPER = os.environ.get("CANOPY_PORT_HELPER", "/usr/local/sbin/canopy-port")`
  - `portcmd(action: str, *args: str, timeout: int = 30) -> dict` — same shape and error handling as `upd()`.
  - Routes (all `@admin_required`, POSTs CSRF-protected like the other admin APIs):
    - `GET /api/port/check?p=<s>` → `portcmd("check", p[:6])`
    - `POST /api/port/apply` JSON `{"port": "<s>"}` → `portcmd("apply", str(port)[:6])`; on ok set `_ADDR["v"] = None`
    - `POST /api/port/keep` → `portcmd("keep")`; set `_ADDR["v"] = None`
    - `GET /api/port/status` → `portcmd("status")`
  - `theme` view passes `port_st=portcmd("status")` and `ui_port=UI_PORT` to `branding.html`.

Template: card `<form id="port">` titled **Web page port**: number input (value `ui_port`), hint text "Port 80 gives the plain address http://{{ mdns or host }}.local/", a pill that updates on input (debounced 400 ms) to "free" / "used by X" / the error; **Apply** button with a `confirm()` that says the page will move and they'll have 3 minutes to press Keep. On success: show "Moving to the new address…", then after 4 s set `location.href = location.protocol + '//' + location.hostname + (port == 80 ? '' : ':' + port) + '/theme'`. If `port_st.pending`, render a banner at the top of the Theme page styled like the Network tab's "Keep the new IP settings?" banner: "Keep port {{ port_st.port }}?" with a countdown from `seconds_left` and a **Keep** button calling `/api/port/keep`, then reloading.

- [ ] **Step 1: Write failing tests** in `tests/test_ui_port.py` (monkeypatch `ui.portcmd` to record calls and return canned dicts):
  - `test_port_api_admin_and_csrf_only` *(Review Focus 5)* — `user_client` POST `/api/port/apply` → 403; `admin_client` POST without CSRF token → 400/403 per the app's existing CSRF behavior; recorder has no calls.
  - `test_apply_passes_port_and_clears_address_cache`
  - `test_apply_truncates_long_input` — `{"port": "8"*50}` → helper called with 6 chars.
  - `test_theme_shows_port_card` — `/theme` contains `id="port"` and the current port value.
  - `test_theme_shows_keep_banner_when_pending` — status `{"pending": true, "port": 80, "old_port": 27, "seconds_left": 120}` → page contains "Keep port 80?".
  - `test_theme_redirect_uses_same_host` *(Review Focus 3)* — page script builds the URL from `location.hostname` (assert the template text contains `location.hostname` in the port card script and no hardcoded `.local` in that redirect).
  - `test_addresses_drop_80_suffix` — with `UI_PORT` monkeypatched to 80 and `_ADDR` cleared, `box_addresses()["ip_url"]` has no `:80`; with 27 it ends `:27/`.
- [ ] **Step 2:** Run `python3 -m pytest tests/test_ui_port.py -q` — expected: FAIL.
- [ ] **Step 3:** Implement routes, `portcmd`, and template card + banner.
- [ ] **Step 4:** Run `python3 -m pytest -q` — expected: all pass.
- [ ] **Step 5:** Commit: `git commit -m "web: change the web page port from System -> Theme with Keep safety net"`

---

### Task 5: Release 3.4.1 — version, notes, README, workflow actions

**Files:**
- Modify: `install-canopy.sh:28` → `CANOPY_VERSION="3.4.1"`
- Create: `docs/releases/3.4.1.md`
- Modify: `README.md` — Theme section: add "**Web page port.**" bullet (change port, 3-minute Keep); Network requirements line "one port: 80 by default, or one you choose" → add "changeable later on System → Theme".
- Modify: `.github/workflows/ci.yml` (`actions/checkout@v5`, `actions/setup-python@v6`), `.github/workflows/release.yml` (`actions/checkout@v5`).
- Test: existing `tests/test_release.py`, `tools/release-check.sh`.

- [ ] **Step 1:** Make the edits. Release notes: what's new (change port from the web page, Keep-or-undo, every address follows), upgrade note (port is kept on update), workflow Node 24 fix.
- [ ] **Step 2:** Run `bash tools/release-check.sh v3.4.1` — expected output: `release`. Run `python3 -m pytest -q` — expected: all pass.
- [ ] **Step 3:** Commit: `git commit -m "release: Canopy Audio 3.4.1"`

---

### After the tasks (Jake, on jonesserver)

Install the branch build on jonesserver, then on System → Theme: change 80 → 27 → press Keep; change again and *don't* press Keep (should return after ~3 min); change and reboot inside the window (should come back on the old port); check footer, login page, console banner, SSH banner and `avahi-browse -rt _http._tcp`. Then merge to `main` and run the release workflow to publish `v3.4.1`.
