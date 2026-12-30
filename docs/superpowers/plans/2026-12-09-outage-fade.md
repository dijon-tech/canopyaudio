# Canopy Audio 26.12.DDNN — Outage Fade Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When the internet drops, the box keeps playing the stream's buffer, crossfades to offline music (or fades to silence if there is none) before the audio runs out, and returns to the best source at the end of the current offline song once the connection has been stable for 60 s, always with a fade.

**Architecture:** A `NetWatch` thread in `engine.py` reports `online` / `up_since`. A new `Engine.outage_tick(now)` state machine (built like `cast_tick()`) runs after the cast layer and owns playback while it fades, waits or hands back. Sources gain `needs_internet`, `set_volume()`, `buffer_seconds()` and `start(volume, paused)`. `pick()`, promotion and `reconcile_priority` skip internet sources while the box is offline. Fades are stepped by the engine loop, which sleeps 0.1 s instead of 1 s while a fade runs.

**Tech Stack:** Bash installer with embedded Python (`engine.py`, `ui.py`, Jinja templates as heredocs in `install-canopy.sh`), mpv JSON IPC, go-librespot local API, pytest via `tools/extract.py`.

**Spec:** `docs/superpowers/specs/2026-12-09-outage-fade-design.md`

## Global Constraints

- All code changes go in `install-canopy.sh` (the `engine.py`, `ui.py`, `dashboard.html` and `settings.html` heredocs). Tests import the extracted modules through the `extracted` / `app_env` fixtures in `tests/conftest.py`.
- Version: `CANOPY_VERSION="26.12.DDNN"` for the day it ships (all four `DDNN` digits); test builds `26.12.DDNN-test.N`; notes in `docs/releases/26.12.DDNN.md`.
- Config defaults (new top-level keys in `DEFAULT_CONFIG`; `deep_merge` brings them into existing installs):
  `outage_enabled: True`, `outage_check_seconds: 5`, `outage_fail_count: 2`, `outage_stable_seconds: 60`,
  `outage_fade_seconds: 5`, `outage_buffer_margin: 10`, `outage_fadein_seconds: 8`,
  `outage_return_fade_seconds: 3`, `outage_return_max_wait: 360`,
  `outage_targets: ["apresolve.spotify.com:443", "1.1.1.1:443", "8.8.8.8:53"]`.
