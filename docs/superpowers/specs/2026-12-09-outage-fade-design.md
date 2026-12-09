# Canopy Audio — Outage fade (get ahead of silence when the internet drops)

Status: design, approved approach A · 2026-12-09 · ships as the first date-style release (`26.12.DDNN`)

## Why

On 2026-12-09 the office box lost its internet. It failed over to the offline library only after the
stream went silent (20 s of dead air per failed source), and when the internet came back it stayed on
the offline library. The only way back to the primary today is the periodic promotion check every
`retry_minutes` (default 15). That check only triggers when the timer comes due, not when the internet
comes back, so the box can sit on local for up to 15 minutes, longer if one promotion attempt fails.

Jake's goal: **avoid as much silence as possible, and never startle anyone.** The box should notice the
outage while the stream is still playing from its buffer, use that buffer, and fade over to offline
music before the speakers go quiet. When the internet is back it should return to the primary at a
natural break, gently.

## Goals

- Detect an internet outage within ~10 s, independent of the audio.
- Keep playing what the streaming source has already buffered; fade to offline music before it runs out.
- No source ever goes silence → full volume or full volume → silence without a fade.
- Return to the best available source after the connection is stable, at the end of the current
  offline song, with a short fade-in.
- Works with an empty offline library: fade out, wait quietly, fade back in when service returns.

## Non-goals

