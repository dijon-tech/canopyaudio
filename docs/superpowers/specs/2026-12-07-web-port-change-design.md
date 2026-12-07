# Canopy Audio 3.4.1 — change the web page port from the web page

Status: approved by Jake · 2026-12-07 · repo: `github.com/dijon-tech/canopyaudio` · starting point: Canopy Audio 3.4.0

## Intent

Let an admin move the web page to a different port without SSH or a re-install. Jake's office box runs at
`http://jakemusic.local:27/` and should become plain `http://jakemusic.local/` (port 80). Every address the
box shows anywhere must follow the new port.

## Goals

- A **Web page port** setting on **System → Theme**, beside the web page address (`.local` name). Admin only.
- Live check while typing: "free" or "used by <program>".
- After **Apply**, the page moves the browser to the new address and asks the admin to **Keep** it within
  3 minutes; otherwise the box goes back to the old port on its own (same safety net as System → Network).
- Every displayed address uses the new port (see "Where the port shows" below).
- Upgrades and GitHub updates keep the new port (they already read it back from the `streamer-ui` unit).

## Non-goals

- Running on two ports at once, HTTPS, or a reverse proxy.
- Changing the engine API port (8701) or AirPlay ports.

## Anti-goals

- A box left unreachable with no way back short of SSH.
- Any root access for the web page beyond one fixed helper program.
- An address on any screen still showing the old port after the change.

## Approaches

1. **New root helper `canopy-port` + one sudoers rule (picked).** Same pattern as `canopy-update` and
   `canopy-net`: the web page can run exactly this program as root; it validates everything itself.
2. Add a `set_port` action to `canopy-net`. Rejected: `canopy-net`'s sudoers rule is tied to the
   "manage network from the web page" answer, so boxes that said No would have no port change.
3. Tell admins to re-run the installer with `UI_PORT=80`. Rejected: not from the web page, and re-running
   from a folder re-mirrors Music Offline.

## Design

**Helper `/usr/local/sbin/canopy-port`** (Python, root, JSON out), sudoers:
`streamer ALL=(root) NOPASSWD: /usr/local/sbin/canopy-port check *, /usr/local/sbin/canopy-port apply *, /usr/local/sbin/canopy-port keep, /usr/local/sbin/canopy-port status`

- `check <port>` → `{free, owner}`. Valid: integer 1–65535. Refused: 8701 (engine), 7000 (AirPlay),
  go-librespot's port, the AirPlay UDP/TCP ranges Canopy opens, and any port another program listens on.
  The current port counts as free (it's ours).
- `apply <port>` → re-checks, saves the old port to `/run/canopy-port/pending.json`, rewrites the port
  everywhere (list below), `daemon-reload`, restarts `streamer-mdns` and avahi's service file reload, and
  restarts `streamer-ui` from a `systemd-run` timer ~2 s later so the HTTP response gets out first.
  Starts a `canopy-port-rollback` timer for 3 min + a few seconds.
- `keep` → cancels the rollback timer, removes the old port's ufw rule, clears `pending.json`.
- Rollback (timer fires without `keep`) → runs the same rewrite with the old port.
- `status` → `{port, pending, old_port, seconds_left}`.

**Rewrite list (the one function used by apply and rollback):**
1. `/etc/systemd/system/streamer-ui.service` — `Environment=STREAMER_UI_PORT=`
2. `/etc/systemd/system/streamer-mdns.service` — second `ExecStart` argument
3. `/etc/avahi/services/canopy-audio.service` — `<port>`
4. ufw (only if active): allow the new port now; delete the old rule on `keep`
5. `/etc/issue.d/canopy-audio.issue` — rewritten by `streamer-mdns` on restart (it takes the port as arg)
6. `/etc/update-motd.d/60-canopy-audio` — SSH login banner; port suffix is baked in, regenerate it

**Where the port shows (all must update):**
- Web page footer and login screen ("Open from any device on this network: …"), System → Theme and
  Settings address boxes: all come from `box_addresses()`, which uses `UI_PORT` read at startup. The UI
  restart picks up the new value; also clear `_ADDR` cache. Port 80 shows no `:80` suffix.
- Network tab redirects already use `location.port` — no change needed, but verify after the move.
- Console login screen (`/etc/issue.d`) and SSH banner (`update-motd.d`) — items 5 and 6 above.
- Bonjour/`_http._tcp` advertisement — item 3.

**Web page (System → Theme):** port field with live check (`GET /api/port/check?p=`), **Apply**
(`POST /api/port/apply`), then the page waits ~4 s and goes to `http://<same host>:<new port>/theme`
(no suffix for 80). On load, if `status.pending`, the page shows a banner with countdown and **Keep**
(`POST /api/port/keep`). If the new address never answers, the old one comes back after 3 minutes.

**Version:** 3.4.1, release notes in `docs/releases/3.4.1.md`.

## Left to the builder

- Exact styling of the field and banner (match the Network tab's Keep banner).
- Tests: helper validation/rewrite logic as pure functions under `tests/`, like the update helper.
