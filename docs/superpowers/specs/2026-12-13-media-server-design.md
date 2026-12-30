# Canopy Audio — Media Server source (Subsonic API: Navidrome and friends)

Status: design, for Jake's approval · 2026-12-13 · ships in the next full release together with outage fade
(26.12.0901-test) and store ads (26.12.1001-test)

## Why

A lot of people who'd run Canopy already keep their music on a home server. Jake's NAS library is served by
Navidrome (`music.trside.com`, or `192.168.1.100:4533` on the LAN). Copying that library into the offline
folder would make two copies to keep in sync, and the Local Library is a shuffle-only last resort anyway.

A **Media Server** source plays straight from the server: pick a playlist, starred songs or a random mix,
and it behaves like every other source. It sits in the priority list, fails over, shows album art, pauses
for ads and steps aside for casts.

It is built as **one source with a pluggable adapter per server type**. v1 ships the **Subsonic API**
adapter, which covers Navidrome, Gonic, Airsonic(-Advanced), Nextcloud Music, Ampache, Supysonic, LMS
and Funkwhale. Jellyfin is planned as the next adapter. Plex waits until someone asks, because it depends
on plex.tv accounts.

## Goals

- A new source, key `mediaserver`, label **Media Server**, with server type **Subsonic / Navidrome**.
- Admin login: server URL + username + password, a **Test** button, and **Forget**.
- Things to play: server **playlists**, **Starred songs**, **Random mix** (whole library or one genre).
- Library picker when the server has more than one music folder (Jake: main + "ipod").
- Album art, Now Playing text, skip, pause/resume (so ads work), volume and fades (so outage fade works).
- Plays reported back to the server (play counts, "recently played"), with an on/off switch.
- A LAN server keeps playing through an **internet** outage. Only servers that are reached over the
  internet are treated as internet sources.
- An engine-side adapter interface, so Jellyfin later is one new file plus a choice in the dropdown.

## Non-goals (v1)

- Jellyfin and Plex adapters (the interface is ready for them).
- Browsing albums or artists, or searching, from the web page. Playlists, starred songs and random
  mixes cover always-on play; making a playlist in Navidrome or Amperfy covers the rest.
- More than one media server at once.
- Writing to the server: no starring, rating or playlist editing from Canopy.
- Downloading or caching the library on the box for offline play. The Local Library is still the
  offline fallback.

## Anti-goals (would be a failure even if it "works")

- The password, or a reusable token, showing up in the web page, the event log, `mediaserver.log` or
  the album-art URLs the browser loads.
- A LAN server faded out to local music just because the internet went down.
- Random mix replaying the same 200 songs in a loop all day.
- A server that's down blocking the engine or the web page. Every call has a timeout and runs off the
  main tick.
- Upgrading boxes that don't use it: the source must stay off until someone logs in, with no change to
  their current playback.

## Approaches considered

| | Approach | Trade-off | Decision |
|---|---|---|---|
| **A** | One `MediaServerSource(MpvSource)` + an adapter interface in a new `/opt/streamer/mediaserver.py`; mpv plays stream URLs from the adapter | Reuses mpv playback, pause/resume, fades, buffer reading and art; Jellyfin becomes one adapter class | **Picked** (Jake, 2026-12-13) |
| B | A separate source per server type (Navidrome, Jellyfin, Plex…) | Duplicate UI and engine code; clutters the priority list | Rejected |
| C | Mount the NAS share into the Local Library | Shuffle-only, no playlists; the installer's mirror can delete files on the share | Rejected |

## Behavior

### 1. Login (Sources → Media Server, admin only)

| Field | Notes |
|---|---|
| Server type | Dropdown. v1 has only **Subsonic / Navidrome** (`subsonic`). |
| Server URL | `http://` or `https://`. Trailing `/` and a trailing `/rest` are stripped. A path prefix is kept (`https://host/navidrome`). |
| Username | |
| Password | Write-only. The page shows "saved" and never fills the field back in. |

- **Test & save:** calls `ping` and then `getMusicFolders`. If both succeed, the login is saved and the
  page shows the server name and version (from the OpenSubsonic fields when the server sends them,
  e.g. "Navidrome 0.5x"), plus the library list. If either fails, nothing is saved and the page shows
  why, in plain words:
  - Subsonic error 40 → "Wrong username or password"
  - Connection refused or timeout → "Can't reach the server at {url}"
  - TLS error → "The server's HTTPS certificate isn't trusted"
  - Not Subsonic JSON → "That address doesn't look like a Subsonic/Navidrome server (try adding or
    removing /navidrome)"
