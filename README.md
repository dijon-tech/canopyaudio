<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="canopy-audio-logo.svg">
    <img src="canopy-audio-logo-light.svg" alt="Canopy Audio" width="420">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/dijon-tech/canopyaudio/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/dijon-tech/canopyaudio?label=release&color=EE8A3C"></a>
  <a href="https://github.com/dijon-tech/canopyaudio/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/dijon-tech/canopyaudio/total?color=F6C04A"></a>
  <img alt="Platforms" src="https://img.shields.io/badge/runs%20on-Debian%20%7C%20Ubuntu%20%7C%20Raspberry%20Pi%20OS-5B6169">
  <a href="https://github.com/dijon-tech/canopyaudio/discussions"><img alt="Discussions" src="https://img.shields.io/github/discussions/dijon-tech/canopyaudio?color=5B6169"></a>
  <a href="LICENSE"><img alt="License: source-available" src="https://img.shields.io/badge/license-source--available-5B6169"></a>
</p>

# Canopy Audio

**Always-on music · any room · all the time.**

A self-hosted music player that doesn't go silent. If Spotify, a radio stream or your internet drops, Canopy Audio switches to the next source you picked, down to music stored on the box. It plays Spotify, Pandora, YouTube Music, Navidrome/Subsonic, internet radio and your own files, takes AirPlay 2 and Bluetooth casts, and runs from a web page. Free to use.

<p align="center">
  <a href="https://dijontech.org/assets/screenshots/01-now-playing%5B1%5D.png"><img src="https://dijontech.org/assets/screenshots/01-now-playing%5B1%5D.png" alt="Now Playing page with album art, playback controls and the source priority list" width="100%"></a>
</p>

<details>
<summary><b>More screenshots</b>: internet radio, offline library, casting</summary>

| Internet radio | Offline library | AirPlay and Bluetooth |
|---|---|---|
| <a href="https://dijontech.org/assets/screenshots/02-sources-2-internet-radio%5B1%5D.png"><img src="https://dijontech.org/assets/screenshots/02-sources-2-internet-radio%5B1%5D.png" alt="Internet radio stations" width="100%"></a> | <a href="https://dijontech.org/assets/screenshots/02-sources-4-local-library%5B1%5D.png"><img src="https://dijontech.org/assets/screenshots/02-sources-4-local-library%5B1%5D.png" alt="Offline music library" width="100%"></a> | <a href="https://dijontech.org/assets/screenshots/02-sources-1-casting%5B1%5D.png"><img src="https://dijontech.org/assets/screenshots/02-sources-1-casting%5B1%5D.png" alt="AirPlay and Bluetooth casting settings" width="100%"></a> |

</details>

