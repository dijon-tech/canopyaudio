# Canopy Audio — Store ads (play short announcements between the music)

Status: design, approved by Jake · 2026-12-09 · ships **after** outage fade (reuses its volume/fade hooks)

## Why

A building running Canopy may want to play its own announcements over the speakers, such as store ads,
specials or reminders, without someone standing at a mixer. The admin uploads short clips, turns ads on,
picks how often they play, and the box handles the rest: the music fades down, an ad plays, and the
music fades back up where it left off.

Jake's standing goal from the outage-fade work applies here too: **never startle anyone.** Nothing
cuts in or out at full volume, and an ad is never much louder than the music around it.

## Goals

- An admin-only ads library, separate from the offline music.
- Ads on/off switch, **off by default**. With ads off, behavior is exactly what it is today.
- Interval in minutes between ad breaks.
- Play ads **in order** or **shuffled**.
- Fade the music down → play one ad → fade the music back up, without losing the song's place.
- Ads come out at roughly the same loudness as the music, whatever their mastering.

## Non-goals (v1)

- Per-ad schedules (time of day, business hours, day of week) and start/expiry dates.
- More than one ad per break.
- Ducking (music low under the ad instead of fully faded).
- Per-ad play reports beyond a play count and the event log.
- Ads in casts: a cast (AirPlay / Bluetooth) is never interrupted by an ad.

## Anti-goals (would be a failure even if it "works")

- An ad blasting in louder than the music, or music cutting back in at full volume.
- Losing the listener's place in a Pandora / Spotify / YouTube Music song because of an ad.
- Silence-failover treating an ad break as a dead source and switching or putting a source in cooldown.
- The same ad playing back-to-back in shuffle mode while other ads haven't played yet.
- Ads interrupting a cast, or playing while the box is stopped or paused.

## Approaches considered

| | Approach | Trade-off | Decision |
|---|---|---|---|
| **A** | Ad layer inside the engine, like the cast override and the outage layer: an ad state machine in `Engine.tick()`, a separate mpv instance plays the ad, the music source is faded and paused through the `set_volume()` / `pause()` / `resume()` hooks | Needs outage fade's volume hooks first; reuses existing patterns; testable with a fake clock | **Picked** (2026-12-09) |
| B | Fade at the PulseAudio level (`pactl set-sink-input-volume`) | Already rejected for outage fade: maps processes to sink inputs and tangles with the speaker/headphone auto-switch | Rejected |
| C | Treat ads as another source in the priority list | Stops and restarts the stream at every break: loses the song position and uses up Pandora skips | Rejected |

## Behavior (decided with Jake)

### 1. The ads library
- Folder: `/srv/music/ads` (`STREAMER_ADS_DIR`). Separate from `/srv/music/offline`, so the outage
  fallback and the Local Library never play ads as music.
- Admin-only **Ads** page (`@admin_required`): upload, list, delete. Reuses the offline-music upload
  path: same accepted extensions (`MUSIC_EXT`), one file per request, the same "stop 1 GB short of
  full" disk guard.
- Per ad, stored in the config (keyed by file name): **enabled** (on/off), **position** (for in-order
  mode, drag or up/down), **volume trim** (−6 to +6 dB, default 0), **play count**, **last played**.
- An ad added by upload is enabled and goes to the end of the order. A file that disappears from the
  folder drops out of the list.

### 2. Loudness
- mpv plays each ad with a loudness filter: `--af=lavfi=[loudnorm=I=-16:TP=-1.5:LRA=11]` plus
  `--volume` for the per-ad trim. No new packages, the uploaded file is never modified.
- The target (`ads_loudness_lufs`, default **−16**) is config-file only. Builder: sanity-check it by ear
  against Pandora/Spotify on jonesserver and adjust the default if ads sit clearly above or below the
  music.
- Ads play through the same sink as the music, so the box's master volume applies to both.

### 3. Settings (on the Ads page)
| Setting | Default | Range |
|---|---|---|
| Ads enabled | **off** | on/off |
| Play an ad every | **15** min | 1–240 |
| Order | **in order** | in order / shuffle |
| When | **at end of song** | at end of song / exactly on the interval |

Config-file only: `ads_fade_down_seconds` (**2**), `ads_fade_up_seconds` (**3**), `ads_gap_seconds`
(**0.5**, silence between fade-down and ad and between ad and fade-up), `ads_max_wait_seconds`
(**180**), `ads_loudness_lufs` (**−16**).

### 4. When a break happens
- The **interval timer** counts only while music is actually playing to the speakers. It does not count
  while stopped, paused, during a cast, or in the outage layer's `waiting` state (nothing playing).
  It restarts at the end of each break, so "every 15 min" means 15 min of music between ads.
  Turning ads on starts the timer fresh (no ad right away).
- **Due** = the timer has reached the interval.
- **Exactly on the interval:** the break starts as soon as it's due.
- **At end of song:** once due, the break starts when the current song has ≤ 1.5 s left, or the
  track changes, whichever comes first. If neither happens within `ads_max_wait_seconds` (180 s) of
  becoming due, the break starts anyway.
  - mpv sources: `time-remaining` / track change via IPC (same data the outage layer reads).
  - Spotify: track position/duration or track change from go-librespot's status (builder verifies the
    fields against the pinned version); if unavailable, the 180 s cap applies.
  - Radio has no song boundaries. *Builder's call (marked):* use the ICY stream-title change as the
    song boundary when the station sends one; otherwise the cap decides.