- Clamps on save: check 2–60, stable 10–600, fade 1–30, margin 3–60, fade-in 1–30, return fade 1–30. `outage_fail_count`, `outage_targets`, `outage_return_max_wait` are config-file only.
- Net check: TCP connect, 3 s timeout per target, targets in parallel; **up if any target answers**; failed DNS = failed target.
- Silence safety net while riding the buffer: **2 s** of monitor silence → fade now.
- Return trigger from local: local song has **≤ 1.5 s** (final-review ruling; was 1 s) left, or its playlist position changed, or `outage_return_max_wait` elapsed (then crossfade over `outage_fade_seconds`).
- Now Playing copy (exact): `Internet down — playing offline music` (phases `fading`, `on_local`), `Internet down — waiting to resume` (`waiting`), `Internet back — returning to {label} after this song` (`returning`), `Internet down — switching to offline music soon` (`riding`; **plan's call**, the spec has no line for this phase).
- Event copy (exact prefixes): `internet down — riding buffer ({label}, {n} s left)`, `fading to offline music`, `internet down — waiting (no offline music)`, `internet back, stable {n} s — returning to {label} at end of song`, `back on {label}`.
- Silence-failover and the `retry_minutes` promotion stay for failures that aren't network related; promotion is skipped while `outage.phase != "none"`.
- **Plan's call:** NetWatch's first check runs synchronously in `start()`, and a first all-fail sets `online = False` immediately (no debounce at boot), so a box booting offline never tries the streams.

## Review Focus

1. **Link flaps (down 15 s / up 15 s, repeatedly)** → expected: never more than one fade to local; no return until 60 s continuous up (Task 5 test `test_flapping_link_returns_once_after_stable`).
2. **Internet comes back while still riding the buffer, before any fade** → expected: phase back to `none`, the stream keeps playing at volume 100, no fade (Task 4 test `test_blip_while_riding_keeps_stream`).
3. **Local player dies while on local during an outage** (corrupt file / mpv crash) → expected: local restarts (cooldown permitting) or the box goes to `waiting`. Never a stream start attempt while offline (Task 6 test `test_local_dies_during_outage_never_tries_streams`).
4. **Admin turns outage fade off mid-outage** → expected: layer goes to `none` and today's behavior resumes; any pre-started source is stopped (Task 6 test `test_disable_mid_outage_releases`).
5. **Pre-started return source dies before the local song ends** → expected: cooldown, next source pre-started, local keeps playing (Task 5 test `test_prestarted_source_dies_falls_to_next`).

---

### Task 1: NetWatch

**Files:**
- Modify: `install-canopy.sh`, the `engine.py` heredoc: new `class NetWatch` placed before `class Engine`; `DEFAULT_CONFIG` gains the `outage_*` keys from Global Constraints.
- Test: `tests/test_netwatch.py` (new)

**Interfaces:**
- Produces:
  - `NetWatch(cfg_fn: Callable[[], dict], connect: Callable[[str, int, float], bool] | None = None, clock=time.time)`
  - `NetWatch.check_once() -> bool`: one round (all targets in parallel, `ThreadPoolExecutor`); updates state; returns whether any target answered.
  - `NetWatch.online: bool`, `NetWatch.up_since: float | None` (time of the first success after the last outage; `None` while offline), `NetWatch.last_check: float`.
  - `NetWatch.start() -> None`: runs `check_once()` synchronously, then a daemon thread loops `check_once()` every `cfg["outage_check_seconds"]`.
  - `NetWatch.state() -> dict` → `{"online", "up_since", "last_check"}`.
- Default `connect`: `socket.create_connection((host, port), timeout)`, closed at once; any `OSError` (including `socket.gaierror`) → `False`.

- [ ] **Step 1: Write the failing tests**

```python
def test_up_if_any_target_answers(E):
    nw = E.NetWatch(lambda: cfg(), connect=lambda h, p, t: h == "8.8.8.8")
    assert nw.check_once() is True and nw.online is True

def test_down_after_fail_count(E, clock):
    ok = {"v": True}
    nw = E.NetWatch(lambda: cfg(), connect=lambda h, p, t: ok["v"], clock=clock)
    nw.check_once(); ok["v"] = False
    nw.check_once(); assert nw.online is True            # 1 failure: still online
    nw.check_once(); assert nw.online is False and nw.up_since is None

def test_up_since_set_on_first_success_after_outage(E, clock): ...
    # down (2 fails) -> clock=+30 -> success: online True, up_since == clock()

def test_failure_during_stable_window_resets_up_since(E, clock): ...
    # down, success at t0, one failure, success at t1: up_since == t1, online stays True after 1 failure

def test_start_first_check_all_fail_is_offline_immediately(E):
    nw = E.NetWatch(lambda: cfg(), connect=lambda *a: False); nw._loop = lambda: None
    nw.start(); assert nw.online is False

def test_dns_failure_counts_as_failed_target(E, monkeypatch): ...
    # default connect with socket.create_connection raising socket.gaierror -> False

def test_targets_parsed_host_port(E):
    seen = []
    nw = E.NetWatch(lambda: cfg(outage_targets=["a.example:443", "1.2.3.4:53"]),
                    connect=lambda h, p, t: seen.append((h, p, t)) or False)
    nw.check_once(); assert sorted(seen) == [("1.2.3.4", 53, 3.0), ("a.example", 443, 3.0)]
```

(`E` = `import engine` after `app_env`; `cfg(**kw)` = `DEFAULT_CONFIG` copy with overrides; `clock` = a mutable fake clock fixture. Put `E`, `cfg` and `clock` in `tests/conftest.py`, since Tasks 2–6 reuse them.)

- [ ] **Step 2: Run to verify they fail**
Run: `pytest tests/test_netwatch.py -v` → FAIL (`AttributeError: module 'engine' has no attribute 'NetWatch'`)

- [ ] **Step 3: Implement `NetWatch` and the config defaults** as specified in Interfaces. `start()` makes the loop a `self._loop` method so tests can stub it.

- [ ] **Step 4: Run to verify they pass**
Run: `pytest tests/test_netwatch.py -v && pytest -q` → all PASS

- [ ] **Step 5: Commit**
`git add install-canopy.sh tests/conftest.py tests/test_netwatch.py && git commit -m "feat(engine): NetWatch internet check"`

---

### Task 2: Source volume, buffer and start hooks

**Files:**
- Modify: `install-canopy.sh` `engine.py`: `Source`, `MpvSource.start`, `RadioSource.start/_launch`, `PandoraSource.start`, `SpotifySource.start`, `LocalSource`, `Engine.switch_to`
- Test: `tests/test_source_hooks.py` (new)

**Interfaces:**
- Produces:
  - `Source.needs_internet: bool = True`; `LocalSource.needs_internet = False`
  - `Source.set_volume(pct: int) -> None`: default no-op. `MpvSource`: IPC `["set_property", "volume", pct]` (ignore `OSError`). `SpotifySource`: `POST /player/volume` `{"volume": pct}` (ignore `RequestException`). Verify the body/scale against the installed go-librespot (`volume_steps: 100` is already set) and note the result in the commit message.
  - `Source.buffer_seconds() -> float | None`: default `None`. `MpvSource`: `cache = demuxer-cache-duration`, `rem = time-remaining`; `None` if `cache is None`; else `min(cache, rem)` when `rem` is not `None`, else `cache` (live radio).
  - `LocalSource.song_remaining() -> float | None` (`time-remaining`), `LocalSource.track_pos() -> int | None` (`playlist-pos`), `LocalSource.playable() -> bool` = `self.precheck()[0]`.
  - `start(self, volume: int = 100, paused: bool = False)` on every source. mpv sources pass `--volume={volume}` (replacing the hard-coded `--volume=100`) and `--pause` when `paused` (Radio `_launch` and Pandora's own mpv command too). Spotify: after a successful play, `set_volume(volume)`, then `POST /player/pause` when `paused`.
  - `Engine.switch_to(key, reason, volume: int = 100, paused: bool = False) -> bool` passes both through to `src.start`.

- [ ] **Step 1: Write the failing tests** (monkeypatch `E.mpv_ipc` to record commands and return canned `{"data": ...}`; monkeypatch `E.spawn` to return a fake proc; `requests.request` faked for Spotify)

```python
def test_local_is_the_only_offline_source(E, eng): assert [k for k, s in eng.sources.items() if not s.needs_internet] == ["local"]
def test_mpv_set_volume_sends_ipc(E, ipc, pandora): pandora.set_volume(40); assert ["set_property", "volume", 40] in ipc.sent
def test_buffer_is_min_of_cache_and_remaining(E, ipc, pandora): ipc.props = {"demuxer-cache-duration": 200.0, "time-remaining": 74.0}; assert pandora.buffer_seconds() == 74.0
def test_buffer_live_radio_uses_cache(E, ipc, radio): ipc.props = {"demuxer-cache-duration": 14.0, "time-remaining": None}; assert radio.buffer_seconds() == 14.0
def test_buffer_unknown_is_none(E, ipc, pandora): ipc.props = {}; assert pandora.buffer_seconds() is None
def test_spotify_buffer_is_none(E, eng): assert eng.sources["spotify"].buffer_seconds() is None
def test_mpv_start_volume_and_paused_args(E, spawned, local): local.start(volume=0, paused=True); assert "--volume=0" in spawned.args and "--pause" in spawned.args
def test_mpv_start_default_args_unchanged(E, spawned, local): local.start(); assert "--volume=100" in spawned.args and "--pause" not in spawned.args
def test_spotify_start_paused_pauses_after_play(E, golib, spotify): spotify.start(volume=0, paused=True); assert golib.calls[-2:] == [("POST", "/player/volume", {"volume": 0}), ("POST", "/player/pause", {})]
def test_switch_to_passes_volume_and_paused(E, eng, rec_source): eng.switch_to("local", "t", volume=0, paused=True); assert rec_source.start_kw == {"volume": 0, "paused": True}
```

- [ ] **Step 2: Run** `pytest tests/test_source_hooks.py -v` → FAIL
- [ ] **Step 3: Implement** the hooks per Interfaces.
- [ ] **Step 4: Run** `pytest tests/test_source_hooks.py -v && pytest -q` → all PASS
- [ ] **Step 5: Commit** `git commit -am "feat(engine): per-source volume, buffer and paused start"` (add the new test file)

---

### Task 3: Fades stepped by the engine loop

**Files:**
- Modify: `install-canopy.sh` `engine.py`: `Fade` dataclass, `fade_level()`, `Engine.start_fade/fade_step`, `Engine.run` sleep
- Test: `tests/test_fade.py` (new)

**Interfaces:**
- Produces:
  - `fade_level(v0: int, v1: int, frac: float) -> int`: equal-perceived-loudness curve (builder's choice, e.g. cubic on the 0→1 ramp); `frac` clamped to [0, 1]; exact `v0` at 0 and `v1` at 1; monotonic.
  - `@dataclass Fade: parts: list[tuple[str, int, int]]; start: float; seconds: float`
  - `Engine.start_fade(parts: list[tuple[str, int, int]], seconds: float, now: float) -> None`: sets `self.fade` and applies the `v0` levels at once.
  - `Engine.fade_step(now) -> bool`: applies `fade_level` to every part via `sources[key].set_volume`; returns `True` and clears `self.fade` when `now >= start + seconds` (final levels applied exactly).
  - `Engine.run`: `time.sleep(0.1 if self.fade else 1)`.

- [ ] **Step 1: Write the failing tests**

```python
def test_fade_level_endpoints(E): assert E.fade_level(100, 0, 0) == 100 and E.fade_level(100, 0, 1) == 0 and E.fade_level(0, 100, 1.7) == 100
def test_fade_level_monotonic(E): vals = [E.fade_level(0, 100, i / 20) for i in range(21)]; assert vals == sorted(vals)
def test_fade_step_ends_with_exact_levels(E, eng, vol): eng.start_fade([("pandora", 100, 0), ("local", 0, 100)], 5, now=0); assert not eng.fade_step(2.5); assert eng.fade_step(5.0); assert vol.last == {"pandora": 0, "local": 100} and eng.fade is None
def test_start_fade_applies_start_levels(E, eng, vol): eng.start_fade([("local", 0, 100)], 8, now=0); assert vol.last["local"] == 0
```

- [ ] **Step 2: Run** `pytest tests/test_fade.py -v` → FAIL
- [ ] **Step 3: Implement** per Interfaces.
- [ ] **Step 4: Run** `pytest tests/test_fade.py -v && pytest -q` → PASS
- [ ] **Step 5: Commit** `git commit -m "feat(engine): stepped volume fades"`

---

### Task 4: Outage layer: detect, ride the buffer, fade to local or silence

**Files:**
- Modify: `install-canopy.sh` `engine.py`: `OutageState`, `Engine.__init__` (`self.net = NetWatch(lambda: self.config.data)`, `self.outage = OutageState()`), `Engine.run` (`self.net.start()` before the loop), `Engine.net_down()`, `Engine.outage_tick()`, `pick()`, promotion block in `tick()`
- Test: `tests/test_outage.py` (new): the 2026-12-09 simulation turned into fixtures: fake clock patched into `E.time`, fake sources (internet-aware `start`/`precheck`, settable `buffer`, recorded `volume`, `song_remaining`/`track_pos` for local), `FakeMon`, `FakeNet` (`online`, `up_since`), `Nop` AirPlay/Bluetooth, and a `run(eng, seconds, net=...)` helper that ticks once per simulated second (10× per second while `eng.fade`).

**Interfaces:**
- Consumes: Task 1 `NetWatch.online/up_since`; Task 2 hooks; Task 3 `start_fade/fade_step`.
- Produces:
  - `@dataclass OutageState: phase: str = "none"; since: float = 0.0; stream: str | None = None; to_local: bool = False; ret_key: str | None = None; ret_ready_at: float | None = None; ret_pos: int | None = None; no_buffer: bool = False`
    (`phase` ∈ `none | riding | fading | on_local | waiting | returning | fade_back`)
  - `Engine.net_down() -> bool` = `cfg["outage_enabled"] and not self.net.online`
  - `Engine.net_restored(now) -> bool` = `self.net.online and self.net.up_since is not None and now - self.net.up_since >= cfg["outage_stable_seconds"]`
  - `Engine.outage_tick(now) -> bool`: called in `tick()` right after `if self.cast_tick(now): return`; when it returns `True`, `tick()` returns.
  - `pick()` skips `needs_internet` sources while `net_down()`.
  - The promotion block runs only when `self.outage.phase == "none"` and not `net_down()`.

Transitions this task owns (the code the tests don't fully determine):

| From | Condition | Action → To | `outage_tick` returns |
|---|---|---|---|
| none | `net_down()`, playing, `current` needs internet, not paused | log riding event → `riding` | False |
| none | `net_down()`, playing, `current is None` | local `playable()`: `switch_to("local", ..., volume=0)`, `start_fade([("local",0,100)], fadein)` → `fading` (`to_local=True`); else log waiting → `waiting` | True |
| riding | `not net_down()` | → `none` (stream untouched) | False |
| riding | `buffer_seconds()` is `None` or `≤ margin`, or `no_buffer`, or monitor silent > 2 s, or `not src.alive()` | local `playable()`: `sources["local"].start(volume=0)` **without stopping the stream**, fade `[(stream,100,0), ("local",0,100)]`; else fade `[(stream,100,0)]` → `fading` | True |
| fading | `fade_step(now)` done | stop `stream` (if any); `to_local` → `current="local"`, `started_at=now`, `monitor.last_sound=now` → `on_local`; else `current=None` → `waiting` | True while fading |
| waiting | — (return path is Task 5) | stay; silence-failover not reached | True |

- [ ] **Step 1: Write the failing tests**

```python
def test_pandora_rides_full_song_then_crossfades(sim):
    sim.play("pandora"); sim.src("pandora").buffer = 74.0
    sim.net_down(); sim.run(12)
    assert sim.eng.outage.phase == "riding" and sim.eng.current == "pandora"
    sim.src("pandora").buffer = 9.0; sim.run(6)
    assert sim.eng.current == "local" and sim.vol("local") == 100 and not sim.src("pandora").running
    assert sim.max_silence() < 1.0

def test_radio_fades_within_margin(sim): ...   # buffer=14 -> fade starts once ≤10 s, ends on local
def test_spotify_fades_immediately(sim): ...   # buffer None -> fade starts on the tick the outage is declared
def test_empty_library_fades_to_silence_and_waits(sim):
    sim.play("pandora"); sim.src("local").has_tracks = False; sim.src("pandora").buffer = None
    sim.net_down(); sim.run(20)
    assert sim.eng.outage.phase == "waiting" and sim.eng.current is None and sim.vol("pandora") == 0
    assert sim.start_attempts(["spotify", "pandora", "radio", "ytmusic"]) == sim.start_attempts_before_outage
def test_no_stream_starts_while_offline(sim): ...   # 10 min offline on local: zero start() calls on internet sources, no cooldowns set
def test_blip_while_riding_keeps_stream(sim): ...  # Review Focus 2
def test_silence_while_riding_fades_now(sim): ...  # buffer=60 but monitor silent 3 s -> fading
def test_promotion_skipped_while_offline(sim): ... # retry_minutes timer due during outage: no precheck calls
def test_local_primary_untouched(sim): ...        # priority ["local", ...]: outage changes nothing, phase stays none
```

(`sim` fixture wraps the harness above: `play(key)`, `src(key)`, `vol(key)`, `net_down()`, `net_up()`, `run(seconds)`, `max_silence()` = longest stretch with no source both running and at volume > 0, and `start_attempts(keys)`.)

- [ ] **Step 2: Run** `pytest tests/test_outage.py -v` → FAIL
- [ ] **Step 3: Implement** per the table and Interfaces.
- [ ] **Step 4: Run** `pytest tests/test_outage.py -v && pytest -q` → PASS
- [ ] **Step 5: Commit** `git commit -m "feat(engine): outage layer rides the buffer and fades to offline music"`

---

### Task 5: Coming back

**Files:**
- Modify: `install-canopy.sh` `engine.py`: `Engine.outage_tick` (return phases)
- Test: `tests/test_outage.py`

**Interfaces:**
- Consumes: Task 4 `OutageState`, `net_restored`, `pick()`.
- Produces: phases `returning` and `fade_back`, per this table:

| From | Condition | Action → To | returns |
|---|---|---|---|
| on_local | `net_restored(now)` and `pick()` gives `k != "local"` | `sources[k].start(volume=0, paused=True)`; on exception `cooldown[k]` and try again next tick; on success `ret_key=k`, `ret_ready_at=now`, `ret_pos=local.track_pos()`, log returning event → `returning` | False |
| waiting | `net_restored(now)` and `pick()` gives `k` | `switch_to(k, "internet back", volume=0)`, `start_fade([(k,0,100)], fadein)` → `fade_back` | True |
| returning | `net_down()` | stop `ret_key` source, clear `ret_*` → `on_local` | False |
| returning | `ret_key` source `not alive()` | `cooldown[ret_key]`, clear `ret_*` → `on_local` (next tick pre-starts the next source) | False |
| returning | local `song_remaining() ≤ 1` or `track_pos() != ret_pos` | stop local; `sources[ret_key].resume()`; `current=ret_key`, `started_at=now`; `start_fade([(ret_key,0,100)], return_fade)` → `fade_back` | True |
| returning | `now - ret_ready_at ≥ outage_return_max_wait` | `sources[ret_key].resume()`; `start_fade([("local",100,0),(ret_key,0,100)], fade_seconds)`; `current=ret_key` → `fade_back` (stop local when done) | True |
| fade_back | `fade_step(now)` done | stop local if still running; log `back on {label}` → `none` | True while fading |
| fade_back | `switch_to` from `waiting` failed (`current is None`) | → `waiting` | True |

While `returning`, `outage_tick` returns False so local's now-playing keeps updating; the promotion block stays skipped (phase ≠ none).

- [ ] **Step 1: Write the failing tests**

```python
def test_returns_at_end_of_local_song_after_stable(sim):
    sim.offline_on_local(); sim.local_song(remaining=200)
    sim.net_up(); sim.run(59); assert sim.eng.outage.phase == "on_local"
    sim.run(2);  assert sim.eng.outage.phase == "returning" and sim.src("spotify").paused and sim.vol("spotify") == 0
    sim.local_song(remaining=0.5); sim.run(4)
    assert sim.eng.current == "spotify" and sim.vol("spotify") == 100 and not sim.src("local").running and sim.eng.outage.phase == "none"

def test_return_on_track_change(sim): ...           # local playlist-pos advances -> hand back
def test_return_cap_crossfades_after_max_wait(sim): ...  # song_remaining stays 500: hand back with crossfade at ret_ready_at + 360
def test_waiting_fades_primary_in(sim): ...         # waiting + 60 s stable -> spotify starts at 0, reaches 100 after 8 s, never above 0 before the fade
def test_flapping_link_returns_once_after_stable(sim): ...   # Review Focus 1
def test_prestart_failure_falls_to_next(sim): ...   # spotify start raises -> cooldown, pandora pre-started, local still current
def test_prestarted_source_dies_falls_to_next(sim): ...      # Review Focus 5
def test_outage_during_returning_cancels(sim): ...  # net_down while returning: pre-started stopped, phase on_local, local still playing
def test_failed_promotion_retries_after_cooldown_not_15_min(sim): ...  # all streams fail pre-start once; retried at cooldown_seconds (120), not retry_minutes
```

- [ ] **Step 2: Run** `pytest tests/test_outage.py -v` → new tests FAIL
- [ ] **Step 3: Implement** per the table.
- [ ] **Step 4: Run** `pytest tests/test_outage.py -v && pytest -q` → PASS
- [ ] **Step 5: Commit** `git commit -m "feat(engine): return to the primary at the end of the offline song"`

---

### Task 6: Edge cases: pause, stop/play, casts, boot, admin switch

**Files:**
- Modify: `install-canopy.sh` `engine.py`: `Engine._resume`, `Engine._play` (no change expected; covered by the none/`current is None` rule), `Engine.cast_tick`, `Engine.outage_tick` (disable + not-playing reset)
- Test: `tests/test_outage.py`

**Interfaces:**
- Consumes: Tasks 4–5.
- Produces:
  - `_resume()`: if `net_down()` and the current source `needs_internet`, set `self.outage.no_buffer = True` (the next tick fades).
  - `cast_tick()`, when a cast ends while `net_down()` and the source to bring back `needs_internet`: stop it and leave `current=None` (the outage layer starts local or waits) instead of resuming or restarting it.
  - `outage_tick()`: if `not cfg["outage_enabled"]` or `not self.playing`, stop any pre-started `ret_key` source, cancel `self.fade` for stream parts (set the stream back to 100 if it's still current), → `none`, return False. `no_buffer` resets whenever the phase goes to `none`.

- [ ] **Step 1: Write the failing tests**

```python
def test_paused_stream_stays_paused_then_fades_on_resume(sim): ...  # paused when outage hits: phase none, still paused; resume -> fades on next tick
def test_play_pressed_during_outage_starts_local_with_fade_in(sim): ...  # stopped -> outage -> play: local 0→100 over 8 s
def test_stop_during_outage_resets_layer(sim): ...
def test_cast_ending_during_outage_goes_to_local(sim): ...   # cast_resume key=pandora; cast ends offline -> local fades in, pandora never started
def test_boot_offline_plays_local(sim): ...       # FakeNet online=False from t=0, playing=True, current None -> local fades in, zero stream starts
def test_local_dies_during_outage_never_tries_streams(sim): ...   # Review Focus 3
def test_disable_mid_outage_releases(sim): ...    # Review Focus 4
def test_local_disabled_treated_as_empty(sim): ...  # sources.local.enabled False -> fade out, waiting
```

- [ ] **Step 2: Run** `pytest tests/test_outage.py -v` → new tests FAIL
- [ ] **Step 3: Implement** per Interfaces.
- [ ] **Step 4: Run** `pytest -q` → all PASS
- [ ] **Step 5: Commit** `git commit -m "feat(engine): outage layer handles pause, casts, boot and the admin switch"`

---

### Task 7: Status, settings and Now Playing line

**Files:**
- Modify: `install-canopy.sh`: `engine.py` `Engine.status()` (new `"outage"` block; `settings` gains the seven UI keys), `save_settings` allowed keys plus clamps; `ui.py` `/settings` POST; `templates/settings.html` Failover grid; `templates/dashboard.html` (`<div id="outage-note" class="small mut" role="status" hidden>` right after `#cast-banner`, filled from `st.outage` in the status refresh)
- Test: `tests/test_ui_outage.py` (new; uses the `ui_mod` client fixtures and `_stub_engine`)

**Interfaces:**
- Produces:
  - `status()["outage"] = {"phase": str, "online": bool, "since": int (seconds in phase), "returning_to": label | None, "enabled": bool}`
  - Settings form fields (names = config keys): `outage_enabled` (checkbox), `outage_check_seconds`, `outage_stable_seconds`, `outage_fade_seconds`, `outage_buffer_margin`, `outage_fadein_seconds`, `outage_return_fade_seconds`; labels: "Fade to offline music when the internet drops", "Check the internet every (seconds)", "Internet must be back for (seconds) before returning", "Crossfade length (seconds)", "Start the fade with this much buffered audio left (seconds)", "Fade in after silence (seconds)", "Fade in when returning (seconds)".
  - Dashboard copy: exactly the Now Playing strings in Global Constraints, by phase; hidden when phase is `none`.

- [ ] **Step 1: Write the failing tests**

```python
def test_settings_page_shows_outage_fields(admin_client): html = admin_client.get("/settings").data.decode(); assert 'name="outage_stable_seconds"' in html and "Fade to offline music when the internet drops" in html
def test_settings_post_sends_clamped_values(admin_client, engine_calls): post_settings(admin_client, outage_fade_seconds="99", outage_check_seconds="1"); s = engine_calls.last("save_settings")["settings"]; assert s["outage_fade_seconds"] == 30 and s["outage_check_seconds"] == 2
def test_settings_checkbox_off(admin_client, engine_calls): post_settings(admin_client, outage_enabled=None); assert engine_calls.last("save_settings")["settings"]["outage_enabled"] is False
def test_engine_save_settings_clamps(E, eng): eng.handle_cmd_sync({"action": "save_settings", "settings": {"outage_stable_seconds": 5}}); assert eng.config.data["outage_stable_seconds"] == 10
def test_status_has_outage_block(E, eng): assert set(eng.status()["outage"]) == {"phase", "online", "since", "returning_to", "enabled"}
def test_dashboard_has_outage_copy(client_user): html = client_user.get("/").data.decode(); assert "Internet down — waiting to resume" in html and 'id="outage-note"' in html
```

(Use whatever synchronous command entry point the existing engine tests use for `save_settings`; if none exists, call the method `handle()` dispatches to.)

- [ ] **Step 2: Run** `pytest tests/test_ui_outage.py -v` → FAIL
- [ ] **Step 3: Implement** per Interfaces; clamps live in both `ui.py` (form) and the engine `save_settings` (API), matching how `cast_grace_seconds` is done.
- [ ] **Step 4: Run** `pytest -q` → all PASS
- [ ] **Step 5: Commit** `git commit -m "feat(ui): outage fade settings and Now Playing status"`

---

### Task 8: Release 26.12.DDNN

**Files:**
- Modify: `install-canopy.sh:28` (`CANOPY_VERSION`), `README.md` ("For maintainers: publishing a release" section, line ~216), `tests/test_updates.py` (`test_ordering` params)
- Create: `docs/releases/26.12.DDNN.md`

**Interfaces:** none.

- [ ] **Step 1: Write the failing ordering tests:** add to `test_ordering`'s parametrize list: `("3.4.1", "26.12.0701")`, `("26.12.0701", "26.12.0702")`, `("26.12.0702", "26.12.1501")`, `("26.12.1501", "27.01.0301")`, `("26.12.1501-test.1", "26.12.1501")`.
- [ ] **Step 2: Run** `pytest tests/test_updates.py -v`. These should already PASS (the versioning note says no code change is needed). If any fails, stop and report it; don't change `parse_version` without asking.
- [ ] **Step 3:** Set `CANOPY_VERSION="26.12.DDNN-test.1"` for the first jonesserver test build (final value at release). Write `docs/releases/26.12.DDNN.md` in the style of `docs/releases/3.4.1.md`: what's new (outage fade, faster return, no failover cascade while offline), the new settings, and that the version format changed to date-based. Add one line to the README release section: "Versions are `YY.MM.DDNN` (year, month, day + that day's release number, e.g. `26.12.1501`). Always four `DDNN` digits."
- [ ] **Step 4: Run** `pytest -q && bash tools/release-check.sh` (per its usage) → PASS
- [ ] **Step 5: Commit** `git commit -am "release: 26.12.DDNN-test.1 outage fade"` (add the notes file)
- [ ] **Step 6: Manual test on jonesserver** (Jake runs it; report the results in the PR): install the test build, then block egress for 2 min with
  `sudo nft add table inet t; sudo nft add chain inet t o '{ type filter hook output priority 0; }'; sudo nft add rule inet t o oifname != "lo" ip daddr != 192.168.0.0/16 drop`
  and restore with `sudo nft delete table inet t`. Do this with Pandora, Radio and Spotify each as primary, then once with `/srv/music/offline` emptied. Expected: no dead air, fade to local within margin, return at end of song about 60 s after the rule is removed.