Screenshots are from version 3.4.0. [Website and product tour](https://dijontech.org/canopyaudio/)

**Quick install** on Debian, Ubuntu or Raspberry Pi OS (64-bit):

```
curl -fsSLO https://github.com/dijon-tech/canopyaudio/releases/latest/download/install-canopy.sh
sudo bash install-canopy.sh
```

Then open `http://music.local/` from any phone or computer on the same network. Full steps are under [Install](#install).

Canopy Audio turns a spare PC, mini PC or Raspberry Pi into an always-on music box for the speakers in a room, an office, a shop or a whole building. You control it from a web page on any phone or computer on the same network.

- **Many sources, with automatic failover.** Plays Spotify, Pandora, internet radio, YouTube Music, your own music server (Navidrome and other Subsonic servers) and an offline music library. If the current source goes silent, it switches to the next one in your priority list. When the higher source is healthy again, it switches back.
- **Casting from phones.** AirPlay 2 (Apple Music and any iPhone app) and Bluetooth can take over the speakers. When the phone stops, the normal sources pick up again. Casting is off until an admin sets an AirPlay password and turns it on.
- **Album art everywhere.** Every source shows artwork, and radio songs get a cover lookup.
- **Station search.** Find and add internet radio stations from the web page.
- **Recovers on its own.** Starts playing again after a power cut, a crash or a reboot.
- **Works without accounts.** Internet radio (17 stations preloaded) and the offline library play with no account at all.
- **Your branding.** Admins set the device name (also the Spotify and AirPlay speaker name), logo and theme colors.
- **Easy address.** Open it at `http://music.local/`, or a name you pick. The name follows the box when the router gives it a new IP. No router or firewall changes are needed.
- **Updates from the web page.** **System → Updates** checks for a new version and installs it with one click.
- **Web control page with logins.**
  - Admins control everything.
  - Regular users can play, stop, skip, change the volume and pick a playlist or station.
  - Anyone logged in can upload songs to the offline library.
- **Local network only.** Nothing is exposed to the internet, and the box itself needs no cloud account.

## System requirements

### The music box (the computer that plays the music)

| | Minimum | Recommended |
|---|---|---|
| **Operating system** | Debian 12 or 13, Ubuntu 22.04 or 24.04, or Raspberry Pi OS 64-bit (Bookworm). A minimal or server install is fine. | Debian 12 or Ubuntu 24.04 |
| **Processor** | Any 64-bit **x86-64 (amd64)** or **ARM64** CPU. 32-bit systems aren't supported. | Intel/AMD dual-core or better, or a Raspberry Pi 4/5 |
| **Memory (RAM)** | 1 GB | 2 GB or more |
| **Disk space** | 3 GB free, plus room for offline music | 16 GB or more |
| **Network** | Wired Ethernet or Wi-Fi on the same network as the phones and PCs that control it | Wired Ethernet |
| **Internet** | Needed for streaming (about 0.5 Mbps per stream) and for updates. Not needed for the offline library. | |
| **Audio output** | Headphone/line-out jack, HDMI or a USB sound card, connected to powered speakers or an amplifier | A USB DAC or line-out into an amplifier |
| **Bluetooth** | Optional. Needed only for Bluetooth casting. | |
| **Power** | Any | BIOS/UEFI **"Restore on AC power loss" = Power On** |
| **Access to install** | A user with `sudo`, at a keyboard or over SSH | |

Good choices include an old office PC or laptop, or a used mini PC (Dell OptiPlex Micro, Lenovo ThinkCentre Tiny, HP EliteDesk Mini). An Intel NUC or a Raspberry Pi 4/5 with a 64-bit OS also works.

### The phones and computers that control it

- Any modern browser on the same network: Chrome or Edge 111+, Safari 16.2+, or Firefox 121+. No app to install.
- `http://name.local/` works on Windows 10/11, macOS, iPhone/iPad, Linux and Android 12+. Older devices can use the IP address.
- AirPlay casting needs iOS 11.4+ or macOS.

### Network

- **The web page** uses one port: **80** by default, or one you choose. You can change it later on **System → Theme**.
- **AirPlay** uses 7000/tcp, 6101–6110/udp and 319–320/udp on the local network.
- **The `.local` address** uses mDNS (UDP 5353).
- **If ufw is active,** the installer opens these ports on the box itself. Nothing is opened on the router.
- **Checking for updates** makes outbound HTTPS requests to `api.github.com`, `github.com` and `objects.githubusercontent.com`.

### Streaming accounts (all optional)

| Source | Needs |
|---|---|
| Internet radio | Nothing; 17 stations are preloaded and you can search for more |
| Offline library | Nothing; your own MP3/FLAC/M4A/OGG/OPUS/WAV files |
| Spotify | **Spotify Premium** (free accounts can't play on speaker devices) |
| Pandora | A Pandora account; US only; Plus or Premium recommended |
| YouTube Music | Public playlists work without an account; Premium plus a cookies file for no ads and private playlists |
| Media Server | Your own Navidrome, or any Subsonic API server (Gonic, Airsonic, Nextcloud Music, Ampache…), and a login on it |

## Install

**From the internet** (no USB stick): run the two Quick install lines above on the music box, then continue at step 3. You can upload songs for the offline library later on **Sources → Local Library**.

**From a USB stick:**

1. Download the newest `canopy-audio-X.Y.Z-usb.zip` from [Releases](https://github.com/dijon-tech/canopyaudio/releases) and unzip it to a USB stick. Put a few songs in **Music Offline** (see below).
2. On the music box, open a terminal or SSH in, go to the folder and run:
   ```
   sudo bash install-canopy.sh
   ```
3. Answer the questions. After that it runs on its own, which takes about 5–10 minutes. On small boxes the AirPlay build can take longer.

   | Question | What it means |
   |---|---|
   | **Web page port** | Port 80 gives the plain address `http://<box-ip>/`. If the computer already runs a website, pick another port such as **8090**. |
   | **Dedicated music box?** | **Yes**: never sleeps, keeps running with a laptop lid closed, and reboots itself if the system freezes. Say **No** on a shared computer. |
   | **Nightly restart** | Restarts at 4:00 AM every night. Recommended for a box that runs 24/7. |
   | **Admin login** | A new username and password **just for the web page**. Not a Spotify, Pandora or Linux login. |
   | **Manage network from the web page?** | **Yes** lets the admin switch between DHCP and a static IP and join Wi-Fi from **System → Network**. The IP can change once at the end of the install. |
   | **Friendly name** | The easy address, e.g. **music** → `http://music.local/`. Use a different name for each box. Type `none` to skip it. |

4. Reboot once: `sudo reboot`.
5. In the BIOS/UEFI, set **"Restore on AC power loss" = Power On**.
6. Open the web page shown at the end of the install and log in.

**Unattended install** (no questions asked):
```
sudo ASSUME_YES=1 UI_PORT=8090 HARDEN=no NIGHTLY_REBOOT=no MDNS_NAME=music NET_MANAGE=yes \
     ADMIN_USER=admin ADMIN_PASSWORD='choose-a-good-one' bash install-canopy.sh
```
- If you leave out `ADMIN_PASSWORD`, the installer generates a random password and shows it at the end.
- To turn casting on during install, add `CAST=yes AIRPLAY_PASSWORD='...'`.
- `BT=yes` sets up Bluetooth even if no adapter is detected yet.

## Updates

Open **System → Updates** and click **Check for updates**.

- **If a newer version is out,** the page shows its number and what's new. Click **Update** to install it. The page shows progress, keeps working through the restart and reloads when it's done. Music stops for a moment while the box restarts.
- **If there's nothing newer,** the page says *"You're running the current version, X.Y.Z."*

**What an update keeps:** the port, the `.local` name, settings, logins, streaming accounts, the theme (including a logo uploaded on **System → Theme**) and every song (USB and uploaded). An update never changes the network settings. A logo that came from the USB stick goes back to the built-in one, so upload it on **System → Theme** if you want it kept.

**Include beta releases:** beta releases are early versions for trying new features. Leave this off on boxes people rely on. (Earlier versions called these "test builds"; a box that had them turned on keeps getting betas.)

**Going back to stable:** if a box is on a beta and you turn **Include beta releases** off, the Updates page offers **Switch to stable** with the newest finished release, even if it's older than the beta. Settings, logins, accounts, theme and songs are kept. Features newer than that release stop showing until you update again. The box can only go back to the newest stable release, never to an older one.

**Daily check:** once a day the box looks for an update and puts a dot on **System** if one is out. It never installs anything on its own. Turn it off on **System → Settings**.

**How it's protected:**
- Only admins can update.
- The box downloads only from this repository's releases.
- It checks the file's checksum and version number before installing.
- It refuses older versions.

**If an update fails:** the Updates page shows the reason and the last log lines, and you can **Try again**. To go back to the version you had before, run this on the box:
```
sudo bash /var/lib/canopy-update/installer-previous.sh
```
The full update log is at `/var/log/canopy-update.log`.

**Upgrading by hand** still works. Run a newer installer the same way you installed. It finds the existing install and keeps everything.

## Finding the web page

- **Friendly name:** `http://music.local/` (or the name you chose), plus `http://<computer-name>.local/`.
- **IP address:** it appears in these places:
  - on the login screen and in the footer of every page
  - on **System → Settings**
  - on the computer's console login screen
- Change the friendly name any time on **System → Theme**.
- If a device can't open the `.local` name, use the IP address.

## Using the web page

| Menu | What's there |
|---|---|
| **Now Playing** | Album art, play/pause, skip and volume, plus the cast banner when a phone is casting. Admins set the **source order** here. On Internet Radio, the buttons are previous station / play-pause / next station. |
| **Sources** | **Casting** (AirPlay password, on/off, Bluetooth pairing and connect) and then one tab per source in play order. Each tab holds that source's status, Test button, account (admin), and playlists or stations. **Internet Radio** has station search. **Media Server** logs in to your music server and adds its playlists, starred songs and random mixes. **Local Library** lets you upload and remove songs. |
| **System** (admin) | **Settings** (playback, failover, daily update check), **Theme** (name, address, logo, colors), **Network**, **Users**, **Logs** and **Updates**. |

Click your name to change your password.

**Forgot the admin password?** On the box, run `sudo streamer-passwd`.

## Casting (AirPlay and Bluetooth)

- **Turning it on:** casting is off by default. An admin sets an **AirPlay password** and turns casting on under **Sources → Casting**.
- **AirPlay:** the box appears under the device name. Phones need the password.
- **Bluetooth** (boxes with an adapter):
  - An admin opens a short **pairing window** to add a phone.
  - Already-paired phones can connect and take over.
  - Bluetooth is A2DP audio only, so calls stay on the phone.
- **When casting ends,** the normal source resumes after a few seconds. You can change that delay on **System → Settings**.
- **Stopping a cast:** any logged-in user can press **Stop cast**.

## Media Server (Navidrome and other Subsonic servers)

Play the music you already keep on a home server. On **Sources → Media Server**, an admin enters the server address (for example `http://192.168.1.10:4533` or `https://music.example.com`), a username and a password, then clicks **Test & save**.

- **Works with:** Navidrome, and any server with the Subsonic API: Gonic, Airsonic(-Advanced), Nextcloud Music, Ampache, Supysonic, LMS, Funkwhale.
- **What it plays:** click **Add from server** and pick your server's playlists, **Starred songs**, a **Random mix** of the whole library, or a random mix of one genre. A random mix keeps drawing new songs, so it doesn't repeat.
- **Library:** if the server has more than one music library, pick one (or all) for random mixes and starred songs.
- **Controls:** **Previous** goes back a song, or to the start of the song after 3 seconds. **Next** skips.
- **Stream quality:** *Original* suits a server on your network. Pick 320, 192 or 128 kbps for a server reached over a slow internet upload.
- **Report plays to the server:** on by default, so play counts and "recently played" stay right. Tip: give the box its own user on the server, without admin rights.
- **Internet outages:** a server on your own network keeps playing when the internet goes down. One reached over the internet fades to offline music like the streaming services.
- **Security:** the password is kept only on the box (mode 600). Each request to the server uses a one-time salted token, not the password, unless the server can't do tokens. Then use an `https://` address.

## Offline music

Anything in the **Music Offline** folder next to the installer is copied to the box (`/srv/music/offline`). It always plays on random shuffle and is the last-resort fallback.

- **Mirroring:** re-running the installer from a USB stick makes the box match the stick. Songs added to the stick are copied over, and songs removed from the stick are removed from the box.
- **Uploaded songs:** songs uploaded from the web page go in a separate `Uploaded` folder, and the mirror never touches it.
- **Updates leave songs alone:** an update from **System → Updates** never mirrors the folder, so it leaves all songs alone.
- **Licensing:** only include music you have the right to share, and list each song in `Music Offline/CREDITS.txt`. Good sources:
  - [Free Music Archive](https://freemusicarchive.org) (CC0 / public domain)
  - [Wikimedia Commons](https://commons.wikimedia.org/wiki/Commons:Free_media_resources/Music)
  - [Musopen](https://musopen.org)
  - [incompetech](https://incompetech.com) (CC BY, needs a credit line)

## Theme (name, logo, colors)

On **System → Theme**, an admin can change:

- **Device name:** the header, the browser tab, and the Spotify and AirPlay speaker name.
- **Web page address:** the friendly `.local` name.
- **Web page port:** move the page to another port, e.g. from `:27` to plain port 80. The page moves to the new address, and you have 3 minutes to press **Keep**; if the new address doesn't work, the old port comes back by itself (also after a reboot). Every address the box shows (page footer, login screen, console and SSH login) follows the new port.
- **Logo:** upload a PNG, JPG, WEBP or GIF up to 5 MB, or paste an image link.
- **Colors:** four presets, or **Custom** with three hex codes.

A small "Powered by Canopy Audio" mark, with the version number, stays at the bottom of every page. Theme settings live in `/var/lib/streamer` and survive updates.

## What gets installed

| Piece | What it does |
|---|---|
| `streamer-engine` service | Runs the players (go-librespot for Spotify, mpv for everything else), casting (shairport-sync and nqptp for AirPlay, BlueZ for Bluetooth), silence detection and failover. Covered by a systemd watchdog. |
| `streamer-ui` service | The web page (Flask + waitress). Talks to the engine only on 127.0.0.1. |
| `canopy-net` helper | Lets the web page change network settings. It's the only network program the page can run as root, and it checks every value. |
| `canopy-update` helper | Lets the web page install an update. It's the only update program the page can run as root, and it accepts only `apply <version>` and `status`. |
| `streamer-mdns` service + avahi | Announces `<name>.local` on the LAN. |
| Weekly update timers | Keep yt-dlp, pydora and go-librespot current, because those services change often. |
| PipeWire | Runs in the `streamer` user's session from boot. No one needs to be logged in. |

**Files**
- `/opt/streamer`: the app, with its version in `/opt/streamer/VERSION`.
- `/var/lib/streamer`: settings, logins and saved streaming logins. Readable only by the service account.
- `/var/lib/canopy-update`: the current and previous installers, plus update downloads.
- `/srv/music/offline`: the offline library.

**Logs:** `journalctl -u streamer-engine -u streamer-ui -u streamer-mdns -f`, or **System → Logs**.

## Scripting / macro pads (local control API)

The engine listens on `127.0.0.1:8701`, on the box itself only:

```
curl -s http://127.0.0.1:8701/status | jq '{state, current_label, now_playing, volume}'
curl -s -d '{"action":"toggle"}'                 http://127.0.0.1:8701/cmd   # pause <-> resume
curl -s -d '{"action":"next"}'                   http://127.0.0.1:8701/cmd   # skip (radio: next station)
curl -s -d '{"action":"volume_step","delta":5}'  http://127.0.0.1:8701/cmd   # volume +5 (-5 for down)
```

## Feedback and help

Canopy Audio is built from what people running it actually need.

- **Questions or setup help:** [Discussions → Q&A](https://github.com/dijon-tech/canopyaudio/discussions/categories/q-a)
- **Show where you run it** (hardware, OS, what kind of space): [Discussions](https://github.com/dijon-tech/canopyaudio/discussions)
- **Ideas for what's next:** [feature request](https://github.com/dijon-tech/canopyaudio/issues/new?template=feature_request.yml). Add a 👍 to requests you want; that's how they're ranked.
- **Something broken:** [bug report](https://github.com/dijon-tech/canopyaudio/issues/new?template=bug_report.yml)
- **Security problems:** report privately, see [SECURITY.md](SECURITY.md).

If Canopy Audio is useful to you, a ⭐ helps other people find it. See [CONTRIBUTING.md](CONTRIBUTING.md) for more.

## For maintainers: publishing a release

The whole product is one file, `install-canopy.sh`. Its version lives in one line near the top:

```
CANOPY_VERSION="26.12.0901"
```

Versions are `YY.MM.DDNN` (year, month, day + that day's release number, e.g. `26.12.1501`). Always four `DDNN` digits.

To publish:

1. Change `CANOPY_VERSION`.
   - Beta releases use `<version>-beta.N` (for example `26.12.1301-beta.1`), which sorts before the release. Older pre-releases used `-test.N`; those tags still work.
   - Optionally, add notes in `docs/releases/<version>.md`.
2. Commit and push to `main`.
3. On GitHub, open **Actions → release → Run workflow** (branch `main`). Pushing a tag like `v26.12.0901` from git does the same thing.
4. GitHub Actions does the rest:
   - It runs the checks and confirms the tag matches `CANOPY_VERSION`.
   - It publishes the release with `install-canopy.sh`, its `.sha256` and a USB zip.
   - A `-beta.N` tag is marked **pre-release**, so only boxes with **Include beta releases** see it.
   - A finished release needs a `LICENSE` file in the repo.

**Download and visitor history:** the `stats` workflow runs daily and saves release downloads, stars and (with a `TRAFFIC_TOKEN` secret) page views, clones and referrers to the [`stats` branch](https://github.com/dijon-tech/canopyaudio/tree/stats). Its README has the summary.

To run the checks locally: `pip install flask requests waitress pillow mutagen pytest`, then `pytest`, `bash -n install-canopy.sh` and `shellcheck -S error install-canopy.sh`.

## Security notes

- Keep the box on a trusted local network. Don't port-forward it to the internet.
- Streaming logins are stored only on the box (`/var/lib/streamer`, mode 600). They are never part of the installer or this repository.
- Web page passwords are stored as salted hashes.
- Updates come only from this repository's releases and are checked against a checksum and their version number before installing.

## License

Canopy Audio is source-available under the [Canopy Audio License](LICENSE). You can install and use it for free on boxes you own or run, including in a business. Selling it, selling boxes with it preloaded, or distributing changed versions needs permission from DijonTech.

## Licensing note (streaming services)

Consumer streaming accounts (Spotify, Pandora, YouTube Music) are licensed for personal use. Playing them in a business is generally not covered, so commercial spaces need a business music service. The Spotify, Pandora and YouTube Music support uses community tools (go-librespot, pydora, yt-dlp). It isn't affiliated with or endorsed by those companies, and it can break when a service changes. See [THIRD-PARTY.md](THIRD-PARTY.md) for the software the installer downloads.