- **Forget:** clears the URL, username, password and the imported items, and turns the source off.
- Help text on the tab: *"Tip: create a separate user on your server for this box, without admin
  rights."*

### 2. Auth (Subsonic adapter)

- Every request sends `u`, `t = md5(password + salt)`, `s = salt` (a new random 12-char salt per
  request), `v=1.16.1`, `c=CanopyAudio` and `f=json`.
- If the server answers **error 41** (token auth not supported, e.g. LDAP-backed users), the adapter
  switches to `p=enc:<hex(password)>` for that server and remembers it in config (`auth: "enc"`). Over
  plain `http://` to a non-LAN host, this shows a warning on the tab: "This server only accepts
  the password itself; use https."
- The password is stored in `config.json` under `sources.mediaserver`, alongside the Pandora login
  (`/var/lib/streamer`, mode 600). Token auth needs the real password to make each token, so storing
  only a hash isn't possible.

### 3. What it plays

Imported items work like Pandora stations, through an **"Add from server"** page that has checkboxes.
Each becomes an entry in `playlists` with a `ref`:

| Item | `ref` | Server calls |
|---|---|---|
| A server playlist | `playlist:<id>` | `getPlaylist` |
| Starred songs | `starred` | `getStarred2` (with `musicFolderId` when a library is picked) |
| Random mix | `random` | `getRandomSongs` (`size`, `musicFolderId`) |
| Random mix: a genre | `random:genre:<name>` | `getRandomSongs` (`genre`, `musicFolderId`) |

- The import page lists the server's playlists (name and song count), plus Starred songs, Random mix
  and up to the 40 largest genres from `getGenres`.
- **Library** (on the tab): "All libraries" (default) or one music folder. It applies to Starred and
  the random mixes. Playlists play as they are on the server.
- **Shuffle** uses the existing per-source switch for playlists and starred. Random mixes are random
  by nature, so the switch is hidden for them.
- **Random top-up:** fetch 200 songs. When 10 or fewer are left in mpv's playlist, fetch another 200
  in a background thread and append them (`loadfile <url> append`), skipping any id played in the last
  500. mpv's playlist is trimmed so it never grows past 400 entries. Random refs run with
  `--loop-playlist=no`; the top-up keeps them going.
- Playlists and starred loop (`--loop-playlist=inf`) as other sources do. An empty item →
  "playlist is empty" and normal failover.

### 3a. Skip and Previous (decided with Jake)

The Now Playing controls for this source are **Previous · Play/Pause · Next**, the same layout as Internet
Radio. Stop moves off the main row for this source, as it did for radio.

- **Next:** the existing `next()` (mpv `playlist-next force`). On a random mix, if the next song isn't
  queued yet, the top-up runs first, so Next never lands on silence.
- **Previous** works like every music app:
  - **more than 3 s into the song:** restart it (`seek 0 absolute`)
  - **in the first 3 s:** go back one song (`playlist-prev force`)
  - **on the first song of a playlist or starred list:** wraps to the last song, because those loop
  - **on a random mix:** goes back through the songs already played. mpv's playlist keeps them, and
    the 400-entry trim only removes the oldest *played* songs, so Previous can go back up to ~200
    songs. At the very first song of the session it restarts that song.
- Previous and Next work the same way during an ad and a fade as they do for radio today: during an ad,
  it ends the ad; during a fade-down or fade-up, it aborts the break, then moves.
- A song reached by Previous gets reported to the server again only if it passes the 50% / 4 min mark
  again.
- **Engine:** `MediaServerSource.prev()`. The engine's `prev` command already calls `src.prev()` when the
  source has one, so it needs no change except the error text, which becomes "Previous isn't available
  for {source}".
- **Status / UI:** status gains `can_prev` (true for radio and mediaserver). The dashboard's left button
  uses `can_prev` instead of the `RADIO` flag, with the label "Previous" (radio keeps "Previous station").
  That way Local Library or YouTube Music can get Previous later by adding just a `prev()`.

### 4. Streaming

- mpv gets `stream` URLs, one per song: `…/rest/stream?id=<id>&<auth>` plus quality options.
- **Stream quality** setting on the tab:

  | Choice | Params |
  |---|---|
  | **Original** (default) | none (the server sends the file as stored) |
  | 320 kbps | `format=mp3&maxBitRate=320` |
  | 192 kbps | `format=mp3&maxBitRate=192` |
  | 128 kbps | `format=mp3&maxBitRate=128` |

  Original suits the LAN. A box reaching the server over the internet with a slow upload can pick lower.
- Each m3u entry gets `#EXTINF:<duration>,<artist> - <title>`, and the source keeps an id → song map
  (title, artist, album, duration, coverArt id) so `now_playing()` and `art()` come from the map, not
  from the URL.