- No break if ads are on but no ad is enabled. The Ads page shows "Ads are on, but no ads are enabled."

### 5. The break
1. Fade the current source 100 → 0 over `ads_fade_down_seconds` (2 s).
2. **Radio:** keeps running at volume 0 (live, nothing to lose). **Pandora, Spotify, YouTube Music,
   offline music:** pause at 0.
3. Wait `ads_gap_seconds`, play **one** ad in the separate ad player.
4. Wait `ads_gap_seconds`. Resume the paused source (or keep the radio running), fade 0 → 100 over
   `ads_fade_up_seconds` (3 s).
   - Radio's existing `resume(paused_for)` logic is irrelevant (it was never paused).
5. Increment the ad's play count, set last played, log the event, restart the interval timer.

**Which ad:**
- *In order:* the next enabled ad after the last one played, wrapping round. Order changes take effect
  from the next break.
- *Shuffle:* a shuffle-bag. Every enabled ad plays once, in random order, before any repeats; a new bag
  never starts with the ad that ended the previous one (unless there's only one). Enabling/adding an ad
  adds it to the current bag; disabling/deleting removes it.

### 6. Interactions and edge cases
- **Cast starts during a break:** stop the ad immediately; the cast wins. The music source is left
  paused/muted for the cast layer to handle as it does today; when the cast ends, the source resumes with
  the normal 3 s fade-up. The interval timer restarts.
- **Skip pressed during an ad:** ends the ad early and goes straight to step 4. *(My call: whoever can
  press Skip on Now Playing can skip an ad; the same button, no new permission.)*
- **Stop pressed during an ad:** stop the ad and the music, as Stop does today.
- **Pause pressed during an ad:** stop the ad, leave the source paused (already is), restart the timer.
  Resume brings the music back with the 3 s fade-up.
- **Ads turned off during a break:** the current ad finishes, then the music fades back up.
- **Internet drops during a break:** the ad finishes (local file). The source isn't resumed; the
  outage layer takes over from there (local or waiting) as if the outage had just been declared with
  no buffer left.
- **During an outage on offline music:** breaks happen as normal (both the ad and the music are local).
- **Ad fails to play** (corrupt file, mpv dies, nothing audible within 3 s): warning event, skip
  straight to step 4, restart the timer. A file that fails 3 breaks in a row is disabled with a warning
  event.
- **Silence-failover / outage silence safety-net:** suppressed for the whole break and for 5 s after
  fade-up completes.
- **Promotion check (`retry_minutes`) and outage return:** never start a source switch during a break;
  if one comes due, it waits until the break has finished.
- **Source dies during a break** (paused player exits): after the ad, the engine's normal failover runs
  instead of the resume.

## Engine changes (for the builder)

- New `AdPlayer`: owns its own mpv process (own IPC socket, log `ads.log`), `play(path, trim_db)`,
  `stop()`, `alive()`, `finished()`.
- `Engine.ads_tick(now)` called after `cast_tick()` and `outage_tick()` (both win over ads) and before
  the normal pick/silence logic; returns True while it owns playback (fading down, in the ad, fading up),
  like `cast_tick()`.
- Small state record like `CastState`: `phase` ∈ {`idle`, `due`, `fading_down`, `playing_ad`,
  `fading_up`}, `music_seconds` (interval counter), `due_since`, current ad, shuffle bag, the source being
  faded and whether it was paused.
- Uses outage fade's `Source.set_volume(pct)` and the fade stepping (same helper/thread), and the existing
  `pause()` / `resume()`.
- Status JSON gains an `ads` block: enabled, phase, current ad name, seconds until next break.
- Events: `ad break — {name}`, `ad skipped — {name}`, `ad failed — {name} ({why})`, `ad disabled after 3
  failures — {name}`.

## UI changes

- New admin-only **Ads** page in the nav: the four settings, upload (same widget as offline music), the
  list with enabled toggle, order (in-order mode), trim, play count, last played, delete.
- Now Playing status line during a break: **"Ad: {name}"** (file name without the extension).
  Between breaks, when ads are on, a small line: **"Next ad in ~{n} min"**.
- Users without admin rights see the "Ad: …" line and can press Skip, but don't see the Ads page.

## Release

- Date-style version (`26.12.DDNN`) after the outage-fade release; notes in `docs/releases/`.

## Testing

- `tests/test_ads.py`: drive the real `Engine.tick()` with a fake clock, fake sources (volume recorder,
  pause/resume recorder, reportable time-remaining) and a fake AdPlayer, like the outage tests.
  Cases: interval counts only while playing; exact-interval break; end-of-song break; 180 s cap; radio
  stays running muted, others pause and resume; in-order wraps; shuffle-bag never repeats before the bag
  empties and never starts a bag with the previous ad; cast mid-ad; skip / stop / pause mid-ad; ads turned
  off mid-break; outage during a break; failed ad disables after 3; no silence-failover during and 5 s
  after a break; promotion waits for the break.
- On jonesserver: each source as primary with a 1-minute interval for 15 minutes; a loud and a quiet ad
  to check loudnorm by ear; a cast during an ad.

## Left to the builder

- Fade curve (same choice as outage fade).
- Ads page layout and help text, following the existing pages' style.
- Exact Spotify status fields for song end; ICY title handling for radio.
- Where the shuffle bag lives (memory is fine; it may restart after a reboot).
