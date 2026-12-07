# Third-party software

Canopy Audio's installer downloads or installs these programs on the music box at install time.
None of them are stored in this repository. Each keeps its own license; check the upstream project
for the current terms.

| Program | What Canopy uses it for | Where it comes from | License |
|---|---|---|---|
| go-librespot | Spotify Connect playback | https://github.com/devgianlu/go-librespot (release binaries) | GPL-3.0 |
| shairport-sync | AirPlay 2 receiver | https://github.com/mikebrady/shairport-sync (built from source) | see upstream `COPYING` and `LICENSES/` |
| nqptp | Timing companion for AirPlay 2 | https://github.com/mikebrady/nqptp (built from source) | GPL-2.0 |
| yt-dlp | YouTube Music playback | Python package `yt-dlp` | Unlicense |
| pydora | Pandora playback | Python package `pydora` | see upstream |
| Deno | JavaScript runtime used by yt-dlp | https://github.com/denoland/deno (release binaries) | MIT |
| mpv | Audio player for radio, Pandora, YouTube Music and the offline library | Debian/Ubuntu package | GPL-2.0+ / LGPL-2.1+ |
| PipeWire, WirePlumber | Audio system | Debian/Ubuntu packages | MIT |
| BlueZ | Bluetooth | Debian/Ubuntu package | GPL-2.0+ |
| avahi | `.local` names (mDNS) | Debian/Ubuntu package | LGPL-2.1+ |
| NetworkManager | Network settings page | Debian/Ubuntu package | GPL-2.0+ |
| Flask, waitress, requests, Pillow, mutagen, dbus-fast | Web page and engine | Python packages | each per its upstream project |
| Inter Tight, IBM Plex Mono | Web page fonts (embedded in the installer) | https://github.com/rsms/inter-tight, IBM Plex | SIL Open Font License 1.1 (license text installed with the fonts) |

Streaming services (Spotify, Pandora, YouTube Music) are not affiliated with or endorsing Canopy
Audio. Consumer streaming accounts are licensed for personal use; see the README's licensing note.