- Every URL carries a salted token, so a leaked URL can't be turned back into the password. The m3u
  still lives in `/run/streamer` (service-user only), and every log and event line goes through a
  `redact()` that replaces `t=`, `s=`, `p=` and `u=` values with `***`.

### 5. Internet or LAN (`needs_internet`)

`needs_internet` becomes a property for this source:
- **False** when the URL's host is an IP literal that's private, loopback, link-local or CGNAT
  (100.64/10, which covers Tailscale), or a `.local` / dotless hostname. It is also False when the host
  name *resolves* only to such addresses; that check is cached for 10 minutes.
- **True** otherwise (e.g. `music.trside.com` through the Cloudflare Tunnel).
- Config-file override `mediaserver_internet`: `auto` (default) / `yes` / `no`.

With False, the outage layer leaves this source alone: no fade to local, no outage events. If the
server itself goes down, the existing failover handles it (mpv can't open the next URL → silence /
dead process → next source). Recommendation for Jake's own box: use `http://192.168.1.100:4533`.

### 6. Health and failover

- `precheck()` = `ping` (8 s timeout) + the active item resolves to at least 1 song. That's what the
  promotion check (`retry_minutes`) uses before switching back to this source.
- `configured()` fails with "log in to your media server (Sources → Media Server)" until a login is
  saved, so the source is never picked before then.
- `buffer_seconds()`, `song_remaining()`, `track_marker()`, `pause()` / `resume()` and `set_volume()`
  are inherited from `MpvSource`, so outage fade, ads and casts work unchanged.

### 7. Album art

- `art()` returns the `getCoverArt?id=<coverArt>&size=600&<auth>` URL with a **stable cache key**
  `ms:<server-host>:<coverArt>`. `ArtCache.fetch()` gains an optional `key=` argument, because the
  salted URL changes every time and would otherwise never hit the cache. The browser only ever loads
  `/art/<hash>` from the box, so the token never reaches the browser.
- No cover → the existing designed fallback tile.

### 8. Reporting plays

- **Report plays to the server** switch, default **on**.
- At song start: `scrobble?id=<id>&submission=false` (shows as "now playing" on the server).
- When the song passes 50% or 4 minutes, whichever comes first: `scrobble?id=<id>&submission=true`.
- Calls are fire-and-forget in a worker thread with a 5 s timeout. A failure is logged once per
  10 minutes and never affects playback.

### 9. Upgrades

- `SOURCE_LABELS` gains `"mediaserver": "Media Server"`. `full_priority()` already places a new key just
  above Local Library, so no migration code is needed.
- The default config block is `{"enabled": true, "type": "subsonic", "url": "", "username": "",
  "password": "", "auth": "token", "library": "", "quality": "original", "report_plays": true,
  "shuffle": true, "playlists": [], "active": 0}`. With no URL, `configured()` fails, so upgraded boxes
  behave exactly as before.

## Engine and code changes (for the builder)

- **New file `/opt/streamer/mediaserver.py`** (another heredoc in the installer):
  - `class MediaServerError(Exception)`, carrying a user-facing `message` and a `kind`
    (`auth`, `unreachable`, `tls`, `not_server`, `other`).
  - Dataclasses `ServerInfo(name, version)`, `Library(id, name)`, `Item(ref, name, count)` and
    `Song(id, title, artist, album, duration, cover_id)`.
  - `class Adapter` (interface): `ping() -> ServerInfo`, `libraries()`, `items()` (playlists + built-ins
    + genres for the import page), `songs(ref, library, limit=None, exclude=()) -> [Song]`,
    `stream_url(song, quality)`, `cover(song) -> (url, cache_key) | None`,
    `report(song, finished: bool)`.
  - `class SubsonicAdapter(Adapter)`: a `requests.Session`, 8 s timeout, JSON envelope checking
    (`subsonic-response.status` / `error.code`), salted-token auth with the error-41 fallback,
    and `redact()`.
  - `ADAPTERS = {"subsonic": SubsonicAdapter}`. Jellyfin later adds `"jellyfin": JellyfinAdapter`.
- **`MediaServerSource(MpvSource)`** in engine.py: `key = "mediaserver"`, the `needs_internet`
  property, `build_playlist(ref)` through the adapter, the id → song map, the random top-up thread,
  `now_playing()` / `art()` from the map, and the scrobble worker. `stop()` also stops the threads.