- No change to how casts (AirPlay / Bluetooth) work. They're LAN-only and keep playing through an outage.
- No new sources, no UI redesign beyond a status line and a few settings.
- Doesn't replace silence-failover or the 15-minute promotion. Those stay for failures that aren't
  network related (a dead player, an expired account, a station that's down).

## Anti-goals (would be a failure even if it "works")

- Music cutting in at full volume after silence, or stopping dead mid-song.
- Flapping: fading back and forth on a link that drops for a few seconds at a time.
- Cascading through Pandora → Radio → YouTube Music during an outage, each failing in turn. That cascade
  is today's behavior and it's pointless when the internet is down.
- Waiting on a 15-minute timer after the internet comes back.

## Approaches considered

| | Approach | Trade-off | Decision |
|---|---|---|---|
| **A** | Outage layer inside the engine, built like the cast override: a background net-check thread + an outage state machine in `Engine.tick()`; per-source volume and buffer hooks (mpv IPC, go-librespot API) | Each source needs a small volume hook; reuses existing patterns and is testable with a fake clock | **Picked** (Jake, 2026-12-09) |
| B | Fade at the PulseAudio level (`pactl set-sink-input-volume`) | One fade method for all sources, but has to map processes to sink inputs and tangles with the speaker/headphone auto-switch | Rejected |
| C | Separate watchdog service driving the engine's control API | Keeps engine code untouched, but duplicates engine state and races its failover | Rejected |

## Behavior (decided with Jake)

### 1. Detecting an outage
- A `NetWatch` thread checks every `outage_check_seconds` (default **5**).
- Each check tries a TCP connect (timeout 3 s) to a small set of targets in parallel; the internet is
  **up if any target answers**. Default targets: `apresolve.spotify.com:443`, `1.1.1.1:443`, `8.8.8.8:53`.
  A failed DNS lookup counts as a failed target.
- **Outage** = `outage_fail_count` (default **2**) checks in a row with every target failing (~10 s).
- **Restored** = the internet has been continuously up for `outage_stable_seconds` (default **60**).
  Any failed check during that window restarts the 60 s.
- NetWatch never blocks the engine loop; the engine reads its state each tick.

### 2. When an outage is declared (picked: option B, "ride the buffer")
Applies only if something is playing, it's not paused, no cast owns the speakers, and the current source
needs the internet (everything except `local`).

- Every tick, ask the current source how much audio it still has: `buffer_seconds()`.
  - mpv sources (Pandora, YouTube Music, Radio): `min(demuxer-cache-duration, time-remaining)`.
    Prefetched next tracks don't count, only the current song.
  - Spotify (go-librespot): unknown → `None`.
- **Start the fade when** `buffer_seconds() <= outage_buffer_margin` (default **10**) **or it's `None`**.
  - Pandora with a fully cached song → the fade lands on the end of the song.
  - Radio (≈10–30 s burst buffer) → fades almost immediately, mid-song. That's accepted: a 5 s crossfade, never dead air.
  - Spotify → fades immediately.
- Safety net: if the audio monitor hears silence for more than 2 s while riding the buffer, fade now
  (the buffer ran dry sooner than reported).

### 3. The fade
- **Offline library has playable tracks** (LocalSource precheck finds ≥1 file):
  start `local` at volume 0, then over `outage_fade_seconds` (default **5**) ramp the stream 100 → 0 and
  local 0 → 100 together. Stop the stream. Local is marked *playing because of an outage*.
- **Offline library is empty / missing**: ramp the stream 100 → 0 over the same time, stop it. Enter
  **waiting** state: nothing plays.
- In both cases internet-dependent sources are **skipped** by `pick()`, the promotion check and
  `reconcile_priority` while the outage lasts. No futile start attempts, no failure events, no cooldowns.
- Silence-failover is suppressed in waiting state (silence is expected) and on local during an outage it
  behaves as today.

### 4. Coming back (picked: option 2, "wait for the song to end")
When NetWatch reports *restored*:

- **From local:** pre-start the best available source (normal `pick()` order) **muted and paused** in the
  background while local keeps playing. When the current local song has ≤ 1.5 s left (checked 10×/s while returning) (or the track
  changes), stop local and unpause the new source, fading it 0 → 100 over `outage_return_fade_seconds`
  (default **3**).
  - If the pre-start fails, that source gets the normal cooldown and the next one in order is pre-started.
    If none can start, stay on local and try again after the cooldown (not 15 minutes).
  - Cap: if the local song still has more than `outage_return_max_wait` (default **360 s**) left when
    the pre-start is ready, crossfade after that wait instead of waiting longer (my call: a 10-minute
    track shouldn't hold the box off the primary).
- **From waiting (no offline music):** start the best available source at volume 0 and fade up over
  `outage_fadein_seconds` (default **8**).
- If the outage comes back during any of this, cancel the return, stop the pre-started source, stay put.

### 5. Edge cases
- **Paused when the outage hits:** stay paused. On resume during the outage, the source is treated as
  having no buffer → fade to local / waiting.
- **Stopped (playback off):** the layer tracks the internet state but does nothing; pressing Play
  during an outage starts local (with the 8 s fade-in) or waits.
- **Cast active:** the cast always wins. When the cast ends during an outage, `cast_tick()`'s resume or
  restart of a source that needs the internet is routed through the outage layer (local or waiting)
  instead of restarting the stream.
- **Boot with no internet:** same rules as any outage: local fades in, or the box waits silently, then
  returns when the internet is stable. (Matches the CTGMusicPC requirement: boot and play without
  internet, start on its own once a connection comes up.)
- **Local is the primary (top of the order):** the outage layer has nothing to do.
- **Local disabled by the admin:** treated like an empty library: fade out, wait, fade back in (my call).
- **Manual controls:** Skip on local works normally. Choosing a source on the page or changing the
  priority during an outage only reorders. Sources that need the internet aren't started until it's
  back.

## Engine changes (for the builder)

- `NetWatch` class (thread): `state()` → `{"up": bool, "since": t, "last_check": t}`; injectable connect
  function for tests.
- `Engine.outage_tick(now)` called after `cast_tick()` and before the normal pick/silence logic; returns
  True while it owns playback (riding/fading/waiting/returning), like `cast_tick()`.
- Small state record like `CastState`: `phase` ∈ {`none`, `riding`, `fading`, `on_local`, `waiting`,
  `returning`}, timestamps, the source being returned to.
- `Source` gains `needs_internet` (False only for `local`), `set_volume(pct)` and `buffer_seconds()`
  (default `None`).
  - `MpvSource`: `set_volume` via IPC `set_property volume`; `buffer_seconds` from
    `demuxer-cache-duration` and `time-remaining`; `start(volume=100, paused=False)` instead of the
    hard-coded `--volume=100`. Applies to Pandora's own mpv start too.
  - `SpotifySource`: `set_volume` via go-librespot `POST /player/volume` (verify the endpoint and its
    0–100 vs steps scale against the pinned go-librespot version, `volume_steps: 100` is already set);
    `start(volume, paused)` = play then immediately pause when `paused`.
- Fades are stepped in the engine loop (~10 steps/s over the fade length; the loop sleeps 1 s today, so
  fades run in a short helper thread per fade or the loop shortens its sleep while a fade is active,
  builder's choice).
- `pick()` / promotion / `reconcile_priority` skip `needs_internet` sources while NetWatch says down.
- Events: `internet down — riding buffer (Pandora, 74 s left)`, `fading to offline music`,
  `internet down — waiting (no offline music)`, `internet back, stable 60 s — returning to Spotify at
  end of song`, `back on Spotify`.

## UI changes

- Now Playing status line: **"Internet down — playing offline music"** / **"Internet down — waiting
  to resume"** / **"Internet back — returning to Spotify after this song"**.
- Settings → Failover, new fields with the defaults above: enable outage fade (on), check interval
  (5 s), stable-for (60 s), fade length (5 s), buffer margin (10 s), fade-in from silence (8 s), return
  fade (3 s). `outage_fail_count`, targets and max-wait are config-only (not on the page).
- Engine status JSON gains an `outage` block (phase, internet up/down, since).

## Release

- First date-style version: `CANOPY_VERSION="26.12.DDNN"` for the day it ships; notes in
  `docs/releases/26.12.DDNN.md`; test builds `-test.N`.
- The versioning note's one-time tasks ship with it: ordering test (`26.12.0701` > `3.4.1`, etc.) and the
  README line under "For maintainers: publishing a release".

## Testing

- `tests/test_outage.py`: drive the real `Engine.tick()` with a fake clock, fake sources (internet-aware
  start/precheck, reportable buffer, volume recorder) and a fake NetWatch, like the 2026-12-09 simulation.
  Cases: Pandora rides to end of song; radio fades within margin; Spotify fades immediately; empty
  library → fade out, wait, fade in; return waits for end of local song; return cap; flapping link
  (down/up every 20 s) never fades back; pre-start failure falls to next source; cast during outage;
  paused during outage; boot offline.
- `NetWatch` unit tests with an injected connect function (any-target-up, fail count, stable window).
- On jonesserver: pull the WAN cable / block egress with nftables for 2 min, with Pandora, Radio and
  Spotify each as primary, and with the offline folder emptied.

## Left to the builder

- Exact fade curve (linear in perceived loudness is nicer than linear percent; either is acceptable).
- Fade threads vs a faster loop while fading.
- Exact wording of events and settings help text, following the existing style.