- **Engine commands** (same shape as Pandora's): `mediaserver_set_account(type, url, username,
  password)` → test then save; `mediaserver_forget`; `mediaserver_items` (for the import page);
  `mediaserver_set_options(library, quality, report_plays)`. Imports reuse the existing playlist
  add/remove commands.
- **Status JSON:** `sources.mediaserver` → `{configured, type, url, username, has_password,
  server_name, server_version, library, quality, report_plays, error}`. The password is never included.
- **Events:** `Media Server: logged in to {server_name} at {host}`, `Media Server: playing '{item}'
  ({n} songs)`, `Media Server: can't reach {host} ({why})`, `Media Server: login forgotten`.
- **`ArtCache.fetch(url, square=False, key=None)`:** `key` replaces the URL as the cache key when
  given. Existing callers are unchanged.

## UI changes

- **Sources → Media Server** tab, in priority order like the others:
  - status dot and Test
  - login box (type, URL, username, password, Test & save, Forget)
  - server name/version line
  - Library, Stream quality, Report plays
  - the imported items list (pick / remove, as on other sources)
  - **Add from server** button, which opens `mediaserver_import.html` (like `pandora_import.html`)
- Non-admins see the items list and can pick one, as on other sources, but not the login box or
  options.
- Now Playing: "Artist – Title", album art, and the item name as the source detail (e.g. "Media Server ·
  Starred songs").

## Release

- **Test builds:** `26.12.1001-test.2`, `-test.3`, … on jonesserver. These continue the current test line,
  which already holds outage fade and ads.
- **The mass release:** the first full date-style release, carrying outage fade + store ads + Media
  Server. Under `specs/versioning.md`, its version is the **day it ships**, e.g. `26.12.1501` for Dec 15,
  not `26.12.1001`. The tag `v26.12.1001-test.1` already exists and dates the ads build. The updater
  orders `26.12.1501` above every `26.12.1001-test.N`, so test boxes see it as an update.
- **Release notes:** `docs/releases/26.12.DDNN.md` merges 26.12.0901.md, 26.12.1001.md and a Media
  Server section, and drops the maintainer test sections. The old test notes stay as they are.
- **Release gates:** the outage-fade and ads test checklists from their notes must pass on jonesserver
  with the final build, plus the Media Server checks below.

## Testing

- **`tests/test_mediaserver.py`**, against a fake Subsonic server (`http.server` in a thread with canned
  JSON and a 3-second audio file):
  - token = md5(password + salt), with a new salt on every request
  - the error-41 → `enc:` fallback, and that it's remembered
  - 40 / timeout / TLS / non-JSON → the right `kind` and message
  - URL normalization (trailing `/`, `/rest`, path prefix)
  - every ref type builds the right call and params, including `musicFolderId`
  - random top-up appends at ≤ 10 left, skips recent ids and caps at 400
  - quality params
  - scrobble timing (start, 50% / 4 min), and a failure doesn't affect playback
  - Previous: restart after 3 s, back one song in the first 3 s, wrap on looped lists, walk back
    through a random mix, restart at the first song of a session; Next on a random mix tops up first;
    Previous/Next during an ad and during a fade
  - `redact()` on a log line containing every secret param
  - the art cache key is the same across two salted URLs
  - the `needs_internet` table: 192.168.x, 10.x, 172.16–31, 127.x, 169.254.x, 100.64.x, `nas.local`,
    `nas`, `music.trside.com`, and a public name resolving to a private IP
  - the `mediaserver_internet` override
- **`tests/test_outage.py`:** a LAN media server keeps playing through a declared outage, and an
  internet one fades like the others.
- **`tests/test_ads.py`:** a break during a Media Server song pauses and resumes at the same position.
- **`tests/test_ui_mediaserver.py`:**
  - admin-only login and forget, with CSRF
  - the password is never in the HTML or status JSON
  - the import page lists items and adds the checked ones
  - a non-admin can pick an item
- **Upgrade test:** a 26.12.1001-test.1 config gains a `mediaserver` block, the priority puts it above
  `local`, and playback is unchanged.
- **On jonesserver:**
  - log in to Navidrome by the LAN URL, then by `https://music.trside.com`
  - play each item type for 10 min, including the "ipod" library on its own
  - a random mix for 2 h with no repeats
  - stop Navidrome mid-song → fails over, then comes back when Navidrome returns
  - block WAN at the gateway → the LAN URL keeps playing and the trside URL fades to local
  - an ad break and an AirPlay cast mid-song
  - check that plays show up in Navidrome under the box's user

## Left to the builder

- The exact Subsonic API version string to send, and whether to read OpenSubsonic extensions beyond
  the server name/version.
- The top-up batch size and thresholds, if 200 / 10 / 400 behaves badly on the Chromebox's 2 GB.
- Layout and help text of the tab and the import page, following the existing Sources tabs.
- Whether genre mixes show song counts.
