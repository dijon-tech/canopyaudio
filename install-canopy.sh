#!/bin/bash
# =============================================================================
#  Canopy Audio — installer (version: see CANOPY_VERSION below)
#  Debian 12 / Ubuntu 22.04+ (amd64 or arm64, incl. Raspberry Pi OS 64-bit)
#
#  Always-on music · any room · all the time. Spotify, Pandora, internet radio,
#  YouTube Music and an offline library, with automatic failover on silence, plus
#  casting from phones over AirPlay (Apple Music and any iPhone app) and Bluetooth.
#  Recovers after power loss; web control page with user logins.
#
#  Run it from the folder it's in (e.g. the USB stick):
#      sudo bash install-canopy.sh
#  It asks a few questions first (web page port, admin login, ...), then runs
#  on its own. Re-running it upgrades the app and keeps settings and logins.
#
#  Unattended install: answer the questions with environment variables, e.g.
#      sudo ASSUME_YES=1 UI_PORT=8090 ADMIN_USER=admin ADMIN_PASSWORD='...' bash install-canopy.sh
#  UI_PORT  HARDEN=yes|no  NIGHTLY_REBOOT=yes|no  MDNS_NAME=music|none  ADMIN_USER  ADMIN_PASSWORD
#  LOGO=/path/logo.png  MUSIC_SRC=/path/folder  ASSUME_YES=1 (never prompt)
#  CAST=yes|no + AIRPLAY_PASSWORD='...' (turn casting on)  BT=yes (set up Bluetooth even if no adapter is seen yet)
# =============================================================================
set -euo pipefail

APP_DIR=/opt/streamer
DATA_DIR=/var/lib/streamer
MUSIC_DIR=/srv/music
SVC_USER=streamer
CANOPY_VERSION="26.12.1301-beta.2"
CANOPY_REPO="${CANOPY_REPO:-dijon-tech/canopyaudio}"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!  %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mXX  %s\033[0m\n' "$*"; exit 1; }
hdr()  { printf '\n\033[1;33m%s\033[0m\n' "──────────────────────────────────────────────────────────────────────"; printf '\033[1;33m  %s\033[0m\n' "$@"; printf '\033[1;33m%s\033[0m\n' "──────────────────────────────────────────────────────────────────────"; }

[ "$(id -u)" -eq 0 ] || die "run as root:  sudo bash $0"
. /etc/os-release
case "${ID:-}:${ID_LIKE:-}" in
    debian:*|ubuntu:*|*:*debian*) ;;
    *) warn "made for Debian/Ubuntu; detected ${PRETTY_NAME:-unknown} — continuing anyway" ;;
esac
ARCH=$(dpkg --print-architecture)
case "$ARCH" in amd64|arm64) ;; *) die "unsupported architecture: $ARCH (needs 64-bit: amd64 or arm64)" ;; esac

INTERACTIVE=0
[ -t 0 ] && [ "${ASSUME_YES:-0}" != 1 ] && INTERACTIVE=1
UPGRADE=0
[ -f /etc/systemd/system/streamer-ui.service ] && UPGRADE=1

ask_yn() {   # ask_yn "question" default(yes|no) -> echoes yes|no
    local q="$1" def="$2" a hint="[Y/n]"
    [ "$def" = no ] && hint="[y/N]"
    while true; do
        read -rp "  $q $hint " a </dev/tty || a=""
        a="${a,,}"
        [ -z "$a" ] && { echo "$def"; return; }
        case "$a" in y|yes) echo yes; return ;; n|no) echo no; return ;; esac
        echo "  please answer y or n" >/dev/tty
    done
}
port_owner() {   # prints the program listening on TCP port $1 (empty if free)
    if command -v ss >/dev/null 2>&1; then
        local o; o=$(ss -Hltnp "sport = :$1" 2>/dev/null | head -1)
        [ -z "$o" ] && return 0
        o=$(echo "$o" | grep -o 'users:(("[^"]*"' | cut -d'"' -f2)
        echo "${o:-another program}"
    elif (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; then
        echo "another program"
    fi
}
port_free_for_us() {   # free, or already ours (upgrade on the same port)
    local o; o=$(port_owner "$1")
    [ -z "$o" ] && return 0
    [ "$UPGRADE" = 1 ] && [ "$1" = "$CUR_PORT" ] && return 0
    return 1
}

# ---- current settings (upgrades keep them unless told otherwise)
CUR_PORT=80; CUR_HARDEN=yes; CUR_NIGHTLY=yes; CUR_MDNS=music
if [ "$UPGRADE" = 1 ]; then
    _m=$(sed -n 's/^Environment=STREAMER_MDNS_NAME=//p' /etc/systemd/system/streamer-ui.service | head -1)
    [ -n "$_m" ] && CUR_MDNS=$_m
    [ -s "$DATA_DIR/mdns-name" ] && CUR_MDNS=$(head -1 "$DATA_DIR/mdns-name" | tr -d '[:space:]')
    # a web page port change still waiting for Keep is undone first, so this install starts from a settled port
    if [ -f /var/lib/canopy-port/pending.json ] && [ -x /usr/local/sbin/canopy-port ]; then
        /usr/local/sbin/canopy-port _revert >/dev/null 2>&1 || true
    fi
    CUR_PORT=$(sed -n 's/^Environment=STREAMER_UI_PORT=//p' /etc/systemd/system/streamer-ui.service | head -1)
    CUR_PORT=${CUR_PORT:-80}
    [ -f /etc/systemd/logind.conf.d/streamer.conf ] && CUR_HARDEN=yes || CUR_HARDEN=no
    systemctl is-enabled streamer-nightly-reboot.timer >/dev/null 2>&1 && CUR_NIGHTLY=yes || CUR_NIGHTLY=no
fi

[ "$INTERACTIVE" = 1 ] && { clear 2>/dev/null || true; }
hdr "Canopy Audio — setup" \
    "$( [ "$UPGRADE" = 1 ] && echo "Existing install found: upgrading. Settings, logins and accounts are kept." || echo "New install. A few questions first, then it runs on its own (5-10 min).")"

# ---- 1. web page port
if [ -n "${UI_PORT:-}" ]; then
    :
elif [ "$INTERACTIVE" = 1 ]; then
    cat <<EOT

  1) WEB CONTROL PAGE PORT
     The music is controlled from a web page on this computer, opened from any
     phone or PC on the same network.  Port 80 is the normal web port, so the
     address is simply  http://<this-computer's-IP>/
     If this computer already runs another website or service (Apache, nginx,
     Pi-hole, a NAS page...) on port 80, choose another port such as 8090 —
     the address then becomes  http://<IP>:8090/
EOT
    DEF=$CUR_PORT
    port_free_for_us "$DEF" || { warn "port $DEF is in use by '$(port_owner "$DEF")'"; DEF=8090; while ! port_free_for_us "$DEF"; do DEF=$((DEF+1)); done; }
    while true; do
        read -rp "  Port for the web page [$DEF]: " UI_PORT </dev/tty || UI_PORT=""
        UI_PORT=${UI_PORT:-$DEF}
        if ! [[ "$UI_PORT" =~ ^[0-9]+$ ]] || [ "$UI_PORT" -lt 1 ] || [ "$UI_PORT" -gt 65535 ]; then
            echo "  enter a number from 1 to 65535"; continue
        fi
        if ! port_free_for_us "$UI_PORT"; then
            echo "  port $UI_PORT is already used by '$(port_owner "$UI_PORT")' — pick another (e.g. 8090)"; continue
        fi
        break
    done
else
    UI_PORT=$CUR_PORT
    if ! port_free_for_us "$UI_PORT"; then
        warn "port $UI_PORT is in use by '$(port_owner "$UI_PORT")'"
        UI_PORT=8090; while ! port_free_for_us "$UI_PORT"; do UI_PORT=$((UI_PORT+1)); done
        warn "using port $UI_PORT for the web page instead"
    fi
fi

# ---- 2. dedicated box?
if [ -z "${HARDEN:-}" ]; then
    if [ "$INTERACTIVE" = 1 ]; then
        cat <<EOT

  2) IS THIS COMPUTER A DEDICATED MUSIC BOX?
     Yes = never sleep or suspend, keep running with a laptop lid closed, reboot by
     itself if the system freezes, and cap log size.  Say No if this computer is
     also someone's desktop or a shared server.
EOT
        HARDEN=$(ask_yn "Dedicated music box?" "$CUR_HARDEN")
    else
        HARDEN=$CUR_HARDEN
    fi
fi

# ---- 3. nightly reboot
if [ -z "${NIGHTLY_REBOOT:-}" ]; then
    if [ "$INTERACTIVE" = 1 ]; then
        cat <<EOT

  3) NIGHTLY RESTART
     Restarting at 4:00 AM every night keeps a box that runs 24/7 fresh (music
     pauses for about a minute).  Say No if this computer does other jobs.
EOT
        NIGHTLY_REBOOT=$(ask_yn "Restart every night at 4:00 AM?" "$CUR_NIGHTLY")
    else
        NIGHTLY_REBOOT=$CUR_NIGHTLY
    fi
fi

# ---- 4. admin login for the web page (only when no accounts exist yet)
HAS_ACCOUNTS=0
[ -f "$DATA_DIR/ui.json" ] && grep -qE '"(password_)?hash"' "$DATA_DIR/ui.json" && HAS_ACCOUNTS=1
GEN_PW=""
if [ "$HAS_ACCOUNTS" = 0 ]; then
    ADMIN_USER="${ADMIN_USER:-}"
    if [ -n "${ADMIN_PASSWORD:-}" ]; then
        ADMIN_USER=${ADMIN_USER:-admin}
        [ ${#ADMIN_PASSWORD} -ge 8 ] || die "ADMIN_PASSWORD must be at least 8 characters"
    elif [ "$INTERACTIVE" = 1 ]; then
        cat <<EOT

  4) CREATE THE ADMIN LOGIN FOR THE WEB CONTROL PAGE
     ┌────────────────────────────────────────────────────────────────────┐
     │ This is a NEW username + password just for this music box's web    │
     │ page. It is NOT your Spotify / Pandora / YouTube login and NOT     │
     │ this computer's Linux password.                                    │
     │                                                                    │
     │ The admin can: connect streaming accounts, change playlists and    │
     │ settings, and add or remove other people's logins.                 │
     │ Anyone with this login controls what plays on the speakers —       │
     │ choose a strong password and write it down somewhere safe.         │
     │                                                                    │
     │ Forgot it later?  On this computer run:  sudo streamer-passwd      │
     └────────────────────────────────────────────────────────────────────┘
EOT
        while true; do
            read -rp "  Admin username [admin]: " ADMIN_USER </dev/tty || ADMIN_USER=""
            ADMIN_USER=$(echo "${ADMIN_USER:-admin}" | tr '[:upper:]' '[:lower:]')
            [[ "$ADMIN_USER" =~ ^[a-z0-9][a-z0-9._-]{1,31}$ ]] && break
            echo "  2-32 characters: lowercase letters, numbers, dot, dash or underscore"
        done
        while true; do
            read -rsp "  Admin password (8+ characters, typing is hidden): " P1 </dev/tty; echo
            read -rsp "  Type it again to confirm: " P2 </dev/tty; echo
            [ ${#P1} -ge 8 ] || { echo "  too short — at least 8 characters"; continue; }
            [ "$P1" = "$P2" ] || { echo "  the two entries don't match — try again"; continue; }
            ADMIN_PASSWORD=$P1; break
        done
        unset P1 P2
    else
        ADMIN_USER=${ADMIN_USER:-admin}
        GEN_PW=$(LC_ALL=C tr -dc 'A-HJ-NP-Za-km-z2-9' </dev/urandom 2>/dev/null | head -c 14 || true)
        ADMIN_PASSWORD=$GEN_PW
        warn "no ADMIN_PASSWORD given — a random one is generated and shown at the end"
    fi
fi

# ---- 5. friendly address (mDNS)
valid_mdns() { [ "$1" = none ] || [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]]; }
if [ -z "${MDNS_NAME:-}" ]; then
    if [ "$INTERACTIVE" = 1 ]; then
        cat <<EOT

  5) EASY ADDRESS THAT SURVIVES IP CHANGES
     The box announces itself on the local network (mDNS / Bonjour — no router
     or firewall changes), so people can type a name instead of an IP address:
         http://<name>.local/      e.g.  http://music.local/
     It keeps working when the router (DHCP) gives this computer a new IP.
     http://$(hostname -s | tr '[:upper:]' '[:lower:]').local/ works too.  Use a different name for each box on the
     same network.  Type "none" to skip the extra name.
EOT
        while true; do
            read -rp "  Friendly name [$CUR_MDNS]: " MDNS_NAME </dev/tty || MDNS_NAME=""
            MDNS_NAME=$(echo "${MDNS_NAME:-$CUR_MDNS}" | tr '[:upper:]' '[:lower:]'); MDNS_NAME=${MDNS_NAME%.local}
            valid_mdns "$MDNS_NAME" && break
            echo "  letters, numbers and dashes only (e.g. music, shop-audio)"
        done
    else
        MDNS_NAME=$CUR_MDNS
    fi
fi
MDNS_NAME=$(echo "$MDNS_NAME" | tr '[:upper:]' '[:lower:]'); MDNS_NAME=${MDNS_NAME%.local}
valid_mdns "$MDNS_NAME" || die "MDNS_NAME must be letters, numbers and dashes (or 'none')"

# ---- 6. network settings from the web page (NetworkManager)
nm_manages_default() {   # NetworkManager already runs the connection to the internet?
    command -v nmcli >/dev/null 2>&1 || return 1
    local dev; dev=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
    [ -n "$dev" ] && nmcli -t -f DEVICE,STATE device 2>/dev/null | grep -q "^${dev}:connected"
}
NM_ALREADY=no; nm_manages_default && NM_ALREADY=yes
if [ "$NM_ALREADY" = yes ]; then
    NET_MANAGE=yes
elif [ -z "${NET_MANAGE:-}" ]; then
    DEFN=no; [ "$HARDEN" = yes ] && DEFN=yes
    [ -f /etc/sudoers.d/canopy-net ] && [ "$UPGRADE" = 1 ] && DEFN=no   # asked before and said no
    if [ "$INTERACTIVE" = 1 ]; then
        cat <<EOT

  6) MANAGE NETWORK SETTINGS FROM THE WEB PAGE?
     Yes = the admin can switch DHCP / static IP and join Wi-Fi from the web page
     (System -> Network), so a new box only needs an Ethernet cable the first time.
     This hands the network over to NetworkManager once, at the very end of the
     install.  The box may get a NEW IP address at that moment and an SSH session
     can drop — reconnect at  http://${MDNS_NAME:-<name>}.local  or the computer name.
     Say No on a shared server or if you manage its network yourself.
EOT
        NET_MANAGE=$(ask_yn "Manage network settings from the web page?" "$DEFN")
    else
        NET_MANAGE=$DEFN
    fi
fi

if [ "$INTERACTIVE" = 1 ]; then
    echo
    echo "  Ready:  web page port ${UI_PORT} · dedicated box: ${HARDEN} · nightly restart: ${NIGHTLY_REBOOT} · name: ${MDNS_NAME}.local · network from web page: ${NET_MANAGE}"
    [ "$HAS_ACCOUNTS" = 0 ] && echo "          admin login: ${ADMIN_USER} (password set)"
    read -rp "  Press Enter to install (Ctrl+C to cancel) " _ </dev/tty || true
fi

# ----------------------------------------------------------------------------- packages
log "Installing packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q || warn "apt-get update reported errors (often a broken third-party repo) — continuing; package install below will fail if it actually matters"
apt-get install -y -q --no-install-recommends \
    pipewire pipewire-pulse pipewire-alsa wireplumber pulseaudio-utils alsa-utils \
    dbus-user-session libpam-systemd \
    mpv python3 python3-venv python3-pip \
    curl ca-certificates unzip rsync openssh-server \
    avahi-daemon avahi-utils libnss-mdns iproute2 sudo
if [ "$NET_MANAGE" = yes ] && [ "$NM_ALREADY" = no ]; then
    log "Installing NetworkManager (network settings from the web page)"
    apt-get install -y -q --no-install-recommends network-manager wpasupplicant
fi

# ----------------------------------------------------------------------------- service user
log "Creating service user '$SVC_USER'"
if ! id "$SVC_USER" >/dev/null 2>&1; then
    useradd --system --create-home --home-dir "$DATA_DIR" --shell /usr/sbin/nologin "$SVC_USER"
fi
usermod -aG audio "$SVC_USER"            # headless: no seat/logind ACL on /dev/snd, so use the group
SVC_UID=$(id -u "$SVC_USER")
mkdir -p "$DATA_DIR" "$MUSIC_DIR"
chown "$SVC_USER:$SVC_USER" "$DATA_DIR"
chmod 750 "$DATA_DIR"
chown "$SVC_USER:$SVC_USER" "$MUSIC_DIR"
chmod 775 "$MUSIC_DIR"

# PipeWire runs in the service user's systemd --user session; linger starts it at boot with nobody logged in
log "Enabling PipeWire user session at boot"
loginctl enable-linger "$SVC_USER"
systemctl start "user@${SVC_UID}.service"
for _ in $(seq 20); do [ -S "/run/user/${SVC_UID}/bus" ] && break; sleep 1; done
as_user() { runuser -u "$SVC_USER" -- env XDG_RUNTIME_DIR="/run/user/${SVC_UID}" \
              DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${SVC_UID}/bus" "$@"; }
as_user systemctl --user enable --now pipewire.socket pipewire-pulse.socket wireplumber.service || \
    warn "could not enable PipeWire user units — check: journalctl --user-unit for $SVC_USER"

# ----------------------------------------------------------------------------- deno (yt-dlp needs a JS runtime for YouTube)
log "Installing Deno (JavaScript runtime used by yt-dlp)"
if ! command -v deno >/dev/null 2>&1; then
    case "$ARCH" in amd64) DENO_T=x86_64-unknown-linux-gnu ;; arm64) DENO_T=aarch64-unknown-linux-gnu ;; esac
    TMPD=$(mktemp -d)
    curl -fsSL -o "$TMPD/deno.zip" "https://github.com/denoland/deno/releases/latest/download/deno-${DENO_T}.zip"
    unzip -q -o "$TMPD/deno.zip" -d "$TMPD"
    install -m 0755 "$TMPD/deno" /usr/local/bin/deno
    rm -rf "$TMPD"
fi
deno --version | head -1

# ----------------------------------------------------------------------------- go-librespot (Spotify Connect)
log "Installing go-librespot (Spotify player with saved login + local control API)"
cat > /usr/local/sbin/streamer-update-golibrespot <<'GLEOF'
#!/bin/bash
# Install/refresh go-librespot from its latest GitHub release. Safe to run any time.
set -euo pipefail
case "$(dpkg --print-architecture)" in
    amd64) V=x86_64 ;; arm64) V=arm64 ;; armhf) V=armv6 ;; *) echo "unsupported arch"; exit 1 ;;
esac
URL="https://github.com/devgianlu/go-librespot/releases/latest/download/go-librespot_linux_${V}.tar.gz"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
curl -fsSL --retry 3 -o "$T/gl.tgz" "$URL"
tar -xzf "$T/gl.tgz" -C "$T" go-librespot
if [ -x /usr/local/bin/go-librespot ] && cmp -s "$T/go-librespot" /usr/local/bin/go-librespot; then
    echo "go-librespot already up to date"
else
    install -m 0755 "$T/go-librespot" /usr/local/bin/go-librespot.new
    mv -f /usr/local/bin/go-librespot.new /usr/local/bin/go-librespot   # next Spotify start uses the new one
    echo "go-librespot updated"
fi
GLEOF
chmod 0755 /usr/local/sbin/streamer-update-golibrespot
/usr/local/sbin/streamer-update-golibrespot || warn "go-librespot download failed — Spotify won't work until it's installed (re-run: streamer-update-golibrespot)"
[ -x /usr/local/bin/go-librespot ] && echo "go-librespot installed at /usr/local/bin/go-librespot"
systemctl disable --now raspotify.service >/dev/null 2>&1 || true   # old librespot setup, no longer used

# ----------------------------------------------------------------------------- python app
log "Installing application to $APP_DIR"
mkdir -p "$APP_DIR/templates" "$APP_DIR/static"
if [ ! -x "$APP_DIR/venv/bin/python" ]; then
    python3 -m venv "$APP_DIR/venv"
fi
"$APP_DIR/venv/bin/pip" install -q --upgrade pip
"$APP_DIR/venv/bin/pip" install -q --upgrade flask waitress requests pillow "yt-dlp[default]" pydora mutagen "dbus-fast<6"

# ----------------------------------------------------------------------------- app files
cat > /opt/streamer/engine.py <<'STREAMER_EOF_ENGINE_PY'
#!/usr/bin/env python3
"""
Streamer engine
- Owns the player processes (librespot for Spotify, mpv for YouTube Music + local files)
- Listens to the real audio output (PipeWire sink monitor) and fails over on silence
- Retries higher-priority sources periodically and promotes back when healthy
- Exposes a control API on 127.0.0.1 for the web UI
"""
import array
import json
import logging
import math
import os
import queue
import random
import re
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.parse
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from concurrent.futures import wait as futures_wait
from copy import deepcopy
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import requests

from airplay import AirPlay
from bt import BluetoothManager
from art import ArtCache, itunes_lookup, local_art, parse_radio_title
import mediaserver

def _read_version(path=os.environ.get("CANOPY_VERSION_FILE", "/opt/streamer/VERSION")):
    try:
        with open(path) as f:
            return f.read().strip() or "unknown"
    except OSError:
        return "unknown"


VERSION = _read_version()
DATA = os.environ.get("STREAMER_DATA", "/var/lib/streamer")
RUN = os.environ.get("STREAMER_RUN", "/run/streamer")
LOGDIR = os.path.join(DATA, "logs")
CONFIG_PATH = os.path.join(DATA, "config.json")
GOLIB_DIR = os.path.join(DATA, "go-librespot")          # config.yml + state.json (saved Spotify login)
GOLIB_PORT = int(os.environ.get("STREAMER_GOLIB_PORT", "3678"))
SPOTIFY_PROBE_URL = os.environ.get("STREAMER_SPOTIFY_PROBE", "https://apresolve.spotify.com/?type=accesspoint")
YT_COOKIES = os.path.join(DATA, "yt-cookies.txt")
OFFLINE_DIR = os.environ.get("STREAMER_OFFLINE_DIR", "/srv/music/offline")   # synced from the USB "Music Offline" folder
ADS_DIR = os.environ.get("STREAMER_ADS_DIR", "/srv/music/ads")                # store ads, uploaded from the web UI
API_HOST = "127.0.0.1"
API_PORT = int(os.environ.get("STREAMER_API_PORT", "8701"))
VENV_BIN = os.path.dirname(os.path.abspath(sys.executable))
AUDIO_EXT = {".mp3", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".wav", ".wma", ".alac", ".aiff"}
ADS_EXT = {".mp3", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".wav"}          # same set the web UI accepts for uploads

SOURCE_LABELS = {"spotify": "Spotify", "pandora": "Pandora", "radio": "Internet Radio",
                 "ytmusic": "YouTube Music", "mediaserver": "Media Server", "local": "Local Library"}

# Pandora partner keys (the public Android-client keys pianobar/pydora also use). If Pandora ever
# rotates them, the engine fetches the current ones from the pandora-apidoc page automatically.
PANDORA_PARTNER = {"DECRYPTION_KEY": "R=U!LH$O2B#", "ENCRYPTION_KEY": "6#26FRL$ZWD",
                   "PARTNER_USER": "android", "PARTNER_PASSWORD": "AC7IBG09A3DTSYM4R41UJWL07VLN8JI7",
                   "DEVICE": "android-generic"}

F181 = "http://listen.181fm.com/181-{}_128k.mp3"
DEFAULT_STATIONS = [
    {"name": "80s Hits (181.FM Awesome 80's)", "ref": F181.format("awesome80s")},
    {"name": "80s Hair Bands (181.FM)", "ref": F181.format("hairband")},
    {"name": "90s Hits (181.FM Star 90's)", "ref": F181.format("star90s")},
    {"name": "2000s Hits (0N 2000s)", "ref": "https://0n-2000s.radionetz.de/0n-2000s.mp3"},
    {"name": "Today's Hits - clean (181.FM Power 181)", "ref": F181.format("power")},
    {"name": "Today's Country (181.FM Kickin' Country)", "ref": F181.format("kickincountry")},
    {"name": "Country Hits (181.FM Highway 181)", "ref": F181.format("highway")},
    {"name": "90s Country (181.FM)", "ref": F181.format("90scountry")},
    {"name": "80s Country (181.FM)", "ref": F181.format("80scountry")},
    {"name": "Classic Rock (181.FM The Eagle)", "ref": F181.format("eagle")},
    {"name": "Rock (181.FM Rock 181)", "ref": F181.format("rock")},
    {"name": "70s Hits (181.FM Super 70s)", "ref": F181.format("70s")},
    {"name": "Oldies (181.FM Classic Hits)", "ref": F181.format("greatoldies")},
    {"name": "Yacht Rock / Soft Rock (181.FM)", "ref": F181.format("yachtrock")},
    {"name": "Office Mix (181.FM The Office)", "ref": F181.format("office")},
    {"name": "Old School Hip-Hop & R&B (181.FM)", "ref": F181.format("oldschool")},
    {"name": "Americana / Alt-Country (SomaFM Boot Liquor)", "ref": "https://ice.somafm.com/bootliquor"},
]

DEFAULT_CONFIG = {
    "device_name": "Canopy Audio",
    "boot_behavior": "always",          # always | resume | stopped
    "playing": True,
    "priority": ["spotify", "pandora", "radio", "ytmusic", "mediaserver", "local"],
    "silence_timeout": 20,               # seconds of silence before failover
    "silence_threshold": 150,            # RMS (s16) below this counts as silence
    "startup_grace": 45,                 # seconds a source gets to start making sound
    "retry_minutes": 15,                 # how often to try promoting back to a higher source
    "cooldown_seconds": 120,             # how long a failed source is skipped
    "volume": 60,
    "sink": "",
    "cast_enabled": False,               # AirPlay / Bluetooth casting (admin switch)
    "cast_grace_seconds": 10,            # wait this long after a cast ends before resuming
    "radio_art_lookup": True,            # look up album art for radio songs (iTunes Search API)
    "update_channel": "stable",          # stable | beta (System -> Updates: "Include beta releases"; old boxes saved "test")
    "update_daily_check": True,          # look for an update once a day (never installs on its own)
    "outage_enabled": True,              # fade to offline music when the internet drops
    "outage_check_seconds": 5,           # how often NetWatch probes the internet
    "outage_fail_count": 2,              # consecutive failed rounds before "offline" (config file only)
    "outage_stable_seconds": 60,         # internet must be back this long before returning
    "outage_fade_seconds": 5,            # crossfade length into offline music
    "outage_buffer_margin": 10,          # start the fade with this much buffered audio left
    "outage_fadein_seconds": 8,          # fade in after silence
    "outage_return_fade_seconds": 3,     # fade length when returning to the stream
    "outage_return_max_wait": 360,       # give up waiting for a song end after this (config file only)
    "outage_targets": ["apresolve.spotify.com:443", "1.1.1.1:443", "8.8.8.8:53"],  # config file only
    "ads_enabled": False,                # play store ads between the music (admin switch)
    "ads_interval_minutes": 15,          # an ad break comes due this often (1-240)
    "ads_order": "in_order",             # in_order | shuffle
    "ads_timing": "song_end",            # song_end | interval
    "ads_fade_down_seconds": 2,          # config file only
    "ads_fade_up_seconds": 3,            # config file only
    "ads_gap_seconds": 0.5,              # silence either side of the ad (config file only)
    "ads_max_wait_seconds": 180,         # play the ad anyway after waiting this long for a song end (config file only)
    "ads_loudness_lufs": -16,            # ad loudness target (config file only)
    "ads_items": {},                     # file name -> {enabled, pos, trim_db, plays, last_played, fails}
    "mediaserver_internet": "auto",      # auto | yes | no: is the media server reached over the internet? (config file only)
    "sources": {
        "spotify": {"enabled": True, "shuffle": True, "active": 0, "playlists": [],
                    "auth_mode": "device_auth"},
        "pandora": {"enabled": True, "shuffle": False, "active": 0, "playlists": [],
                    "email": "", "password": "", "quality": "high"},
        "radio": {"enabled": True, "shuffle": False, "active": 0, "playlists": DEFAULT_STATIONS},
        "ytmusic": {"enabled": True, "shuffle": True, "active": 0, "playlists": []},
        "mediaserver": {"enabled": True, "shuffle": True, "active": 0, "playlists": [],
                        "type": "subsonic", "url": "", "username": "", "password": "", "auth": "token",
                        "server_name": "", "server_version": "", "libraries": [], "library": "",
                        "quality": "original", "report_plays": True},
        "local": {"enabled": True, "shuffle": True, "active": 0,
                  "playlists": [{"name": "Music Offline", "ref": OFFLINE_DIR}]},
    },
}

logging.basicConfig(level=logging.INFO, stream=sys.stdout,
                    format="%(levelname)s %(message)s")
log = logging.getLogger("streamer")
EVENTS = deque(maxlen=300)


def event(level, msg):
    getattr(log, level)(msg)
    EVENTS.append({"t": time.time(), "level": level, "msg": msg})


def sd_notify(msg):
    addr = os.environ.get("NOTIFY_SOCKET")
    if not addr:
        return
    if addr.startswith("@"):
        addr = "\0" + addr[1:]
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        s.connect(addr)
        s.sendall(msg.encode())
        s.close()
    except OSError:
        pass


def deep_merge(base, override):
    out = deepcopy(base)
    for k, v in (override or {}).items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = deep_merge(out[k], v)
        else:
            out[k] = v
    return out


def full_priority(prio):
    """Known keys in the given order; any missing source is added just above Local Library
    (so a newly added source never ends up below the offline last resort)."""
    out = [k for k in prio if k in SOURCE_LABELS]
    for k in SOURCE_LABELS:
        if k not in out:
            out.insert(out.index("local") if "local" in out else len(out), k)
    return out


def tail(path, lines=40):
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - 16384))
            return "\n".join(f.read().decode(errors="replace").splitlines()[-lines:])
    except OSError:
        return ""


# --------------------------------------------------------------------------- config
class Config:
    def __init__(self, path):
        self.path = path
        self.lock = threading.RLock()
        self.data = deepcopy(DEFAULT_CONFIG)
        self.load()

    def load(self):
        with self.lock:
            try:
                with open(self.path) as f:
                    self.data = deep_merge(DEFAULT_CONFIG, json.load(f))
            except FileNotFoundError:
                self.save()
            except Exception as e:  # corrupt file: keep a copy, start from defaults
                event("error", f"config unreadable ({e}); using defaults")
                try:
                    shutil.copy(self.path, self.path + ".bad")
                except OSError:
                    pass
                self.data = deepcopy(DEFAULT_CONFIG)
                self.save()
            if not self.data.get("offline_migrated"):    # one-time: point Local Library at the offline folder
                loc = self.data["sources"]["local"]
                if not any(p.get("ref") == OFFLINE_DIR for p in loc["playlists"]):
                    loc["playlists"].insert(0, {"name": "Music Offline", "ref": OFFLINE_DIR})
                    loc["active"] = 0
                self.data["offline_migrated"] = True
                self.save()
            self.data["priority"] = full_priority(self.data["priority"])

    def save(self):
        with self.lock:
            tmp = self.path + ".tmp"
            with open(tmp, "w") as f:
                json.dump(self.data, f, indent=2)
                f.flush()
                os.fsync(f.fileno())
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.path)

    def src(self, key):
        return self.data["sources"][key]


# --------------------------------------------------------------------------- audio monitor
class AudioMonitor(threading.Thread):
    """Reads the default sink's monitor via parec and tracks when we last heard sound."""

    def __init__(self, threshold_fn):
        super().__init__(daemon=True)
        self.threshold_fn = threshold_fn
        self.last_sound = 0.0
        self.last_data = 0.0
        self.level = 0.0
        self.error = "starting"

    @property
    def available(self):
        return time.time() - self.last_data < 5

    def run(self):
        while True:
            parec = shutil.which("parec")
            if not parec:
                self.error = "parec not installed (pulseaudio-utils)"
                time.sleep(30)
                continue
            try:
                p = subprocess.Popen(
                    [parec, "-d", "@DEFAULT_MONITOR@", "--format=s16le", "--rate=8000",
                     "--channels=1", "--raw", "--latency-msec=100"],
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                while True:
                    buf = p.stdout.read(1600)          # 0.1 s
                    if not buf:
                        break
                    if len(buf) % 2:
                        buf = buf[:-1]
                    a = array.array("h", buf)
                    if sys.byteorder == "big":
                        a.byteswap()
                    rms = math.sqrt(sum(x * x for x in a) / len(a)) if len(a) else 0.0
                    now = time.time()
                    self.level = rms
                    self.last_data = now
                    self.error = None
                    if rms >= self.threshold_fn():
                        self.last_sound = now
                err = p.stderr.read().decode(errors="replace").strip()
                p.wait()
                self.error = f"parec exited: {err[-200:]}" if err else "parec exited"
            except Exception as e:
                self.error = str(e)
            time.sleep(3)


# --------------------------------------------------------------------------- helpers
def mpv_ipc(path, command, timeout=2.0):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        s.connect(path)
        rid = random.randint(1, 1 << 30)
        s.sendall((json.dumps({"command": command, "request_id": rid}) + "\n").encode())
        buf = b""
        while True:
            chunk = s.recv(65536)
            if not chunk:
                return None
            buf += chunk
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if msg.get("request_id") == rid:
                    return msg
    finally:
        s.close()


MPV_AUDIO_ARGS = ["--ao=pulse"]                  # audio output shared by every mpv instance (music sources and ads)


def spawn(args, logname, env=None):
    os.makedirs(LOGDIR, exist_ok=True)
    logf = open(os.path.join(LOGDIR, logname + ".log"), "wb")
    logf.write(("$ " + " ".join(args) + "\n").encode())
    logf.flush()
    return subprocess.Popen(args, stdout=logf, stderr=subprocess.STDOUT,
                            stdin=subprocess.DEVNULL, env=env, start_new_session=True)


def kill(proc, timeout=5):
    if proc is None or proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
        proc.wait(timeout)
    except (subprocess.TimeoutExpired, ProcessLookupError, PermissionError):
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            proc.wait(2)
        except subprocess.TimeoutExpired:
            pass


def which(name, *extra):
    for p in extra:
        if p and os.path.isfile(p) and os.access(p, os.X_OK):
            return p
    return shutil.which(name)


# --------------------------------------------------------------------------- sources
class Source:
    key = ""
    needs_internet = True

    def __init__(self, engine):
        self.engine = engine
        self.proc = None

    @property
    def label(self):
        return SOURCE_LABELS[self.key]

    def song_remaining(self):
        """Seconds left in the current song, or None when unknown (live streams, errors)."""
        return None

    def track_marker(self):
        """Opaque token that changes when the track changes, or None when unknown."""
        return None

    @property
    def cfg(self):
        return self.engine.config.src(self.key)

    def active_playlist(self):
        pls = self.cfg.get("playlists", [])
        if not pls:
            return None
        i = self.cfg.get("active", 0)
        return pls[i] if 0 <= i < len(pls) else pls[0]

    def configured(self):
        return True, ""

    def eligible(self):
        if not self.cfg.get("enabled", True):
            return False, "disabled"
        ok, msg = self.configured()
        if not ok:
            return ok, msg
        if self.active_playlist() is None:
            return False, "no playlist added yet (Playlists page)"
        return True, ""

    def precheck(self):
        return self.eligible()

    def start(self, volume=100, paused=False):
        raise NotImplementedError

    def set_volume(self, pct):
        """Source-level volume (0-100), for fades. Sources that can't do it ignore the call."""
        pass

    def buffer_seconds(self):
        """Seconds of audio already buffered ahead, or None when unknown."""
        return None

    def stop(self):
        kill(self.proc)
        self.proc = None

    def alive(self):
        return self.proc is not None and self.proc.poll() is None

    def now_playing(self):
        return None

    def art(self):
        """Where to get artwork for what's playing: {"url"}, {"bytes","key"}, {"lookup"...} or None."""
        return None

    def next(self):
        """Skip. Returns a short message, or raises RuntimeError("why") when it can't skip."""
        return "skipped"

    def pause(self):
        raise RuntimeError(f"{self.label} can't pause")

    def resume(self, paused_for=0):
        raise RuntimeError(f"{self.label} can't resume")

    def tick(self):
        pass

    def log_tail(self):
        return tail(os.path.join(LOGDIR, self.key + ".log"))

    def last_error(self):
        lines = [l for l in self.log_tail().splitlines() if l.strip() and not l.startswith("$ ")]
        return " | ".join(lines[-3:])[-300:] or "no output"


class MpvSource(Source):
    def mpv(self):
        return which("mpv")

    def mpv_prop(self, name):
        if not self.alive():
            return None
        try:
            return (mpv_ipc(self.sock(), ["get_property", name]) or {}).get("data")
        except OSError:
            return None

    def sock(self):
        return os.path.join(RUN, f"mpv-{self.key}.sock")

    def set_volume(self, pct):
        try:
            mpv_ipc(self.sock(), ["set_property", "volume", pct])
        except OSError:
            pass

    def song_remaining(self):
        return self.mpv_prop("time-remaining")

    def track_marker(self):
        return f"{self.mpv_prop('playlist-pos')}|{self.mpv_prop('media-title')}"

    def buffer_seconds(self):
        cache = self.mpv_prop("demuxer-cache-duration")
        if cache is None:
            return None
        rem = self.mpv_prop("time-remaining")
        return cache if rem is None else min(cache, rem)

    def configured(self):
        if not self.mpv():
            return False, "mpv not installed"
        return True, ""

    def build_playlist(self, ref):
        raise NotImplementedError

    def extra_args(self):
        return []

    def arrange(self, items):
        if self.cfg.get("shuffle", True):
            random.shuffle(items)
        return items

    def start(self, volume=100, paused=False):
        pl = self.active_playlist()
        items = self.build_playlist(pl["ref"])
        if not items:
            raise RuntimeError("playlist is empty")
        items = self.arrange(items)
        os.makedirs(RUN, exist_ok=True)
        m3u = os.path.join(RUN, f"{self.key}.m3u")
        # surrogateescape: file names that aren't valid UTF-8 (e.g. copied off a FAT stick) are written back
        # byte-for-byte instead of crashing the start; mpv opens them by their real bytes
        with open(m3u, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write("#EXTM3U\n" + "\n".join(items) + "\n")
        try:
            os.unlink(self.sock())
        except FileNotFoundError:
            pass
        args = [self.mpv(), "--no-video", "--no-terminal", "--idle=no",
                "--loop-playlist=inf", *MPV_AUDIO_ARGS, f"--volume={volume}",
                "--msg-level=all=warn", "--input-ipc-server=" + self.sock(),
                "--playlist=" + m3u] + (["--pause"] if paused else []) + self.extra_args()
        self.proc = spawn(args, self.key)
        time.sleep(1.5)
        if not self.alive():
            raise RuntimeError("mpv exited immediately: " + self.last_error())
        event("info", f"{self.label}: playing '{pl['name']}' ({len(items)} tracks)")

    def now_playing(self):
        if not self.alive():
            return None
        try:
            r = mpv_ipc(self.sock(), ["get_property", "media-title"])
            return (r or {}).get("data")
        except OSError:
            return None

    def next(self):
        try:
            r = mpv_ipc(self.sock(), ["playlist-next", "force"])
        except OSError as e:
            raise RuntimeError(f"player not responding ({e})")
        if not r or r.get("error") != "success":
            raise RuntimeError("player refused to skip")
        return "skipped"

    def set_pause(self, on):
        try:
            r = mpv_ipc(self.sock(), ["set_property", "pause", bool(on)])
        except OSError as e:
            raise RuntimeError(f"player not responding ({e})")
        if not r or r.get("error") != "success":
            raise RuntimeError("player refused to " + ("pause" if on else "resume"))

    def pause(self):
        self.set_pause(True)

    def resume(self, paused_for=0):
        self.set_pause(False)


class YTMusicSource(MpvSource):
    key = "ytmusic"

    def ytdlp(self):
        return which("yt-dlp", os.path.join(VENV_BIN, "yt-dlp"))

    def configured(self):
        ok, msg = super().configured()
        if not ok:
            return ok, msg
        if not self.ytdlp():
            return False, "yt-dlp not installed"
        return True, ""

    def cookie_args(self):
        return ["--cookies", YT_COOKIES] if os.path.exists(YT_COOKIES) else []

    def resolve_ids(self, ref, limit=None, timeout=120):
        cmd = [self.ytdlp(), "--flat-playlist", "--print", "id", "--no-warnings",
               "--ignore-errors"] + self.cookie_args()
        if limit:
            cmd += ["--playlist-items", f"1-{limit}"]
        r = subprocess.run(cmd + [ref], capture_output=True, text=True, timeout=timeout)
        ids = [l.strip() for l in r.stdout.splitlines() if re.fullmatch(r"[\w-]{11}", l.strip())]
        if not ids:
            raise RuntimeError("yt-dlp found no tracks: " + (r.stderr.strip()[-300:] or "no output"))
        return ids

    def build_playlist(self, ref):
        return [f"https://music.youtube.com/watch?v={i}" for i in self.resolve_ids(ref)]

    def art(self):
        m = re.search(r"[?&]v=([\w-]{11})", self.mpv_prop("path") or "")
        return {"url": f"https://i.ytimg.com/vi/{m.group(1)}/hqdefault.jpg", "square": True} if m else None

    def extra_args(self):
        args = ["--ytdl=yes", "--ytdl-format=bestaudio/best",
                "--script-opts=ytdl_hook-ytdl_path=" + self.ytdlp()]
        if os.path.exists(YT_COOKIES):
            args.append("--ytdl-raw-options=cookies=" + YT_COOKIES)
        return args

    def precheck(self):
        ok, msg = self.eligible()
        if not ok:
            return ok, msg
        try:
            ids = self.resolve_ids(self.active_playlist()["ref"], limit=3, timeout=45)
            r = subprocess.run([self.ytdlp(), "-f", "bestaudio/best", "-g", "--no-warnings"]
                               + self.cookie_args()
                               + [f"https://music.youtube.com/watch?v={ids[0]}"],
                               capture_output=True, text=True, timeout=60)
            if r.returncode != 0 or not r.stdout.strip():
                return False, "stream URL lookup failed: " + r.stderr.strip()[-300:]
            return True, "ok"
        except Exception as e:
            return False, str(e)


class MediaServerSource(MpvSource):
    """Media Server: the user's own music server (Navidrome and other Subsonic API servers) through an
    adapter from mediaserver.py. mpv plays one stream URL per song. Random mixes are topped up from the
    server as they play, so they never loop the same batch; playlists and starred songs loop like other
    sources. A server on the local network keeps playing through an internet outage."""
    key = "mediaserver"
    TOPUP_AT = 10                    # fetch more random songs when this few are left
    MAX_ENTRIES = 400                # mpv playlist cap: the oldest played songs are dropped
    RECENT = 500                     # don't repeat these many recent songs in a random mix
    PREV_RESTART = 3                 # Previous restarts the song after this many seconds
    LAN_TTL = 600                    # re-check whether the server is on the LAN this often
    REPORT_AFTER = 240               # report a play after 50% or this many seconds

    def __init__(self, engine):
        super().__init__(engine)
        self.lock = threading.RLock()
        self.by_url = {}             # stream URL -> mediaserver.Song
        self.ref = None
        self.recent = deque(maxlen=self.RECENT)
        self.topping = False
        self.err = ""
        self._adapter = None
        self._adapter_for = None
        self._lan = (None, 0.0, None)              # (url, checked at, True/False/None)
        self._lan_busy = False
        self.cur_url = None
        self.reported_done = False
        self.reportq = queue.Queue(maxsize=50)
        self._report_err_at = 0.0
        self._reporter = None

    # ---- account
    def adapter(self):
        c = self.cfg
        ident = (c.get("type"), c.get("url"), c.get("username"), c.get("password"), c.get("auth"))
        with self.lock:
            if self._adapter is None or self._adapter_for != ident:
                self._adapter = mediaserver.make_adapter(c)
                self._adapter_for = ident
            return self._adapter

    def keep_auth(self, ad):
        """The adapter switched to password auth (error 41): remember it so the next start skips the retry."""
        if ad.auth != self.cfg.get("auth", "token"):
            with self.engine.config.lock:
                self.cfg["auth"] = ad.auth
                self.engine.config.save()
            self._adapter_for = (self.cfg.get("type"), self.cfg.get("url"), self.cfg.get("username"),
                                 self.cfg.get("password"), self.cfg.get("auth"))

    def has_login(self):
        c = self.cfg
        return bool(c.get("url") and c.get("username") and c.get("password"))

    def configured(self):
        ok, msg = super().configured()
        if not ok:
            return ok, msg
        if not self.has_login():
            return False, "log in to your media server (Sources → Media Server)"
        return True, ""

    # ---- internet or LAN
    @property
    def needs_internet(self):
        mode = self.engine.config.data.get("mediaserver_internet", "auto")
        if mode == "yes":
            return True
        if mode == "no":
            return False
        url = self.cfg.get("url", "")
        if not url:
            return True
        cached_url, at, val = self._lan
        if cached_url != url or time.time() - at > self.LAN_TTL:
            self.refresh_lan(url)
            cached_url, at, val = self._lan
        return val is not True if cached_url == url else True

    def refresh_lan(self, url, block=False):
        """Work out (in the background: DNS can hang during an outage) whether the server is on the LAN.
        Until the first answer the server counts as an internet one, unless its address alone says LAN."""
        try:
            host = urllib.parse.urlsplit(url).hostname or ""
        except ValueError:
            host = ""
        quick = mediaserver.host_is_lan(host, resolve=False)
        if quick is not None or not host:
            self._lan = (url, time.time(), quick)
            return
        if self._lan[0] != url:
            self._lan = (url, time.time(), None)
        if self._lan_busy:
            return

        def work():
            try:
                val = mediaserver.host_is_lan(host)
                if val is None and self._lan[0] == url:
                    val = self._lan[2]               # DNS failed: keep the last answer
                self._lan = (url, time.time(), val)
            finally:
                self._lan_busy = False
        self._lan_busy = True
        if block:
            work()
        else:
            threading.Thread(target=work, daemon=True).start()

    # ---- playlist
    def is_random(self):
        return mediaserver.is_random(self.ref)

    def arrange(self, items):
        if self.is_random():
            return items                             # already random
        return super().arrange(items)

    def extra_args(self):
        args = ["--prefetch-playlist=yes"]
        if self.is_random():
            args.append("--loop-playlist=no")        # the top-up keeps a random mix going
        return args

    def fetch(self, ref, limit=None, exclude=()):
        ad = self.adapter()
        try:
            songs = ad.songs(ref, self.cfg.get("library", ""), limit=limit, exclude=exclude)
        finally:
            self.keep_auth(ad)
        q = self.cfg.get("quality", "original")
        out = []
        with self.lock:
            for s in songs:
                u = ad.stream_url(s, q)
                self.by_url[u] = s
                out.append(u)
        return out

    def build_playlist(self, ref):
        self.ref = ref
        with self.lock:
            self.by_url.clear()
        self.cur_url = None
        try:
            urls = self.fetch(ref, exclude=tuple(self.recent) if self.is_random() else ())
        except mediaserver.MediaServerError as e:
            self.err = e.message
            raise RuntimeError(e.message)
        self.err = ""
        return urls

    def start(self, volume=100, paused=False):
        self.ensure_reporter()
        super().start(volume=volume, paused=paused)

    def stop(self):
        super().stop()
        self.cur_url = None

    def song(self):
        path = self.mpv_prop("path")
        with self.lock:
            return self.by_url.get(path) if path else None

    def topup(self):
        """Append another batch to a random mix (background thread)."""
        try:
            urls = self.fetch(self.ref, exclude=tuple(self.recent))
            for u in urls:
                mpv_ipc(self.sock(), ["loadfile", u, "append"])
        except (mediaserver.MediaServerError, OSError) as e:
            msg = getattr(e, "message", None) or str(e)
            if msg != self.err:
                event("warning", f"{self.label}: couldn't add more songs ({mediaserver.redact(msg)})")
            self.err = msg
        finally:
            self.topping = False

    def start_topup(self, block=False):
        if self.topping or not self.is_random():
            return
        self.topping = True
        if block:
            self.topup()
        else:
            threading.Thread(target=self.topup, daemon=True).start()

    def trim(self, pos, count):
        """Keep mpv's playlist under MAX_ENTRIES by dropping the oldest songs that already played."""
        drop = min(count - self.MAX_ENTRIES, pos)
        for _ in range(max(0, drop)):
            try:
                r = mpv_ipc(self.sock(), ["playlist-remove", 0])
            except OSError:
                return
            if not r or r.get("error") != "success":
                return
        if drop > 0:
            with self.lock:                          # forget URLs mpv no longer has
                keep = set()
                n = self.mpv_prop("playlist-count") or 0
                for i in range(int(n)):
                    u = self.mpv_prop(f"playlist/{i}/filename")
                    if u:
                        keep.add(u)
                if keep:
                    self.by_url = {u: s for u, s in self.by_url.items() if u in keep}

    def tick(self):
        if not self.alive():
            return
        path = self.mpv_prop("path")
        if path and path != self.cur_url:
            self.cur_url = path
            self.reported_done = False
            s = self.by_url.get(path)
            if s:
                self.recent.append(s.id)
                self.report(s, False)
        if path and not self.reported_done:
            s = self.by_url.get(path)
            tp = self.mpv_prop("time-pos")
            if s and isinstance(tp, (int, float)) and not isinstance(tp, bool):
                need = min(max(s.duration * 0.5, 1), self.REPORT_AFTER) if s.duration else self.REPORT_AFTER
                if tp >= need:
                    self.reported_done = True
                    self.report(s, True)
        if self.is_random():
            pos, count = self.mpv_prop("playlist-pos"), self.mpv_prop("playlist-count")
            if isinstance(pos, int) and isinstance(count, int) and pos >= 0:
                if count - pos - 1 <= self.TOPUP_AT:
                    self.start_topup()
                elif count > self.MAX_ENTRIES:
                    self.trim(pos, count)

    # ---- now playing
    def now_playing(self):
        s = self.song()
        if s:
            return f"{s.artist} – {s.title}" if s.artist and s.title else (s.title or s.artist or None)
        return super().now_playing()

    def art(self):
        s = self.song()
        if not s:
            return None
        try:
            c = self.adapter().cover(s)
        except mediaserver.MediaServerError:
            return None
        return {"url": c[0], "key": c[1], "square": True} if c else None

    # ---- controls
    def next(self):
        if self.is_random():
            pos, count = self.mpv_prop("playlist-pos"), self.mpv_prop("playlist-count")
            if isinstance(pos, int) and isinstance(count, int) and pos >= count - 1:
                self.start_topup(block=True)         # never skip into silence
        return super().next()

    def prev(self):
        """Like any music app: past the first 3 s, back to the start of the song; otherwise the song before
        (a looping playlist wraps to its last song; a random mix stops at the first song it played)."""
        if not self.alive():
            raise RuntimeError("the player isn't running")
        tp = self.mpv_prop("time-pos")
        pos, count = self.mpv_prop("playlist-pos"), self.mpv_prop("playlist-count")
        restart = isinstance(tp, (int, float)) and not isinstance(tp, bool) and tp > self.PREV_RESTART
        if not restart and isinstance(pos, int) and isinstance(count, int) and count > 0:
            if pos > 0:
                target = pos - 1
            elif not self.is_random() and count > 1:
                target = count - 1
            else:
                target = None
            if target is not None:
                try:
                    r = mpv_ipc(self.sock(), ["playlist-play-index", target])
                except OSError as e:
                    raise RuntimeError(f"player not responding ({e})")
                if r and r.get("error") == "success":
                    return "previous song"
        try:
            r = mpv_ipc(self.sock(), ["seek", 0, "absolute"])
        except OSError as e:
            raise RuntimeError(f"player not responding ({e})")
        if not r or r.get("error") != "success":
            raise RuntimeError("player refused to go back")
        self.cur_url = None                          # the restarted song counts as a new play
        return "back to the start of the song"

    # ---- play reporting
    def ensure_reporter(self):
        if self._reporter is None or not self._reporter.is_alive():
            self._reporter = threading.Thread(target=self._report_loop, daemon=True)
            self._reporter.start()

    def report(self, song, finished):
        if not self.cfg.get("report_plays", True):
            return
        self.ensure_reporter()
        try:
            self.reportq.put_nowait((self.adapter(), song, finished))
        except (queue.Full, mediaserver.MediaServerError):
            pass

    def _report_loop(self):
        while True:
            ad, song, finished = self.reportq.get()
            try:
                ad.report(song, finished)
            except Exception as e:
                if time.time() - self._report_err_at > 600:
                    self._report_err_at = time.time()
                    log.info(f"{self.label}: play report failed: {mediaserver.redact(e)}")

    # ---- health
    def precheck(self):
        ok, msg = self.eligible()
        if not ok:
            return ok, msg
        pl = self.active_playlist()
        ad = self.adapter()
        try:
            info = ad.ping()
            n = len(ad.songs(pl["ref"], self.cfg.get("library", ""), limit=1 if mediaserver.is_random(pl["ref"]) else None))
        except mediaserver.MediaServerError as e:
            self.err = e.message
            return False, e.message
        finally:
            self.keep_auth(ad)
        if not n:
            return False, f"'{pl['name']}' has no songs"
        self.err = ""
        what = "songs available" if mediaserver.is_random(pl["ref"]) else f"{n} song{'s' if n != 1 else ''}"
        return True, f"{info.name} answered · '{pl['name']}': {what}"

    def log_tail(self):
        return mediaserver.redact(super().log_tail())


class LocalSource(MpvSource):
    """Offline fallback. Always shuffled: several independent shuffles back to back, so it doesn't
    replay the same order every loop and never plays the same track twice in a row."""
    key = "local"
    ALWAYS_SHUFFLE = True
    needs_internet = False

    def track_pos(self):
        return self.mpv_prop("playlist-pos")

    def playable(self):
        return self.precheck()[0]

    def art(self):
        path = self.mpv_prop("path")
        if not path or "://" in path:
            return None
        data = local_art(path)
        return {"bytes": data, "key": path} if data else None

    def arrange(self, items):
        if len(items) < 2:
            return items
        passes = max(1, min(25, 5000 // len(items)))
        out = []
        for _ in range(passes):
            batch = items[:]
            random.shuffle(batch)
            if out and batch[0] == out[-1]:
                batch[0], batch[-1] = batch[-1], batch[0]
            out += batch
        return out

    def add_tracks(self, paths):
        """Uploaded while the offline library is playing: slot each new song in somewhere in the next
        ~50 tracks of the running shuffle so it gets heard soon, without interrupting playback."""
        if not self.alive():
            return 0
        added = 0
        try:
            count = (mpv_ipc(self.sock(), ["get_property", "playlist-count"]) or {}).get("data") or 0
            pos = (mpv_ipc(self.sock(), ["get_property", "playlist-pos"]) or {}).get("data")
            pos = 0 if pos is None or pos < 0 else pos
            for p in paths:
                r = mpv_ipc(self.sock(), ["loadfile", p, "append"])
                if not r or r.get("error") != "success":
                    continue
                if count > pos + 1:
                    mpv_ipc(self.sock(), ["playlist-move", count, random.randint(pos + 1, min(count, pos + 50))])
                count += 1
                added += 1
        except OSError:
            pass
        return added

    def build_playlist(self, ref):
        ref = os.path.expanduser(ref)
        if os.path.isfile(ref) and ref.lower().endswith((".m3u", ".m3u8")):
            base = os.path.dirname(ref)
            out = []
            with open(ref, errors="replace") as f:
                for line in f:
                    line = line.strip()
                    if not line or line.startswith("#"):
                        continue
                    out.append(line if "://" in line or line.startswith("/") else os.path.join(base, line))
            return out
        if os.path.isdir(ref):
            out = []
            for root, _dirs, files in os.walk(ref, followlinks=True):
                for fn in files:
                    if os.path.splitext(fn)[1].lower() in AUDIO_EXT:
                        out.append(os.path.join(root, fn))
            return sorted(out)
        raise RuntimeError(f"path not found: {ref}")

    def precheck(self):
        ok, msg = self.eligible()
        if not ok:
            return ok, msg
        try:
            n = len(self.build_playlist(self.active_playlist()["ref"]))
            return (True, f"{n} tracks") if n else (False, "no audio files found")
        except Exception as e:
            return False, str(e)


def spotify_uri(ref):
    ref = ref.strip()
    m = re.match(r"https?://open\.spotify\.com/(?:intl-\w+/)?(playlist|album|artist|track|show)/([A-Za-z0-9]+)", ref)
    if m:
        return f"spotify:{m.group(1)}:{m.group(2)}"
    return ref


def http_error(r):
    try:
        j = r.json()
        return j.get("error") or j.get("message") or r.text[:200]
    except ValueError:
        return r.text[:200] or f"HTTP {r.status_code}"


class RadioSource(MpvSource):
    """Internet radio: plain stream URLs, no accounts. Falls through to the next station if one is down."""
    key = "radio"
    NO_SHUFFLE = True

    def __init__(self, engine):
        super().__init__(engine)
        self.station = None

    def song_remaining(self):
        return None

    def track_marker(self):
        return self.mpv_prop("media-title") or None

    def art(self):
        logo = (self.station or {}).get("favicon") or None
        song = parse_radio_title(self.mpv_prop("media-title") or "")
        if song and self.engine.config.data.get("radio_art_lookup", True):
            return {"lookup": song, "fallback_url": logo}
        return {"url": logo} if logo else None

    @staticmethod
    def probe(url, timeout=8):
        """True if the URL answers 200 and actually sends audio bytes."""
        try:
            with requests.get(url, stream=True, timeout=timeout,
                              headers={"User-Agent": "CanopyAudio/2.0", "Icy-MetaData": "0"}) as r:
                if r.status_code != 200:
                    return False, f"HTTP {r.status_code}"
                got = 0
                for chunk in r.iter_content(4096):
                    got += len(chunk)
                    if got >= 8192:
                        return True, r.headers.get("content-type", "ok")
                return False, "stream ended immediately"
        except requests.RequestException as e:
            return False, type(e).__name__

    def candidates(self):
        pls = self.cfg.get("playlists", [])
        if not pls:
            return []
        a = self.cfg.get("active", 0)
        a = a if 0 <= a < len(pls) else 0
        return pls[a:] + pls[:a]

    def start(self, volume=100, paused=False):
        tried = []
        for st in self.candidates()[:5]:
            ok, why = self.probe(st["ref"])
            if not ok:
                tried.append(f"{st['name']}: {why}")
                event("warning", f"Internet Radio: '{st['name']}' unreachable ({why}), trying next station")
                continue
            self._launch(st, volume=volume, paused=paused)
            return
        raise RuntimeError("no station reachable — " + "; ".join(tried))

    def _tuned(self, st):
        """Remember the station that is actually playing: the page, the playlist menu and a restart follow it."""
        self.station = st
        pls = self.cfg.get("playlists", [])
        if st in pls and self.cfg.get("active") != pls.index(st):
            with self.engine.config.lock:
                self.cfg["active"] = pls.index(st)
                self.engine.config.save()

    def _launch(self, st, volume=100, paused=False):
        os.makedirs(RUN, exist_ok=True)
        try:
            os.unlink(self.sock())
        except FileNotFoundError:
            pass
        m3u = os.path.join(RUN, "radio.m3u")
        with open(m3u, "w") as f:
            f.write("#EXTM3U\n" + st["ref"] + "\n")
        args = [self.mpv(), "--no-video", "--no-terminal", "--idle=no", "--loop-playlist=inf",
                *MPV_AUDIO_ARGS, f"--volume={volume}", "--msg-level=all=warn", "--cache=yes", "--cache-secs=15",
                "--input-ipc-server=" + self.sock(), "--playlist=" + m3u] + (["--pause"] if paused else [])
        self.proc = spawn(args, self.key)
        time.sleep(1.5)
        if not self.alive():
            raise RuntimeError("mpv exited immediately: " + self.last_error())
        self._tuned(st)
        event("info", f"Internet Radio: tuned to '{st['name']}'")

    def now_playing(self):
        title = super().now_playing()
        name = self.station["name"] if self.station else ""
        if title and self.station and title not in (self.station["ref"], os.path.basename(self.station["ref"])):
            return f"{name} · {title}"
        return name or title

    def next(self):
        """Skip on radio = next station in the list."""
        return self.step(1)

    def prev(self):
        return self.step(-1)

    def step(self, direction):
        pls = self.cfg.get("playlists", [])
        if not pls or not self.station:
            return
        try:
            i = pls.index(self.station)
        except ValueError:
            i = self.cfg.get("active", 0)
        order = [pls[(i + direction * k) % len(pls)] for k in range(1, len(pls))]
        for st in order[:5]:
            ok, why = self.probe(st["ref"])
            if ok:
                vol = self.mpv_prop("volume")       # mid-fade or mid-break: the new station starts as loud
                vol = 100 if isinstance(vol, bool) or not isinstance(vol, (int, float)) else int(round(vol))
                kill(self.proc)
                self._launch(st, volume=vol)
                return f"{'next' if direction > 0 else 'previous'} station: {st['name']}"
            event("warning", f"Internet Radio: '{st['name']}' unreachable ({why})")
        raise RuntimeError(f"none of the {'next' if direction > 0 else 'previous'} 5 stations answered, so it stayed on this one")

    def resume(self, paused_for=0):
        if paused_for > 20 and self.station:          # live stream: rejoin "now" instead of old buffered audio
            try:
                mpv_ipc(self.sock(), ["loadfile", self.station["ref"], "replace"])
            except OSError:
                pass
        self.set_pause(False)

    def precheck(self):
        ok, msg = self.eligible()
        if not ok:
            return ok, msg
        for st in self.candidates()[:3]:
            ok, why = self.probe(st["ref"])
            if ok:
                return True, f"'{st['name']}' is streaming"
        return False, "none of the first 3 stations answered"

    def test_all(self):
        out = []
        for st in self.cfg.get("playlists", []):
            ok, why = self.probe(st["ref"])
            out.append({"name": st["name"], "ref": st["ref"], "ok": ok, "detail": why})
        return out


def pandora_station_ref(ref):
    """Accept a station token/ID or a pandora.com station link; return the token."""
    ref = ref.strip()
    m = re.search(r"pandora\.com/station/(?:play/)?(\d+)", ref)
    return m.group(1) if m else ref


def pandora_err(e):
    """Readable text for pydora exceptions (they carry a short message + Pandora's own detail)."""
    msg = getattr(e, "message", "") or str(e) or type(e).__name__
    ext = getattr(e, "extended_message", "")
    txt = f"{msg}: {ext}" if ext and ext != msg else msg
    if "country" in txt.lower() or "LISTENER_NOT_AUTHORIZED" in txt:
        txt += " (Pandora only works from US internet connections)"
    return txt[:300]


class PandoraSource(MpvSource):
    """Pandora via pydora (unofficial Pandora JSON API, same one pianobar uses). Logs in with the
    account email/password, pulls a few tracks at a time from the selected station and feeds them to
    mpv. Track links expire after a while, so only the next track or two is ever queued."""
    key = "pandora"
    NO_SHUFFLE = True
    QUALITY = {"high": "highQuality", "medium": "mediumQuality", "low": "lowQuality"}

    def __init__(self, engine):
        super().__init__(engine)
        self.lock = threading.RLock()
        self.client = None
        self.client_ident = None
        self.titles = {}
        self.arts = {}
        self.station_name = ""
        self.feeder = None
        self.stop_evt = threading.Event()
        self.kick = threading.Event()
        self.last_fetch = 0.0
        self.err = ""
        self.dead = False

    # ---- account
    @staticmethod
    def lib_ok():
        try:
            import pandora.clientbuilder  # noqa: F401
            return True
        except ImportError:
            return False

    def account(self):
        c = self.cfg
        return c.get("email", ""), c.get("password", "")

    def configured(self):
        ok, msg = super().configured()
        if not ok:
            return ok, msg
        if not self.lib_ok():
            return False, "pydora not installed (re-run the installer)"
        email, pw = self.account()
        if not (email and pw):
            return False, "add your Pandora login (Accounts page)"
        return True, ""

    def _build(self, partner):
        from pandora.clientbuilder import SettingsDictBuilder
        settings = dict(partner)
        settings["AUDIO_QUALITY"] = self.QUALITY.get(self.cfg.get("quality", "high"), "highQuality")
        return SettingsDictBuilder(settings).build()

    def fetch_partner_keys(self):
        """Pandora rotated the partner keys? Pull the current Android ones from the pandora-apidoc page."""
        from pydora.configure import PandoraKeysConfigParser
        k = PandoraKeysConfigParser().load()["android"]
        return {"DECRYPTION_KEY": k["decryption_key"], "ENCRYPTION_KEY": k["encryption_key"],
                "PARTNER_USER": k["username"], "PARTNER_PASSWORD": k["password"],
                "DEVICE": k["device"], "API_HOST": k.get("api_host", "tuner.pandora.com/services/json/")}

    def get_client(self, fresh=False):
        from pandora import errors as perr
        with self.lock:
            email, pw = self.account()
            ident = (email, pw, self.cfg.get("quality", "high"))
            if self.client and not fresh and self.client_ident == ident:
                return self.client
            if not (email and pw):
                raise RuntimeError("no Pandora login saved (Accounts page)")
            partner = self.engine.config.data.get("pandora_partner") or PANDORA_PARTNER
            client = self._build(partner)
            try:
                client.login(email, pw)
            except perr.InvalidUserLogin:
                raise RuntimeError("Pandora rejected the email/password")
            except perr.InvalidPartnerLogin:
                try:
                    partner = self.fetch_partner_keys()
                    client = self._build(partner)
                    client.login(email, pw)
                except perr.InvalidUserLogin:
                    raise RuntimeError("Pandora rejected the email/password")
                except Exception as e:
                    raise RuntimeError("Pandora refused this app's partner keys and fresh keys couldn't be "
                                       f"loaded ({pandora_err(e)}) — try 'pip install -U pydora' / re-run installer")
                with self.engine.config.lock:
                    self.engine.config.data["pandora_partner"] = partner
                    self.engine.config.save()
                event("info", "Pandora: partner keys refreshed")
            except perr.PandoraException as e:
                raise RuntimeError(pandora_err(e))
            except requests.RequestException as e:
                raise RuntimeError(f"can't reach Pandora: {type(e).__name__}")
            self.client, self.client_ident = client, ident
            return client

    def forget_client(self):
        with self.lock:
            self.client = None
            self.client_ident = None

    def stations(self):
        try:
            sl = self.get_client().get_station_list()
        except RuntimeError:
            raise
        except Exception as e:
            self.forget_client()
            raise RuntimeError(pandora_err(e))
        return [{"name": s.name, "ref": s.token, "shuffle": bool(s.is_quickmix)} for s in sl]

    # ---- tracks
    def fetch_tracks(self, token):
        self.last_fetch = time.time()
        last = None
        for attempt in range(2):                 # second try with a fresh login
            try:
                pl = self.get_client(fresh=attempt > 0).get_playlist(token)
                break
            except RuntimeError as e:
                last = e
            except Exception as e:
                last = RuntimeError(pandora_err(e))
            self.forget_client()
        else:
            raise last
        out = []
        for item in pl:
            try:
                item.prepare_playback()           # for audio ads this registers the ad impression
            except Exception as e:
                log.info(f"pandora: skipping item ({pandora_err(e)})")
                continue
            url = item.audio_url
            if not url:
                continue
            if item.is_ad:
                title = "Advertisement" + (f" – {item.company_name}" if getattr(item, "company_name", None) else "")
            else:
                title = f"{item.artist_name} – {item.song_name}"
            out.append((url, title, None if item.is_ad else getattr(item, "album_art_url", None)))
        return out

    def ipc(self, *command):
        return mpv_ipc(self.sock(), list(command))

    def prop(self, name, default=None):
        try:
            r = self.ipc("get_property", name)
            if r and r.get("error") == "success":
                return r.get("data")
        except OSError:
            pass
        return default

    def enqueue(self, tracks):
        for url, title, *rest in tracks:
            self.titles[url] = title
            self.arts[url] = rest[0] if rest else None
            self.ipc("loadfile", url, "append-play")
        if len(self.titles) > 200:                 # forget titles of long-gone tracks
            for u in list(self.titles)[:-50]:
                self.titles.pop(u, None)
                self.arts.pop(u, None)

    def art(self):
        u = self.arts.get(self.mpv_prop("path") or "")
        return {"url": u} if u else None

    def start(self, volume=100, paused=False):
        pl = self.active_playlist()
        token = pandora_station_ref(pl["ref"])
        tracks = self.fetch_tracks(token)
        if not tracks:
            raise RuntimeError("Pandora returned no playable tracks for this station")
        os.makedirs(RUN, exist_ok=True)
        try:
            os.unlink(self.sock())
        except FileNotFoundError:
            pass
        args = [self.mpv(), "--no-video", "--no-terminal", "--idle=yes", *MPV_AUDIO_ARGS, f"--volume={volume}",
                "--msg-level=all=warn", "--cache=yes", "--prefetch-playlist=yes",
                "--input-ipc-server=" + self.sock()] + (["--pause"] if paused else [])
        self.proc = spawn(args, self.key)
        for _ in range(50):
            if os.path.exists(self.sock()) or not self.alive():
                break
            time.sleep(0.1)
        if not self.alive():
            raise RuntimeError("mpv exited immediately: " + self.last_error())
        self.titles = {}
        self.arts = {}
        self.err = ""
        self.dead = False
        self.station_name = pl["name"]
        self.enqueue(tracks)
        self.stop_evt = threading.Event()
        self.kick.clear()
        self.feeder = threading.Thread(target=self.feed_loop, args=(token, self.stop_evt), daemon=True)
        self.feeder.start()
        event("info", f"Pandora: playing station '{pl['name']}' as {self.account()[0]}")

    def feed_loop(self, token, stop):
        fails = 0
        while not stop.is_set():
            self.kick.wait(3)
            self.kick.clear()
            if stop.is_set() or not self.alive():
                return
            count = self.prop("playlist-count", 0) or 0
            pos = self.prop("playlist-pos", -1)
            pos = -1 if pos is None else pos
            try:
                if pos > 1:                         # drop finished tracks so the queue stays short
                    for _ in range(pos - 1):
                        self.ipc("playlist-remove", 0)
                    pos = 1
                elif pos < 0 and count:             # idle: everything played (or failed) — start over
                    self.ipc("playlist-clear")
                    count = 0
            except OSError:
                continue
            remaining = count - pos - 1 if pos >= 0 else 0
            if remaining >= 1 or time.time() - self.last_fetch < 8:
                continue
            try:
                tracks = self.fetch_tracks(token)
                if not tracks:
                    raise RuntimeError("station returned no playable tracks")
                fails = 0
                self.err = ""
                if not stop.is_set():
                    self.enqueue(tracks)
            except Exception as e:
                fails += 1
                self.err = str(e)
                event("warning", f"Pandora: couldn't get more tracks ({e})")
                if fails >= 3 and self.prop("playlist-pos", -1) in (-1, None):
                    self.dead = True              # queue ran dry: let the engine fail over now
                    return
                stop.wait(min(60, 5 * fails))

    def stop(self):
        self.stop_evt.set()
        self.kick.set()
        super().stop()
        if self.feeder and self.feeder is not threading.current_thread():
            self.feeder.join(5)
        self.feeder = None

    def alive(self):
        return not self.dead and super().alive()

    def now_playing(self):
        if not self.alive():
            return None
        path = self.prop("path")
        title = self.titles.get(path) if path else None
        if title:
            return f"{self.station_name} · {title}" if self.station_name else title
        return self.station_name or None

    def next(self):
        """Pandora skip. The unofficial API keeps no skip counter, but asking for new songs too often
        gets refused (error 1039) — then we keep playing the current song and say why."""
        count = self.prop("playlist-count", 0) or 0
        pos = self.prop("playlist-pos", -1)
        pos = -1 if pos is None else pos
        if count - pos - 1 < 1:                      # nothing queued: get more before skipping
            try:
                tracks = self.fetch_tracks(pandora_station_ref(self.active_playlist()["ref"]))
            except Exception as e:
                msg = str(e)
                if "1039" in msg or "exceed" in msg.lower():
                    raise RuntimeError("Pandora's skip limit for now — try again in a few minutes")
                raise RuntimeError(f"Pandora didn't give another song ({msg})")
            if not tracks:
                raise RuntimeError("Pandora didn't give another song")
            self.enqueue(tracks)
        try:
            self.ipc("playlist-next", "force")
        except OSError as e:
            raise RuntimeError(f"player not responding ({e})")
        self.kick.set()
        return "skipped"

    def last_error(self):
        return self.err or super().last_error()

    def precheck(self):
        ok, msg = self.eligible()
        if not ok:
            return ok, msg
        try:
            token = pandora_station_ref(self.active_playlist()["ref"])
            self.forget_client()
            found = [s for s in self.stations() if s["ref"] == token]
            if not found:
                return False, "logged in, but the selected station isn't on this account any more"
            return True, f"logged in as {self.account()[0]}; station '{found[0]['name']}' found"
        except Exception as e:
            return False, str(e)


class SpotifySource(Source):
    """Spotify via go-librespot: its own saved login + local control API. No developer app, no Web API tokens."""
    key = "spotify"

    def __init__(self, engine):
        super().__init__(engine)
        self.pair_proc = None
        self.pair_until = 0
        self.pair_info = None
        self._np = (0, None)
        self._art_url = None

    def art(self):
        return {"url": self._art_url} if self._art_url else None

    # ---- helpers
    def binary(self):
        return which("go-librespot", "/usr/local/bin/go-librespot")

    def base(self):
        return f"http://127.0.0.1:{GOLIB_PORT}"

    def api(self, method, path, timeout=8, **kw):
        return requests.request(method, self.base() + path, timeout=timeout, **kw)

    def state(self):
        try:
            with open(os.path.join(GOLIB_DIR, "state.json")) as f:
                return json.load(f)
        except (OSError, ValueError):
            return {}

    def paired(self):
        return bool((self.state().get("credentials") or {}).get("data"))

    def username(self):
        return (self.state().get("credentials") or {}).get("username", "")

    def configured(self):
        if not self.binary():
            return False, "go-librespot not installed (re-run the installer)"
        if not self.paired():
            return False, "not linked to a Spotify account yet (Accounts page)"
        return True, ""

    def write_config(self, mode=None):
        mode = mode or self.cfg.get("auth_mode", "device_auth")
        rt = os.environ.get("XDG_RUNTIME_DIR", "")
        sock = os.environ.get("PULSE_SERVER") or (f"unix:{rt}/pulse/native" if rt else "")
        name = json.dumps(self.engine.config.data["device_name"])
        lines = [
            "log_level: info",
            f"device_name: {name}",
            "device_type: speaker",
            "audio_backend: pulseaudio",
            f"audio_backend_runtime_socket: {json.dumps(sock)}",
            "bitrate: 320",
            "volume_steps: 100",
            "initial_volume: 100",
            "ignore_last_volume: true",
            "server:",
            "  enabled: true",
            "  address: 127.0.0.1",
            f"  port: {GOLIB_PORT}",
        ]
        if mode == "zeroconf":
            lines += ["zeroconf_enabled: true", "credentials:", "  type: zeroconf",
                      "  zeroconf:", "    persist_credentials: true"]
        else:
            lines += ["zeroconf_enabled: false", "credentials:", "  type: device_auth"]
        os.makedirs(GOLIB_DIR, exist_ok=True)
        with open(os.path.join(GOLIB_DIR, "config.yml"), "w") as f:
            f.write("\n".join(lines) + "\n")

    def spawn_daemon(self, logname, mode=None):
        self.write_config(mode)
        return spawn([self.binary(), "--config_dir", GOLIB_DIR], logname)

    def wait_ready(self, proc, timeout=40):
        deadline = time.time() + timeout
        while time.time() < deadline:
            if proc.poll() is not None:
                raise RuntimeError("go-librespot exited: " + self.last_error())
            try:
                r = self.api("GET", "/", timeout=3)
                if r.status_code == 200:
                    try:
                        ready = r.json().get("playback_ready", True)
                    except ValueError:
                        ready = True
                    if ready:
                        return
            except requests.RequestException:
                pass
            time.sleep(1)
        raise RuntimeError("go-librespot did not become ready (login failed? check Logs page)")

    # ---- playback
    def set_volume(self, pct):
        try:
            self.api("POST", "/player/volume", json={"volume": pct}, timeout=3)
        except requests.RequestException:
            pass

    def start(self, volume=100, paused=False):
        self.stop_pairing()
        pl = self.active_playlist()
        uri = spotify_uri(pl["ref"])
        self.proc = self.spawn_daemon(self.key)
        self.wait_ready(self.proc)
        shuffle = bool(self.cfg.get("shuffle", True))
        self.api("POST", "/player/shuffle_context", json={"shuffle_context": shuffle})
        if volume < 100:                         # starting quiet (a fade): never play loud first
            try:
                rv = self.api("POST", "/player/volume", json={"volume": volume}, timeout=3)
            except requests.RequestException as e:
                raise RuntimeError(f"couldn't set the volume ({type(e).__name__})")
            if rv.status_code >= 300:
                raise RuntimeError(f"couldn't set the volume ({rv.status_code}): {http_error(rv)}")
        r = None
        for _ in range(5):                       # session can need a moment after "ready"
            r = self.api("POST", "/player/play", json={"uri": uri}, timeout=15)
            if r.status_code < 300:
                break
            time.sleep(2)
        if r is None or r.status_code >= 300:
            raise RuntimeError(f"play failed ({r.status_code}): {http_error(r)}")
        try:
            self.api("POST", "/player/repeat_context", json={"repeat_context": True})
        except requests.RequestException:
            pass
        if volume >= 100:
            self.set_volume(volume)
        if paused:
            try:
                self.api("POST", "/player/pause", json={}, timeout=3)
            except requests.RequestException:
                pass
        event("info", f"Spotify: playing '{pl['name']}' as {self.username() or '?'}")

    def _status(self):
        """go-librespot GET /status as a dict, or None when stopped, unavailable or unreadable."""
        if not self.alive():
            return None
        try:
            r = self.api("GET", "/status", timeout=3)
            if r.status_code != 200:
                return None
            st = r.json()
        except (requests.RequestException, ValueError):
            return None
        if not isinstance(st, dict) or st.get("stopped"):
            return None
        return st

    def song_remaining(self):
        # track.duration and track.position are milliseconds in go-librespot's /status
        tr = (self._status() or {}).get("track")
        if not isinstance(tr, dict):
            return None
        try:
            dur, pos = float(tr["duration"]), float(tr["position"])
        except (KeyError, TypeError, ValueError):
            return None
        if dur <= 0:
            return None
        return max(0.0, (dur - pos) / 1000.0)

    def track_marker(self):
        tr = (self._status() or {}).get("track")
        return (tr.get("uri") or None) if isinstance(tr, dict) else None

    def now_playing(self):
        if not self.alive():
            return None
        t, val = self._np
        if time.time() - t < 5:
            return val
        val = None
        try:
            r = self.api("GET", "/status", timeout=3)
            if r.status_code == 200:
                tr = r.json().get("track") or {}
                self._art_url = tr.get("album_cover_url") or None
                artists = ", ".join(tr.get("artist_names") or [])
                if tr.get("name"):
                    val = f"{artists} – {tr['name']}" if artists else tr["name"]
        except (requests.RequestException, ValueError):
            pass
        self._np = (time.time(), val)
        return val

    def next(self):
        try:
            r = self.api("POST", "/player/next", json={})
        except requests.RequestException as e:
            raise RuntimeError(f"Spotify player not responding ({type(e).__name__})")
        if r.status_code >= 300:
            raise RuntimeError(f"Spotify refused to skip: {http_error(r)}")
        self._np = (0, None)
        return "skipped"

    def _player(self, path):
        try:
            r = self.api("POST", path, json={})
        except requests.RequestException as e:
            raise RuntimeError(f"Spotify player not responding ({type(e).__name__})")
        if r.status_code >= 300:
            raise RuntimeError(f"Spotify: {http_error(r)}")

    def pause(self):
        self._player("/player/pause")

    def resume(self, paused_for=0):
        self._player("/player/resume")

    def precheck(self):
        ok, msg = self.eligible()
        if not ok:
            return ok, msg
        try:
            with requests.get(SPOTIFY_PROBE_URL, timeout=8, stream=True):
                pass
        except requests.RequestException as e:
            return False, f"can't reach Spotify: {type(e).__name__}"
        return True, f"linked as {self.username() or '?'}"

    # ---- library (playlist import, no Web API needed)
    def my_playlists(self):
        temp = None
        try:
            if not self.alive():
                if not self.paired():
                    raise RuntimeError("link Spotify on the Accounts page first")
                if self.pairing():
                    raise RuntimeError("finish pairing first")
                temp = self.spawn_daemon("spotify-list")
                self.wait_ready(temp)
            r = self.api("GET", "/library/playlists?limit=500", timeout=30)
            if r.status_code == 404:
                raise RuntimeError("this go-librespot version can't list playlists — paste links instead "
                                   "(or update go-librespot)")
            if r.status_code != 200:
                raise RuntimeError(f"playlist listing failed ({r.status_code}): {http_error(r)}")
            return [{"name": p.get("name", "?"), "ref": p.get("uri", ""),
                     "owner": p.get("owner_username", "")} for p in r.json().get("items", [])]
        finally:
            if temp:
                kill(temp)

    # ---- pairing: device code at spotify.com/pair (falls back to Spotify Connect discovery on old builds)
    def start_pairing(self, minutes=10):
        if not self.binary():
            raise RuntimeError("go-librespot not installed")
        if self.alive():
            raise RuntimeError("stop playback from Spotify first (or wait until another source is playing)")
        self.stop_pairing()
        mode = self.cfg.get("auth_mode", "device_auth")
        self.pair_proc = self.spawn_daemon("spotify-pairing", mode)
        self.pair_until = time.time() + minutes * 60
        self.pair_info = {"mode": mode}
        event("info", f"Spotify: pairing started ({'code at spotify.com/pair' if mode == 'device_auth' else 'Spotify Connect discovery'})")
        return "Pairing started."

    def stop_pairing(self):
        if self.pair_proc:
            kill(self.pair_proc)
        self.pair_proc = None
        self.pair_info = None

    def pairing(self):
        return self.pair_proc is not None and self.pair_proc.poll() is None

    def forget_pairing(self):
        self.stop_pairing()
        try:
            os.unlink(os.path.join(GOLIB_DIR, "state.json"))
        except FileNotFoundError:
            pass

    def tick(self):
        if not self.pair_proc:
            return
        if self.paired():
            time.sleep(1)
            self.stop_pairing()
            event("info", f"Spotify: linked as {self.username()} — login saved on this box")
            return
        if self.pair_proc.poll() is not None:
            logtxt = tail(os.path.join(LOGDIR, "spotify-pairing.log"), 60).lower()
            if self.pair_info and self.pair_info.get("mode") == "device_auth" and "device_auth" in logtxt:
                with self.engine.config.lock:          # older go-librespot without device_auth
                    self.cfg["auth_mode"] = "zeroconf"
                    self.engine.config.save()
                event("warning", "Spotify: this go-librespot build has no pairing-code login; "
                                 "switching to Spotify Connect discovery")
                self.pair_proc = None
                self.start_pairing(max(1, int((self.pair_until - time.time()) / 60)))
                return
            self.pair_proc = None
            self.pair_info = None
            event("error", "Spotify: pairing process exited — see Logs page")
            return
        if time.time() > self.pair_until:
            self.stop_pairing()
            event("warning", "Spotify: pairing window closed without linking")
            return
        if self.pair_info and self.pair_info.get("mode") == "device_auth":
            try:
                r = self.api("GET", "/auth/code", timeout=2)
                if r.status_code == 200:
                    j = r.json()
                    self.pair_info.update(code=j.get("code"), url=j.get("url"), expires_at=j.get("expires_at"))
            except (requests.RequestException, ValueError):
                pass


# --------------------------------------------------------------------------- cast override
@dataclass
class CastState:
    active: bool = False
    kind: str = None                 # "airplay" | "bluetooth"
    device: str = ""
    since: float = 0.0
    track: dict = None
    art: str = None
    ended_at: float = None           # set when the cast stopped; resume after the grace period


# --------------------------------------------------------------------------- fades
def fade_level(v0, v1, frac):
    """mpv volume % between v0 and v1 at frac (0..1). Equal-power in amplitude: a fade-out follows
    cos(frac*pi/2), a fade-in sin(frac*pi/2), so a crossfade never dips below -3 dB. mpv's volume is
    already cubic (amplitude = (pct/100)^3), so the curve works in amplitude and converts back."""
    frac = min(1.0, max(0.0, frac))
    if frac <= 0 or v0 == v1:
        return v0
    if frac >= 1:
        return v1
    a0, a1 = (v0 / 100) ** 3, (v1 / 100) ** 3
    if v1 > v0:
        g = a0 + (a1 - a0) * math.sin(frac * math.pi / 2)
    else:
        g = a1 + (a0 - a1) * math.cos(frac * math.pi / 2)
    return round(100 * g ** (1 / 3))


@dataclass
class Fade:
    parts: list                      # [(source key, from %, to %)]
    start: float
    seconds: float


# --------------------------------------------------------------------------- outage layer
OUTAGE_SILENCE_SECONDS = 2           # monitor silence while riding the buffer -> fade now


@dataclass
class OutageState:
    phase: str = "none"              # none | riding | fading | on_local | waiting | returning | fade_back
    since: float = 0.0               # when the current outage was first acted on
    stream: str | None = None        # the internet source being ridden / faded out
    to_local: bool = False           # the fade ends on local (else: silence, then waiting)
    ret_key: str | None = None       # return path (Task 5)
    ret_ready_at: float | None = None
    ret_pos: int | None = None
    ret_wait_paused: float = 0.0     # time paused (or cast over) while returning: not part of the max wait
    no_buffer: bool = False          # treat the stream as having nothing buffered


# --------------------------------------------------------------------------- ads layer
AD_SONG_END_SECONDS = 1.5            # "end of song": this little left (or a track change) starts the break
AD_QUIET_SECONDS = 5                 # silence-failover stays off this long after a break's fade-up
AD_MAX_TICK_COUNT = 2                # interval timer: at most this much music counted per tick
AD_OVERRUN_SECONDS = 10              # watchdog: an ad still playing this long after its duration has failed
AD_MAX_SECONDS = 600                 # watchdog when mpv never reports the duration


@dataclass
class AdState:
    phase: str = "idle"              # idle | fading_down | gap_in | playing_ad | gap_out | fading_up | restore
    music_seconds: float = 0.0       # music played to the speakers since the last break
    last_tick: float | None = None
    due_since: float | None = None   # first tick the break was due (end-of-song cap counts from here)
    marker: str | None = None        # source's track_marker() when the break became due
    due_src: str | None = None       # the source that marker belongs to (a switch re-arms)
    src: str | None = None           # the music source the break faded down
    src_paused: bool = False         # the break paused it (else it kept running at volume 0, like radio)
    src_started: float = 0.0         # engine.started_at for src: a restart (at volume 100) ends the break
    ad: str | None = None            # file name of the ad being played
    t: float = 0.0                   # when the current phase began
    quiet_until: float = 0.0         # silence-failover off until then
    last_ad: str | None = None       # the last ad that played through (in-order picks the next one)
    level: int = 0                   # restore: the volume an aborted break left the source at
    ad_limit: float | None = None    # playing_ad: the ad's duration + AD_OVERRUN_SECONDS, once mpv knows it
    src_dead: bool = False           # playing_ad: the music source died; failover runs after the ad


BREAK_PHASES = {"fading_down", "gap_in", "playing_ad", "gap_out", "fading_up"}


# --------------------------------------------------------------------------- ads library
def ads_files(ads_dir=ADS_DIR):
    """Audio file names in the (flat) ads folder, sorted case-insensitively; [] if it is missing."""
    try:
        names = os.listdir(ads_dir)
    except OSError:
        return []
    ok = [n for n in names if os.path.splitext(n)[1].lower() in ADS_EXT and os.path.isfile(os.path.join(ads_dir, n))]
    return sorted(ok, key=lambda n: (n.lower(), n))


def _int_or(v, default, lo=None, hi=None):
    if isinstance(v, bool) or not isinstance(v, (int, float)) or v != v or v in (float("inf"), float("-inf")):
        return default
    v = int(v)
    if lo is not None:
        v = max(lo, v)
    if hi is not None:
        v = min(hi, v)
    return v


def reconcile_ads(items, files):
    """A new ads_items dict matching the files on disk: stale entries dropped, new files added enabled at the
    end, positions renumbered 0..n-1 in their existing order, values clamped/coerced to valid types."""
    items = items if isinstance(items, dict) else {}
    keep = [n for n in files if n in items]
    keep.sort(key=lambda n: _int_or(items[n].get("pos") if isinstance(items[n], dict) else None, len(files)))
    out = {}
    for i, n in enumerate(keep + sorted(n for n in files if n not in items)):
        it = items.get(n)
        it = it if isinstance(it, dict) else {}
        lp = it.get("last_played")
        out[n] = {"enabled": it["enabled"] if isinstance(it.get("enabled"), bool) else True,
                  "pos": i,
                  "trim_db": _int_or(it.get("trim_db"), 0, -6, 6),
                  "plays": _int_or(it.get("plays"), 0, 0),
                  "last_played": float(lp) if isinstance(lp, (int, float)) and not isinstance(lp, bool) else None,
                  "fails": _int_or(it.get("fails"), 0, 0)}
    return out


class AdPicker:
    """Chooses the next ad: in library order, or shuffled so every ad plays once per round."""

    def __init__(self, rng=None):
        self.rng = rng or random.Random()
        self.bag = []
        self.round_played = set()

    def _shuffled(self, names):
        names = sorted(names)
        self.rng.shuffle(names)
        return names

    def next(self, items, order, last):
        enabled = {n for n, it in items.items() if it["enabled"]}
        if not enabled:
            return None
        if order == "shuffle":
            return self._next_shuffle(enabled, last)
        names = sorted(enabled, key=lambda n: items[n]["pos"])
        after = items[last]["pos"] if last in items else None
        if after is not None:
            for n in names:
                if items[n]["pos"] > after:
                    return n
        return names[0]

    def _next_shuffle(self, enabled, last):
        self.bag = [n for n in self.bag if n in enabled]
        self.bag += self._shuffled(n for n in enabled if n not in self.bag and n not in self.round_played)
        if not self.bag:                                  # round over: refill
            self.round_played = set()
            self.bag = self._shuffled(enabled)
            if len(self.bag) > 1 and self.bag[0] == last:
                j = self.rng.randrange(1, len(self.bag))
                self.bag[0], self.bag[j] = self.bag[j], self.bag[0]
        pick = self.bag.pop(0)
        self.round_played.add(pick)
        return pick


# --------------------------------------------------------------------------- engine
class NetWatch:
    """Internet reachability: a round succeeds if any target accepts a TCP connection."""

    CONNECT_TIMEOUT = 3.0
    WAIT_BOUND = CONNECT_TIMEOUT + 1   # hard cap on one round (covers slow DNS)

    def __init__(self, cfg_fn, connect=None, clock=time.time, extra_targets_fn=None):
        self.cfg_fn = cfg_fn
        self.connect = connect or self._tcp_connect
        self.extra_targets_fn = extra_targets_fn or (lambda: [])   # [(host, port)]: the streams' own hosts
        self.clock = clock
        self.online = True
        self.up_since = None
        self.last_check = 0.0
        self._fails = 0
        self._checked = False

    @staticmethod
    def _tcp_connect(host, port, timeout):
        try:
            socket.create_connection((host, port), timeout).close()
            return True
        except OSError:
            return False

    def _targets(self):
        out = []
        for t in self.cfg_fn().get("outage_targets") or []:
            host, _, port = str(t).rpartition(":")
            try:
                out.append((host, int(port)))
            except ValueError:
                continue
        try:
            out += [(str(h), int(p)) for h, p in self.extra_targets_fn()]
        except Exception as e:
            log.warning("netwatch: stream hosts: %s", e)
        return list(dict.fromkeys(out))

    def check_once(self):
        targets = self._targets()
        ok = False
        if targets:
            # create_connection's timeout does not cover DNS resolution, so bound the whole
            # round here; a target still running when the bound expires counts as failed.
            ex = ThreadPoolExecutor(max_workers=len(targets))
            try:
                futs = [ex.submit(self.connect, h, p, self.CONNECT_TIMEOUT) for h, p in targets]
                done, _ = futures_wait(futs, timeout=self.WAIT_BOUND)
                for f in done:
                    try:
                        ok = bool(f.result()) or ok
                    except Exception:
                        pass
            finally:
                ex.shutdown(wait=False)
        now = self.clock()
        self.last_check = now
        if ok:
            self._fails = 0
            self.online = True
            if self.up_since is None:
                self.up_since = now
        else:
            self._fails += 1
            self.up_since = None
            if not self._checked or self._fails >= int(self.cfg_fn().get("outage_fail_count", 2)):
                self.online = False
        self._checked = True
        return ok

    def _loop(self):
        while True:
            time.sleep(max(1, float(self.cfg_fn().get("outage_check_seconds", 5))))
            try:
                self.check_once()
            except Exception as e:
                log.warning("netwatch: %s", e)

    def start(self):
        self.check_once()
        threading.Thread(target=self._loop, daemon=True, name="netwatch").start()

    def state(self):
        return {"online": self.online, "up_since": self.up_since, "last_check": self.last_check}


def ads_lufs(v):
    """ads_loudness_lufs from the config file: a number clamped to -40..-5, else -16."""
    if isinstance(v, bool) or not isinstance(v, (int, float)) or v != v:
        return -16
    return min(-5, max(-40, v))


class AdPlayer:
    """Plays one ad file in its own mpv process, loudness-normalised, so the music source is left alone."""

    def __init__(self, cfg_fn, ads_dir=ADS_DIR):
        self.cfg_fn = cfg_fn
        self.ads_dir = ads_dir
        self.proc = None

    def sock(self):
        return os.path.join(RUN, "ads.sock")

    def play(self, name, trim_db):
        self.stop()
        self.proc = None
        path = os.path.join(self.ads_dir, name)
        if os.path.basename(name) != name or not os.path.isfile(path):
            raise RuntimeError(f"ad file missing: {name}")
        mpv = which("mpv")
        if not mpv:
            raise RuntimeError("mpv not found")
        lufs = ads_lufs(self.cfg_fn().get("ads_loudness_lufs"))
        af = f"--af=lavfi=[loudnorm=I={lufs}:TP=-1.5:LRA=11,volume={trim_db}dB]"
        try:
            os.unlink(self.sock())
        except OSError:
            pass
        args = [mpv, "--no-video", "--no-terminal", "--idle=no", "--keep-open=no", *MPV_AUDIO_ARGS,
                "--volume=100", "--msg-level=all=warn", "--input-ipc-server=" + self.sock(), af, path]
        try:
            self.proc = spawn(args, "ads")
        except OSError as e:
            raise RuntimeError(f"could not start mpv: {e}")

    def stop(self):
        if self.proc is not None:
            kill(self.proc)

    def alive(self):
        return self.proc is not None and self.proc.poll() is None

    def duration(self):
        """The ad's length in seconds from mpv, or None (not playing, not known yet, no IPC)."""
        if not self.alive():
            return None
        try:
            d = (mpv_ipc(self.sock(), ["get_property", "duration"]) or {}).get("data")
        except OSError:
            return None
        return d if isinstance(d, (int, float)) and not isinstance(d, bool) and d > 0 else None

    def result(self):
        """None while running; "done" on a clean exit; "failed" otherwise (including never started)."""
        if self.proc is None:
            return "failed"
        rc = self.proc.poll()
        if rc is None:
            return None
        return "done" if rc == 0 else "failed"


class Engine:
    def __init__(self):
        os.makedirs(DATA, exist_ok=True)
        os.makedirs(RUN, exist_ok=True)
        self.config = Config(CONFIG_PATH)
        self.sources = {s.key: s for s in (SpotifySource(self), PandoraSource(self), RadioSource(self),
                                                YTMusicSource(self), MediaServerSource(self), LocalSource(self))}
        self.current = None
        self.starting = False
        self.started_at = 0.0
        self.cooldown = {}
        self.last_promote = time.time()
        self.last_reason = ""
        self.np = None
        self.np_at = 0
        self.all_down_logged = False
        self.volume_applied = False
        self.cmdq = queue.Queue()
        self.monitor = AudioMonitor(lambda: self.config.data["silence_threshold"])
        b = self.config.data["boot_behavior"]
        self.playing = True if b == "always" else (False if b == "stopped" else self.config.data["playing"])
        self.ytdlp_updating = False
        self.paused = False
        self.fade = None
        self.paused_at = 0.0
        self.audio_error = ""
        self.vol_lock = threading.Lock()
        self._sink = (0.0, None, None)              # (read at, volume %, muted)
        self.art_cache = ArtCache(os.path.join(DATA, "art"))
        self.np_art = None
        self._art_for = None                        # (source key, now-playing text) the art belongs to
        self.cast = CastState()
        self.cast_resume = None                     # {"key", "paused", "playing", "mode"}
        self.net = NetWatch(lambda: self.config.data,   # started in run(): first check is synchronous
                            extra_targets_fn=self.outage_extra_targets)
        self.outage = OutageState()
        self.ads = AdState()
        self.ad_player = AdPlayer(lambda: self.config.data)
        self.ad_picker = AdPicker()
        self.ads_reconcile()
        self.airplay = AirPlay(self, data_dir=DATA, run_dir=RUN)
        self.bt = BluetoothManager(self)            # started in run(): needs the system D-Bus
        probe = self.cast_probe()
        if probe:                                   # restarted while a phone was casting
            self.cast_started(probe[0], probe[1])

    # ---- helpers
    def order(self):
        return list(self.config.data["priority"])

    def set_playing(self, val):
        self.playing = val
        with self.config.lock:
            self.config.data["playing"] = val
            self.config.save()

    def stop_current(self):
        if self.current:
            self.sources[self.current].stop()
        self.current = None
        self.np = None
        self.paused = False

    def switch_to(self, key, reason, volume=100, paused=False):
        self.stop_current()
        src = self.sources[key]
        self.last_reason = reason
        event("info", f"switching to {src.label}: {reason}")
        try:
            self.current = key
            self.starting = True
            self.started_at = time.time()
            src.start(volume=volume, paused=paused)
            self.started_at = time.time()
            self.cooldown.pop(key, None)
            self.all_down_logged = False
            return True
        except Exception as e:
            self.fail(f"start failed: {e}")
            return False
        finally:
            self.starting = False

    def fail(self, reason):
        key = self.current
        if not key:
            return
        src = self.sources[key]
        event("error", f"{src.label} failed: {reason}")
        self.last_reason = f"{src.label} failed: {reason}"
        src.stop()
        self.cooldown[key] = time.time() + self.config.data["cooldown_seconds"]
        self.current = None
        self.np = None
        self.paused = False

    def pick(self):
        now = time.time()
        offline = self.net_down()
        for k in self.order():
            if offline and self.sources[k].needs_internet:
                continue
            ok, _ = self.sources[k].eligible()
            if ok and self.cooldown.get(k, 0) <= now:
                return k
        return None

    # ---- cast override (AirPlay / Bluetooth take over, then hand back)
    def cast_probe(self):
        """(kind, device) if a cast is already playing when the engine starts, else None."""
        for rx in (self.airplay, self.bt):
            try:
                a = rx.active() if rx else None
            except Exception:
                a = None
            if a:
                return a
        return None

    def cast_started(self, kind, device, track=None, now=None):
        now = time.time() if now is None else now
        c = self.cast
        if c.active:                                # another cast, or the same one back during grace
            c.kind, c.device, c.since, c.track, c.art, c.ended_at = kind, device or c.device, now, track, None, None
            event("info", f"casting from {device or 'a device'} ({kind})")
            return
        level = None
        if self.outage.phase in ("fading", "fade_back"):    # the cast wins: drop the fade
            level = self._outage_release(now)
            if self.current == "local":
                self.outage = OutageState(phase="on_local", since=now)
        if self.ads.phase in BREAK_PHASES:          # the cast wins: stop the ad now
            self.ads_abort(now, "cast")
            self.ads.src_paused = False             # the cast layer owns the pause from here
        r = {"key": self.current, "paused": self.paused, "playing": self.playing, "mode": None}
        if self.current and not self.paused:
            src = self.sources[self.current]
            try:
                src.pause()
                self.paused, self.paused_at = True, now
                r["mode"] = "resume"
                if level is not None and level < 100:
                    src.set_volume(100)             # paused first: no blip at full volume
            except RuntimeError:
                src.stop()
                self.current, self.np = None, None
                r["mode"] = "restart"
        elif self.current:
            r["mode"] = "resume"
        self.cast_resume = r
        self.cast = CastState(True, kind, device or "", now, track, None, None)
        event("info", f"casting from {device or 'a device'} ({kind})")

    def cast_ended(self, kind, now=None):
        if self.cast.active and self.cast.kind == kind and self.cast.ended_at is None:
            self.cast.ended_at = time.time() if now is None else now
            event("info", f"{kind} cast ended")

    def cast_tick(self, now):
        """True while a cast owns the speakers (tick() must not touch playback)."""
        c = self.cast
        if not c.active:
            return False
        if c.ended_at is None or now - c.ended_at < self.config.data["cast_grace_seconds"]:
            return True
        self.cast = CastState()
        r, self.cast_resume = self.cast_resume or {}, None
        key = r.get("key")
        if not (self.playing and r.get("playing") and key):
            return False                            # was stopped: stay stopped; nothing to bring back
        src = self.sources[key]
        if self.net_down() and src.needs_internet and not r.get("paused"):
            if self.current == key:                 # nothing to resume offline: the outage layer takes over
                self.stop_current()
            log.info(f"cast ended while the internet is down; not restarting {src.label}")
            return False
        if r.get("mode") == "resume" and self.current == key and self.paused and not r.get("paused"):
            paused_for = now - self.paused_at
            self.paused = False
            self.monitor.last_sound = time.time()
            if self.outage.phase == "returning":
                self.outage.ret_wait_paused += paused_for
            try:
                src.resume(paused_for)
                event("info", f"resuming {src.label}")
            except RuntimeError as e:
                self.switch_to(key, f"resume after cast failed ({e}), restarting")
        elif r.get("mode") == "restart" and self.current is None:
            ok, _ = src.eligible()
            if ok and self.cooldown.get(key, 0) <= now:
                self.switch_to(key, "cast ended")
            # otherwise normal pick() below takes the next available source
        return False

    def cast_status(self, now=None):
        now = time.time() if now is None else now
        c = self.cast
        grace = None
        if c.active and c.ended_at is not None:
            grace = max(0, int(self.config.data["cast_grace_seconds"] - (now - c.ended_at)))
        return {"active": c.active, "kind": c.kind, "device": c.device,
                "since": int(now - c.since) if c.active else 0, "track": c.track, "art": c.art,
                "grace_left": grace, "enabled": bool(self.config.data.get("cast_enabled"))}

    # ---- outage layer (internet down: ride the stream's buffer, then fade to offline music)
    def net_down(self):
        return bool(self.config.data["outage_enabled"]) and not self.net.online

    def net_restored(self, now):
        return (self.net.online and self.net.up_since is not None
                and now - self.net.up_since >= self.config.data["outage_stable_seconds"])

    def outage_extra_targets(self):
        """Hosts of the enabled internet sources, probed with outage_targets: a network that blocks
        outside DNS / well-known addresses still lets the streams through."""
        srcs, out = self.config.data["sources"], []
        radio = srcs.get("radio", {})
        pls = radio.get("playlists") or []
        if radio.get("enabled", True) and pls:
            i = radio.get("active", 0)
            st = pls[i] if isinstance(i, int) and 0 <= i < len(pls) else pls[0]
            try:
                u = urllib.parse.urlsplit(str(st.get("ref", "")))
                port = u.port or {"https": 443, "http": 80}.get(u.scheme)
            except ValueError:
                u, port = None, None
            if u is not None and u.hostname and port:
                out.append((u.hostname, port))
        if srcs.get("pandora", {}).get("enabled", True):
            out.append(("tuner.pandora.com", 443))
        if srcs.get("ytmusic", {}).get("enabled", True):
            out.append(("music.youtube.com", 443))
        ms = self.sources.get("mediaserver")
        msc = srcs.get("mediaserver", {})
        if ms is not None and msc.get("enabled", True) and msc.get("url") and ms.needs_internet:
            try:                                # a LAN server must never count as "the internet is up"
                u = urllib.parse.urlsplit(msc["url"])
                port = u.port or {"https": 443, "http": 80}.get(u.scheme)
            except ValueError:
                u, port = None, None
            if u is not None and u.hostname and port:
                out.append((u.hostname, port))
        return out

    def outage_busy(self):
        """An outage is being handled (or the internet is down): don't start internet sources."""
        return self.outage.phase != "none" or self.net_down()

    def outage_tick(self, now):
        """True while the outage layer owns playback (tick() must not touch it)."""
        o = self.outage
        if o.phase != "none" and not self.playing:
            self._outage_release(now)               # stopped: tick() stops the current source
            return False
        if o.phase != "none" and not self.config.data["outage_enabled"]:
            self._outage_release(now, current_volume="fade")   # admin switched it off: today's behavior
            return False
        if o.phase == "none":
            if self.fade is not None:               # left over from a release: finish bringing it up
                if self.playing:
                    self.fade_step(now)
                else:
                    self.fade = None
            if not (self.net_down() and self.playing):
                o.no_buffer = False
                return False
            if self.current is None:
                return self._outage_start_from_nothing(now)
            src = self.sources[self.current]
            if not src.needs_internet or self.paused:
                return False                        # local keeps playing; paused stays paused
            buf = src.buffer_seconds()
            event("info", f"internet down — riding buffer ({src.label}, {int(buf or 0)} s left)")
            self.outage = o = OutageState(phase="riding", since=now, stream=self.current,
                                          no_buffer=o.no_buffer)
            # fall through: a stream with nothing buffered fades on this same tick
        if o.phase == "riding":
            return self._outage_ride(now)
        if o.phase == "fading":
            if not self.fade_step(now):
                return True
            return self._outage_faded(now)
        if o.phase == "waiting":
            return self._outage_wait(now)
        if o.phase == "fade_back":
            return self._outage_fade_back(now)
        if o.phase == "returning":
            return self._outage_returning(now)
        if self.current is None:                    # on_local, but local died / was turned off
            o.phase = "waiting"
            return self._outage_wait(now)
        return self._outage_prestart(now)           # on_local: normal tick keeps local going

    def _local_ok(self, now):
        return self.cooldown.get("local", 0) <= now and self.sources["local"].playable()

    def _outage_release(self, now, current_volume=None):
        """Leave the outage layer: stop what it started (all but the current source), drop the fade.
        current_volume: None leaves the current source as it is (it is about to be stopped or paused),
        "fade" brings it back up to 100 with a fade. Returns the current source's fade level (None if
        it was not fading)."""
        o, f = self.outage, self.fade
        keys = {o.stream, o.ret_key} | ({"local"} if o.to_local else set())
        level = None
        if self.ads.phase in BREAK_PHASES:
            f = None                                # the fade is the break's: it carries on
        if f is not None:
            frac = 1.0 if f.seconds <= 0 else (now - f.start) / f.seconds
            for k, v0, v1 in f.parts:
                keys.add(k)
                if k == self.current:
                    level = fade_level(v0, v1, frac)
            self.fade = None
        for k in keys - {None, self.current}:
            self.sources[k].stop()
        self.outage = OutageState()
        if level is not None and level < 100 and current_volume == "fade":
            self.start_fade([(self.current, level, 100)], self.config.data["outage_fade_seconds"], now)
        return level

    def _outage_pause(self, now):
        """Pause pressed mid-fade: pause wins. The incoming source ends up paused at full volume."""
        o, f = self.outage, self.fade
        incoming = [k for k, _, v1 in f.parts if v1 > 0]
        k = incoming[0] if incoming else self.current   # fading to silence: keep the stream, paused
        src = self.sources[k]
        try:
            src.pause()
        except RuntimeError as e:
            return {"ok": False, "error": str(e)}
        self.fade = None
        for key, _, _ in f.parts:
            if key != k:
                self.sources[key].stop()
        src.set_volume(100)
        self.current, self.np = k, None
        self.paused, self.paused_at = True, now
        if k == "local":
            self.outage = OutageState(phase="on_local", since=o.since)
        else:                                       # fade_back (or a stream fading to silence)
            self.outage = OutageState()
        event("info", f"{src.label} paused")
        return {"ok": True, "msg": "paused", "state": "paused"}

    def _outage_start_from_nothing(self, now):
        """Offline and nothing playing: fade local in, or wait silently."""
        cfg = self.config.data
        if self._local_ok(now):
            event("info", "fading to offline music")
            if self.switch_to("local", "internet down", volume=0):
                self.outage = OutageState(phase="fading", since=now, to_local=True)
                self.start_fade([("local", 0, 100)], cfg["outage_fadein_seconds"], now)
                return True
        event("info", "internet down — waiting (no offline music)")
        self.outage = OutageState(phase="waiting", since=now)
        return True

    def _outage_ride(self, now):
        cfg = self.config.data
        o = self.outage
        if not self.net_down():
            self.outage = OutageState()             # a blip: the stream never stopped
            return False
        if self.current != o.stream:
            self.outage = OutageState()             # changed under us (e.g. a cast ended): re-evaluate now
            return self.outage_tick(now)
        if self.paused:
            return False
        if self.ads.phase in BREAK_PHASES or (self.ads.phase == "restore" and self.ads.src == o.stream):
            return False                            # the break owns the volume until its fade-up ends

        src = self.sources[o.stream]
        buf = src.buffer_seconds()
        silent_for = now - max(self.monitor.last_sound, o.since)
        if not (buf is None or buf <= cfg["outage_buffer_margin"] or o.no_buffer or not src.alive()
                or (self.monitor.available and silent_for > OUTAGE_SILENCE_SECONDS)):
            return False
        parts = [(o.stream, 100, 0)]
        local = self.sources["local"]
        if self._local_ok(now):
            try:
                local.start(volume=0)               # under the stream; current stays the stream
                parts.append(("local", 0, 100))
                o.to_local = True
                event("info", "fading to offline music")
            except Exception as e:
                local.stop()
                log.warning(f"offline music failed to start: {e}")
        o.phase = "fading"
        self.start_fade(parts, cfg["outage_fade_seconds"], now)
        return True

    def _outage_faded(self, now):
        o = self.outage
        if o.stream:
            self.sources[o.stream].stop()
        self.np = None
        self.paused = False
        if o.to_local:
            self.current = "local"
            self.started_at = now
            self.monitor.last_sound = now
            self.last_reason = "internet down — playing offline music"
            o.phase = "on_local"
        else:
            self.current = None
            o.phase = "waiting"
            event("info", "internet down — waiting (no offline music)")
        return True

    # ---- outage layer: coming back (internet stable again)
    def _outage_wait(self, now):
        """Nothing playing: once the internet is stable, fade the best source in from silence.
        Until then, fade offline music in if it is (again) available."""
        if not self.net_restored(now):
            if self._local_ok(now):
                return self._outage_start_from_nothing(now)
            return True
        k = self.pick()
        if k is None:
            return True
        if self.switch_to(k, "internet back", volume=0):
            self.start_fade([(k, 0, 100)], self.config.data["outage_fadein_seconds"], now)
        self.outage.phase = "fade_back"
        return True

    def _outage_prestart(self, now):
        """On local: once the internet is stable, start the best source muted and paused."""
        if not self.net_restored(now) or self.current != "local":
            return False
        k = self.pick()
        if k is None:
            return False
        order = self.order()
        if k == "local":
            ahead = order[:order.index("local")] if "local" in order else []
            if not any(self.cooldown.get(a, 0) > now for a in ahead):
                self.outage = OutageState()         # local is the best source: nothing to return to
            return False                            # else: the streams are cooling down; retry then
        src = self.sources[k]
        pos = self.sources["local"].track_pos()     # before the start: a song change during it counts
        try:
            src.start(volume=0, paused=True)
        except Exception as e:
            src.stop()
            event("error", f"{src.label} failed: start failed: {e}")
            self.cooldown[k] = now + self.config.data["cooldown_seconds"]
            return False                            # next tick pre-starts the next source
        o = self.outage
        o.phase, o.ret_key, o.ret_ready_at, o.ret_wait_paused = "returning", k, now, 0.0
        o.ret_pos = pos
        event("info", f"internet back, stable {int(now - self.net.up_since)} s — "
                      f"returning to {src.label} at end of song")
        return False

    def _outage_returning(self, now):
        """Local plays on while the pre-started source waits for the end of the song."""
        cfg = self.config.data
        o = self.outage
        src, local = self.sources[o.ret_key], self.sources["local"]
        if self.net_down():
            src.stop()
            event("info", "internet down again — staying on offline music")
            self._outage_clear_return()
            return False
        ok, why = src.eligible()
        if not ok:                                  # e.g. disabled since the pre-start
            self._outage_return_failed(now, why)
            return False
        if not src.alive():
            self._outage_return_failed(now, "player process exited")
            return False
        if self.paused:                             # paused on purpose: hand back after resume
            return False
        if self.ads.phase in BREAK_PHASES or self.ads.phase == "restore":
            return False                            # hand back once the break (and its fade-up) is over
        rem, pos = local.song_remaining(), local.track_pos()
        if o.ret_pos is None:                       # position unknown at the pre-start: learn it now
            o.ret_pos = pos
        if (not local.alive() or (rem is not None and rem <= 1.5)
                or (pos is not None and pos != o.ret_pos)):
            return self._outage_hand_back(now, crossfade=False)
        if now - o.ret_ready_at - o.ret_wait_paused >= cfg["outage_return_max_wait"]:
            return self._outage_hand_back(now, crossfade=True)
        return False

    def _outage_hand_back(self, now, crossfade):
        cfg = self.config.data
        o = self.outage
        k = o.ret_key
        try:
            self.sources[k].resume(paused_for=now - o.ret_ready_at)   # still at volume 0
        except Exception as e:
            self._outage_return_failed(now, f"resume failed: {e}")
            return False
        if crossfade:                               # a long local song: don't wait any longer
            self.start_fade([("local", 100, 0), (k, 0, 100)], cfg["outage_fade_seconds"], now)
        else:
            self.sources["local"].stop()
            self.start_fade([(k, 0, 100)], cfg["outage_return_fade_seconds"], now)
        self.current = k
        self.started_at = now
        self.monitor.last_sound = now
        self.np = None
        self.paused = False
        self.last_reason = "internet back"
        o.phase = "fade_back"
        return True

    def _outage_return_failed(self, now, reason):
        o = self.outage
        src = self.sources[o.ret_key]
        src.stop()
        event("error", f"{src.label} failed: {reason}")
        self.cooldown[o.ret_key] = now + self.config.data["cooldown_seconds"]
        self._outage_clear_return()                 # next tick pre-starts the next source

    def _outage_clear_return(self):
        o = self.outage
        o.phase, o.ret_key, o.ret_ready_at, o.ret_pos = "on_local", None, None, None
        o.ret_wait_paused = 0.0

    def _outage_fade_back(self, now):
        if self.current is None:                    # starting from waiting failed
            self.fade = None
            self.outage.phase = "waiting"
            return True
        if not self.fade_step(now):
            return True
        if self.current != "local":
            self.sources["local"].stop()
        event("info", f"back on {self.sources[self.current].label}")
        self.outage = OutageState()
        return True

    # ---- ads layer (a short ad between songs every N minutes of music)
    def ads_cfg(self):
        """The ads settings, garbage (hand-edited config) replaced by defaults so tick() never crashes."""
        cfg, d = self.config.data, DEFAULT_CONFIG

        def num(k, lo, hi):
            v = cfg.get(k)
            ok = isinstance(v, (int, float)) and not isinstance(v, bool) and lo <= v <= hi
            return v if ok else d[k]
        items = cfg.get("ads_items")
        return {"enabled": cfg.get("ads_enabled") is True,
                "interval": _int_or(cfg.get("ads_interval_minutes"), d["ads_interval_minutes"], 1, 240),
                "order": cfg.get("ads_order") if cfg.get("ads_order") in ("in_order", "shuffle") else d["ads_order"],
                "timing": cfg.get("ads_timing") if cfg.get("ads_timing") in ("song_end", "interval") else d["ads_timing"],
                "fade_down": num("ads_fade_down_seconds", 0, 60), "fade_up": num("ads_fade_up_seconds", 0, 60),
                "gap": num("ads_gap_seconds", 0, 60), "max_wait": num("ads_max_wait_seconds", 0, 3600),
                "loudness": ads_lufs(cfg.get("ads_loudness_lufs")),
                "items": items if isinstance(items, dict) else {}}

    def ads_reconcile(self):
        """ads_items matches the files in the ads folder (startup and the Rescan button)."""
        if not os.path.isdir(ADS_DIR):              # folder missing or unmounted: never wipe the library
            return
        cfg = self.config
        with cfg.lock:
            new = reconcile_ads(cfg.data.get("ads_items"), ads_files(ADS_DIR))
            if new != cfg.data.get("ads_items"):
                cfg.data["ads_items"] = new
                cfg.save()

    def ads_status(self):
        """Read from the HTTP thread: copy what the loop may change before using it."""
        c, a = self.ads_cfg(), self.ads
        phase, ad, music = a.phase, a.ad, a.music_seconds
        count = sum(1 for it in c["items"].values() if isinstance(it, dict) and it.get("enabled") is True)
        counting = (c["enabled"] and phase == "idle" and self.playing and not self.paused
                    and not self.cast.active)       # the timer only runs while music plays
        return {"enabled": c["enabled"], "phase": phase,
                "ad": os.path.splitext(ad)[0] if phase in BREAK_PHASES and ad else None,
                "next_in": max(0, int(c["interval"] * 60 - music)) if counting else None,
                "enabled_count": count}

    def ads_due(self):
        c = self.ads_cfg()
        return c["enabled"] and self.ads.music_seconds >= c["interval"] * 60

    def _ads_phase(self, phase, now):
        self.ads.phase, self.ads.t = phase, now

    def _ads_reset(self, now):
        """The break is over (or never happened): restart the interval timer."""
        a = self.ads
        a.music_seconds = 0.0
        a.due_since = a.marker = a.due_src = a.ad = None
        a.last_tick = now

    def _ads_fade_level(self, now):
        """The break source's level in the running ads fade (0 when there is none)."""
        a, f = self.ads, self.fade
        if f is None:
            return 0
        frac = 1.0 if f.seconds <= 0 else min(1.0, max(0.0, (now - f.start) / f.seconds))
        for k, v0, v1 in f.parts:
            if k == a.src:
                return fade_level(v0, v1, frac)
        return 0

    def ads_abort(self, now, why):
        """End a break early: stop the ad, drop the ads fade, leave the source as it is (paused or muted)
        for `restore` to fade up once it plays again. A stopped or vanished source goes straight to idle."""
        a = self.ads
        if a.phase not in BREAK_PHASES:
            return
        if self.ad_player.alive():
            self.ad_player.stop()                   # our own stop: never counted as a failure
        a.level = self._ads_fade_level(now) if a.phase in ("fading_down", "fading_up") else 0
        if a.phase in ("fading_down", "fading_up"):
            self.fade = None
        log.info(f"ad break ended early ({why})")
        self._ads_reset(now)
        if (a.src is None or not self.playing or self.current != a.src
                or not self.sources[a.src].alive()):
            a.src, a.src_paused = None, False
            self._ads_phase("idle", now)
        else:
            self._ads_phase("restore", now)

    @staticmethod
    def _ad_ok(it):
        """A well-formed ads_items entry (what AdPicker needs)."""
        return (isinstance(it, dict) and isinstance(it.get("pos"), (int, float))
                and not isinstance(it.get("pos"), bool))

    def _ads_split(self, items):
        """(playable items, names of enabled but malformed items)."""
        good = {n: it for n, it in items.items() if self._ad_ok(it)}
        bad = [n for n, it in items.items() if not self._ad_ok(it) and isinstance(it, dict) and it.get("enabled")]
        return good, bad

    def _ad_failed(self, name, why, now):
        """Count a failed ad (when it is still in the list); 3 in a row disable it."""
        event("warning", f"ad failed — {name} ({why})")
        with self.config.lock:
            it = self.ads_cfg()["items"].get(name) if isinstance(name, str) else None
            if not isinstance(it, dict):
                return
            it["fails"] = _int_or(it.get("fails"), 0, 0) + 1
            if it["fails"] >= 3 and it.get("enabled"):
                it["enabled"] = False
                event("warning", f"ad disabled after 3 failures — {name}")
            self.config.save()

    def ads_skip(self, now):
        """Skip pressed during a break. Returns a reply, or None for a normal song skip."""
        a = self.ads
        if a.phase == "playing_ad":
            self.ad_player.stop()
            event("info", f"ad skipped — {a.ad}")
            self._ads_phase("gap_out", now)
            return {"ok": True, "msg": "ad skipped"}
        if a.phase in ("fading_down", "gap_in"):
            self.ads_abort(now, "skip")
        return None                                 # gap_out / fading_up: the fade carries on

    def _ads_done(self, now):
        a = self.ads
        a.quiet_until = now + AD_QUIET_SECONDS
        self._ads_reset(now)
        a.src = None
        self._ads_phase("idle", now)

    def ads_tick(self, now):
        """True while an ad break owns playback (tick() must not touch it)."""
        a, c = self.ads, self.ads_cfg()
        if a.phase == "idle":
            return self._ads_idle(now)
        if a.phase == "restore":
            return self._ads_restore(now, c)
        if a.phase not in BREAK_PHASES:
            return False
        if not self.playing:                        # stopped some other way: the source is about to stop
            self.ads_abort(now, "stopped")
            return False
        if (a.phase == "playing_ad" and self.current == a.src and self.started_at == a.src_started
                and not self.sources[a.src].alive()):
            if not a.src_dead:                      # spec §6: the ad plays out, then normal failover
                a.src_dead = True
                log.info("ad break: the music source stopped; failover runs after the ad")
        elif (self.current != a.src or self.started_at != a.src_started
                or not self.sources[a.src].alive()):
            if self.ad_player.alive():
                self.ad_player.stop()
            if a.phase in ("fading_down", "fading_up"):
                self.fade = None
            log.info("ad break ended: the music source stopped or restarted")
            self._ads_reset(now)
            a.src, a.src_paused = None, False
            self._ads_phase("idle", now)
            return False                            # normal failover runs this tick
        if a.phase == "fading_down":
            if self.fade_step(now):
                src = self.sources[a.src]
                a.src_paused = False
                if a.src != "radio":                # live radio keeps running at volume 0
                    try:
                        src.pause()
                        a.src_paused = True
                    except Exception as e:          # can't pause: keep it running muted, like radio
                        log.info(f"ad break: {src.label} didn't pause ({e}); keeping it muted")
                self._ads_phase("gap_in", now)
            return True
        if a.phase == "gap_in":
            if now - a.t >= c["gap"]:
                items, bad = self._ads_split(c["items"])
                for n in bad:                       # hand-edited garbage: counted, disabled after 3
                    self._ad_failed(n, "bad ads settings", now)
                try:
                    name = self.ad_picker.next(items, c["order"], a.last_ad)
                except Exception as e:              # malformed hand-edited ads_items: skip this break
                    self._ad_failed("ads list", f"bad ads settings: {type(e).__name__} {e}", now)
                    name = None
                    self._ads_phase("gap_out", now)
                    return True
                if name is None:
                    self._ads_phase("gap_out", now)
                    return True
                try:
                    self.ad_player.play(name, _int_or(items[name].get("trim_db"), 0, -6, 6))
                except Exception as e:
                    self._ad_failed(name, str(e) or type(e).__name__, now)
                    self._ads_phase("gap_out", now)
                    return True
                a.ad, a.ad_limit, a.src_dead = name, None, False
                event("info", f"ad break — {name}")
                self._ads_phase("playing_ad", now)
            return True
        if a.phase == "playing_ad":
            res = self.ad_player.result()
            if res is None and a.ad_limit is None and now - a.t <= AD_OVERRUN_SECONDS:
                d = self.ad_player.duration()       # mpv knows it once the file is open
                if d is not None:
                    a.ad_limit = d + AD_OVERRUN_SECONDS
            why = None
            if res == "failed":
                why = "the player stopped with an error"
            elif (res is None and self.monitor.available and now - a.t > 3
                  and self.monitor.last_sound < a.t):
                why = "no sound for 3 s"
            elif res is None and now - a.t > (a.ad_limit if a.ad_limit is not None else AD_MAX_SECONDS):
                why = "timed out"
            if res is None and why is None:
                return True
            if why is not None:
                self.ad_player.stop()
                self._ad_failed(a.ad, why, now)
            else:                                   # "done"
                with self.config.lock:
                    it = self.ads_cfg()["items"].get(a.ad)   # gone if deleted mid-ad
                    if isinstance(it, dict):
                        it["plays"] = _int_or(it.get("plays"), 0, 0) + 1
                        it["last_played"] = now
                        it["fails"] = 0
                        self.config.save()
                a.last_ad = a.ad
            if a.src_dead:                          # nothing to resume: the normal failover runs this tick
                a.src_dead = False
                self._ads_done(now)
                return False
            self._ads_phase("gap_out", now)
            return True
        if a.phase == "gap_out":
            if now - a.t >= c["gap"]:
                src = self.sources[a.src]
                if self.net_down() and src.needs_internet:
                    # internet dropped mid-break: nothing to resume. Stop the (paused or muted) stream
                    # here so the outage layer never fades it from 100; it fades offline music in from
                    # silence (or waits), as if the stream had had no buffer left
                    self.outage.no_buffer = True
                    a.src_paused = False
                    self.stop_current()
                    self._ads_done(now)
                    return True
                if a.src_paused:
                    try:
                        src.resume()
                    except Exception as e:
                        self.switch_to(a.src, f"resume after ad failed ({e}), restarting", volume=0)
                        a.src_started = self.started_at     # our own restart, at volume 0
                    a.src_paused = False
                self.start_fade([(a.src, 0, 100)], c["fade_up"], now)
                self._ads_phase("fading_up", now)
            return True
        if a.phase == "fading_up":
            if self.fade_step(now):
                self._ads_done(now)
            return True
        return False

    def _ads_restore(self, now, c):
        """An aborted break left the source paused or muted: fade it up once it plays again."""
        a = self.ads
        k = a.src
        if (k is None or not self.playing or self.current != k or self.started_at != a.src_started
                or not self.sources[k].alive()):
            a.src, a.src_paused = None, False       # stopped, switched or restarted (at 100): nothing to do
            self._ads_phase("idle", now)
            return False
        if self.paused:
            return False                            # resume fades it up
        src = self.sources[k]
        if a.src_paused:                            # skipped in gap_in: the break's pause is still on
            a.src_paused = False
            try:
                src.resume()
            except Exception as e:
                self.switch_to(k, f"resume after ad failed ({e}), restarting")
                a.src = None
                self._ads_phase("idle", now)
                return False
        self.start_fade([(k, a.level, 100)], c["fade_up"], now)
        self._ads_phase("fading_up", now)
        return True

    def _ads_idle(self, now):
        a, c = self.ads, self.ads_cfg()
        last, a.last_tick = a.last_tick, now
        if not (self.playing and self.current and not self.paused):
            a.due_since = a.marker = a.due_src = None   # song-end wait starts over once music plays
            return False
        if last is not None:
            a.music_seconds += max(0.0, min(now - last, AD_MAX_TICK_COUNT))
        if not self.ads_due():
            a.due_since = a.marker = a.due_src = None   # (switched off, or a new interval): arm afresh when due
            return False
        if self.outage.phase not in ("none", "on_local"):
            return False
        good, bad = self._ads_split(c["items"])
        if not bad and not any(it.get("enabled") for it in good.values()):
            return False                            # nothing to play: no break, the timer keeps counting
        src = self.sources[self.current]
        if a.due_since is None or a.due_src != self.current:   # newly due, or another source: (re-)arm
            a.due_since, a.marker, a.due_src = now, src.track_marker(), self.current
        if c["timing"] != "interval":
            rem = src.song_remaining()
            if not ((rem is not None and rem <= AD_SONG_END_SECONDS) or src.track_marker() != a.marker
                    or now - a.due_since >= c["max_wait"]):
                return False
        if not any(it.get("enabled") for it in good.values()):
            for n in bad:                           # only malformed ads: an empty break, no fade
                self._ad_failed(n, "bad ads settings", now)
            self._ads_reset(now)
            return False
        a.src, a.src_paused, a.ad, a.src_started = self.current, False, None, self.started_at
        self.start_fade([(a.src, 100, 0)], c["fade_down"], now)
        self._ads_phase("fading_down", now)
        return True

    # ---- main loop step
    def tick(self):
        now = time.time()
        cfg = self.config.data
        for s in self.sources.values():
            s.tick()
        if not self.volume_applied:
            self.volume_applied = self.apply_audio_settings()
        for rx in (self.airplay, self.bt):
            if rx:
                try:
                    rx.tick()
                except Exception as e:
                    log.info(f"cast receiver: {e}")
        if self.cast_tick(now):
            return
        if self.outage_tick(now):
            return
        if self.ads_tick(now):
            return
        if not self.playing:
            if self.current:
                self.stop_current()
                event("info", "playback stopped")
            return
        if self.current is None:
            k = self.pick()
            if k:
                if self.all_down_logged:
                    reason = f"{SOURCE_LABELS[k]} is available again"
                else:
                    reason = self.last_reason or "starting playback"
                self.switch_to(k, reason)
            elif not self.all_down_logged:
                event("error", "no source available right now; will keep retrying")
                self.all_down_logged = True
            return
        src = self.sources[self.current]
        if not src.alive():
            self.fail(f"ran out of tracks — {src.last_error()}" if getattr(src, "dead", False)
                      else "player process exited")
            return
        if self.paused:                          # paused on purpose: silence is expected, don't fail over
            return
        grace_end = self.started_at + cfg["startup_grace"]
        if self.monitor.available and now > grace_end and now >= self.ads.quiet_until:
            silent_for = now - max(self.monitor.last_sound, grace_end)
            if silent_for > cfg["silence_timeout"]:
                self.fail(f"no audio for {int(silent_for)}s")
                return
        # periodically try to get back to a higher-priority source (not during an outage)
        if (self.outage.phase == "none" and not self.net_down()
                and now - self.last_promote > cfg["retry_minutes"] * 60):
            self.last_promote = now
            for k in self.order():
                if k == self.current:
                    break
                if self.cooldown.get(k, 0) > now:
                    continue                      # failed recently; let its cooldown run out first
                ok, msg = self.sources[k].precheck()
                if ok:
                    self.switch_to(k, f"{self.sources[k].label} is healthy again (higher priority)")
                    return
                log.info(f"promotion check {k}: {msg}")
        if now - self.np_at > 5:
            self.np_at = now
            try:
                self.np = src.now_playing()
            except Exception:
                self.np = None
            self.update_art(src, self.np)

    # ---- artwork
    def resolve_art(self, spec):
        """Turn a source's art() answer into a cached image hash (or None)."""
        if not spec:
            return None
        c = self.art_cache
        if spec.get("bytes"):
            return c.put_bytes(spec["bytes"], key=spec.get("key"))
        h = None
        if spec.get("lookup"):
            u = itunes_lookup(*spec["lookup"])
            h = c.fetch(u) if u else None
        if not h and spec.get("url"):
            h = c.fetch(spec["url"], square=spec.get("square", False), key=spec.get("key"))
        if not h and spec.get("fallback_url"):
            h = c.fetch(spec["fallback_url"])
        return h

    def update_art(self, src, np, sync=False):
        key = (getattr(src, "key", ""), np)
        if key == self._art_for:
            return
        self._art_for = key
        self.np_art = None

        def work():
            try:
                h = self.resolve_art(src.art())
            except Exception as e:
                log.info(f"artwork: {e}")
                h = None
            if self._art_for == key:
                self.np_art = h
        if sync:
            work()
        else:
            threading.Thread(target=work, daemon=True).start()

    def apply_audio_settings(self):
        """Set the output device (if one was chosen) and its volume. The two are independent: a stale device
        name (e.g. config copied from another PC) must not stop volume changes. Errors land in audio_error."""
        pactl = shutil.which("pactl")
        if not pactl:
            self.audio_error = "pactl not installed (pulseaudio-utils)"
            return False
        cfg = self.config.data
        errs = []
        vol_ok = False
        if cfg.get("sink"):
            r = subprocess.run([pactl, "set-default-sink", cfg["sink"]], timeout=5, capture_output=True, text=True)
            if r.returncode != 0:
                errs.append(f"output '{cfg['sink']}' not found — pick one on the Settings page")
        r = subprocess.run([pactl, "set-sink-volume", "@DEFAULT_SINK@", f"{int(cfg['volume'])}%"],
                           timeout=5, capture_output=True, text=True)
        if r.returncode != 0:
            errs.append("volume change failed: " + (r.stderr.strip() or "pactl error")[-200:])
        else:
            vol_ok = True
            subprocess.run([pactl, "set-sink-mute", "@DEFAULT_SINK@", "0"], timeout=5, capture_output=True)
        self._sink = (0.0, None, None)
        self.audio_error = "; ".join(errs)
        if errs and self.audio_error != getattr(self, "_logged_audio_error", None):
            log.warning("audio: " + self.audio_error)
            self._logged_audio_error = self.audio_error
        return vol_ok                     # a stale output name is reported, but isn't a volume failure

    def sink_state(self, max_age=2.0):
        """(volume %, muted) of the default output as PipeWire reports it; (None, None) if unreadable."""
        t, vol, muted = self._sink
        if time.time() - t < max_age:
            return vol, muted
        vol = muted = None
        pactl = shutil.which("pactl")
        if pactl:
            try:
                r = subprocess.run([pactl, "get-sink-volume", "@DEFAULT_SINK@"], timeout=3,
                                   capture_output=True, text=True)
                m = re.search(r"(\d+)%", r.stdout)
                vol = int(m.group(1)) if r.returncode == 0 and m else None
                r = subprocess.run([pactl, "get-sink-mute", "@DEFAULT_SINK@"], timeout=3,
                                   capture_output=True, text=True)
                muted = ("yes" in r.stdout.lower()) if r.returncode == 0 else None
            except (OSError, subprocess.SubprocessError):
                pass
        self._sink = (time.time(), vol, muted)
        return vol, muted

    def set_volume(self, value=None, delta=None):
        with self.vol_lock:
            if delta is not None:
                cur, _ = self.sink_state(max_age=0)
                base = cur if cur is not None else self.config.data["volume"]
                value = base + int(delta)
            v = max(0, min(100, int(value)))
            with self.config.lock:
                self.config.data["volume"] = v
                self.config.save()
            ok = self.apply_audio_settings()
            actual, _ = self.sink_state(max_age=0)
        out = {"ok": ok, "volume": actual if actual is not None else v}
        if self.audio_error:
            out["error" if not ok else "warning"] = self.audio_error
        return out

    # ---- commands from the loop queue (things that touch players)
    def handle(self, cmd):
        res = self._handle(cmd)
        q = cmd.get("_reply")
        if q is not None:
            q.put(res if isinstance(res, dict) else {"ok": True})

    def _pause(self):
        if not self.playing or not self.current:
            return {"ok": False, "error": "nothing is playing"}
        if self.paused:
            return {"ok": True, "msg": "already paused", "state": "paused"}
        if self.ads.phase in BREAK_PHASES:
            return self._ads_pause(time.time())
        if self.fade is not None and self.outage.phase in ("fading", "fade_back"):
            return self._outage_pause(time.time())
        src = self.sources[self.current]
        try:
            src.pause()
        except RuntimeError as e:
            return {"ok": False, "error": str(e)}
        self.paused, self.paused_at = True, time.time()
        event("info", f"{src.label} paused")
        return {"ok": True, "msg": "paused", "state": "paused"}

    def _ads_pause(self, now):
        """Pause pressed during a break: stop the ad, keep the source paused; resume fades it up."""
        a = self.ads
        src = self.sources[self.current]
        if not a.src_paused:                        # still running (muted or fading): pause it first
            try:
                src.pause()
            except RuntimeError as e:
                return {"ok": False, "error": str(e)}
        self.ads_abort(now, "pause")
        a.src_paused = False                        # the engine's own pause owns it from here
        self.paused, self.paused_at = True, now
        event("info", f"{src.label} paused")
        return {"ok": True, "msg": "paused", "state": "paused"}

    def _resume(self):
        if not self.paused or not self.current:
            return None
        src = self.sources[self.current]
        paused_for = time.time() - self.paused_at
        self.paused = False
        self.monitor.last_sound = time.time()        # restart the silence timer from now
        if self.outage.phase == "returning":
            self.outage.ret_wait_paused += paused_for   # the max wait counts playing time only
        offline = self.net_down() and src.needs_internet
        if offline:
            self.outage.no_buffer = True             # the next tick fades to offline music / waits
        try:
            src.resume(paused_for)
        except RuntimeError as e:
            if offline:                              # can't restart a stream offline: the outage layer takes over
                self.stop_current()
                return {"ok": True, "msg": "internet down — switching to offline music", "state": "playing"}
            self.switch_to(self.current, f"resume failed ({e}), restarting")
            return {"ok": True, "msg": "restarted (couldn't resume)", "state": "playing"}
        event("info", f"{src.label} resumed")
        return {"ok": True, "msg": "resumed", "state": "playing"}

    def _play(self):
        r = self._resume()
        if r:
            return r
        if self.playing and self.current:
            return {"ok": True, "msg": "already playing", "state": "playing"}
        self.set_playing(True)
        self.cooldown.clear()
        self.last_reason = "started from web UI / controls"
        event("info", "play requested")
        return {"ok": True, "msg": "starting", "state": "starting"}

    def _handle(self, cmd):
        a = cmd.get("action")
        if a == "play":
            return self._play()
        elif a == "pause":
            return self._pause()
        elif a == "resume":
            return self._resume() or self._play()
        elif a == "toggle":
            if self.playing and self.current and not self.paused:
                return self._pause()
            return self._play()
        elif a == "stop":
            self.paused = False
            self.set_playing(False)
            k = self.ads.src if self.ads.phase in BREAK_PHASES or self.ads.phase == "restore" else None
            if k:                                    # mid-break: stop the ad and the music now
                self.ads_abort(time.time(), "stop")
                self.ads.src, self.ads.src_paused = None, False
                self._ads_phase("idle", time.time())
                if self.current == k:
                    self.stop_current()
                    event("info", "playback stopped")
                self.sources[k].set_volume(100)      # its next start isn't silent
            return {"ok": True, "msg": "stopped", "state": "stopped"}
        elif a == "next":
            if not self.playing or not self.current:
                return {"ok": False, "error": "nothing is playing"}
            r = self.ads_skip(time.time())
            if r is not None:                            # skipped the ad itself
                return r
            self._resume()                               # skipping while paused also un-pauses
            src = self.sources[self.current]
            try:
                msg = src.next() or "skipped"
            except RuntimeError as e:
                return {"ok": False, "error": str(e)}
            self.np_at = 0
            return {"ok": True, "msg": msg}
        elif a == "prev":
            if not self.playing or not self.current:
                return {"ok": False, "error": "nothing is playing"}
            src = self.sources[self.current]
            if not hasattr(src, "prev"):
                return {"ok": False, "error": f"Previous isn't available for {src.label}"}
            now = time.time()
            if self.ads.phase == "playing_ad":          # like Skip: ends the ad, the station stays
                return self.ads_skip(now)
            if self.ads.phase in BREAK_PHASES:          # restore fades the new station up from the break's level
                self.ads_abort(now, "previous")
            self._resume()
            try:
                msg = src.prev() or "back a station"
            except RuntimeError as e:
                return {"ok": False, "error": str(e)}
            self.np_at = 0
            return {"ok": True, "msg": msg}
        elif a == "restart_if_current":
            if self.playing and self.current == cmd.get("source"):
                if self.sources[self.current].needs_internet and self.outage_busy():
                    return None                      # the return path restarts it once the internet is back
                self.switch_to(self.current, cmd.get("reason", "settings changed"))
        elif a == "reconcile_priority":
            if self.playing and not self.outage_busy():   # during an outage the return path applies it
                top = self.pick()
                if top and top != self.current:
                    self.switch_to(top, "priority changed from web UI")
        elif a == "local_added":
            n = self.sources["local"].add_tracks(cmd.get("paths", []))
            event("info", f"Offline music: {len(cmd.get('paths', []))} song(s) uploaded"
                          + (f", {n} added to the current shuffle" if n else ""))
        elif a == "cast_event":
            if cmd.get("state") == "start":
                self.cast_started(cmd.get("kind", "airplay"), cmd.get("device", ""), cmd.get("track"))
            else:
                self.cast_ended(cmd.get("kind", "airplay"))
        elif a == "cast_meta":
            c = self.cast
            if c.active and c.kind == cmd.get("kind"):
                if cmd.get("device"):
                    c.device = str(cmd["device"])[:80]
                if cmd.get("track"):
                    c.track = cmd["track"]
                if cmd.get("art_bytes"):
                    c.art = self.art_cache.put_bytes(cmd["art_bytes"])
        elif a == "stop_source":
            if self.current == cmd.get("source"):
                self.stop_current()
                self.last_reason = f"{SOURCE_LABELS[cmd['source']]} turned off or unlinked from web UI"
        elif a == "ads_settings":
            cfg = self.config
            s = cmd.get("settings", cmd)
            with cfg.lock:
                d = cfg.data
                was_on = d.get("ads_enabled") is True
                if "enabled" in s:
                    d["ads_enabled"] = s["enabled"] is True
                if "interval_minutes" in s:
                    v = s["interval_minutes"]
                    try:
                        v = int(v.strip()) if isinstance(v, str) else v     # "30" from a form
                    except ValueError:
                        pass
                    d["ads_interval_minutes"] = _int_or(v, _int_or(d.get("ads_interval_minutes"), 15, 1, 240), 1, 240)
                if s.get("order") in ("in_order", "shuffle"):
                    d["ads_order"] = s["order"]
                if s.get("timing") in ("song_end", "interval"):
                    d["ads_timing"] = s["timing"]
                if d["ads_enabled"] and not was_on:
                    self.ads.music_seconds = 0.0        # turning ads on never plays one at once
                    self.ads.due_since = self.ads.marker = self.ads.due_src = None
                cfg.save()
            event("info", "ads settings saved")
            return {"ok": True}
        elif a == "ads_rescan":
            self.ads_reconcile()
            return {"ok": True}
        elif a == "ads_update":
            cfg = self.config
            name = cmd.get("name")
            with cfg.lock:
                items = cfg.data.get("ads_items")
                it = items.get(name) if isinstance(items, dict) else None
                if not isinstance(it, dict):
                    return {"ok": False, "error": "no such ad"}
                if "enabled" in cmd:
                    on = cmd["enabled"] is True
                    if on and not it.get("enabled"):
                        it["fails"] = 0
                    it["enabled"] = on
                if "trim_db" in cmd:
                    v = cmd["trim_db"]
                    try:
                        v = int(v.strip()) if isinstance(v, str) else v     # "3" from a form
                    except ValueError:
                        pass
                    try:
                        it["trim_db"] = _int_or(v, it.get("trim_db", 0), -6, 6)
                    except (TypeError, ValueError, OverflowError):
                        pass
                if cmd.get("move") in ("up", "down"):
                    names = sorted((n for n, v in items.items() if isinstance(v, dict)),
                                   key=lambda n: _int_or(items[n].get("pos"), 0))
                    i = names.index(name)
                    j = i - 1 if cmd["move"] == "up" else i + 1
                    if 0 <= j < len(names):
                        names[i], names[j] = names[j], names[i]
                    for pos, n in enumerate(names):
                        items[n]["pos"] = pos
                cfg.save()
            return {"ok": True}

    # ---- synchronous commands (from HTTP thread)
    def command(self, cmd):
        a = cmd.get("action")
        cfg = self.config
        if a in ("play", "pause", "resume", "toggle", "stop", "next", "prev",
                 "ads_settings", "ads_rescan", "ads_update"):
            reply = queue.Queue()                    # run on the engine loop, wait for the result
            self.cmdq.put({**cmd, "_reply": reply})
            try:
                return reply.get(timeout=45)
            except queue.Empty:
                return {"ok": True, "msg": "still working on it"}
        if a in ("local_added", "cast_event"):
            self.cmdq.put(cmd)
            return {"ok": True}
        if a == "cast_stop":
            rx = {"airplay": self.airplay, "bluetooth": self.bt}.get(self.cast.kind)
            if not self.cast.active or rx is None:
                return {"ok": False, "error": "nothing is casting"}
            try:
                (rx.disconnect if self.cast.kind == "airplay" else rx.disconnect_active)()
            except Exception as e:
                return {"ok": False, "error": f"couldn't stop the cast: {e}"}
            self.cmdq.put({"action": "cast_event", "kind": self.cast.kind, "state": "end"})
            return {"ok": True, "msg": "cast stopped"}
        if a in ("bt_pair_open", "bt_connect_open", "bt_forget"):
            if not self.bt or not self.bt.available():
                return {"ok": False, "error": "no Bluetooth on this box"}
            if a == "bt_pair_open":
                self.bt.pair_open()
                event("info", "Bluetooth pairing open for 2 minutes")
            elif a == "bt_connect_open":
                self.bt.connect_open()
                event("info", "Bluetooth open for paired phones for 2 minutes")
            else:
                addr = str(cmd.get("address", "")).upper()
                if not re.fullmatch(r"[0-9A-F]{2}(:[0-9A-F]{2}){5}", addr) or not self.bt.forget(addr):
                    return {"ok": False, "error": "unknown phone"}
                event("info", f"Bluetooth: forgot {addr}")
            return {"ok": True}
        if a == "airplay_password_get":
            return {"ok": True, "password": self.airplay.password()}
        if a == "airplay_password":
            pw = str(cmd.get("password", ""))
            if not (4 <= len(pw) <= 64) or not pw.isprintable():
                return {"ok": False, "error": "use 4 to 64 letters, numbers or symbols"}
            self.airplay.set_password(pw)
            event("info", "AirPlay password changed")
            return {"ok": True}
        if a == "cast_enable":
            if cmd.get("value") and not self.airplay.password():
                return {"ok": False, "error": "Set an AirPlay password first"}
            with cfg.lock:
                cfg.data["cast_enabled"] = bool(cmd.get("value"))
                cfg.save()
            for rx in (self.airplay, self.bt):
                if rx:
                    try:
                        rx.apply()
                    except Exception as e:
                        event("error", f"casting setting not applied: {e}")
            event("info", "casting turned " + ("on" if cfg.data["cast_enabled"] else "off"))
            return {"ok": True}
        if a == "set_volume":
            return self.set_volume(value=cmd["value"])
        if a == "volume_step":
            return self.set_volume(delta=cmd.get("delta", 5))
        if a == "set_priority":
            prio = full_priority(cmd["priority"])
            with cfg.lock:
                cfg.data["priority"] = prio
                cfg.save()
            self.cooldown.clear()
            event("info", "priority set to " + " > ".join(SOURCE_LABELS[k] for k in prio))
            self.cmdq.put({"action": "reconcile_priority"})
            return {"ok": True}
        if a == "set_enabled":
            k = cmd["source"]
            with cfg.lock:
                cfg.src(k)["enabled"] = bool(cmd["enabled"])
                cfg.save()
            event("info", f"{SOURCE_LABELS[k]} {'enabled' if cmd['enabled'] else 'disabled'}")
            if not cmd["enabled"]:
                self.cmdq.put({"action": "stop_source", "source": k})
            else:
                self.cmdq.put({"action": "reconcile_priority"})
            return {"ok": True}
        if a == "set_shuffle":
            k = cmd["source"]
            if getattr(self.sources[k], "ALWAYS_SHUFFLE", False):
                return {"ok": False, "error": "the offline library always plays shuffled"}
            if getattr(self.sources[k], "NO_SHUFFLE", False):
                return {"ok": False, "error": f"{SOURCE_LABELS[k]} picks its own song order"}
            with cfg.lock:
                cfg.src(k)["shuffle"] = bool(cmd["shuffle"])
                cfg.save()
            self.cmdq.put({"action": "restart_if_current", "source": k, "reason": "shuffle changed"})
            return {"ok": True}
        if a == "set_playlist":
            k, i = cmd["source"], int(cmd["index"])
            with cfg.lock:
                if not 0 <= i < len(cfg.src(k)["playlists"]):
                    return {"ok": False, "error": "bad playlist index"}
                cfg.src(k)["active"] = i
                cfg.save()
            name = cfg.src(k)["playlists"][i]["name"]
            event("info", f"{SOURCE_LABELS[k]}: playlist set to '{name}'")
            self.cooldown.pop(k, None)
            self.cmdq.put({"action": "restart_if_current", "source": k, "reason": f"playlist changed to '{name}'"})
            self.cmdq.put({"action": "reconcile_priority"})
            return {"ok": True}
        if a == "radio_probe":
            url = str(cmd.get("url", ""))
            if not url.lower().startswith(("http://", "https://")):
                return {"ok": False, "error": "not a web stream link"}
            ok, why = RadioSource.probe(url)
            return {"ok": True} if ok else {"ok": False, "error": why}
        if a == "add_playlist":
            k = cmd["source"]
            name, ref = cmd["name"].strip(), cmd["ref"].strip()
            if not name or not ref:
                return {"ok": False, "error": "name and link/path are required"}
            if k == "spotify":
                ref = spotify_uri(ref)
            elif k == "pandora":
                ref = pandora_station_ref(ref)
            elif k == "mediaserver" and not mediaserver.valid_ref(ref):
                return {"ok": False, "error": "pick items with \"Add from server\""}
            with cfg.lock:
                pls = cfg.src(k)["playlists"]
                if any(p["ref"] == ref for p in pls):
                    return {"ok": False, "error": "already in the list"}
                entry = {"name": name, "ref": ref}
                fav = str(cmd.get("favicon") or "").strip()
                if k == "radio" and fav.lower().startswith(("http://", "https://")):
                    entry["favicon"] = fav
                pls.append(entry)
                cfg.save()
            self.cmdq.put({"action": "reconcile_priority"})
            return {"ok": True}
        if a == "delete_playlist":
            k, i = cmd["source"], int(cmd["index"])
            with cfg.lock:
                s = cfg.src(k)
                if not 0 <= i < len(s["playlists"]):
                    return {"ok": False, "error": "bad index"}
                was_active = s["active"] == i
                s["playlists"].pop(i)
                if s["active"] > i or s["active"] >= len(s["playlists"]):
                    s["active"] = max(0, s["active"] - 1)
                cfg.save()
            if was_active:
                self.cmdq.put({"action": "restart_if_current", "source": k, "reason": "active playlist removed"})
            return {"ok": True}
        if a == "save_settings":
            allowed = {"device_name": str, "boot_behavior": str, "silence_timeout": int,
                       "silence_threshold": int, "startup_grace": int, "retry_minutes": int,
                       "cooldown_seconds": int, "cast_grace_seconds": int, "radio_art_lookup": bool,
                       "update_channel": str, "update_daily_check": bool,
                       "outage_enabled": bool, "outage_check_seconds": int, "outage_stable_seconds": int,
                       "outage_fade_seconds": int, "outage_buffer_margin": int,
                       "outage_fadein_seconds": int, "outage_return_fade_seconds": int}
            with cfg.lock:
                old_name = cfg.data["device_name"]
                for k, t in allowed.items():
                    if k in cmd["settings"]:
                        cfg.data[k] = t(cmd["settings"][k])
                cfg.data["cast_grace_seconds"] = min(120, max(3, cfg.data["cast_grace_seconds"]))
                for k, lo, hi in (("outage_check_seconds", 2, 60), ("outage_stable_seconds", 10, 600),
                                  ("outage_fade_seconds", 1, 30), ("outage_buffer_margin", 3, 60),
                                  ("outage_fadein_seconds", 1, 30), ("outage_return_fade_seconds", 1, 30)):
                    cfg.data[k] = min(hi, max(lo, cfg.data[k]))
                if cfg.data["update_channel"] == "test":        # saved by versions before beta releases
                    cfg.data["update_channel"] = "beta"
                if cfg.data["update_channel"] not in ("stable", "beta"):
                    cfg.data["update_channel"] = "stable"
                if cfg.data["boot_behavior"] not in ("always", "resume", "stopped"):
                    cfg.data["boot_behavior"] = "always"
                cfg.save()
            if cfg.data["device_name"] != old_name:
                self.cmdq.put({"action": "restart_if_current", "source": "spotify", "reason": "device name changed"})
                for rx in (self.airplay, self.bt):
                    if rx:
                        try:
                            rx.apply()
                        except Exception as e:
                            event("error", f"new name not applied to casting: {e}")
            event("info", "settings saved")
            return {"ok": True}
        if a == "set_sink":
            with cfg.lock:
                cfg.data["sink"] = cmd["sink"]
                cfg.save()
            return {"ok": self.apply_audio_settings()}
        if a == "list_sinks":
            try:
                r = subprocess.run(["pactl", "list", "short", "sinks"], capture_output=True, text=True, timeout=5)
                sinks = [l.split("\t")[1] for l in r.stdout.splitlines() if "\t" in l]
                d = subprocess.run(["pactl", "get-default-sink"], capture_output=True, text=True, timeout=5)
                return {"ok": True, "sinks": sinks, "default": d.stdout.strip()}
            except Exception as e:
                return {"ok": False, "error": str(e), "sinks": []}
        if a == "spotify_pair":
            try:
                return {"ok": True, "msg": self.sources["spotify"].start_pairing()}
            except Exception as e:
                return {"ok": False, "error": str(e)}
        if a == "spotify_forget_device":
            self.cmdq.put({"action": "stop_source", "source": "spotify"})
            self.sources["spotify"].forget_pairing()
            return {"ok": True}
        if a == "spotify_playlists":
            try:
                return {"ok": True, "playlists": self.sources["spotify"].my_playlists()}
            except Exception as e:
                return {"ok": False, "error": str(e)}
        if a == "pandora_set_account":
            pd = self.sources["pandora"]
            email = (cmd.get("email") or "").strip()
            pw = cmd.get("password") or ""
            q = cmd.get("quality") if cmd.get("quality") in pd.QUALITY else "high"
            with cfg.lock:
                c = cfg.src("pandora")
                if not email:
                    return {"ok": False, "error": "email is required"}
                if not pw and not c.get("password"):
                    return {"ok": False, "error": "password is required"}
                changed = email != c.get("email") or (pw and pw != c.get("password")) or q != c.get("quality")
                c["email"] = email
                if pw:
                    c["password"] = pw
                c["quality"] = q
                cfg.save()
            pd.forget_client()
            try:
                n = len(pd.stations())
            except Exception as e:
                return {"ok": False, "error": f"saved, but login test failed: {e}"}
            event("info", f"Pandora: login saved for {email} ({n} stations on the account)")
            if changed:
                self.cmdq.put({"action": "restart_if_current", "source": "pandora", "reason": "Pandora login changed"})
            self.cmdq.put({"action": "reconcile_priority"})
            return {"ok": True, "msg": f"Logged in — {n} station(s) on this account", "count": n}
        if a == "pandora_forget":
            self.cmdq.put({"action": "stop_source", "source": "pandora"})
            with cfg.lock:
                cfg.src("pandora").update(email="", password="")
                cfg.save()
            self.sources["pandora"].forget_client()
            event("info", "Pandora: login removed from this box")
            return {"ok": True}
        if a == "pandora_stations":
            try:
                return {"ok": True, "stations": self.sources["pandora"].stations()}
            except Exception as e:
                return {"ok": False, "error": str(e)}
        if a == "mediaserver_set_account":
            ms = self.sources["mediaserver"]
            kind = cmd.get("type") or "subsonic"
            if kind not in mediaserver.ADAPTERS:
                return {"ok": False, "error": "unknown server type"}
            try:
                url = mediaserver.normalize_url(cmd.get("url"))
            except mediaserver.MediaServerError as e:
                return {"ok": False, "error": e.message}
            user = str(cmd.get("username") or "").strip()
            pw = str(cmd.get("password") or "")
            if not user:
                return {"ok": False, "error": "username is required"}
            old = dict(cfg.src("mediaserver"))
            same_login = url == old.get("url") and user == old.get("username")
            if not pw:
                if not (same_login and old.get("password")):
                    return {"ok": False, "error": "password is required"}
                pw = old["password"]
            trial = {"type": kind, "url": url, "username": user, "password": pw,
                     "auth": old.get("auth", "token") if same_login else "token"}
            try:
                ad = mediaserver.make_adapter(trial)
                info = ad.ping()
                libs = ad.libraries()
            except mediaserver.MediaServerError as e:
                return {"ok": False, "error": e.message}
            with cfg.lock:
                c = cfg.src("mediaserver")
                changed = any(c.get(k) != v for k, v in (("type", kind), ("url", url), ("username", user),
                                                         ("password", pw)))
                c.update(type=kind, url=url, username=user, password=pw, auth=ad.auth,
                         server_name=info.name, server_version=info.version,
                         libraries=[{"id": l.id, "name": l.name} for l in libs])
                if c.get("library") and c["library"] not in {l.id for l in libs}:
                    c["library"] = ""
                cfg.save()
            ms.err = ""
            ms.refresh_lan(url)
            host = urllib.parse.urlsplit(url).hostname
            event("info", f"Media Server: logged in to {info.name} at {host}")
            if changed:
                self.cmdq.put({"action": "restart_if_current", "source": "mediaserver",
                               "reason": "media server login changed"})
            self.cmdq.put({"action": "reconcile_priority"})
            what = f"{info.name} {info.version}".strip()
            return {"ok": True, "count": len(libs),
                    "msg": f"Connected to {what} · {len(libs)} librar{'y' if len(libs) == 1 else 'ies'}"}
        if a == "mediaserver_forget":
            self.cmdq.put({"action": "stop_source", "source": "mediaserver"})
            with cfg.lock:
                cfg.src("mediaserver").update(url="", username="", password="", auth="token", server_name="",
                                              server_version="", libraries=[], library="", playlists=[],
                                              active=0)
                cfg.save()
            self.sources["mediaserver"].err = ""
            event("info", "Media Server: login removed from this box")
            return {"ok": True}
        if a == "mediaserver_items":
            ms = self.sources["mediaserver"]
            if not ms.has_login():
                return {"ok": False, "error": "log in to your media server first"}
            ad = ms.adapter()
            try:
                items = ad.items()
            except mediaserver.MediaServerError as e:
                return {"ok": False, "error": e.message}
            finally:
                ms.keep_auth(ad)
            return {"ok": True, "items": [{"ref": i.ref, "name": i.name, "count": i.count, "kind": i.kind}
                                          for i in items]}
        if a == "mediaserver_set_options":
            with cfg.lock:
                c = cfg.src("mediaserver")
                old = (c.get("library", ""), c.get("quality", "original"))
                lib = str(cmd.get("library") or "")
                if lib and lib not in {str(l.get("id")) for l in c.get("libraries") or []}:
                    return {"ok": False, "error": "unknown library"}
                q = cmd.get("quality") if cmd.get("quality") in mediaserver.QUALITY else "original"
                c.update(library=lib, quality=q, report_plays=cmd.get("report_plays") is True)
                cfg.save()
            if (lib, q) != old:
                self.cmdq.put({"action": "restart_if_current", "source": "mediaserver",
                               "reason": "media server settings changed"})
            return {"ok": True}
        if a == "radio_test":
            return {"ok": True, "results": self.sources["radio"].test_all()}
        if a == "test_source":
            ok, msg = self.sources[cmd["source"]].precheck()
            return {"ok": ok, "msg": msg}
        if a == "update_ytdlp":
            if self.ytdlp_updating:
                return {"ok": False, "error": "update already running"}
            threading.Thread(target=self.update_ytdlp, daemon=True).start()
            return {"ok": True}
        if a == "logs":
            return {"ok": True, "events": list(EVENTS)[::-1],
                    "sources": {k: s.log_tail() for k, s in self.sources.items()},
                    "pairing": tail(os.path.join(LOGDIR, "spotify-pairing.log"))}
        return {"ok": False, "error": f"unknown action {a}"}

    def update_ytdlp(self):
        self.ytdlp_updating = True
        event("info", "updating yt-dlp…")
        try:
            r = subprocess.run([os.path.join(VENV_BIN, "pip"), "install", "-U", "--quiet",
                                "yt-dlp[default]"], capture_output=True, text=True, timeout=600)
            if r.returncode == 0:
                v = subprocess.run([os.path.join(VENV_BIN, "yt-dlp"), "--version"],
                                   capture_output=True, text=True).stdout.strip()
                event("info", f"yt-dlp updated to {v}")
            else:
                event("error", "yt-dlp update failed: " + r.stderr[-300:])
        except Exception as e:
            event("error", f"yt-dlp update failed: {e}")
        self.ytdlp_updating = False

    def status(self):
        now = time.time()
        cfg = self.config.data
        srcs = []
        for k in self.order():
            s = self.sources[k]
            ok, reason = s.eligible()
            pl = s.active_playlist()
            srcs.append({
                "key": k, "label": s.label, "enabled": s.cfg.get("enabled", True),
                "ready": ok, "reason": reason,
                "shuffle": True if getattr(s, "ALWAYS_SHUFFLE", False) else s.cfg.get("shuffle", True),
                "shuffle_locked": bool(getattr(s, "ALWAYS_SHUFFLE", False)),
                "shuffle_na": bool(getattr(s, "NO_SHUFFLE", False)),
                "cooling": max(0, int(self.cooldown.get(k, 0) - now)),
                "playlist": pl["name"] if pl else None, "active": s.cfg.get("active", 0),
                "playlists": [p["name"] for p in s.cfg.get("playlists", [])],
            })
        sp = self.sources["spotify"]
        pd = self.sources["pandora"]
        ms = self.sources["mediaserver"]
        msc = cfg["sources"]["mediaserver"]
        vol, muted = self.sink_state()
        return {
            "version": VERSION, "playing": self.playing, "current": self.current, "starting": self.starting,
            "current_label": SOURCE_LABELS.get(self.current, ""),
            "can_prev": bool(self.current and hasattr(self.sources.get(self.current), "prev")),
            "since": int(now - self.started_at) if self.current else 0,
            "now_playing": self.np, "art": self.np_art if self.current else None,
            "last_reason": self.last_reason,
            "paused": self.paused,
            "state": ("stopped" if not self.playing else "paused" if self.paused else
                      "starting" if self.starting else "playing" if self.current else "recovering"),
            "volume": vol if vol is not None else cfg["volume"],   # real output level when readable
            "volume_target": cfg["volume"], "muted": muted, "audio_error": self.audio_error,
            "priority": self.order(), "sources": srcs,
            "monitor": {"available": self.monitor.available, "level": round(self.monitor.level),
                        "silent_for": int(now - self.monitor.last_sound) if self.monitor.last_sound else None,
                        "error": self.monitor.error},
            "spotify": {"paired": sp.paired(), "username": sp.username(), "pairing": sp.pairing(),
                        "pair": sp.pair_info, "installed": bool(sp.binary()),
                        "auth_mode": cfg["sources"]["spotify"].get("auth_mode", "device_auth")},
            "ytmusic": {"cookies": os.path.exists(YT_COOKIES), "updating": self.ytdlp_updating},
            "pandora": {"installed": pd.lib_ok(), "email": pd.account()[0], "has_password": bool(pd.account()[1]),
                        "quality": cfg["sources"]["pandora"].get("quality", "high"), "error": pd.err},
            "mediaserver": {"configured": ms.has_login(), "type": msc.get("type", "subsonic"),
                            "type_label": mediaserver.TYPE_LABELS.get(msc.get("type", "subsonic"), ""),
                            "types": mediaserver.TYPE_LABELS,
                            "url": msc.get("url", ""), "username": msc.get("username", ""),
                            "has_password": bool(msc.get("password")),
                            "server_name": msc.get("server_name", ""), "server_version": msc.get("server_version", ""),
                            "libraries": msc.get("libraries") or [], "library": msc.get("library", ""),
                            "quality": msc.get("quality", "original"), "report_plays": msc.get("report_plays", True),
                            "lan": bool(msc.get("url")) and not ms.needs_internet,
                            "password_sent": msc.get("auth") == "enc", "error": ms.err},
            "settings": {k: cfg[k] for k in ("device_name", "boot_behavior", "silence_timeout",
                                             "silence_threshold", "startup_grace", "retry_minutes",
                                             "cooldown_seconds", "sink", "cast_grace_seconds",
                                             "radio_art_lookup", "update_channel", "update_daily_check",
                                             "outage_enabled", "outage_check_seconds",
                                             "outage_stable_seconds", "outage_fade_seconds",
                                             "outage_buffer_margin", "outage_fadein_seconds",
                                             "outage_return_fade_seconds")},
            "outage": {"phase": self.outage.phase, "online": self.net.online,
                       "since": int(now - self.outage.since) if self.outage.phase != "none" else 0,
                       "returning_to": SOURCE_LABELS.get(self.outage.ret_key), "enabled": bool(cfg["outage_enabled"])},
            "ads": self.ads_status(),
            "events": list(EVENTS)[-15:][::-1],
            "cast": self.cast_status(now),
            "airplay": {"available": self.airplay.available(), "password_set": bool(self.airplay.password()),
                        "running": self.airplay.alive(), "error": self.airplay.error},
            "bluetooth": self.bt.status(),
        }

    # ---- run
    def run(self):
        self.monitor.start()
        self.bt.start()
        srv = ThreadingHTTPServer((API_HOST, API_PORT), make_handler(self))
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        event("info", f"engine {VERSION} started; control API on {API_HOST}:{API_PORT}")
        sd_notify("READY=1")

        def shutdown(*_):
            event("info", "shutting down")
            self.ad_player.stop()
            for s in self.sources.values():
                s.stop()
            self.sources["spotify"].stop_pairing()
            if self.airplay:
                self.airplay.stop()
            sys.exit(0)

        signal.signal(signal.SIGTERM, shutdown)
        signal.signal(signal.SIGINT, shutdown)
        self.net.start()
        while True:
            try:
                while True:
                    self.handle(self.cmdq.get_nowait())
            except queue.Empty:
                pass
            except Exception as e:
                event("error", f"command error: {e}")
            try:
                self.tick()
            except Exception as e:
                event("error", f"loop error: {e}")
                time.sleep(2)
            sd_notify("WATCHDOG=1")
            time.sleep(self.loop_delay())

    def loop_delay(self):
        """Seconds between ticks: fast while a fade runs or a return waits for the song end."""
        return 0.1 if (self.fade or self.outage.phase == "returning"
                       or self.ads.phase in ("gap_in", "gap_out")) else 1

    def start_fade(self, parts, seconds, now):
        self.fade = Fade(list(parts), now, seconds)
        for key, v0, _ in parts:
            self.sources[key].set_volume(v0)

    def fade_step(self, now):
        """Apply the current fade level; True (and fade cleared) once it has finished."""
        f = self.fade
        if f is None:
            return True                  # True = no fade pending
        done = now >= f.start + f.seconds
        frac = 1.0 if done or f.seconds <= 0 else (now - f.start) / f.seconds
        for key, v0, v1 in f.parts:
            self.sources[key].set_volume(fade_level(v0, v1, frac))
        if done:
            self.fade = None
        return done


def make_handler(engine):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def reply(self, obj, code=200):
            body = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path == "/status":
                self.reply(engine.status())
            else:
                self.reply({"error": "not found"}, 404)

        def do_POST(self):
            if self.path != "/cmd":
                return self.reply({"error": "not found"}, 404)
            try:
                n = int(self.headers.get("Content-Length", 0))
                cmd = json.loads(self.rfile.read(n) or b"{}")
                self.reply(engine.command(cmd))
            except Exception as e:
                self.reply({"ok": False, "error": str(e)}, 500)
    return H


if __name__ == "__main__":
    Engine().run()
STREAMER_EOF_ENGINE_PY
cat > /opt/streamer/art.py <<'STREAMER_EOF_ART_PY'
"""Canopy Audio — album/station artwork cache.

Images are downloaded once, checked, shrunk to at most 600 px, re-encoded as JPEG and kept in a
size-capped folder (least recently used are deleted first). The web page loads them from the box
itself (/art/<hash>), so artwork keeps working through internet blips.
"""
import hashlib
import io
import os
import re
import threading
import time

import requests
from PIL import Image

MAX_SIDE = 600
UA = "CanopyAudio/3.0"
_HASH = re.compile(r"^[0-9a-f]{16}$")


class ArtCache:
    def __init__(self, root, max_bytes=50_000_000, timeout=5, max_download=5_000_000):
        self.root = root
        self.max_bytes = max_bytes
        self.timeout = timeout
        self.max_download = max_download
        self.lock = threading.Lock()
        self.failed = {}                    # url -> time of the failure (don't hammer bad URLs)
        os.makedirs(root, exist_ok=True)

    @staticmethod
    def key_hash(key):
        return hashlib.sha1(key.encode() if isinstance(key, str) else key).hexdigest()[:16]

    def path(self, h):
        if not isinstance(h, str) or not _HASH.match(h):
            return None
        p = os.path.join(self.root, h + ".jpg")
        if not os.path.exists(p):
            return None
        try:
            os.utime(p)                     # mark as recently used
        except OSError:
            pass
        return p

    def fetch(self, url, square=False, key=None):
        """Download url (once) and return its hash, or None if it isn't a usable image. key, when given,
        names the image in the cache instead of the URL (for URLs that change every time, e.g. signed ones)."""
        if not url or not url.startswith(("http://", "https://")):
            return None
        key = key or url
        h = self.key_hash(key)
        if self.path(h):
            return h
        if time.time() - self.failed.get(key, 0) < 600:
            return None
        data = self._download(url)
        if data is None or self.put_bytes(data, key=key, square=square) is None:
            self.failed[key] = time.time()
            if len(self.failed) > 500:
                self.failed.clear()
            return None
        return h

    def _download(self, url):
        deadline = time.time() + self.timeout
        try:
            with requests.get(url, stream=True, timeout=self.timeout, headers={"User-Agent": UA}) as r:
                if r.status_code != 200:
                    return None
                if not r.headers.get("Content-Type", "").lower().startswith("image/"):
                    return None
                if int(r.headers.get("Content-Length") or 0) > self.max_download:
                    return None
                buf = io.BytesIO()
                for chunk in r.iter_content(65536):
                    buf.write(chunk)
                    if buf.tell() > self.max_download or time.time() > deadline:
                        return None
                return buf.getvalue()
        except (requests.RequestException, ValueError, OSError):
            return None

    def put_bytes(self, data, key=None, square=False):
        """Store raw image bytes (e.g. embedded or AirPlay cover art). Returns the hash or None."""
        if not data:
            return None
        h = self.key_hash(key if key is not None else data)
        if self.path(h):
            return h
        try:
            im = Image.open(io.BytesIO(data))
            im.load()
            im = im.convert("RGB")
        except Exception:
            return None
        if square and im.width != im.height:
            s = min(im.size)
            l, t = (im.width - s) // 2, (im.height - s) // 2
            im = im.crop((l, t, l + s, t + s))
        im.thumbnail((MAX_SIDE, MAX_SIDE))
        out = os.path.join(self.root, h + ".jpg")
        tmp = os.path.join(self.root, f".{h}.{os.getpid()}.tmp")
        try:
            im.save(tmp, "JPEG", quality=85)
            os.replace(tmp, out)
        except OSError:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            return None
        self._evict()
        return h

    def _evict(self):
        with self.lock:
            files = []
            for f in os.listdir(self.root):
                if f.endswith(".jpg"):
                    p = os.path.join(self.root, f)
                    try:
                        st = os.stat(p)
                    except OSError:
                        continue
                    files.append((st.st_mtime, st.st_size, p))
            total = sum(f[1] for f in files)
            for _, size, p in sorted(files):
                if total <= self.max_bytes:
                    break
                try:
                    os.unlink(p)
                    total -= size
                except OSError:
                    pass


def itunes_lookup(artist, title, session=None, timeout=5):
    """Album art URL (600x600) for a song from Apple's public iTunes Search API, or None."""
    s = session or requests
    try:
        r = s.get("https://itunes.apple.com/search",
                  params={"term": f"{artist} {title}", "entity": "song", "limit": 1, "media": "music"},
                  timeout=timeout, headers={"User-Agent": UA})
        if r.status_code != 200:
            return None
        res = (r.json() or {}).get("results") or []
    except (requests.RequestException, ValueError):
        return None
    u = res[0].get("artworkUrl100") if res else None
    return u.replace("100x100bb", "600x600bb") if u else None


def parse_radio_title(s):
    """'Artist - Title' (ICY StreamTitle) -> (artist, title), or None if it isn't a song."""
    if not s:
        return None
    m = re.match(r"^\s*(.+?)\s+[-–—]\s+(.+?)\s*$", s)
    if not m or not m.group(1).strip() or not m.group(2).strip():
        return None
    return m.group(1).strip(), m.group(2).strip()


def local_art(path):
    """Cover art bytes for a local music file: embedded tag art, else cover/folder image beside it."""
    try:
        import mutagen
        f = mutagen.File(path)
    except Exception:
        f = None
    if f is None or not getattr(f, "tags", None):
        try:                                    # tags on a file mutagen can't identify as audio
            from mutagen.id3 import ID3
            f = type("T", (), {"tags": ID3(path)})()
        except Exception:
            pass
    if f is not None:
        try:
            tags = f.tags or {}
            for k in list(tags.keys()):
                if str(k).startswith("APIC"):
                    return tags[k].data
            if "covr" in tags and tags["covr"]:
                return bytes(tags["covr"][0])
            pics = getattr(f, "pictures", None)
            if pics:
                return pics[0].data
        except Exception:
            pass
    d = os.path.dirname(path)
    for name in ("cover.jpg", "cover.png", "folder.jpg", "folder.png", "Cover.jpg", "Folder.jpg"):
        p = os.path.join(d, name)
        if os.path.isfile(p):
            try:
                with open(p, "rb") as fh:
                    return fh.read(5_000_000)
            except OSError:
                return None
    return None
STREAMER_EOF_ART_PY
cat > /opt/streamer/radio_search.py <<'STREAMER_EOF_RADIO_SEARCH_PY'
"""Canopy Audio — find internet radio stations through the Radio Browser directory (radio-browser.info).

Open, documented API, no key. Servers are found the documented way (all.api.radio-browser.info, then a
reverse lookup of each address); if DNS fails we fall back to a few known mirrors. Stations that get
added are stored as plain stream URLs, so playback never depends on this service afterwards.
"""
import random
import socket
import time

import requests

UA = "CanopyAudio/3.0"
FALLBACK_SERVERS = ["de1.api.radio-browser.info", "nl1.api.radio-browser.info", "at1.api.radio-browser.info"]
CACHE_SECONDS = 300
_cache = {}


class SearchUnavailable(Exception):
    pass


def clear_cache():
    _cache.clear()


def discover_servers(resolve=socket.getaddrinfo, reverse=socket.gethostbyaddr):
    names = []
    try:
        for info in resolve("all.api.radio-browser.info", 443, 0, socket.SOCK_STREAM):
            ip = info[4][0]
            try:
                n = reverse(ip)[0]
            except OSError:
                continue
            if n not in names:
                names.append(n)
    except OSError:
        names = []
    if not names:
        names = list(FALLBACK_SERVERS)
    random.shuffle(names)
    return names


def _norm(row):
    url = (row.get("url_resolved") or row.get("url") or "").strip()
    if not url.lower().startswith(("http://", "https://")):
        return None
    fav = (row.get("favicon") or "").strip()
    return {
        "uuid": row.get("stationuuid") or url,
        "name": (row.get("name") or "").strip() or url,
        "url": url,
        "tags": [t.strip() for t in (row.get("tags") or "").split(",") if t.strip()][:6],
        "codec": row.get("codec") or "",
        "bitrate": int(row.get("bitrate") or 0),
        "favicon": fav if fav.lower().startswith(("http://", "https://")) else "",
        "votes": int(row.get("votes") or 0),
    }


def search(q, country="US", limit=40, session=None, servers=None):
    """Stations matching q by name or genre tag, most popular first. Raises SearchUnavailable."""
    q = (q or "").strip()
    country = (country or "").strip().upper()[:2]
    key = (q.lower(), country, limit)
    hit = _cache.get(key)
    if hit and time.time() - hit[0] < CACHE_SECONDS:
        return hit[1]
    s = session or requests
    base = {"countrycode": country, "hidebroken": "true", "order": "clickcount", "reverse": "true",
            "limit": str(limit)}
    if not country:
        base.pop("countrycode")
    last = None
    for host in (servers or discover_servers()):
        try:
            rows = []
            for field in ("name", "tag"):
                r = s.get(f"https://{host}/json/stations/search", params=dict(base, **{field: q}),
                          timeout=4, headers={"User-Agent": UA})
                if r.status_code != 200:
                    raise requests.HTTPError(f"HTTP {r.status_code}")
                rows += r.json() or []
        except (requests.RequestException, ValueError) as e:
            last = e
            continue
        out, seen = [], set()
        for row in rows:
            n = _norm(row)
            if n and n["uuid"] not in seen:
                seen.add(n["uuid"])
                out.append(n)
        out = out[:limit]
        _cache[key] = (time.time(), out)
        return out
    raise SearchUnavailable(f"station directory unreachable ({last})")
STREAMER_EOF_RADIO_SEARCH_PY

cat > /opt/streamer/mediaserver.py <<'STREAMER_EOF_MEDIASERVER_PY'
#!/usr/bin/env python3
"""Canopy Audio — media server adapters.

One adapter per kind of server, all with the same small interface, so the engine's Media Server source
plays any of them the same way: mpv gets a stream URL per song. v1 has the Subsonic API adapter, which
covers Navidrome, Gonic, Airsonic(-Advanced), Nextcloud Music, Ampache, Supysonic, LMS and Funkwhale.

Every request carries a fresh salted token (t = md5(password + salt)), never the password itself, unless
the server refuses tokens (Subsonic error 41, e.g. LDAP users); then the password goes hex-encoded
("enc:"). Stream and cover URLs carry those parameters too, so anything that writes a URL into a log or
an event goes through redact() first.
"""
import hashlib
import ipaddress
import re
import secrets
import socket
import urllib.parse
from dataclasses import dataclass

import requests

API_VERSION = "1.16.1"
CLIENT = "CanopyAudio"
TIMEOUT = 8.0
BATCH = 200                       # songs per random-mix request (Subsonic allows up to 500)
GENRES_MAX = 40                   # genres offered on the import page, biggest first

QUALITY = {                       # stream quality setting -> extra stream parameters
    "original": {},
    "320": {"format": "mp3", "maxBitRate": "320"},
    "192": {"format": "mp3", "maxBitRate": "192"},
    "128": {"format": "mp3", "maxBitRate": "128"},
}

_SECRET = re.compile(r"((?:^|[?&;\s])(?:t|s|p|u)=)[^&\s\"'<>]*")
_REF = re.compile(r"^(playlist:[^\s]{1,200}|starred|random|random:genre:.{1,100})$")
_CGNAT = ipaddress.ip_network("100.64.0.0/10")         # carrier-grade NAT, also Tailscale


def redact(text):
    """Hide every auth parameter (t, s, p, u) in a URL or a log line."""
    return _SECRET.sub(r"\1***", str(text or ""))


def valid_ref(ref):
    return isinstance(ref, str) and bool(_REF.match(ref))


def is_random(ref):
    return isinstance(ref, str) and (ref == "random" or ref.startswith("random:"))


class MediaServerError(Exception):
    """A server call failed. kind: auth, unreachable, tls, not_server, denied, not_found, bad_url, other."""

    def __init__(self, message, kind="other"):
        super().__init__(message)
        self.message = message
        self.kind = kind


@dataclass
class ServerInfo:
    name: str
    version: str


@dataclass
class Library:
    id: str
    name: str


@dataclass
class Item:
    ref: str
    name: str
    count: int = None
    kind: str = "playlist"        # playlist | starred | random | genre


@dataclass
class Song:
    id: str
    title: str
    artist: str
    album: str
    duration: int
    cover_id: str


def normalize_url(url):
    """'music.example.com/rest/' -> 'https://music.example.com'. Keeps a path prefix (/navidrome)."""
    url = str(url or "").strip()
    if url and "://" not in url:
        url = "http://" + url
    p = urllib.parse.urlsplit(url)
    if p.scheme not in ("http", "https") or not p.hostname:
        raise MediaServerError("Enter the server address, like http://192.168.1.10:4533 or https://music.example.com",
                               "bad_url")
    if p.username or p.password or p.query or p.fragment:
        raise MediaServerError("Enter just the server address, without a login, ? or #", "bad_url")
    path = p.path.rstrip("/")
    if path.endswith("/rest"):
        path = path[:-5]
    return urllib.parse.urlunsplit((p.scheme, p.netloc, path.rstrip("/"), "", ""))


def _ip_is_lan(ip):
    return ip.is_private or ip.is_loopback or ip.is_link_local or (ip.version == 4 and ip in _CGNAT)


def host_is_lan(host, resolve=True):
    """True if the host is on the local network, False if it's on the internet, None if it can't be told
    (the name doesn't resolve). A name counts as local only when every address it resolves to is local."""
    host = (host or "").strip().strip("[]").rstrip(".").lower()
    if not host:
        return None
    try:
        return _ip_is_lan(ipaddress.ip_address(host))
    except ValueError:
        pass
    if host.endswith(".local") or "." not in host:
        return True
    if not resolve:
        return None
    try:
        addrs = {a[4][0] for a in socket.getaddrinfo(host, None)}
    except (OSError, UnicodeError):
        return None
    try:
        return bool(addrs) and all(_ip_is_lan(ipaddress.ip_address(a.split("%")[0])) for a in addrs)
    except ValueError:
        return None


class Adapter:
    """What the Media Server source needs from a server. Every method may raise MediaServerError."""
    kind = ""
    label = ""

    def ping(self):                                            # -> ServerInfo
        raise NotImplementedError

    def libraries(self):                                       # -> [Library]
        raise NotImplementedError

    def items(self):                                           # -> [Item] for the import page
        raise NotImplementedError

    def songs(self, ref, library="", limit=None, exclude=()):  # -> [Song]
        raise NotImplementedError

    def stream_url(self, song, quality="original"):           # -> str
        raise NotImplementedError

    def cover(self, song):                                     # -> (url, cache_key) or None
        raise NotImplementedError

    def report(self, song, finished):                          # play reporting ("scrobble")
        raise NotImplementedError


class SubsonicAdapter(Adapter):
    kind = "subsonic"
    label = "Subsonic / Navidrome"

    def __init__(self, url, username, password, auth="token", session=None, timeout=TIMEOUT):
        self.base = normalize_url(url)
        self.host = urllib.parse.urlsplit(self.base).hostname or ""
        self.username = str(username or "")
        self.password = str(password or "")
        self.auth = "enc" if auth == "enc" else "token"
        self.session = session or requests.Session()
        self.timeout = timeout

    # ---- requests
    def auth_params(self):
        if self.auth == "enc":
            return {"u": self.username, "p": "enc:" + self.password.encode().hex()}
        salt = secrets.token_hex(6)
        return {"u": self.username, "t": hashlib.md5((self.password + salt).encode()).hexdigest(), "s": salt}

    def _params(self, params):
        out = {"v": API_VERSION, "c": CLIENT, "f": "json", **self.auth_params()}
        out.update({k: v for k, v in params.items() if v not in (None, "")})
        return out

    def url(self, method, **params):
        """A ready-to-use URL (stream, cover art) with fresh auth parameters."""
        return f"{self.base}/rest/{method}?" + urllib.parse.urlencode(self._params(params))

    def call(self, method, **params):
        try:
            r = self.session.get(f"{self.base}/rest/{method}", params=self._params(params), timeout=self.timeout)
        except requests.exceptions.SSLError as e:
            raise MediaServerError("The server's HTTPS certificate isn't trusted", "tls") from e
        except (requests.exceptions.ConnectionError, requests.exceptions.Timeout) as e:
            raise MediaServerError(f"Can't reach the server at {self.base}", "unreachable") from e
        except requests.exceptions.RequestException as e:
            raise MediaServerError(f"Request to the server failed ({e.__class__.__name__})", "unreachable") from e
        try:
            body = r.json()["subsonic-response"]
            if not isinstance(body, dict):
                raise ValueError
        except (ValueError, KeyError, TypeError):
            raise MediaServerError("That address doesn't look like a Subsonic/Navidrome server "
                                   "(check the port, or try adding or removing a path like /navidrome)",
                                   "not_server") from None
        if body.get("status") == "ok":
            return body
        err = body.get("error") if isinstance(body.get("error"), dict) else {}
        code = err.get("code")
        if code == 41 and self.auth == "token":       # token auth not supported (LDAP users): send the password
            self.auth = "enc"
            return self.call(method, **params)
        if code in (40, 41, 44):
            raise MediaServerError("Wrong username or password", "auth")
        if code == 50:
            raise MediaServerError("This user isn't allowed to do that on the server", "denied")
        if code == 70:
            raise MediaServerError("Not found on the server (was it deleted?)", "not_found")
        raise MediaServerError(f"The server said: {redact(err.get('message') or 'error ' + str(code))}", "other")

    # ---- interface
    def ping(self):
        b = self.call("ping")
        name = str(b.get("type") or "Subsonic server")
        name = {"navidrome": "Navidrome", "gonic": "Gonic", "airsonic": "Airsonic",
                "ampache": "Ampache", "funkwhale": "Funkwhale", "lms": "LMS"}.get(name.lower(), name)
        return ServerInfo(name=name, version=str(b.get("serverVersion") or b.get("version") or ""))

    def libraries(self):
        mf = (self.call("getMusicFolders").get("musicFolders") or {}).get("musicFolder") or []
        return [Library(id=str(f.get("id")), name=str(f.get("name") or f.get("id")))
                for f in mf if isinstance(f, dict) and f.get("id") is not None]

    def playlists(self):
        pls = (self.call("getPlaylists").get("playlists") or {}).get("playlist") or []
        return [Item(ref=f"playlist:{p['id']}", name=str(p.get("name") or p["id"]),
                     count=p.get("songCount"), kind="playlist")
                for p in pls if isinstance(p, dict) and p.get("id") is not None]

    def genres(self):
        try:
            gs = (self.call("getGenres").get("genres") or {}).get("genre") or []
        except MediaServerError as e:
            if e.kind in ("unreachable", "tls", "auth"):
                raise
            return []                                  # optional on some servers
        out = []
        for g in gs:
            if not isinstance(g, dict):
                continue
            name = str(g.get("value") or g.get("name") or "").strip()
            if name and (g.get("songCount") or 0) > 0:
                out.append((g.get("songCount") or 0, name))
        out.sort(key=lambda x: (-x[0], x[1].lower()))
        return [Item(ref=f"random:genre:{n}", name=f"Random mix: {n}", count=c, kind="genre")
                for c, n in out[:GENRES_MAX]]

    def items(self):
        return ([Item(ref="random", name="Random mix", kind="random"),
                 Item(ref="starred", name="Starred songs", kind="starred")]
                + self.playlists() + self.genres())

    @staticmethod
    def _song(e):
        if not isinstance(e, dict) or e.get("id") is None or e.get("isDir") or e.get("isVideo"):
            return None
        try:
            dur = int(e.get("duration") or 0)
        except (TypeError, ValueError):
            dur = 0
        return Song(id=str(e["id"]), title=str(e.get("title") or ""), artist=str(e.get("artist") or ""),
                    album=str(e.get("album") or ""), duration=dur, cover_id=str(e.get("coverArt") or ""))

    def songs(self, ref, library="", limit=None, exclude=()):
        if not valid_ref(ref):
            raise MediaServerError(f"Unknown item '{ref}'", "not_found")
        lib = library or None
        if ref.startswith("playlist:"):
            raw = (self.call("getPlaylist", id=ref.split(":", 1)[1]).get("playlist") or {}).get("entry") or []
        elif ref == "starred":
            raw = (self.call("getStarred2", musicFolderId=lib).get("starred2") or {}).get("song") or []
        else:
            genre = ref.split(":", 2)[2] if ref.startswith("random:genre:") else None
            size = max(1, min(500, int(limit or BATCH)))
            raw = (self.call("getRandomSongs", size=size, genre=genre, musicFolderId=lib)
                   .get("randomSongs") or {}).get("song") or []
        songs = [s for s in (self._song(e) for e in raw) if s]
        if exclude:
            ex = set(exclude)
            kept = [s for s in songs if s.id not in ex]
            songs = kept or songs                      # a small library: repeats beat silence
        return songs[:limit] if limit and not is_random(ref) else songs

    def stream_url(self, song, quality="original"):
        return self.url("stream", id=song.id, **QUALITY.get(quality, {}))

    def cover(self, song):
        if not song or not song.cover_id:
            return None
        return self.url("getCoverArt", id=song.cover_id, size=600), f"ms:{self.host}:{song.cover_id}"

    def report(self, song, finished):
        self.call("scrobble", id=song.id, submission="true" if finished else "false")


ADAPTERS = {"subsonic": SubsonicAdapter}
TYPE_LABELS = {k: a.label for k, a in ADAPTERS.items()}


def make_adapter(cfg, session=None):
    """Adapter for a Media Server source config dict (type, url, username, password, auth)."""
    cls = ADAPTERS.get(cfg.get("type") or "subsonic")
    if cls is None:
        raise MediaServerError(f"Unknown server type '{cfg.get('type')}'", "other")
    return cls(cfg.get("url", ""), cfg.get("username", ""), cfg.get("password", ""),
               auth=cfg.get("auth", "token"), session=session)
STREAMER_EOF_MEDIASERVER_PY
cat > /opt/streamer/updates.py <<'STREAMER_EOF_UPDATES_PY'
#!/usr/bin/env python3
"""Canopy Audio updates: version numbers and GitHub releases.

Pure logic shared by the web page (System -> Updates) and the root helper /usr/local/sbin/canopy-update.
Versions are MAJOR.MINOR.PATCH, and beta releases are MAJOR.MINOR.PATCH-beta.N, which sort before the
finished release. Older pre-releases were called test builds (-test.N); they still parse and sort the same way. A release is only usable when it carries both install-canopy.sh and its .sha256.
"""
import re
from dataclasses import dataclass

VERSION_RE = re.compile(r"([0-9]+)\.([0-9]+)\.([0-9]+)(?:-(?:beta|test)\.([0-9]+))?")
API = "https://api.github.com"
INSTALLER = "install-canopy.sh"
CHECKSUM = INSTALLER + ".sha256"
NOTES_MAX = 4000
FINAL = 10 ** 9          # a finished release sorts after every -beta.N (or old -test.N) of the same number
BETA_CHANNELS = ("beta", "test")   # "test" is what boxes saved before beta releases had that name


class UpdateCheckError(Exception):
    """GitHub couldn't answer usefully. kind: "unreachable", "not_found" or "incomplete"."""

    def __init__(self, msg, kind="unreachable"):
        super().__init__(msg)
        self.kind = kind


def parse_version(s):
    s = s[1:] if isinstance(s, str) and s.startswith("v") else s
    m = VERSION_RE.fullmatch(s) if isinstance(s, str) else None
    if not m:
        raise ValueError(f"not a Canopy version: {s!r}")
    major, minor, patch, pre = m.groups()
    return int(major), int(minor), int(patch), int(pre) if pre is not None else FINAL


def _key(s):
    try:
        return parse_version(s)
    except ValueError:
        return (0, 0, 0, 0)


def is_newer(candidate, installed):
    return parse_version(candidate) > _key(installed)


@dataclass
class Release:
    version: str
    tag: str
    prerelease: bool
    published: str
    notes: str
    installer_url: str
    sha_url: str


def _release(item):
    """One GitHub API release dict -> Release, or None if it can't be installed."""
    if not isinstance(item, dict) or item.get("draft"):
        return None
    tag = str(item.get("tag_name") or "")
    try:
        parse_version(tag)
    except ValueError:
        return None
    urls = {a.get("name"): a.get("browser_download_url") for a in item.get("assets") or [] if isinstance(a, dict)}
    if not urls.get(INSTALLER) or not urls.get(CHECKSUM):
        return None
    return Release(version=tag[1:] if tag.startswith("v") else tag, tag=tag, prerelease=bool(item.get("prerelease")),
                   published=str(item.get("published_at") or ""), notes=str(item.get("body") or "")[:NOTES_MAX],
                   installer_url=urls[INSTALLER], sha_url=urls[CHECKSUM])


def releases_from_api(items):
    return [r for r in (_release(i) for i in items or []) if r]


def pick_update(releases, installed, channel):
    ok = [r for r in releases if (channel in BETA_CHANNELS or not r.prerelease) and is_newer(r.version, installed)]
    return max(ok, key=lambda r: parse_version(r.version)) if ok else None


def is_prerelease(version):
    """True for a beta (or old -test) version; False for a finished release or anything unreadable."""
    try:
        return parse_version(version)[3] != FINAL
    except ValueError:
        return False


def pick_rollback(releases, installed, channel):
    """A box on a beta with beta releases turned off: the newest finished release, even when it's older
    than the beta, so the admin can go back to stable. None otherwise (or when there's no finished release)."""
    if channel in BETA_CHANNELS or not is_prerelease(installed):
        return None
    stable = [r for r in releases if not r.prerelease and r.version != installed]
    return max(stable, key=lambda r: parse_version(r.version)) if stable else None


def pick_offer(releases, installed, channel):
    """(release, rollback) the Updates page offers: a newer release for the channel, else, on a beta with
    beta releases off, the newest finished release as a rollback. (None, False) when there's nothing."""
    rel = pick_update(releases, installed, channel)
    if rel:
        return rel, False
    rel = pick_rollback(releases, installed, channel)
    return (rel, True) if rel else (None, False)


def _get_json(url, version, session, timeout):
    if session is None:
        import requests as session
    try:
        r = session.get(url, headers={"User-Agent": f"CanopyAudio/{version}",
                                      "Accept": "application/vnd.github+json"}, timeout=timeout)
    except Exception as e:                     # requests' ConnectionError, Timeout, SSLError ...
        raise UpdateCheckError(f"GitHub unreachable: {e.__class__.__name__}") from e
    if str(r.headers.get("X-RateLimit-Remaining", "")) == "0":
        raise UpdateCheckError("GitHub rate limit reached")
    if r.status_code == 404:
        raise UpdateCheckError("not found on GitHub", "not_found")
    if r.status_code != 200:
        raise UpdateCheckError(f"GitHub answered {r.status_code}")
    try:
        return r.json()
    except ValueError as e:
        raise UpdateCheckError("GitHub sent something that isn't JSON") from e


def fetch_releases(repo, version, session=None, timeout=8.0):
    items = _get_json(f"{API}/repos/{repo}/releases?per_page=20", version, session, timeout)
    if not isinstance(items, list):
        raise UpdateCheckError("GitHub sent an unexpected answer")
    return releases_from_api(items)


def find_release(repo, version, tag_version, session=None, timeout=15.0):
    item = _get_json(f"{API}/repos/{repo}/releases/tags/v{tag_version}", version, session, timeout)
    r = _release(item)
    if r is None or r.version != tag_version:
        raise UpdateCheckError("this release is missing its installer", "incomplete")
    return r
STREAMER_EOF_UPDATES_PY
cat > /opt/streamer/airplay.py <<'STREAMER_EOF_AIRPLAY_PY'
"""Canopy Audio — AirPlay 2 receiver (shairport-sync + nqptp).

The engine runs shairport-sync as a child process (like go-librespot), only while casting is switched on
and an AirPlay password is set. shairport-sync tells the engine when a phone starts and stops playing
through the session hooks (hooks/cast-hook), and sends track names, the phone's name and cover art
through its metadata pipe.
"""
import base64
import os
import re
import subprocess
import threading
import time

NAME_MAX = 50
HOOK = "/opt/streamer/hooks/cast-hook"


def _q(s):
    """libconfig string literal."""
    s = re.sub(r"[\x00-\x1f\x7f]+", " ", str(s))
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def render_conf(name, password, hook, udp_base=6101, udp_range=10,
                metadata_pipe="/run/streamer/shairport-metadata"):
    name = re.sub(r"[\x00-\x1f\x7f]+", " ", str(name)).strip()[:NAME_MAX] or "Canopy Audio"
    return f"""// Written by Canopy Audio — changes here are overwritten. Use the web page (Sources -> Casting).
general = {{
\tname = {_q(name)};
\tpassword = {_q(password)};
\toutput_backend = "pipewire";
\tmdns_backend = "avahi";
\tport = 7000;
\tudp_port_base = {int(udp_base)};
\tudp_port_range = {int(udp_range)};
}};

sessioncontrol = {{
\trun_this_before_entering_active_state = {_q(hook + " airplay start")};
\trun_this_after_exiting_active_state = {_q(hook + " airplay end")};
\tactive_state_timeout = 3.0;
\twait_for_completion = "no";
\tallow_session_interruption = "yes";
}};

metadata = {{
\tenabled = "yes";
\tinclude_cover_art = "yes";
\tpipe_name = {_q(metadata_pipe)};
}};
"""


def parse_metadata(lines):
    """Yield (type, code, data) from shairport-sync's metadata pipe (XML-ish items, one field per line)."""
    buf = ""
    for line in lines:
        buf += line if isinstance(line, str) else line.decode("utf-8", "replace")
        while "</item>" in buf:
            item, buf = buf.split("</item>", 1)
            t = re.search(r"<type>([0-9a-f]{8})</type>", item)
            c = re.search(r"<code>([0-9a-f]{8})</code>", item)
            if not t or not c:
                continue
            d = re.search(r"<data encoding=\"base64\">\s*([A-Za-z0-9+/=\s]*)</data>", item)
            try:
                data = base64.b64decode(d.group(1)) if d else b""
                yield bytes.fromhex(t.group(1)).decode(), bytes.fromhex(c.group(1)).decode("latin-1"), data
            except (ValueError, UnicodeDecodeError):
                continue


class AirPlay:
    def __init__(self, engine, data_dir="/var/lib/streamer", binary="/usr/local/bin/shairport-sync",
                 run_dir="/run/streamer", hook=HOOK):
        self.engine = engine
        self.binary = binary
        self.conf = os.path.join(data_dir, "airplay.conf")
        self.pw_file = os.path.join(data_dir, "airplay-password")
        self.pipe = os.path.join(run_dir, "shairport-metadata")
        self.log = os.path.join(data_dir, "logs", "airplay.log")
        self.hook = hook
        self.proc = None
        self.last_start = 0.0
        self._nq = (0.0, False)
        self._meta = {}
        self.error = ""

    # ---- state
    def nqptp_running(self):
        t, ok = self._nq
        if time.time() - t > 30:
            try:
                env = {k: v for k, v in os.environ.items() if k != "NOTIFY_SOCKET"}   # not our watchdog's business
                ok = subprocess.run(["systemctl", "is-active", "--quiet", "nqptp"], timeout=5, env=env).returncode == 0
            except (OSError, subprocess.SubprocessError):
                ok = False
            self._nq = (time.time(), ok)
        return ok

    def available(self):
        return os.path.isfile(self.binary) and os.access(self.binary, os.X_OK) and self.nqptp_running()

    def password(self):
        try:
            with open(self.pw_file) as f:
                return f.read().strip()
        except OSError:
            return ""

    def set_password(self, pw):
        fd = os.open(self.pw_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(pw)
        os.chmod(self.pw_file, 0o600)
        self.apply()

    def should_run(self):
        return bool(self.engine.config.data.get("cast_enabled")) and bool(self.password()) and self.available()

    def alive(self):
        return self.proc is not None and self.proc.poll() is None

    def active(self):
        return None             # a session can't outlive the engine: shairport-sync is our child

    # ---- control
    def write_conf(self):
        text = render_conf(self.engine.config.data.get("device_name") or "Canopy Audio", self.password(),
                           self.hook, metadata_pipe=self.pipe)
        fd = os.open(self.conf, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(text)
        os.chmod(self.conf, 0o600)

    def apply(self):
        """Settings changed (name, password, on/off): rewrite the config and restart if running."""
        self.stop()
        self.last_start = 0.0

    def stop(self):
        p, self.proc = self.proc, None
        if p is not None and p.poll() is None:
            p.terminate()
            try:
                p.wait(timeout=5)
            except Exception:
                p.kill()

    def disconnect(self):
        """Drop the phone's session (Stop cast): restart shairport-sync."""
        self.stop()
        self.last_start = 0.0

    def start(self):
        self.write_conf()
        os.makedirs(os.path.dirname(self.log), exist_ok=True)
        os.makedirs(os.path.dirname(self.pipe), exist_ok=True)
        logf = open(self.log, "ab")
        self.proc = subprocess.Popen([self.binary, "-c", self.conf], stdout=logf, stderr=subprocess.STDOUT,
                                     stdin=subprocess.DEVNULL)
        self.start_metadata_reader()

    def tick(self, now=None):
        now = time.time() if now is None else now
        want = self.should_run()
        if not want:
            if self.alive():
                self.stop()
            return
        if not self.alive() and now - self.last_start >= 10:
            self.last_start = now
            try:
                self.start()
                self.error = ""
            except OSError as e:
                self.error = f"AirPlay couldn't start: {e}"

    # ---- metadata
    def start_metadata_reader(self):
        threading.Thread(target=self._read_pipe, daemon=True).start()

    def _read_pipe(self):
        proc = self.proc
        for _ in range(50):                       # shairport-sync creates the FIFO when it starts
            if os.path.exists(self.pipe):
                break
            time.sleep(0.2)
        while proc is self.proc and proc is not None and proc.poll() is None:
            try:
                with open(self.pipe, "rb") as f:
                    for t, c, d in parse_metadata(f):
                        self.handle_meta(t, c, d)
            except OSError:
                time.sleep(2)

    def handle_meta(self, t, c, d):
        m = self._meta
        if (t, c) == ("ssnc", "snam"):
            m["device"] = d.decode("utf-8", "replace")[:80]
        elif (t, c) == ("core", "minm"):
            m["title"] = d.decode("utf-8", "replace")[:200]
        elif (t, c) == ("core", "asar"):
            m["artist"] = d.decode("utf-8", "replace")[:200]
        elif (t, c) == ("ssnc", "pbeg"):          # play stream begins: a backup to the session hook
            self.engine.cmdq.put({"action": "cast_event", "kind": "airplay", "state": "start"})
        elif (t, c) == ("ssnc", "pend"):          # play stream ended
            self.engine.cmdq.put({"action": "cast_event", "kind": "airplay", "state": "end"})
        elif (t, c) == ("ssnc", "PICT") and d:
            self.engine.cmdq.put({"action": "cast_meta", "kind": "airplay", "art_bytes": d})
        elif (t, c) in (("ssnc", "mden"), ("ssnc", "pcen")):        # end of a metadata bundle
            msg = {"action": "cast_meta", "kind": "airplay"}
            if m.get("device"):
                msg["device"] = m["device"]
            if m.get("title") or m.get("artist"):
                msg["track"] = {"title": m.get("title", ""), "artist": m.get("artist", "")}
            self.engine.cmdq.put(msg)
STREAMER_EOF_AIRPLAY_PY
cat > /opt/streamer/bt.py <<'STREAMER_EOF_BT_PY'
"""Canopy Audio — Bluetooth casting (A2DP sink) with manual connect.

Phones are paired but never trusted, so BlueZ asks our agent before every connection:
  - new phones can pair only while an admin's pairing window (120 s) is open
  - phones that are already paired connect whenever casting is on, and take over the speakers
  - casting off: nothing connects (the adapter is powered off)
Only the A2DP audio-sink service is allowed, so phone calls never come out of the speakers. A phone that
sends no audio for 5 minutes is disconnected.

The D-Bus side runs in its own thread with its own asyncio loop and polls BlueZ every 2 s. Any failure
there is logged once and switches Bluetooth casting off; it never reaches the engine loop.
"""
import asyncio
import inspect
import logging
import re
import threading
import time

log = logging.getLogger("streamer")

WINDOW = 120
IDLE_LIMIT = 300
NAME_MAX = 50
A2DP_SINK = "0000110b-0000-1000-8000-00805f9b34fb"
A2DP_GENERIC = "0000110d-0000-1000-8000-00805f9b34fb"   # BlueZ authorizes incoming A2DP under this (a2dp.c)
AVRCP = ("0000110c-0000-1000-8000-00805f9b34fb", "0000110e-0000-1000-8000-00805f9b34fb",
         "0000110f-0000-1000-8000-00805f9b34fb")
ADDR_RE = re.compile(r"^[0-9A-F]{2}(:[0-9A-F]{2}){5}$")


def adapter_alias(name):
    name = re.sub(r"[\x00-\x1f\x7f]+", "", str(name or "")).strip()
    return name[:NAME_MAX] or "Canopy Audio"


class Windows:
    def __init__(self, length=WINDOW):
        self.length = length
        self.pair_until = 0.0
        self.connect_until = 0.0

    def open_pair(self, now):
        self.pair_until = now + self.length

    def open_connect(self, now):
        self.connect_until = now + self.length

    def pair_allowed(self, now):
        return now < self.pair_until

    def connect_allowed(self, now):
        return now < self.connect_until or self.pair_allowed(now)

    def remaining(self, now):
        return {"pair": max(0, int(self.pair_until - now)),
                "connect": max(0, int(max(self.connect_until, self.pair_until) - now))}


class IdleTracker:
    def __init__(self, limit=IDLE_LIMIT):
        self.limit = limit
        self.last = {}

    def connected(self, addr, now):
        self.last.setdefault(addr, now)

    def audio(self, addr, now):
        self.last[addr] = now

    def dropped(self, addr):
        self.last.pop(addr, None)

    def expired(self, now):
        return [a for a, t in self.last.items() if now - t > self.limit]


class AgentPolicy:
    """Who may do what. Music and remote-control only; calls (HFP/HSP) are always refused.
    Paired phones connect whenever casting is on; anything else only inside a window from the web page."""

    def __init__(self, windows, now=time.time, paired=lambda device: False, enabled=lambda: True):
        self.windows = windows
        self.now = now
        self.paired = paired
        self.enabled = enabled

    def may_pair(self):
        return self.windows.pair_allowed(self.now())

    def may_connect(self, uuid, device=None):
        uuid = (uuid or "").lower()
        if not (uuid in (A2DP_SINK, A2DP_GENERIC) or uuid in AVRCP):
            return False
        if self.windows.connect_allowed(self.now()):
            return True
        return bool(device) and self.enabled() and self.paired(device)


class BluetoothManager:
    def __init__(self, engine, bus_factory=None, poll=2.0):
        self.engine = engine
        self.windows = Windows()
        self.idle = IdleTracker()
        self.policy = AgentPolicy(self.windows,
                                  paired=lambda d: any(x["path"] == d for x in self._devices),
                                  enabled=lambda: bool(self.engine.config.data.get("cast_enabled")))
        self.bus_factory = bus_factory
        self.poll = poll
        self.error = ""
        self.adapter = None
        self._devices = []
        self._casting = None
        self._no_adapter_logged = False
        self._pending = []
        self._lock = threading.Lock()
        self._thread = None

    # ---- called from the engine / web page
    def available(self):
        return self.adapter is not None and not self.error

    def tick(self):
        pass                                     # works in its own thread

    def apply(self):
        pass                                     # name / on-off are re-read every poll

    def active(self):
        return ("bluetooth", self._casting_name) if self._casting else None

    def pair_open(self):
        self.windows.open_pair(time.time())

    def connect_open(self):
        self.windows.open_connect(time.time())

    def forget(self, address):
        for d in self._devices:
            if d["address"] == address:
                with self._lock:
                    self._pending.append(("remove", self.adapter, d["path"]))
                return True
        return False

    def disconnect_active(self):
        if self._casting:
            with self._lock:
                self._pending.append(("disconnect", self._casting))

    def devices(self):
        return [dict(d) for d in self._devices]

    def status(self):
        return {"available": self.available(), "error": self.error, "devices": self.devices(),
                "windows": self.windows.remaining(time.time())}

    # ---- decisions (pure: BlueZ objects in, actions out)
    def process(self, objs, now):
        ad = next((p for p, i in objs.items() if "org.bluez.Adapter1" in i), None)
        self.adapter = ad
        if ad is None:
            if not self._no_adapter_logged:
                log.warning("No Bluetooth adapter found; Bluetooth casting is unavailable")
                self._no_adapter_logged = True
            self._devices = []
            return []
        cfg = self.engine.config.data
        enabled = bool(cfg.get("cast_enabled"))
        a = objs[ad]["org.bluez.Adapter1"]
        acts = []
        with self._lock:
            acts += self._pending
            self._pending = []
        want_alias = adapter_alias(cfg.get("device_name"))
        if a.get("Alias") != want_alias:
            acts.append(("adapter", ad, {"Alias": want_alias}))
        if bool(a.get("Powered")) != enabled:
            acts.append(("adapter", ad, {"Powered": enabled}))
        want_disc = enabled and self.windows.pair_allowed(now)
        if bool(a.get("Discoverable")) != want_disc or bool(a.get("Pairable")) != want_disc:
            acts.append(("adapter", ad, {"Discoverable": want_disc, "Pairable": want_disc}))

        devices, names = [], {}
        for p, ifs in objs.items():
            d = ifs.get("org.bluez.Device1")
            if not d or not p.startswith(ad + "/"):
                continue
            names[p] = d.get("Alias") or d.get("Address") or "a phone"
            if d.get("Paired"):
                devices.append({"address": d.get("Address", ""), "name": names[p],
                                "connected": bool(d.get("Connected")), "path": p})
            if d.get("Trusted"):
                acts.append(("untrust", p))
            if d.get("Connected"):
                self.idle.connected(p, now)
            else:
                self.idle.dropped(p)
        self._devices = devices

        playing = None
        for p, ifs in objs.items():
            t = ifs.get("org.bluez.MediaTransport1")
            if t and t.get("State") == "active" and t.get("Device") in names:
                playing = t["Device"]
                self.idle.audio(playing, now)
        if playing and playing != self._casting:
            self._casting, self._casting_name = playing, names[playing]
            acts.append(("cast", "start", names[playing]))
        elif not playing and self._casting:
            self._casting = None
            acts.append(("cast", "end", None))
        for p in self.idle.expired(now):
            acts.append(("disconnect", p))
            self.idle.dropped(p)
        return acts

    # ---- D-Bus side
    def start(self, block=False):
        if block:
            self._run()
        else:
            self._thread = threading.Thread(target=self._run, daemon=True, name="bluetooth")
            self._thread.start()

    def _run(self):
        try:
            asyncio.run(self._main())
        except Exception as e:                    # never let Bluetooth problems reach the engine
            self.error = str(e) or e.__class__.__name__
            self.adapter = None
            log.warning(f"Bluetooth casting unavailable: {self.error}")

    async def _bus(self):
        if self.bus_factory:
            b = self.bus_factory()
            return await b if inspect.isawaitable(b) else b
        from dbus_fast import BusType
        from dbus_fast.aio import MessageBus
        return await MessageBus(bus_type=BusType.SYSTEM).connect()

    async def _main(self):
        from dbus_fast import Variant
        bus = await self._bus()
        agent = make_agent(self.policy)
        bus.export("/canopy/agent", agent)
        root = bus.get_proxy_object("org.bluez", "/", await bus.introspect("org.bluez", "/"))
        om = root.get_interface("org.freedesktop.DBus.ObjectManager")
        am = bus.get_proxy_object("org.bluez", "/org/bluez", await bus.introspect("org.bluez", "/org/bluez"))
        agents = am.get_interface("org.bluez.AgentManager1")
        await agents.call_register_agent("/canopy/agent", "NoInputNoOutput")
        await agents.call_request_default_agent("/canopy/agent")
        proxies = {}

        async def iface(path, name):
            if path not in proxies:
                proxies[path] = bus.get_proxy_object("org.bluez", path, await bus.introspect("org.bluez", path))
            return proxies[path].get_interface(name)

        while True:
            raw = await om.call_get_managed_objects()
            objs = {p: {i: {k: getattr(v, "value", v) for k, v in props.items()} for i, props in ifs.items()}
                    for p, ifs in raw.items()}
            for act in self.process(objs, time.time()):
                try:
                    if act[0] == "adapter":
                        props = await iface(act[1], "org.freedesktop.DBus.Properties")
                        for k, v in act[2].items():
                            await props.call_set("org.bluez.Adapter1", k,
                                                 Variant("s" if isinstance(v, str) else "b", v))
                    elif act[0] == "untrust":
                        props = await iface(act[1], "org.freedesktop.DBus.Properties")
                        await props.call_set("org.bluez.Device1", "Trusted", Variant("b", False))
                    elif act[0] == "disconnect":
                        await (await iface(act[1], "org.bluez.Device1")).call_disconnect()
                    elif act[0] == "remove":
                        await (await iface(act[1], "org.bluez.Adapter1")).call_remove_device(act[2])
                        proxies.pop(act[2], None)
                    elif act[0] == "cast":
                        msg = {"action": "cast_event", "kind": "bluetooth", "state": act[1]}
                        if act[2]:
                            msg["device"] = act[2]
                        self.engine.cmdq.put(msg)
                except Exception as e:
                    log.info(f"bluetooth: {act[0]} failed: {e}")
            await asyncio.sleep(self.poll)


def make_agent(policy):
    from dbus_fast import DBusError
    from dbus_fast.service import ServiceInterface, method

    def reject():
        raise DBusError("org.bluez.Error.Rejected", "Bluetooth isn't open for new connections on this box")

    class Agent(ServiceInterface):
        def __init__(self):
            super().__init__("org.bluez.Agent1")

        @method()
        def Release(self):
            pass

        @method()
        def RequestPinCode(self, device: "o") -> "s":
            reject()

        @method()
        def DisplayPinCode(self, device: "o", pincode: "s"):
            pass

        @method()
        def RequestPasskey(self, device: "o") -> "u":
            reject()

        @method()
        def DisplayPasskey(self, device: "o", passkey: "u", entered: "q"):
            pass

        @method()
        def RequestConfirmation(self, device: "o", passkey: "u"):
            if not policy.may_pair():
                reject()

        @method()
        def RequestAuthorization(self, device: "o"):
            if not policy.may_pair():
                reject()

        @method()
        def AuthorizeService(self, device: "o", uuid: "s"):
            if not policy.may_connect(uuid, device):
                reject()

        @method()
        def Cancel(self):
            pass

    return Agent()
STREAMER_EOF_BT_PY

cat > /opt/streamer/ui.py <<'STREAMER_EOF_UI_PY'
#!/usr/bin/env python3
"""Streamer web UI (Flask). Thin front end over the engine's localhost control API."""
import functools
import io
import ipaddress
import json
import os
import random
import re
import secrets
import shutil
import socket
import subprocess
import threading
import time

import requests

from art import ArtCache
import radio_search
import updates
from flask import (Flask, abort, flash, g, jsonify, redirect, render_template, request,
                   send_file, session, url_for)
from urllib.parse import urljoin, urlparse
from werkzeug.security import check_password_hash, generate_password_hash

DATA = os.environ.get("STREAMER_DATA", "/var/lib/streamer")
VERSION_RE = updates.VERSION_RE
REPO_RE = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")


def read_version(path):
    """The installed Canopy version from /opt/streamer/VERSION, or "unknown" if missing or garbled."""
    try:
        with open(path, errors="replace") as f:
            v = f.read().strip()
    except OSError:
        return "unknown"
    return v if VERSION_RE.fullmatch(v) else "unknown"


def read_repo(path):
    try:
        with open(path) as f:
            r = f.read().strip()
    except OSError:
        r = ""
    return r if REPO_RE.fullmatch(r) else "dijon-tech/canopyaudio"


APP_VERSION = read_version(os.environ.get("CANOPY_VERSION_FILE", "/opt/streamer/VERSION"))
APP_REPO = read_repo(os.environ.get("CANOPY_REPO_FILE", "/opt/streamer/REPO"))
ENGINE = "http://127.0.0.1:" + os.environ.get("STREAMER_API_PORT", "8701")
UI_FILE = os.path.join(DATA, "ui.json")
YT_COOKIES = os.path.join(DATA, "yt-cookies.txt")
LABELS = {"spotify": "Spotify", "pandora": "Pandora", "radio": "Internet Radio", "ytmusic": "YouTube Music",
          "mediaserver": "Media Server", "local": "Local Library"}


UI_LOCK = threading.RLock()
USERNAME_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{1,31}$")
MIN_PW = 8


def save_ui(ui):
    with UI_LOCK:
        tmp = UI_FILE + ".tmp"
        with open(tmp, "w") as f:
            json.dump(ui, f, indent=1)
        os.chmod(tmp, 0o600)
        os.replace(tmp, UI_FILE)


def load_ui():
    """ui.json holds the session secret and the web UI accounts:
       {"secret_key": ..., "users": {"name": {"hash", "admin": bool, "v": session-version, "created"}}}"""
    with UI_LOCK:
        try:
            with open(UI_FILE) as f:
                ui = json.load(f)
        except (OSError, ValueError):
            ui = {}
        changed = False
        if not ui.get("secret_key"):
            ui["secret_key"] = secrets.token_hex(32)
            changed = True
        if ui.get("password_hash") and not ui.get("users"):      # pre-2.0 single password -> user "admin"
            ui["users"] = {"admin": {"hash": ui["password_hash"], "admin": True, "v": secrets.token_hex(8),
                                     "created": time.time()}}
            changed = True
        if "password_hash" in ui and ui.get("users"):
            del ui["password_hash"]
            changed = True
        ui.setdefault("users", {})
        if changed:
            save_ui(ui)
        return ui


def new_user_record(password, admin):
    return {"hash": generate_password_hash(password), "admin": bool(admin), "v": secrets.token_hex(8),
            "created": time.time()}


def admin_count(ui):
    return sum(1 for u in ui["users"].values() if u.get("admin"))


UI_PORT = int(os.environ.get("STREAMER_UI_PORT", "80"))
MDNS_FILE = os.path.join(DATA, "mdns-name")                 # read by streamer-mdns (root) every few seconds
MDNS_STATE = "/run/streamer-mdns/state.json"                # what streamer-mdns is announcing right now
MDNS_RE = re.compile(r"^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$")
_ADDR = {"t": 0, "v": None}


def mdns_name():
    """Friendly .local name ('' = none). The file wins; the installer's env value is the fallback."""
    try:
        with open(MDNS_FILE) as f:
            n = f.read().strip().lower()
    except OSError:
        n = os.environ.get("STREAMER_MDNS_NAME", "music").strip().lower()
    return "" if n in ("", "none", "-") else n


def mdns_state():
    try:
        with open(MDNS_STATE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def primary_ip():
    """This box's LAN IPv4 (the address the default route leaves from). No packet is actually sent."""
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("192.0.2.1", 9))
            return s.getsockname()[0]
        finally:
            s.close()
    except OSError:
        pass
    try:
        out = subprocess.run(["hostname", "-I"], capture_output=True, text=True, timeout=3).stdout.split()
        return next((a for a in out if "." in a and not a.startswith("127.")), None)
    except Exception:
        return None


def box_addresses():
    """Web addresses people can type to reach this page; re-checked every 30 s so a new DHCP lease shows up."""
    now = time.time()
    if _ADDR["v"] is None or now - _ADDR["t"] > 30:
        port = "" if UI_PORT == 80 else f":{UI_PORT}"
        host = socket.gethostname().split(".")[0].lower()
        ip = primary_ip()
        names = []
        name = mdns_name()
        if name and name != host:
            names.append(f"http://{name}.local{port}/")
        names.append(f"http://{host}.local{port}/")
        _ADDR.update(t=now, v={"ip": ip, "ip_url": f"http://{ip}{port}/" if ip else None,
                               "names": names, "host": host})
    return _ADDR["v"]


# --------------------------------------------------------------------------- branding (name, logo, theme)
BRAND_FILE = os.path.join(DATA, "branding.json")
BRAND_DIR = os.path.join(DATA, "branding")                   # custom logo lives here; survives upgrades
STATIC_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "static")
HEX_RE = re.compile(r"^#[0-9a-fA-F]{6}$")
THEMES = {   # p = primary (buttons, active tab), a = accent (headings, highlights), base = background tint
    "gunmetal":  {"label": "Gunmetal",       "p": "#c0392b", "a": "#d6a33a", "base": "#8a9099"},
    "corporate": {"label": "Corporate Blue", "p": "#2563eb", "a": "#38bdf8", "base": "#4a6a96"},
    "forest":    {"label": "Forest",         "p": "#2f855a", "a": "#d4a72c", "base": "#5d7a64"},
    "royal":     {"label": "Royal Purple",   "p": "#7c3aed", "a": "#f472b6", "base": "#6b5f93"},
}
DEFAULT_NAME = "Canopy Audio"
MAX_LOGO_BYTES = 5 * 1024 * 1024
_BRAND = {"m": None, "v": None}
_CFG = {"m": None, "name": DEFAULT_NAME}


def load_brand():
    try:
        m = os.stat(BRAND_FILE).st_mtime
    except OSError:
        m = 0
    if _BRAND["m"] != m:
        b = {}
        if m:
            try:
                with open(BRAND_FILE) as f:
                    b = json.load(f)
            except (OSError, ValueError):
                b = {}
        b.setdefault("theme", "gunmetal")
        b.setdefault("custom", dict(THEMES["gunmetal"], label="Custom"))
        b.setdefault("logo_v", 0)
        _BRAND.update(m=m, v=b)
    return _BRAND["v"]


def save_brand(b):
    tmp = BRAND_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(b, f, indent=1)
    os.replace(tmp, BRAND_FILE)
    _BRAND["m"] = None


def device_name():
    """Device name = the engine's device_name (also the Spotify speaker name). Read straight from config.json."""
    path = os.path.join(DATA, "config.json")
    try:
        m = os.stat(path).st_mtime
        if _CFG["m"] != m:
            with open(path) as f:
                _CFG.update(m=m, name=(json.load(f).get("device_name") or DEFAULT_NAME))
    except (OSError, ValueError):
        pass
    return _CFG["name"]


def theme_colors(b=None):
    b = b or load_brand()
    t = b["custom"] if b["theme"] == "custom" else THEMES.get(b["theme"], THEMES["gunmetal"])
    return {k: t[k] for k in ("p", "a", "base")}


def custom_logo():
    p = os.path.join(BRAND_DIR, "logo.png")
    return p if os.path.isfile(p) else None


def brand_ctx():
    b = load_brand()
    v = b.get("logo_v", 0) if custom_logo() else 0
    return {"name": device_name(), "logo": f"/brand/logo.png?v={v}", "favicon": f"/brand/favicon.png?v={v}",
            "custom_logo": bool(custom_logo())}


def process_logo(data):
    """Validate and normalise an uploaded/fetched logo: trim transparent edges, keep its shape, cap the size,
       and make a square favicon. Raises ValueError with a friendly message."""
    from PIL import Image, UnidentifiedImageError
    warn = None
    try:
        im = Image.open(io.BytesIO(data))
        im.verify()                                   # reject truncated / non-image data
        im = Image.open(io.BytesIO(data))
        if im.width * im.height > 40_000_000:
            raise ValueError("that image is too large (over 40 megapixels)")
        im = im.convert("RGBA")
    except (UnidentifiedImageError, OSError, Image.DecompressionBombError):
        raise ValueError("that file isn't a picture this box can read — use PNG, JPG, WEBP or GIF")
    alpha = im.getchannel("A")
    bbox = alpha.getbbox() or (0, 0, im.width, im.height)
    if alpha.getextrema()[0] < 255:          # has a transparent background: content touching an edge = probably cropped
        solid = alpha.point(lambda a: 255 if a > 40 else 0).getbbox()
        if solid and (solid[0] == 0 or solid[1] == 0 or solid[2] == im.width or solid[3] == im.height):
            warn = ("it touches the edge of the picture, so the original file may already be cut off. "
                    "If it looks cropped, try a different copy (the company's website or press page usually has the full logo)")
    im = im.crop(bbox)
    if im.width < 16 or im.height < 16:
        raise ValueError("that image is too small to use as a logo")
    logo = im.copy()
    logo.thumbnail((960, 320), Image.LANCZOS)        # header/login show it by height; wide wordmarks stay wide
    side = max(im.size)
    sq = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    sq.paste(im, ((side - im.width) // 2, (side - im.height) // 2))
    os.makedirs(BRAND_DIR, exist_ok=True)
    for img, name in ((logo, "logo.png"), (sq.resize((64, 64), Image.LANCZOS), "favicon.png")):
        tmp = os.path.join(BRAND_DIR, name + ".tmp")
        img.save(tmp, "PNG", optimize=True)
        os.replace(tmp, os.path.join(BRAND_DIR, name))
    b = load_brand()
    b["logo_v"] = int(time.time())
    save_brand(b)
    return warn


def public_host(host):
    """True if every address the host resolves to is on the public internet (no fetching from this box's LAN)."""
    try:
        infos = socket.getaddrinfo(host, None)
    except OSError:
        return False
    for info in infos:
        ip = ipaddress.ip_address(info[4][0])
        if not ip.is_global:
            return False
    return bool(infos)


def fetch_image(url):
    for _ in range(4):                                # follow up to 3 redirects, checking each hop
        u = urlparse(url)
        if u.scheme not in ("http", "https") or not u.hostname:
            raise ValueError("enter a link that starts with http:// or https://")
        if not public_host(u.hostname):
            raise ValueError("that address isn't on the public internet")
        r = requests.get(url, stream=True, timeout=10, allow_redirects=False,
                         headers={"User-Agent": "Mozilla/5.0 (CanopyAudio logo fetch)", "Accept": "image/*,*/*;q=0.5"})
        if r.is_redirect and r.headers.get("location"):
            url = urljoin(url, r.headers["location"])
            r.close()
            continue
        if r.status_code != 200:
            raise ValueError(f"the site answered HTTP {r.status_code}")
        ctype = r.headers.get("content-type", "").split(";")[0].strip().lower()
        if ctype in ("text/html", "application/xhtml+xml"):
            raise ValueError("that link is a web page, not an image. Right-click the picture and choose "
                             "“Copy image address”, then paste that")
        data = b""
        for chunk in r.iter_content(65536):
            data += chunk
            if len(data) > MAX_LOGO_BYTES:
                raise ValueError("that image is over 5 MB")
        return data
    raise ValueError("too many redirects")


app = Flask(__name__, template_folder=os.path.join(os.path.dirname(os.path.abspath(__file__)), "templates"))
app.secret_key = load_ui()["secret_key"]
app.config.update(SESSION_COOKIE_HTTPONLY=True, SESSION_COOKIE_SAMESITE="Lax",
                  PERMANENT_SESSION_LIFETIME=60 * 60 * 24 * 30, MAX_CONTENT_LENGTH=500 * 1024 * 1024)   # one song per upload request


# --------------------------------------------------------------------------- engine calls
def eng_status():
    try:
        return requests.get(ENGINE + "/status", timeout=5).json()
    except Exception:
        return None


def eng(action, timeout=30, **kw):
    try:
        return requests.post(ENGINE + "/cmd", json=dict(action=action, **kw), timeout=timeout).json()
    except Exception as e:
        return {"ok": False, "error": f"engine unreachable: {e}"}


def flash_result(r, ok_msg=None):
    if r.get("ok"):
        if ok_msg:
            flash(ok_msg, "ok")
    else:
        flash(r.get("error") or r.get("msg") or "failed", "err")


# --------------------------------------------------------------------------- auth + csrf
def current_user():
    """Logged-in user record, or None. A deleted user, a password reset or a role change ends old sessions
    (the record's "v" no longer matches the one stored in the session cookie)."""
    name = session.get("user")
    if not name:
        return None
    rec = load_ui()["users"].get(name)
    if not rec or rec.get("v") != session.get("v"):
        return None
    g.user, g.is_admin = name, bool(rec.get("admin"))
    return rec


def login_required(fn):
    @functools.wraps(fn)
    def wrap(*a, **kw):
        if current_user() is None:
            session.pop("user", None)
            if request.path.startswith("/api/"):
                return jsonify({"ok": False, "error": "login required"}), 401
            return redirect(url_for("login", next=request.path))
        return fn(*a, **kw)
    return wrap


def admin_required(fn):
    @functools.wraps(fn)
    @login_required
    def wrap(*a, **kw):
        if not g.is_admin:
            if request.path.startswith("/api/") or request.headers.get("X-Requested-With") == "fetch":
                return jsonify({"ok": False, "error": "admin only"}), 403
            flash("That's for admins only — ask an admin.", "err")
            return redirect(url_for("dashboard"))
        return fn(*a, **kw)
    return wrap


@app.context_processor
def inject_user():
    return {"me": g.get("user"), "is_admin": g.get("is_admin", False), "addr": box_addresses(),
            "brand": brand_ctx(), "theme": theme_colors(), "app_version": APP_VERSION,
            "update_dot": bool(g.get("is_admin")) and update_available()}


def csrf_token():
    if "csrf" not in session:
        session["csrf"] = secrets.token_hex(16)
    return session["csrf"]


app.jinja_env.globals["csrf_token"] = csrf_token
app.jinja_env.globals["LABELS"] = LABELS
app.jinja_env.globals["SRC_KEYS"] = ["spotify", "pandora", "radio", "ytmusic", "mediaserver", "local"]


@app.before_request
def check_csrf():
    if request.method == "POST" and request.endpoint != "login":
        tok = request.headers.get("X-CSRF") or request.form.get("csrf")
        if not tok or tok != session.get("csrf"):
            abort(400, "bad CSRF token — reload the page")


@app.route("/login", methods=["GET", "POST"])
def login():
    ui = load_ui()
    if request.method == "POST":
        name = request.form.get("username", "").strip().lower()
        rec = ui["users"].get(name)
        if rec and check_password_hash(rec["hash"], request.form.get("password", "")):
            session.clear()
            session.update(user=name, v=rec["v"])
            session.permanent = True
            nxt = request.args.get("next", "/")
            return redirect(nxt if nxt.startswith("/") and not nxt.startswith("//") else "/")
        time.sleep(1.5)
        flash("Wrong username or password", "err")
    return render_template("login.html", no_users=not ui["users"])


@app.route("/logout")
def logout():
    session.clear()
    return redirect(url_for("login"))


# --------------------------------------------------------------------------- pages
@app.route("/")
@login_required
def dashboard():
    return render_template("dashboard.html", st=eng_status())


@app.route("/api/status")
@login_required
def api_status():
    st = eng_status()
    return jsonify(st or {"error": "engine unreachable"})


USER_ACTIONS = {"play", "pause", "resume", "toggle", "stop", "next", "prev", "set_volume", "volume_step",
                "set_playlist", "set_shuffle"}   # anyone logged in
ADMIN_ACTIONS = {"set_priority", "set_enabled", "test_source"}                         # admins only


@app.route("/api/cmd", methods=["POST"])
@login_required
def api_cmd():
    body = request.get_json(force=True, silent=True) or {}
    action = body.pop("action", "")
    if action not in USER_ACTIONS | ADMIN_ACTIONS:
        return jsonify({"ok": False, "error": "not allowed"}), 400
    if action in ADMIN_ACTIONS and not g.is_admin:
        return jsonify({"ok": False, "error": "only an admin can do that"}), 403
    return jsonify(eng(action, timeout=150 if action == "test_source" else 30, **body))


def src_url(key):
    return url_for("sources") + "#" + (key if key in LABELS else "")


@app.route("/sources")
@login_required
def sources():
    """Everything about each source on one page: status, account, playlists/stations and (offline) the songs."""
    tracks = offline_tracks()
    try:
        free = shutil.disk_usage(OFFLINE_DIR).free
    except OSError:
        free = 0
    return render_template("sources.html", st=eng_status(), cfg=read_config(), tracks=tracks,
                           total=sum(t["size"] for t in tracks), free=free,
                           uploaded=sum(1 for t in tracks if t["uploaded"]), exts=sorted(MUSIC_EXT))


# old page addresses (bookmarks) land on the matching Sources tab
@app.route("/playlists")
@login_required
def playlists():
    return redirect(url_for("sources"))


@app.route("/accounts")
@login_required
def accounts():
    return redirect(src_url("spotify"))


@app.route("/music")
@login_required
def music():
    return redirect(src_url("local"))


def read_config():
    """Read playlists (names + refs) straight from config.json; secrets are not shown."""
    try:
        with open(os.path.join(DATA, "config.json")) as f:
            c = json.load(f)
        return {k: v.get("playlists", []) for k, v in c.get("sources", {}).items()}
    except (OSError, ValueError):
        return {}


@app.route("/playlists/add", methods=["POST"])
@admin_required
def playlist_add():
    f = request.form
    flash_result(eng("add_playlist", source=f["source"], name=f["name"], ref=f["ref"]),
                 f"Added '{f['name']}' to {LABELS.get(f['source'])}")
    return redirect(src_url(f["source"]))


@app.route("/radio/search")
@login_required
def radio_find():
    q = request.args.get("q", "").strip()
    if len(q) < 2:
        return jsonify({"ok": False, "error": "type at least 2 letters"}), 400
    try:
        res = radio_search.search(q, country=request.args.get("country", "US"))
    except radio_search.SearchUnavailable:
        return jsonify({"ok": False, "error": "The station directory isn't answering right now. Try again in a minute."}), 503
    return jsonify({"ok": True, "results": res})


@app.route("/radio/probe", methods=["POST"])
@login_required
def radio_probe():
    url = str((request.get_json(silent=True) or {}).get("url", ""))
    return jsonify(eng("radio_probe", timeout=20, url=url))


@app.route("/radio/add-found", methods=["POST"])
@admin_required
def radio_add_found():
    f = request.get_json(silent=True) or {}
    url = str(f.get("url", "")).strip()
    if not url.lower().startswith(("http://", "https://")):
        return jsonify({"ok": False, "error": "that station has no usable stream link"}), 400
    kw = {"source": "radio", "name": str(f.get("name", "")).strip()[:80] or url, "ref": url}
    if f.get("favicon"):
        kw["favicon"] = str(f["favicon"])[:500]
    r = eng("add_playlist", **kw)
    return jsonify(r), (200 if r.get("ok") else 400)


@app.route("/playlists/delete", methods=["POST"])
@admin_required
def playlist_delete():
    f = request.form
    flash_result(eng("delete_playlist", source=f["source"], index=int(f["index"])), "Removed")
    return redirect(src_url(f["source"]))


@app.route("/playlists/activate", methods=["POST"])
@login_required
def playlist_activate():
    f = request.form
    flash_result(eng("set_playlist", source=f["source"], index=int(f["index"])), "Playlist selected")
    return redirect(src_url(f["source"]))


@app.route("/playlists/radio-test")
@admin_required
def radio_test():
    r = eng("radio_test", timeout=300)
    return render_template("radio_test.html", r=r)


@app.route("/playlists/spotify-import", methods=["GET", "POST"])
@admin_required
def spotify_import():
    if request.method == "POST":
        added = 0
        for item in request.form.getlist("pick"):
            name, _, ref = item.partition("\t")
            if eng("add_playlist", source="spotify", name=name, ref=ref).get("ok"):
                added += 1
        flash(f"Imported {added} playlist(s)", "ok")
        return redirect(src_url("spotify"))
    r = eng("spotify_playlists", timeout=60)
    if not r.get("ok"):
        flash_result(r)
        return redirect(src_url("spotify"))
    existing = {p["ref"] for p in read_config().get("spotify", [])}
    return render_template("spotify_import.html", items=r["playlists"], existing=existing)


@app.route("/accounts/spotify/<what>", methods=["POST"])
@admin_required
def spotify_action(what):
    m = {"pair": ("spotify_pair", "Pairing started — follow the steps below"),
         "forget": ("spotify_forget_device", "Spotify login removed from this box")}
    if what not in m:
        abort(404)
    flash_result(eng(m[what][0]), m[what][1])
    return redirect(src_url("spotify"))


@app.route("/accounts/pandora", methods=["POST"])
@admin_required
def pandora_account():
    f = request.form
    r = eng("pandora_set_account", timeout=60, email=f.get("email", ""), password=f.get("password", ""),
            quality=f.get("quality", "high"))
    flash_result(r, r.get("msg"))
    if r.get("ok") and r.get("count") and not read_config().get("pandora"):
        return redirect(url_for("pandora_import"))      # first time: go straight to picking stations
    return redirect(src_url("pandora"))


@app.route("/accounts/pandora/forget", methods=["POST"])
@admin_required
def pandora_forget():
    flash_result(eng("pandora_forget"), "Pandora login removed from this box")
    return redirect(src_url("pandora"))


@app.route("/playlists/pandora-import", methods=["GET", "POST"])
@admin_required
def pandora_import():
    if request.method == "POST":
        added = 0
        for item in request.form.getlist("pick"):
            name, _, ref = item.partition("\t")
            if eng("add_playlist", source="pandora", name=name, ref=ref).get("ok"):
                added += 1
        flash(f"Imported {added} station(s)", "ok")
        return redirect(src_url("pandora"))
    r = eng("pandora_stations", timeout=60)
    if not r.get("ok"):
        flash_result(r)
        return redirect(src_url("pandora"))
    existing = {p["ref"] for p in read_config().get("pandora", [])}
    return render_template("pandora_import.html", items=r["stations"], existing=existing)


@app.route("/accounts/mediaserver", methods=["POST"])
@admin_required
def mediaserver_account():
    f = request.form
    r = eng("mediaserver_set_account", timeout=40, type=f.get("type", "subsonic"), url=f.get("url", ""),
            username=f.get("username", ""), password=f.get("password", ""))
    flash_result(r, r.get("msg"))
    if r.get("ok") and not read_config().get("mediaserver"):
        return redirect(url_for("mediaserver_import"))  # first time: go straight to picking what to play
    return redirect(src_url("mediaserver"))


@app.route("/accounts/mediaserver/forget", methods=["POST"])
@admin_required
def mediaserver_forget():
    flash_result(eng("mediaserver_forget"), "Media server login removed from this box")
    return redirect(src_url("mediaserver"))


@app.route("/accounts/mediaserver/options", methods=["POST"])
@admin_required
def mediaserver_options():
    f = request.form
    flash_result(eng("mediaserver_set_options", library=f.get("library", ""), quality=f.get("quality", "original"),
                     report_plays=f.get("report_plays") == "on"), "Saved")
    return redirect(src_url("mediaserver"))


@app.route("/playlists/mediaserver-import", methods=["GET", "POST"])
@admin_required
def mediaserver_import():
    if request.method == "POST":
        added = 0
        for item in request.form.getlist("pick"):
            name, _, ref = item.partition("\t")
            if eng("add_playlist", source="mediaserver", name=name, ref=ref).get("ok"):
                added += 1
        flash(f"Added {added} item(s)", "ok")
        return redirect(src_url("mediaserver"))
    r = eng("mediaserver_items", timeout=40)
    if not r.get("ok"):
        flash_result(r)
        return redirect(src_url("mediaserver"))
    existing = {p["ref"] for p in read_config().get("mediaserver", [])}
    return render_template("mediaserver_import.html", items=r["items"], existing=existing)


@app.route("/accounts/yt/cookies", methods=["POST"])
@admin_required
def yt_cookies():
    f = request.files.get("cookies")
    if not f or not f.filename:
        flash("Choose a cookies.txt file", "err")
        return redirect(src_url("ytmusic"))
    data = f.read(2 * 1024 * 1024 + 1)
    if len(data) > 2 * 1024 * 1024:
        flash("cookies.txt is too large", "err")
        return redirect(src_url("ytmusic"))
    if b"youtube.com" not in data:
        flash("That doesn't look like a Netscape cookies.txt with youtube.com cookies", "err")
        return redirect(src_url("ytmusic"))
    tmp = YT_COOKIES + ".tmp"
    with open(tmp, "wb") as out:
        out.write(data)
    os.chmod(tmp, 0o600)
    os.replace(tmp, YT_COOKIES)
    flash("YouTube cookies saved — next YouTube Music start will use them", "ok")
    return redirect(src_url("ytmusic"))


@app.route("/accounts/yt/cookies/delete", methods=["POST"])
@admin_required
def yt_cookies_delete():
    try:
        os.unlink(YT_COOKIES)
        flash("Cookies removed", "ok")
    except FileNotFoundError:
        pass
    return redirect(src_url("ytmusic"))


@app.route("/accounts/yt/update", methods=["POST"])
@admin_required
def yt_update():
    flash_result(eng("update_ytdlp"), "yt-dlp update started — check Logs in a minute")
    return redirect(src_url("ytmusic"))


# --------------------------------------------------------------------------- offline music (upload / manage)
OFFLINE_DIR = os.environ.get("STREAMER_OFFLINE_DIR", "/srv/music/offline")
ADS_DIR = os.environ.get("STREAMER_ADS_DIR", "/srv/music/ads")
UPLOAD_SUBDIR = "Uploaded"                  # browser uploads live here; the installer's USB re-sync leaves it alone
MUSIC_EXT = {".mp3", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".wav"}
MIN_FREE_BYTES = 1 << 30                    # always keep 1 GB free on the disk


def audio_magic_ok(head, ext):
    """Cheap sanity check that the bytes look like the audio format the extension claims."""
    sync = len(head) > 1 and head[0] == 0xFF and (head[1] & 0xE0) == 0xE0
    if ext in (".mp3", ".aac"):
        return head[:3] == b"ID3" or sync
    if ext == ".flac":
        return head[:4] == b"fLaC" or head[:3] == b"ID3"
    if ext in (".ogg", ".opus"):
        return head[:4] == b"OggS"
    if ext == ".wav":
        return head[:4] == b"RIFF" and head[8:12] == b"WAVE"
    if ext == ".m4a":
        return head[4:8] == b"ftyp"
    return False


def clean_name(name):
    name = (name or "").replace("\\", "/").rsplit("/", 1)[-1]
    name = "".join(c for c in name if ord(c) >= 32 and c not in '/:*?"<>|').strip().lstrip(".")
    stem, ext = os.path.splitext(name)
    stem = stem.strip()[:150]
    return (stem + ext.lower()) if stem else None


def offline_tracks():
    out = []
    root_b = os.fsencode(OFFLINE_DIR)
    for dirpath, _dirs, files in os.walk(root_b):
        for fn in files:
            if os.path.splitext(fn)[1].lower().decode(errors="replace") not in MUSIC_EXT:
                continue
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, root_b)
            try:
                st = os.stat(full)
            except OSError:
                continue
            parts = rel.split(b"/")
            out.append({"id": rel.hex(), "name": parts[-1].decode("utf-8", "replace"),
                        "folder": b"/".join(parts[:-1]).decode("utf-8", "replace"),
                        "uploaded": parts[0] == UPLOAD_SUBDIR.encode() and len(parts) > 1,
                        "size": st.st_size, "mtime": st.st_mtime})
    out.sort(key=lambda t: (not t["uploaded"], t["folder"].lower(), t["name"].lower()))
    return out


@app.template_filter("mb")
def mb(n):
    return f"{n / 1048576:.1f} MB" if n < 1 << 30 else f"{n / (1 << 30):.2f} GB"


def save_uploads(dest_dir, files):
    """Validate and save uploaded audio files into dest_dir. Returns (saved names, error texts, saved paths)."""
    saved, errors, new_paths = [], [], []
    try:
        os.makedirs(dest_dir, exist_ok=True)
    except OSError as e:
        errors.append(f"can't create upload folder: {e}")
    for f in ([] if errors else files):
        name = clean_name(f.filename)
        ext = os.path.splitext(name or "")[1]
        if not name or ext not in MUSIC_EXT:
            errors.append(f"{f.filename or '?'}: not a supported audio file ({', '.join(sorted(MUSIC_EXT))})")
            continue
        head = f.stream.read(16)
        f.stream.seek(0)
        if not audio_magic_ok(head, ext):
            errors.append(f"{name}: doesn't look like a real {ext[1:].upper()} file")
            continue
        f.stream.seek(0, 2)
        size = f.stream.tell()
        f.stream.seek(0)
        if shutil.disk_usage(dest_dir).free - size < MIN_FREE_BYTES:
            errors.append(f"{name}: not enough disk space (keeping 1 GB free)")
            continue
        stem, base, n = os.path.splitext(name)[0], name, 2
        while os.path.exists(os.path.join(dest_dir, base)):
            base = f"{stem} ({n}){ext}"
            n += 1
        final = os.path.join(dest_dir, base)
        tmp = os.path.join(dest_dir, f".part-{secrets.token_hex(6)}")
        try:
            f.save(tmp)
            os.chmod(tmp, 0o644)
            os.replace(tmp, final)
        except OSError as e:
            errors.append(f"{name}: save failed ({e})")
            try:
                os.unlink(tmp)
            except OSError:
                pass
            continue
        saved.append(base)
        new_paths.append(final)
    return saved, errors, new_paths


@app.route("/music/upload", methods=["POST"])
@login_required
def music_upload():
    wants_json = request.headers.get("X-Requested-With") == "fetch"
    saved, errors, new_paths = save_uploads(os.path.join(OFFLINE_DIR, UPLOAD_SUBDIR), request.files.getlist("files"))
    if new_paths:
        eng("local_added", paths=new_paths)
    if wants_json:
        return jsonify({"ok": not errors, "saved": saved, "errors": errors})
    if saved:
        flash(f"Uploaded {len(saved)} song(s)", "ok")
    for e in errors:
        flash(e, "err")
    return redirect(src_url("local"))


# --------------------------------------------------------------------------- store ads (admin)
def ads_page_data():
    """Ad settings and library as the engine keeps them in config.json."""
    try:
        with open(os.path.join(DATA, "config.json")) as f:
            c = json.load(f)
    except (OSError, ValueError):
        c = {}
    c = c if isinstance(c, dict) else {}
    items = c.get("ads_items") if isinstance(c.get("ads_items"), dict) else {}

    def num(v, d):
        return v if isinstance(v, (int, float)) and not isinstance(v, bool) else d
    rows = []
    for name, it in items.items():
        if not isinstance(it, dict):
            continue
        lp = it.get("last_played")
        rows.append({"name": name, "enabled": it.get("enabled") is True, "pos": num(it.get("pos"), 0),
                     "trim_db": int(num(it.get("trim_db"), 0)), "plays": int(num(it.get("plays"), 0)),
                     "last_played": time.strftime("%b %d, %H:%M", time.localtime(lp))
                     if isinstance(lp, (int, float)) and not isinstance(lp, bool) else None})
    rows.sort(key=lambda r: (r["pos"], r["name"].lower()))
    settings = {"enabled": c.get("ads_enabled") is True,
                "interval": int(num(c.get("ads_interval_minutes"), 15)),
                "order": c.get("ads_order") if c.get("ads_order") in ("in_order", "shuffle") else "in_order",
                "timing": c.get("ads_timing") if c.get("ads_timing") in ("song_end", "interval") else "song_end"}
    return settings, rows


@app.route("/ads")
@admin_required
def ads_page():
    settings, rows = ads_page_data()
    try:
        free = shutil.disk_usage(ADS_DIR if os.path.isdir(ADS_DIR) else "/").free
    except OSError:
        free = 0
    return render_template("ads.html", st=eng_status(), ads_settings=settings, ads=rows, free=free,
                           exts=sorted(MUSIC_EXT))


@app.route("/ads/upload", methods=["POST"])
@admin_required
def ads_upload():
    wants_json = request.headers.get("X-Requested-With") == "fetch"
    saved, errors, _paths = save_uploads(ADS_DIR, request.files.getlist("files"))
    if saved:
        eng("ads_rescan")
    if wants_json:
        return jsonify({"ok": not errors, "saved": saved, "errors": errors})
    if saved:
        flash(f"Uploaded {len(saved)} ad(s)", "ok")
    for e in errors:
        flash(e, "err")
    return redirect(url_for("ads_page"))


@app.route("/ads/delete", methods=["POST"])
@admin_required
def ads_delete():
    name = request.form.get("name", "")
    root = os.path.realpath(ADS_DIR)
    p = os.path.realpath(os.path.join(root, name)) if name else ""
    if not name or name != os.path.basename(name) or os.path.dirname(p) != root or not os.path.isfile(p) \
            or os.path.splitext(p)[1].lower() not in MUSIC_EXT:
        flash("That ad isn't in the ads folder", "err")
        return redirect(url_for("ads_page"))
    try:
        os.unlink(p)
    except OSError as e:
        flash(f"Couldn't remove {name}: {e}", "err")
        return redirect(url_for("ads_page"))
    eng("ads_rescan")
    flash(f"Removed {name}", "ok")
    return redirect(url_for("ads_page"))


@app.route("/ads/update", methods=["POST"])
@admin_required
def ads_update():
    f = request.form
    kw = {"name": f.get("name", "")}
    if "enabled" in f:
        kw["enabled"] = f["enabled"] == "1"
    if "trim_db" in f:
        try:
            kw["trim_db"] = min(6, max(-6, int(f["trim_db"].strip())))
        except ValueError:
            flash("Volume trim must be a whole number from -6 to 6", "err")
            return redirect(url_for("ads_page"))
    if f.get("move") in ("up", "down"):
        kw["move"] = f["move"]
    flash_result(eng("ads_update", **kw))
    return redirect(url_for("ads_page"))


@app.route("/ads/settings", methods=["POST"])
@admin_required
def ads_settings():
    f = request.form
    try:
        interval = min(240, max(1, int(f.get("ads_interval_minutes", "").strip())))
    except ValueError:
        flash("Minutes between ads must be a whole number from 1 to 240", "err")
        return redirect(url_for("ads_page"))
    s = {"enabled": f.get("ads_enabled") == "on", "interval_minutes": interval,
         "order": f.get("ads_order", ""), "timing": f.get("ads_timing", "")}
    flash_result(eng("ads_settings", settings=s), "Ad settings saved")
    return redirect(url_for("ads_page"))


@app.route("/music/delete", methods=["POST"])
@admin_required
def music_delete():
    root = os.path.realpath(OFFLINE_DIR)
    removed, failed = 0, 0
    for tid in request.form.getlist("f"):
        try:
            rel = os.fsdecode(bytes.fromhex(tid))
        except ValueError:
            failed += 1
            continue
        p = os.path.realpath(os.path.join(root, rel))
        if not p.startswith(root + os.sep) or not os.path.isfile(p) \
                or os.path.splitext(p)[1].lower() not in MUSIC_EXT:
            failed += 1
            continue
        try:
            os.unlink(p)
            removed += 1
            d = os.path.dirname(p)               # tidy up folders left empty (never the root itself)
            while d != root and d.startswith(root + os.sep) and not os.listdir(d):
                os.rmdir(d)
                d = os.path.dirname(d)
        except OSError:
            failed += 1
    if removed:
        flash(f"Removed {removed} song(s)", "ok")
    if failed:
        flash(f"{failed} song(s) couldn't be removed", "err")
    return redirect(src_url("local"))


@app.route("/settings", methods=["GET", "POST"])
@admin_required
def settings():
    if request.method == "POST":
        f = request.form
        try:
            s = {"boot_behavior": f["boot_behavior"]}
            for k in ("silence_timeout", "silence_threshold", "startup_grace", "retry_minutes",
                      "cooldown_seconds"):
                s[k] = int(f[k])
            s["cast_grace_seconds"] = min(120, max(3, int(f.get("cast_grace_seconds", 10))))
            for k, lo, hi in (("outage_check_seconds", 2, 60), ("outage_stable_seconds", 10, 600),
                              ("outage_fade_seconds", 1, 30), ("outage_buffer_margin", 3, 60),
                              ("outage_fadein_seconds", 1, 30), ("outage_return_fade_seconds", 1, 30)):
                s[k] = min(hi, max(lo, int(f[k])))
            s["outage_enabled"] = f.get("outage_enabled") == "on"
            s["radio_art_lookup"] = f.get("radio_art_lookup") == "on"
            s["update_daily_check"] = f.get("update_daily_check") == "on"
        except (KeyError, ValueError):
            flash("Invalid value", "err")
            return redirect(url_for("settings"))
        flash_result(eng("save_settings", settings=s), "Settings saved")
        if f.get("sink"):
            flash_result(eng("set_sink", sink=f["sink"]))
        return redirect(url_for("settings"))
    return render_template("settings.html", st=eng_status(), sinks=eng("list_sinks"))


CAST_USER_ACTIONS = {"stop": "cast_stop", "connect": "bt_connect_open"}
CAST_ADMIN_ACTIONS = {"enable", "password", "pair", "forget"}


@app.route("/cast/airplay-password")
@login_required
def cast_airplay_password():
    """Anyone logged in may see it: staff need it to cast. Never part of /api/status."""
    r = eng("airplay_password_get") or {}
    resp = jsonify({"ok": bool(r.get("ok")), "password": r.get("password", "")})
    resp.headers["Cache-Control"] = "no-store"
    return resp


@app.route("/cast/<action>", methods=["POST"])
@login_required
def cast_action(action):
    """Casting controls (Sources -> Casting, Now Playing banner). JSON in, JSON out."""
    f = request.get_json(silent=True) or {}
    if action in CAST_USER_ACTIONS:
        r = eng(CAST_USER_ACTIONS[action])
    elif action in CAST_ADMIN_ACTIONS:
        if not g.is_admin:
            return jsonify({"ok": False, "error": "admin only"}), 403
        if action == "enable":
            on = bool(f.get("value"))
            st = eng_status() or {}
            if on and not (st.get("airplay") or {}).get("password_set"):
                return jsonify({"ok": False, "error": "Set an AirPlay password first"}), 400
            r = eng("cast_enable", value=on)
        elif action == "password":
            pw = str(f.get("password", ""))
            if not (4 <= len(pw) <= 64) or not pw.isprintable():
                return jsonify({"ok": False, "error": "Use 4 to 64 letters, numbers or symbols."}), 400
            r = eng("airplay_password", password=pw)
        elif action == "pair":
            r = eng("bt_pair_open")
        else:
            r = eng("bt_forget", address=str(f.get("address", "")))
    else:
        abort(404)
    r = {k: v for k, v in (r or {}).items() if k in ("ok", "error", "msg")}
    return jsonify(r), (200 if r.get("ok") else 400)


@app.route("/art/<h>")
@login_required
def art_image(h):
    """Cached artwork (see art.py). Hashes are 16 hex characters; anything else is a 404."""
    p = ArtCache(os.path.join(DATA, "art")).path(h)
    if not p:
        abort(404)
    resp = send_file(p, mimetype="image/jpeg", max_age=86400)
    resp.headers["Cache-Control"] = "private, max-age=86400"
    return resp


@app.route("/brand/<which>.png")
def brand_image(which):
    """Logo / favicon: the admin's custom one if set, otherwise the installer's (built-in J or the USB logo)."""
    if which not in ("logo", "favicon"):
        abort(404)
    p = os.path.join(BRAND_DIR, which + ".png")
    if not os.path.isfile(p):
        p = os.path.join(STATIC_DIR, which + ".png")
    resp = send_file(p, mimetype="image/png", max_age=0)
    resp.headers["Cache-Control"] = "public, max-age=86400" if request.args.get("v") else "no-cache"
    return resp


@app.route("/branding")
@login_required
def branding_old():
    return redirect(url_for("branding"))


@app.route("/theme")
@admin_required
def branding():
    host = socket.gethostname().split(".")[0].lower()
    return render_template("branding.html", b=load_brand(), themes=THEMES, mdns=mdns_name(),
                           mdns_state=mdns_state(), host=host, port_st=portcmd("status"), ui_port=UI_PORT)


@app.route("/theme/<what>", methods=["POST"])
@admin_required
def branding_save(what):
    f = request.form
    if what == "name":
        name = " ".join("".join(c for c in f.get("name", "") if c.isprintable()).split())[:40]
        if not name:
            flash("Enter a device name", "err")
        else:
            flash_result(eng("save_settings", settings={"device_name": name}),
                         f"Name changed to “{name}” — Spotify shows the new speaker name within a few seconds")
            _CFG["m"] = None
        return redirect(url_for("branding") + "#name")
    if what == "address":
        n = f.get("mdns", "").strip().lower().removesuffix(".local")
        if f.get("none") == "1":
            n = "none"
        if n != "none" and not MDNS_RE.match(n):
            flash("Name: letters, numbers and dashes only (e.g. music, shop-audio)", "err")
        else:
            tmp = MDNS_FILE + ".tmp"
            with open(tmp, "w") as fh:
                fh.write(n + "\n")
            os.chmod(tmp, 0o644)
            os.replace(tmp, MDNS_FILE)
            _ADDR["v"] = None
            flash("Extra name turned off — the computer-name address still works" if n == "none" else
                  f"Now announcing http://{n}.local/ — give it about 15 seconds, then check the status below", "ok")
        return redirect(url_for("branding") + "#address")
    if what in ("logo", "logo-url"):
        try:
            if what == "logo":
                up = request.files.get("logo")
                if not up or not up.filename:
                    raise ValueError("choose a picture file first")
                data = up.read(MAX_LOGO_BYTES + 1)
                if len(data) > MAX_LOGO_BYTES:
                    raise ValueError("that image is over 5 MB")
            else:
                data = fetch_image(f.get("url", "").strip())
            warn = process_logo(data)
            flash("Logo updated", "ok")
            if warn:
                flash(f"Check the logo: {warn}.", "err")
        except ValueError as e:
            flash(f"Logo not changed: {e}", "err")
        except requests.RequestException as e:
            flash(f"Logo not changed: couldn't download it ({e.__class__.__name__})", "err")
        return redirect(url_for("branding") + "#logo")
    if what == "logo-reset":
        for n in ("logo.png", "favicon.png"):
            try:
                os.unlink(os.path.join(BRAND_DIR, n))
            except FileNotFoundError:
                pass
        flash("Logo set back to the default", "ok")
        return redirect(url_for("branding") + "#logo")
    if what == "theme":
        b = load_brand()
        t = f.get("theme", "")
        if t == "custom":
            cols = {k: f.get(k, "").strip() for k in ("p", "a", "base")}
            if not all(HEX_RE.match(v) for v in cols.values()):
                flash("Custom colors must be 6-digit hex codes like #1f6feb", "err")
                return redirect(url_for("branding") + "#theme")
            b["custom"] = dict(cols, label="Custom")
        elif t not in THEMES:
            abort(400)
        b["theme"] = t
        save_brand(b)
        flash(f"Theme set to {THEMES[t]['label'] if t in THEMES else 'Custom'}", "ok")
        return redirect(url_for("branding") + "#theme")
    abort(404)


# --------------------------------------------------------------------------- updates (System -> Updates)
UPDATE_HELPER = os.environ.get("CANOPY_UPDATE_HELPER", "/usr/local/sbin/canopy-update")
UPDATE_NET_DOWN = "Couldn't reach GitHub. Check the internet connection and try again."
UPDATE_CACHE_SECONDS = 600
_UPD = {"checked": None, "result": None, "until": 0.0}
_UPD_LOCK = threading.Lock()


def upd(action, *args, timeout=120):
    """Run the root update helper through its sudo rule; it prints one JSON line."""
    cmd = [UPDATE_HELPER, action, *args]
    if os.geteuid() != 0:
        cmd = ["sudo", "-n"] + cmd
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        out = r.stdout.strip()
        return json.loads(out.splitlines()[-1]) if out else \
            {"ok": False, "error": (r.stderr.strip() or "update helper gave no answer")[:300]}
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "timed out"}
    except (OSError, ValueError) as e:
        return {"ok": False, "error": f"update helper unavailable ({e.__class__.__name__}) — re-run the installer"}


def update_channel():
    s = (eng_status() or {}).get("settings") or {}
    return "beta" if s.get("update_channel") in updates.BETA_CHANNELS else "stable"


def check_updates(force):
    """Newest installable release for this box's channel, cached for 10 minutes (force skips the cache)."""
    now = time.time()
    with _UPD_LOCK:
        if not force and _UPD["result"] is not None and now < _UPD["until"]:
            return _UPD["result"]
    res = {"ok": True, "installed": APP_VERSION, "available": None, "error": None, "checked": now}
    try:
        rel, rollback = updates.pick_offer(updates.fetch_releases(APP_REPO, APP_VERSION), APP_VERSION,
                                           update_channel())
        if rel:
            res["available"] = {"version": rel.version, "published": rel.published[:10], "notes": rel.notes,
                                "prerelease": rel.prerelease, "rollback": rollback}
    except updates.UpdateCheckError:
        res.update(ok=False, error=UPDATE_NET_DOWN)
    with _UPD_LOCK:
        _UPD.update(checked=now, result=res, until=now + UPDATE_CACHE_SECONDS)
    return res


def update_available():
    r = _UPD["result"]
    return bool(r and r.get("available"))


def _daily_loop():
    """Once a day, at a random time, look for an update so admins see a dot. Never installs anything."""
    time.sleep(random.randint(0, 86399))
    while True:
        try:
            s = (eng_status() or {}).get("settings") or {}
            if s.get("update_daily_check", True):
                check_updates(force=True)
        except Exception:
            pass
        time.sleep(86400)


def start_daily_check():
    threading.Thread(target=_daily_loop, name="update-check", daemon=True).start()


@app.route("/updates")
@admin_required
def updates_page():
    return render_template("updates.html", r=_UPD["result"], installed=APP_VERSION, channel=update_channel())


@app.route("/system/update/check", methods=["POST"])
@admin_required
def update_check():
    return jsonify(check_updates(force=True))


@app.route("/system/update/channel", methods=["POST"])
@admin_required
def update_set_channel():
    body = request.get_json(force=True, silent=True) or {}
    ch = "beta" if body.get("beta") is True or body.get("test") is True else "stable"
    r = eng("save_settings", settings={"update_channel": ch})
    with _UPD_LOCK:
        _UPD.update(checked=None, result=None, until=0.0)
    return jsonify({"ok": bool(r.get("ok")), "channel": ch, "error": r.get("error")})


@app.route("/system/update/apply", methods=["POST"])
@admin_required
def update_apply():
    body = request.get_json(force=True, silent=True) or {}
    v = str(body.get("version", ""))
    avail = ((_UPD["result"] or {}).get("available") or {}).get("version")
    if not avail or v != avail:
        return jsonify({"ok": False, "error": "check for updates first"}), 409
    return jsonify(upd("apply", v))


@app.route("/system/update/status")
def update_status():
    # answers JSON (never a login redirect) so the page can tell "box restarting" from "signed out"
    if current_user() is None:
        return jsonify({"ok": False, "error": "login required"}), 401
    if not g.is_admin:
        return jsonify({"ok": False, "error": "admin only"}), 403
    r = upd("status", timeout=30)
    r["installed"] = APP_VERSION
    return jsonify(r)


# --------------------------------------------------------------------------- network (System -> Network)
# --------------------------------------------------------------------------- web page port (System -> Theme)
PORT_HELPER = os.environ.get("CANOPY_PORT_HELPER", "/usr/local/sbin/canopy-port")


def portcmd(action, *args, timeout=30):
    """Run the root port helper through its sudo rule; it prints one JSON line."""
    cmd = [PORT_HELPER, action, *args]
    if os.geteuid() != 0:
        cmd = ["sudo", "-n"] + cmd
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        out = r.stdout.strip()
        return json.loads(out.splitlines()[-1]) if out else \
            {"ok": False, "error": (r.stderr.strip() or "port helper gave no answer")[:300]}
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "timed out"}
    except (OSError, ValueError) as e:
        return {"ok": False, "error": f"port helper unavailable ({e.__class__.__name__}) — re-run the installer"}


@app.route("/api/port/<action>", methods=["GET", "POST"])
@admin_required
def api_port(action):
    if action == "status":
        return jsonify(portcmd("status"))
    if action == "check":
        return jsonify(portcmd("check", str(request.args.get("p", "")).strip()[:6]))
    if request.method != "POST":
        abort(405)
    if action == "apply":
        body = request.get_json(force=True, silent=True) or {}
        r = portcmd("apply", str(body.get("port", "")).strip()[:6])
        if r.get("ok"):
            _ADDR["v"] = None
        return jsonify(r)
    if action == "keep":
        _ADDR["v"] = None
        return jsonify(portcmd("keep"))
    abort(404)


NET_HELPER = os.environ.get("CANOPY_NET_HELPER", "/usr/local/sbin/canopy-net")


def net(action, timeout=75, **kw):
    """Run the root network helper through its single sudo rule. Passwords go over stdin, never argv."""
    cmd = [NET_HELPER, action] if os.geteuid() == 0 else ["sudo", "-n", NET_HELPER, action]
    try:
        r = subprocess.run(cmd, input=json.dumps(kw), capture_output=True, text=True, timeout=timeout)
        return json.loads(r.stdout.strip().splitlines()[-1]) if r.stdout.strip() else \
            {"ok": False, "error": (r.stderr.strip() or "network helper gave no answer")[:300]}
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "timed out"}
    except (OSError, ValueError) as e:
        return {"ok": False, "error": f"network helper unavailable ({e.__class__.__name__}) — re-run the installer"}


MASKS = {p: str(ipaddress.IPv4Network(f"0.0.0.0/{p}").netmask) for p in range(8, 31)}


@app.route("/network")
@admin_required
def network():
    return render_template("network.html", st=net("status", timeout=30), masks=MASKS)


@app.route("/api/net/<action>", methods=["GET", "POST"])
@admin_required
def api_net(action):
    if action == "status":
        return jsonify(net("status", timeout=30))
    if request.method != "POST":
        abort(405)
    body = request.get_json(force=True, silent=True) or {}
    if action == "scan":
        return jsonify(net("scan", timeout=60))
    if action == "wifi_connect":
        return jsonify(net("wifi_connect", ssid=str(body.get("ssid", ""))[:64], password=str(body.get("password", ""))[:64],
                           hidden=bool(body.get("hidden"))))
    if action == "wifi_forget":
        return jsonify(net("wifi_forget", uuid=str(body.get("uuid", ""))[:64]))
    if action == "ipv4_set":
        prefix = body.get("prefix", 24)
        mask = str(body.get("mask", "")).strip()
        if mask:
            try:
                prefix = ipaddress.IPv4Network(f"0.0.0.0/{mask}").prefixlen
            except ValueError:
                return jsonify({"ok": False, "error": "subnet mask isn't valid (e.g. 255.255.255.0)"})
        r = net("ipv4_set", uuid=str(body.get("uuid", "")), method=body.get("method"), address=str(body.get("address", "")),
                prefix=prefix, gateway=str(body.get("gateway", "")), dns=[str(x) for x in body.get("dns", [])][:3])
        if r.get("ok"):
            _ADDR["v"] = None
        return jsonify(r)
    if action in ("confirm", "revert"):
        _ADDR["v"] = None
        return jsonify(net(action, timeout=60))
    abort(404)


@app.route("/password", methods=["GET", "POST"])
@login_required
def my_password():
    if request.method == "POST":
        f = request.form
        ui = load_ui()
        rec = ui["users"].get(g.user)
        if not check_password_hash(rec["hash"], f.get("current", "")):
            flash("Current password is wrong", "err")
        elif len(f.get("new", "")) < MIN_PW or f["new"] != f.get("confirm"):
            flash(f"New password must be {MIN_PW}+ characters and match the confirmation", "err")
        else:
            rec.update(hash=generate_password_hash(f["new"]), v=secrets.token_hex(8))
            save_ui(ui)
            session["v"] = rec["v"]          # stay logged in here; other devices are signed out
            flash("Password changed", "ok")
            return redirect(url_for("dashboard"))
        return redirect(url_for("my_password"))
    return render_template("password.html", min_pw=MIN_PW)


@app.route("/users")
@admin_required
def users_page():
    ui = load_ui()
    rows = sorted(({"name": n, **r} for n, r in ui["users"].items()), key=lambda r: (not r.get("admin"), r["name"]))
    return render_template("users.html", users=rows, admins=admin_count(ui), min_pw=MIN_PW)


@app.route("/users/<action>", methods=["POST"])
@admin_required
def users_action(action):
    f = request.form
    name = f.get("username", "").strip().lower()
    with UI_LOCK:
        ui = load_ui()
        users = ui["users"]
        if action == "add":
            pw = f.get("password", "")
            if not USERNAME_RE.match(name):
                flash("Username: 2-32 characters — lowercase letters, numbers, dot, dash or underscore", "err")
            elif name in users:
                flash(f"'{name}' already exists", "err")
            elif len(pw) < MIN_PW or pw != f.get("confirm"):
                flash(f"Password must be {MIN_PW}+ characters and match the confirmation", "err")
            else:
                users[name] = new_user_record(pw, f.get("admin") == "1")
                save_ui(ui)
                flash(f"Added {'admin' if users[name]['admin'] else 'user'} '{name}'", "ok")
            return redirect(url_for("users_page"))
        rec = users.get(name)
        if not rec:
            flash("No such user", "err")
        elif action == "delete":
            if name == g.user:
                flash("You can't delete yourself — have another admin do it", "err")
            elif rec.get("admin") and admin_count(ui) <= 1:
                flash("Can't delete the last admin", "err")
            else:
                del users[name]
                save_ui(ui)
                flash(f"Deleted '{name}'", "ok")
        elif action == "reset":
            pw = f.get("password", "")
            if len(pw) < MIN_PW:
                flash(f"New password must be {MIN_PW}+ characters", "err")
            else:
                rec.update(hash=generate_password_hash(pw), v=secrets.token_hex(8))
                save_ui(ui)
                if name == g.user:
                    session["v"] = rec["v"]
                flash(f"Password for '{name}' reset — they're signed out everywhere and can log in with the new one", "ok")
        elif action == "role":
            make_admin = f.get("admin") == "1"
            if name == g.user and not make_admin:
                flash("You can't remove your own admin rights — have another admin do it", "err")
            elif not make_admin and rec.get("admin") and admin_count(ui) <= 1:
                flash("Can't remove admin from the last admin", "err")
            else:
                rec.update(admin=make_admin, v=secrets.token_hex(8))
                save_ui(ui)
                if name == g.user:
                    session["v"] = rec["v"]
                flash(f"'{name}' is now {'an admin' if make_admin else 'a regular user'}", "ok")
        else:
            abort(404)
    return redirect(url_for("users_page"))


@app.route("/logs")
@admin_required
def logs():
    return render_template("logs.html", r=eng("logs"))


@app.template_filter("ts")
def ts(t):
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(t))


if __name__ == "__main__":
    from waitress import serve
    start_daily_check()
    serve(app, host=os.environ.get("STREAMER_UI_HOST", "0.0.0.0"), port=UI_PORT, threads=8)
STREAMER_EOF_UI_PY

cat > /opt/streamer/templates/_macros.html <<'STREAMER_EOF_MACROS_HTML'
{% macro tabs(items, active, id, mode='link') -%}
{# items: list of (key, href, label-html). mode 'hash' switches <section class="gpanel" id="p-KEY"> panels on this page #}
<div class="segtabs" data-tabs="{{ id }}" data-mode="{{ mode }}" role="tablist">
  {% for key, href, label in items %}<a href="{{ href }}" data-k="{{ key }}" role="tab" aria-selected="{{ 'true' if key == active else 'false' }}" class="{{ 'on' if key == active }}">{{ label|safe }}</a>{% endfor %}
</div>
{%- endmacro %}

{% macro icon(name, size=22) -%}
<svg class="ic" width="{{ size }}" height="{{ size }}" aria-hidden="true" focusable="false"><use href="#{{ name }}"></use></svg>
{%- endmacro %}

{% macro main_nav(items, active, cls, dot=None) -%}
<nav class="{{ cls }}" aria-label="Main">
  {% for key, href, label, ic in items %}<a href="{{ href }}" class="{{ 'on' if key == active }}" {{ 'aria-current="page"' if key == active }}>{{ icon(ic) }}<span>{{ label }}</span>{% if key == dot %}<span class="dot upd-dot" aria-label="update available"></span>{% endif %}</a>{% endfor %}
</nav>
{%- endmacro %}
STREAMER_EOF_MACROS_HTML

cat > /opt/streamer/templates/base.html <<'STREAMER_EOF_BASE_HTML'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="csrf" content="{{ csrf_token() }}">
<meta name="theme-color" content="#161412">
<title>{% block title %}Canopy Audio{% endblock %} – {{ brand.name }}</title>
<link rel="icon" type="image/png" href="{{ brand.favicon }}">
<style>
@font-face{font-family:"Inter Tight";font-weight:400;font-display:swap;src:url("/static/fonts/InterTight-400.woff2") format("woff2")}
@font-face{font-family:"Inter Tight";font-weight:500;font-display:swap;src:url("/static/fonts/InterTight-500.woff2") format("woff2")}
@font-face{font-family:"Inter Tight";font-weight:600;font-display:swap;src:url("/static/fonts/InterTight-600.woff2") format("woff2")}
@font-face{font-family:"Inter Tight";font-weight:700;font-display:swap;src:url("/static/fonts/InterTight-700.woff2") format("woff2")}
@font-face{font-family:"IBM Plex Mono";font-weight:500;font-display:swap;src:url("/static/fonts/IBMPlexMono-500.woff2") format("woff2")}
:root{
  --p:#c06a2b; --a:#e0a83a; --base:#8a9099;          /* theme (System -> Theme): primary, highlight, ground tint */
  --accent:var(--p); --on-accent:#fff;
  --ground:color-mix(in srgb,var(--base) 6%,#161412);
  --ground-2:color-mix(in srgb,var(--base) 8%,#1f1c19);
  --field:color-mix(in srgb,var(--base) 4%,#12100e);
  --line:color-mix(in srgb,var(--base) 10%,#2c2824);
  --fg:#f1ede6; --mut:#a8a097; --ok:#6fbf73; --warn:#e0a83a; --err:#e88070;
  --font:"Inter Tight",system-ui,-apple-system,"Segoe UI",sans-serif;
  --mono:"IBM Plex Mono",ui-monospace,Menlo,Consolas,monospace;
  --side:232px;
}
*{box-sizing:border-box}
[hidden]{display:none!important}
html{-webkit-text-size-adjust:100%}
body{margin:0;background:var(--ground);color:var(--fg);font:16px/1.5 var(--font);min-height:100vh}
a{color:var(--fg);text-underline-offset:3px}
a:hover{color:#fff}
.sr-only{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}
:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
h1{font-size:26px;line-height:1.2;font-weight:700;margin:0 0 16px;letter-spacing:-.01em}
h2{font-size:17px;line-height:1.3;font-weight:600;margin:0 0 12px}
h2 .small{font-weight:400}
p{margin:0 0 10px}
.ic{flex:none;display:inline-block;vertical-align:middle}

/* ---- navigation: left sidebar on a computer, bottom tab bar on a phone */
.side{position:fixed;inset:0 auto 0 0;width:var(--side);padding:20px 12px;display:flex;flex-direction:column;gap:20px;
  border-right:1px solid var(--line);background:var(--ground)}
.brand{display:flex;align-items:center;gap:10px;padding:0 8px;text-decoration:none;color:var(--fg);font-weight:700;font-size:17px;line-height:1.2}
.brand img{height:40px;width:auto;max-width:96px;object-fit:contain}
.sidebar{display:flex;flex-direction:column;gap:2px}
.sidebar a{display:flex;align-items:center;gap:12px;min-height:44px;padding:0 12px;border-radius:8px;text-decoration:none;color:var(--mut);font-weight:600}
.sidebar a:hover{color:var(--fg);background:var(--ground-2)}
.sidebar a.on{color:var(--fg);background:var(--ground-2)}
.sidebar a.on .ic{color:var(--accent)}
.side .me{margin-top:auto;display:flex;flex-direction:column;gap:2px;font-size:14px}
.side .me a{display:flex;align-items:center;gap:10px;min-height:40px;padding:0 12px;border-radius:8px;color:var(--mut);text-decoration:none}
.side .me a:hover{color:var(--fg);background:var(--ground-2)}
.topbar{display:none}
.tabs-bottom{display:none}
.main{margin-left:var(--side)}
.wrap{max-width:1040px;margin:0 auto;padding:28px 32px 24px}
body.anon .main{margin-left:0}

@media (max-width:899px){
  .side{display:none}
  .main{margin-left:0}
  .wrap{padding:12px 16px 24px}
  body.nav{padding-bottom:calc(72px + env(safe-area-inset-bottom))}
  .topbar{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:12px 16px 4px}
  .topbar .brand{padding:0}
  .topbar .brand img{height:32px}
  .topbar .me{display:flex;align-items:center}
  .topbar .me a{display:grid;place-items:center;width:44px;height:44px;border-radius:22px;border:1px solid var(--line);
    font-weight:600;font-size:14px;text-decoration:none;color:var(--fg)}
  .tabs-bottom{display:flex;position:fixed;left:0;right:0;bottom:0;z-index:5;background:var(--ground);border-top:1px solid var(--line);
    padding:4px 8px env(safe-area-inset-bottom)}
  .tabs-bottom a{flex:1;display:flex;flex-direction:column;align-items:center;gap:3px;padding:8px 0 10px;min-height:56px;
    text-decoration:none;color:var(--mut);font-size:12px;font-weight:500}
  .tabs-bottom a.on{color:var(--fg);font-weight:600}
  .tabs-bottom a.on .ic{color:var(--accent)}
}

/* ---- sub-tabs (Sources, System): a plain row, scrolls sideways on a phone */
.segtabs{display:flex;gap:4px;overflow-x:auto;scrollbar-width:none;border-bottom:1px solid var(--line);margin:0 0 20px}
.segtabs::-webkit-scrollbar{display:none}
.segtabs a{flex:none;display:flex;align-items:center;gap:8px;min-height:44px;padding:0 14px;text-decoration:none;color:var(--mut);font-weight:600;white-space:nowrap}
.segtabs a:hover{color:var(--fg)}
.segtabs a.on{color:var(--fg);box-shadow:inset 0 -2px 0 var(--accent)}
.gpanel{display:none}
.gpanel.on{display:block}

/* ---- sections: spacing and a thin rule, not boxes */
.card,.sect{padding:22px 0;border-top:1px solid var(--line)}
.card.inset{padding:16px;margin:12px 0;border:1px solid var(--line);border-radius:8px;background:var(--ground-2)}
.card:first-child,.sect:first-child{border-top:0;padding-top:4px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:0 40px}
.row{display:flex;flex-wrap:wrap;align-items:center;gap:10px}
.between{justify-content:space-between}
.small{font-size:14px}
.mut{color:var(--mut)}
.ok{color:var(--ok)}.warn{color:var(--warn)}.err{color:var(--err)}
.gold{color:var(--a)}
.lbl{font-size:14px;font-weight:600;color:var(--mut)}
.mono,code,pre{font-family:var(--mono);font-weight:500}
code{font-size:14px;background:var(--field);border:1px solid var(--line);border-radius:5px;padding:1px 5px}
pre{font-size:13px;background:var(--field);border:1px solid var(--line);border-radius:8px;padding:12px;overflow:auto}

/* ---- controls */
button,.btn{font:600 15px/1.2 var(--font);color:var(--fg);background:var(--ground-2);border:1px solid var(--line);border-radius:8px;
  min-height:44px;padding:0 16px;cursor:pointer;text-decoration:none;display:inline-flex;align-items:center;justify-content:center;gap:8px}
button:hover,.btn:hover{border-color:color-mix(in srgb,var(--fg) 30%,var(--line))}
button:disabled{opacity:.45;cursor:default}
.primary{background:var(--accent);color:var(--on-accent);border-color:transparent}
.primary:hover{border-color:transparent;filter:brightness(1.08)}
.danger{color:var(--err)}
button.big{min-height:52px;padding:0 22px;font-size:16px}
label{display:block;font-size:14px;font-weight:600;color:var(--mut);margin:0 0 6px}
input[type=text],input[type=email],input[type=password],input[type=number],input[type=url],select,textarea{
  font:16px/1.3 var(--font);width:100%;min-height:44px;padding:9px 12px;color:var(--fg);background:var(--field);
  border:1px solid var(--line);border-radius:8px}
input:focus,select:focus,textarea:focus{outline:2px solid var(--accent);outline-offset:0;border-color:transparent}
input[type=range]{accent-color:var(--accent);height:28px}
input[type=checkbox],input[type=radio]{accent-color:var(--accent);width:20px;height:20px;vertical-align:middle}
.flash{padding:12px 14px;border-radius:8px;margin:0 0 14px;background:var(--ground-2);border:1px solid var(--line)}
.flash.ok{border-color:color-mix(in srgb,var(--ok) 45%,var(--line))}
.flash.err{border-color:color-mix(in srgb,var(--err) 55%,var(--line));color:var(--fg)}
table{width:100%;border-collapse:collapse}
th{text-align:left;font-size:14px;font-weight:600;color:var(--mut);padding:8px;border-bottom:1px solid var(--line)}
td{padding:10px 8px;border-bottom:1px solid var(--line);vertical-align:middle}
td.td-r{text-align:right;white-space:nowrap}
.pill{display:inline-block;font-size:13px;font-weight:600;line-height:1.4;padding:2px 8px;border-radius:6px;background:var(--ground-2);color:var(--mut)}
.pill.ok{color:var(--ok)}.pill.warn{color:var(--warn)}.pill.err{color:var(--err)}
.dot{display:inline-block;width:8px;height:8px;border-radius:4px;background:var(--mut);flex:none}
.dot.upd-dot{background:var(--accent);margin-left:6px;vertical-align:middle}
.dot.play{background:var(--ok)}.dot.ready{background:color-mix(in srgb,var(--mut) 70%,transparent)}
.dot.off{background:transparent;box-shadow:inset 0 0 0 1.5px var(--mut)}.dot.bad{background:var(--err)}.dot.cool{background:var(--warn)}
.meter{height:6px;background:var(--field);border-radius:3px;overflow:hidden}
.meter>div{height:100%;width:0;background:var(--accent);transition:width .4s}
.rank{font-family:var(--mono);color:var(--mut)}
.login-logo{display:block;max-width:280px;max-height:140px;width:auto;height:auto;margin:0 auto 14px}
.addr{font:500 16px var(--mono);color:var(--fg);word-break:break-all}
.addr-box{padding:14px 0;margin-top:16px;text-align:left;border-top:1px solid var(--line)}

footer{padding:8px 32px 32px;color:var(--mut);font-size:13px}
footer .where{display:flex;flex-wrap:wrap;gap:4px 14px;margin-bottom:10px}
footer code{background:none;border:0;padding:0;color:var(--fg)}
.powered{display:inline-flex;align-items:center;gap:7px;color:var(--mut);text-decoration:none}
.powered img{width:18px;height:18px}
.powered b{color:var(--fg);font-weight:700}.powered b span{font-weight:400}
.powered .ver{font-family:var(--mono);font-size:12px;color:var(--mut)}
@media (min-width:900px){body.nav footer{margin-left:var(--side)}}
@media (max-width:899px){footer{padding:8px 16px 24px}}
@media (max-width:700px){
  table.stack thead{display:none}
  table.stack tr{display:block;border-bottom:1px solid var(--line);padding:10px 0}
  table.stack td{display:block;border:0;padding:4px 0;text-align:left}
  table.stack td.td-r{text-align:left;white-space:normal}
  table.stack td[data-l]::before{content:attr(data-l);display:inline-block;width:80px;font-size:13px;color:var(--mut)}
  table.stack select{width:100%}
}
@media (prefers-reduced-motion:reduce){*{transition:none!important}}
</style>
{% if theme %}<style id="theme">:root{--p:{{ theme.p }};--a:{{ theme.a }};--base:{{ theme.base }};--accent:{{ theme.p }}}</style>{% endif %}
<script>
/* text on accent-coloured buttons: dark on light accents, white on dark ones */
function canopyOn(hex){const m=/^#?([0-9a-f]{6})$/i.exec((hex||'').trim());if(!m)return'#fff';const n=parseInt(m[1],16);
  const L=[n>>16,n>>8&255,n&255].map(v=>{v/=255;return v<=.03928?v/12.92:Math.pow((v+.055)/1.055,2.4)});
  return (.2126*L[0]+.7152*L[1]+.0722*L[2])>.32?'#161412':'#ffffff'}
document.documentElement.style.setProperty('--on-accent',canopyOn(getComputedStyle(document.documentElement).getPropertyValue('--p')));
</script>
</head>
{% import "_macros.html" as ui %}
<body class="{{ 'nav' if me else 'anon' }}">
<svg width="0" height="0" style="position:absolute" aria-hidden="true">
  <symbol id="i-play" viewBox="0 0 24 24"><path d="M7 4.5v15l12.5-7.5z" fill="currentColor"/></symbol>
  <symbol id="i-pause" viewBox="0 0 24 24"><rect x="6" y="4" width="4" height="16" rx="1" fill="currentColor"/><rect x="14" y="4" width="4" height="16" rx="1" fill="currentColor"/></symbol>
  <symbol id="i-stop" viewBox="0 0 24 24"><rect x="5.5" y="5.5" width="13" height="13" rx="1.5" fill="currentColor"/></symbol>
  <symbol id="i-prev" viewBox="0 0 24 24"><path d="M19 5l-9 7 9 7z" fill="currentColor"/><rect x="5" y="5" width="3" height="14" rx="1" fill="currentColor"/></symbol>
  <symbol id="i-next" viewBox="0 0 24 24"><path d="M5 5l9 7-9 7z" fill="currentColor"/><rect x="16" y="5" width="3" height="14" rx="1" fill="currentColor"/></symbol>
  <symbol id="i-vol" viewBox="0 0 24 24"><path d="M4 9h4l5-4v14l-5-4H4z M16.5 8.5a5 5 0 0 1 0 7" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></symbol>
  <symbol id="i-now" viewBox="0 0 24 24"><circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="12" cy="12" r="2.5" fill="currentColor"/></symbol>
  <symbol id="i-sources" viewBox="0 0 24 24"><path d="M4 6h16M4 12h16M4 18h10" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></symbol>
  <symbol id="i-system" viewBox="0 0 24 24"><circle cx="12" cy="12" r="3" fill="none" stroke="currentColor" stroke-width="2"/><path d="M12 2.5v3M12 18.5v3M2.5 12h3M18.5 12h3M5.3 5.3l2.1 2.1M16.6 16.6l2.1 2.1M5.3 18.7l2.1-2.1M16.6 7.4l2.1-2.1" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></symbol>
  <symbol id="i-cast" viewBox="0 0 24 24"><path d="M5 17H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2h-1" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/><path d="M12 14l5 6H7z" fill="currentColor"/></symbol>
  <symbol id="i-bt" viewBox="0 0 24 24"><path d="M7 7l10 10-5 4V3l5 4L7 17" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></symbol>
  <symbol id="i-radio" viewBox="0 0 24 24"><rect x="3" y="8" width="18" height="12" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M7 8l9-5" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><circle cx="15.5" cy="14" r="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M6.5 12.5h3M6.5 15.5h3" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></symbol>
  <symbol id="i-server" viewBox="0 0 24 24"><rect x="3" y="4" width="18" height="7" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><rect x="3" y="13" width="18" height="7" rx="2" fill="none" stroke="currentColor" stroke-width="2"/><path d="M7 7.5h.01M7 16.5h.01" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"/></symbol>
  <symbol id="i-library" viewBox="0 0 24 24"><path d="M5 4v16M9.5 4v16M14 5l4.5 15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></symbol>
  <symbol id="i-note" viewBox="0 0 24 24"><path d="M9 18V5l11-2v13" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/><circle cx="6" cy="18" r="3" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="17" cy="16" r="3" fill="none" stroke="currentColor" stroke-width="2"/></symbol>
  <symbol id="i-ads" viewBox="0 0 24 24"><path d="M3 10v4a1 1 0 0 0 1 1h3l8 4V5L7 9H4a1 1 0 0 0-1 1zM19 9a4 4 0 0 1 0 6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></symbol>
  <symbol id="i-user" viewBox="0 0 24 24"><circle cx="12" cy="8" r="4" fill="none" stroke="currentColor" stroke-width="2"/><path d="M4 21a8 8 0 0 1 16 0" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></symbol>
  <symbol id="i-out" viewBox="0 0 24 24"><path d="M15 4h3a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-3M10 17l-5-5 5-5M5 12h11" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></symbol>
</svg>
{% if me %}
{% set ep = request.endpoint %}
{% set section = 'ads' if ep == 'ads_page' else 'sources' if ep in ('sources','spotify_import','pandora_import','radio_test') else
                 'system' if ep in ('settings','branding','network','users_page','logs','updates_page') else
                 'dashboard' if ep == 'dashboard' else '' %}
{% set nav = [('dashboard', '/', 'Now Playing', 'i-now'), ('sources', '/sources', 'Sources', 'i-sources')] %}
{% if is_admin %}{% set nav = nav + [('ads', '/ads', 'Ads', 'i-ads'), ('system', '/settings', 'System', 'i-system')] %}{% endif %}
<aside class="side">
  <a class="brand" href="/"><img src="{{ brand.logo }}" alt=""><span>{{ brand.name }}</span></a>
  {{ ui.main_nav(nav, section, 'sidebar', 'system' if update_dot) }}
  <div class="me">
    <a href="/password" title="Change my password">{{ ui.icon('i-user', 20) }}{{ me }}</a>
    <a href="/logout">{{ ui.icon('i-out', 20) }}Log out</a>
  </div>
</aside>
<header class="topbar">
  <a class="brand" href="/"><img src="{{ brand.logo }}" alt=""><span>{{ brand.name }}</span></a>
  <div class="me"><a href="/password" aria-label="My account ({{ me }})">{{ me[:2] }}</a></div>
</header>
{% endif %}
<main class="main"><div class="wrap">
{% if me and section == 'system' %}
  {{ ui.tabs([('settings','/settings','Settings'),('branding','/theme','Theme'),('network','/network','Network'),('users_page','/users','Users'),('logs','/logs','Logs'),('updates_page','/updates','Updates' ~ (' <span class="dot upd-dot" aria-label="update available"></span>' if update_dot else ''))], ep, 'system') }}
{% endif %}
{% for cat, msg in get_flashed_messages(with_categories=true) %}<div class="flash {{ cat }}" role="status">{{ msg }}</div>{% endfor %}
{% if st is defined and st is none %}<div class="flash err">The playback engine isn't responding. Check <code>systemctl status streamer-engine</code>.</div>{% endif %}
{% block body %}{% endblock %}
</div></main>
<footer>
{% if me and addr %}<div class="where">
  <span>Open from any device on this network:</span>
  {% for n in addr.names[:1] %}<code>{{ n }}</code>{% endfor %}
  {% if addr.ip_url %}<code>{{ addr.ip_url }}</code>{% endif %}
</div>{% endif %}
<span class="powered" title="Canopy Audio: always-on music, any room, all the time">Powered by <img src="{{ url_for('static', filename='canopy-mark.svg') }}" alt=""><b>canopy<span> audio</span></b> <span class="ver">{{ app_version }}</span></span>
</footer>
{% if me %}{{ ui.main_nav(nav, section, 'tabs-bottom', 'system' if update_dot) }}{% endif %}
<script>
const IS_ADMIN={{ "true" if is_admin else "false" }};
const CSRF=document.querySelector('meta[name=csrf]').content;
async function cmd(action,extra={}){
  const r=await fetch('/api/cmd',{method:'POST',headers:{'Content-Type':'application/json','X-CSRF':CSRF},body:JSON.stringify(Object.assign({action},extra))});
  const j=await r.json().catch(()=>({ok:false,error:'The box sent back something unexpected. Reload the page.'}));
  if(!j.ok && j.error) alert(j.error);
  if(typeof refresh==='function'){ refresh(); [500,1500,3000,6000].forEach(t=>setTimeout(refresh,t)); }
  return j;
}
/* forms with data-confirm ask first; the text sits in an attribute (autoescaped), never inside inline JS */
document.addEventListener('submit',e=>{const m=e.target&&e.target.dataset&&e.target.dataset.confirm;if(m&&!confirm(m))e.preventDefault()});
/* hash-mode tabs switch <section class="gpanel" id="p-KEY"> panels and remember the choice in the address */
document.querySelectorAll('.segtabs[data-mode=hash]').forEach(el=>{
  const tabs=[...el.querySelectorAll('a[data-k]')];
  const show=a=>{tabs.forEach(t=>{t.classList.toggle('on',t===a);t.setAttribute('aria-selected',t===a)});
    document.querySelectorAll('.gpanel').forEach(p=>p.classList.toggle('on',p.id==='p-'+a.dataset.k));
    if(el.scrollWidth>el.clientWidth)el.scrollTo({left:a.offsetLeft-(el.clientWidth-a.offsetWidth)/2})};
  el.addEventListener('click',e=>{const a=e.target.closest('a[data-k]');if(!a)return;e.preventDefault();show(a);history.replaceState(null,'','#'+a.dataset.k)});
  show(tabs.find(a=>'#'+a.dataset.k===location.hash)||tabs.find(a=>a.classList.contains('on'))||tabs[0]);
  addEventListener('hashchange',()=>{const a=tabs.find(t=>'#'+t.dataset.k===location.hash);if(a)show(a)});
});
</script>
{% block script %}{% endblock %}
</body>
</html>
STREAMER_EOF_BASE_HTML

cat > /opt/streamer/templates/dashboard.html <<'STREAMER_EOF_DASHBOARD_HTML'
{% extends "base.html" %}{% block title %}Now Playing{% endblock %}
{% import "_macros.html" as ui %}
{% block body %}
<style>
.np{display:grid;gap:22px;padding-bottom:28px}
.np-art{position:relative;width:100%;max-width:420px;aspect-ratio:1;border-radius:6px;overflow:hidden;background:var(--ground-2)}
.np-art img{position:absolute;inset:0;width:100%;height:100%;object-fit:cover}
.art-tile{position:absolute;inset:0;background:var(--tile,var(--accent));color:var(--on-tile,var(--on-accent));padding:24px;display:flex;flex-direction:column;justify-content:flex-end}
.art-tile-name{font-size:clamp(30px,9vw,46px);line-height:1.02;font-weight:700;letter-spacing:-.02em;overflow-wrap:anywhere;
  display:-webkit-box;-webkit-line-clamp:4;-webkit-box-orient:vertical;overflow:hidden}
.art-tile-icon{position:absolute;top:22px;right:22px;width:30px;height:30px;opacity:.85}
.np-src{display:flex;align-items:center;gap:8px;color:var(--mut);font-size:15px;margin:0}
.np-title{font-size:30px;line-height:1.15;font-weight:700;letter-spacing:-.015em;margin:6px 0 2px;overflow-wrap:anywhere}
.np-artist{font-size:18px;color:var(--mut);margin:0;min-height:27px}
.np-reason{font-size:14px;color:var(--mut);margin:8px 0 0;min-height:21px}
.np-ctl{display:flex;align-items:center;justify-content:space-between;max-width:340px;margin:22px 0 4px}
.np-ctl button{border:0;background:transparent;width:56px;height:56px;padding:0;border-radius:28px}
.np-ctl button.side{position:relative}
.np-ctl .cap{position:absolute;top:58px;left:50%;transform:translateX(-50%);white-space:nowrap;font-size:13px;font-weight:500;color:var(--mut)}
.np-ctl.radio{margin-bottom:26px}
.np-ctl button:hover{background:var(--ground-2)}
.np-ctl .pp{width:76px;height:76px;border-radius:38px;background:var(--accent-live,var(--accent));color:var(--on-live,var(--on-accent))}
.np-ctl .pp:hover{background:var(--accent-live,var(--accent));filter:brightness(1.08)}
.np-vol{display:flex;align-items:center;gap:12px;max-width:420px;margin-top:18px;color:var(--mut)}
.np-vol input{flex:1;accent-color:var(--accent-live,var(--accent))}
.np-vol output{font:500 16px var(--mono);color:var(--fg);width:32px;text-align:right}
.np-mon{display:flex;align-items:center;gap:10px;max-width:420px;margin-top:12px;font-size:14px;color:var(--mut)}
.np-mon .meter{flex:1}
.cast{display:flex;flex-wrap:wrap;align-items:center;gap:12px;padding:12px 14px;margin:0 0 18px;border:1px solid var(--line);border-radius:8px;background:var(--ground-2)}
.cast .ic{color:var(--accent)}
.cast div{flex:1;min-width:180px}
@media (min-width:900px){
  .np{grid-template-columns:minmax(280px,400px) minmax(0,1fr);gap:40px;align-items:center}
  .np-title{font-size:36px}
}
</style>
<div id="cast-banner" class="cast" role="status" hidden>
  {{ ui.icon('i-cast') }}
  <div><b id="cast-who"></b><div id="cast-what" class="small mut"></div></div>
  <button type="button" onclick="castStop(this)">Stop cast</button>
</div>
<div id="outage-note" class="small mut" role="status" hidden></div>
<div id="ad-note" class="small mut" role="status" hidden></div>

<section class="np" aria-label="Now playing">
  <div class="np-art">
    <div class="art-tile" id="art-tile"><span class="art-tile-name" id="tile-name">{{ brand.name }}</span>
      <svg class="art-tile-icon" aria-hidden="true"><use id="tile-icon" href="#i-note"></use></svg></div>
    <img id="art-img" alt="" hidden>
  </div>
  <div class="np-info">
    <p class="np-src"><span class="dot" id="np-dot"></span><span id="np-src">Connecting…</span></p>
    <h1 class="np-title" id="np-title">&nbsp;</h1>
    <p class="np-artist" id="np-artist"></p>
    <p class="np-reason" id="reason"></p>
    <div class="np-ctl">
      <button type="button" id="ctl-left" class="side" aria-label="Stop" title="Stop" onclick="leftBtn()"><svg class="ic" width="24" height="24" aria-hidden="true"><use id="ctl-left-icon" href="#i-stop"></use></svg><span class="cap" id="ctl-left-cap"></span></button>
      <button type="button" class="pp" id="ppbtn" aria-label="Play" title="Play" onclick="cmd('toggle')"><svg class="ic" width="30" height="30" aria-hidden="true"><use id="pp-icon" href="#i-play"></use></svg></button>
      <button type="button" id="ctl-right" class="side" aria-label="Next" title="Next" onclick="cmd('next')">{{ ui.icon('i-next', 26) }}<span class="cap" id="ctl-right-cap"></span></button>
    </div>
    <div class="np-vol">
      <label for="vol" class="sr-only">Volume</label>{{ ui.icon('i-vol') }}
      <input id="vol" type="range" min="0" max="100" oninput="volLbl.value=this.value" onchange="cmd('set_volume',{value:+this.value})">
      <output id="volLbl" for="vol"></output>
    </div>
    <div class="np-mon"><span id="mon">Output</span><div class="meter" aria-hidden="true"><div id="meter"></div></div></div>
  </div>
</section>

<section class="card">
  <h2>Source order</h2>
  <p class="small mut">The top source plays. If it goes quiet, the next one takes over, and the box moves back up when the top one works again. Casting from a phone overrides this list.</p>
  <div style="overflow-x:auto"><table class="stack">
    <thead><tr><th>#</th><th>Source</th><th>Status</th><th>Playlist</th><th>Shuffle</th><th>On</th><th></th></tr></thead>
    <tbody id="srcs"></tbody>
  </table></div>
</section>

<section class="card">
  <h2>Recent events</h2>
  <table><tbody id="events"></tbody></table>
  <p style="margin-top:10px"><a href="/logs" class="small">Full logs</a></p>
</section>
{% endblock %}

{% block script %}
<script>
let ST=null;
const BOX={{ brand.name|tojson }};
const ICONS={radio:'i-radio',local:'i-library',spotify:'i-note',pandora:'i-note',ytmusic:'i-note',mediaserver:'i-server'};
function splitTitle(np,playlist){
  if(!np)return{title:'',artist:''};
  let s=String(np);
  const dot=s.lastIndexOf(' · '); if(dot>=0)s=s.slice(dot+3);          // "Station · Artist – Title"
  const m=s.match(/^(.+?)\s+[–—-]\s+(.+)$/);
  return m?{title:m[2],artist:m[1]}:{title:s,artist:''};
}
let ART=null, PREV=false;
function leftBtn(){ if(PREV) cmd('prev'); else if(confirm('Stop the music?')) cmd('stop'); }
function lum(r,g,b){return [r,g,b].map(v=>{v/=255;return v<=.03928?v/12.92:Math.pow((v+.055)/1.055,2.4)}).reduce((a,v,i)=>a+v*[.2126,.7152,.0722][i],0)}
function setArt(h,name,icon){
  document.getElementById('tile-name').textContent=name;
  document.getElementById('tile-icon').setAttribute('href','#'+icon);
  if(h===ART)return; ART=h;
  const img=document.getElementById('art-img'), np=document.querySelector('.np');
  np.style.removeProperty('--accent-live');np.style.removeProperty('--on-live');
  if(!h){img.hidden=true;img.removeAttribute('src');return}
  img.onerror=()=>{img.hidden=true};
  img.onload=()=>{img.hidden=false;
    try{const c=document.createElement('canvas');c.width=c.height=16;const x=c.getContext('2d');x.drawImage(img,0,0,16,16);
      const d=x.getImageData(0,0,16,16).data;let r=0,g=0,b=0;for(let i=0;i<d.length;i+=4){r+=d[i];g+=d[i+1];b+=d[i+2]}
      const n=d.length/4;r=r/n|0;g=g/n|0;b=b/n|0;
      const L=lum(r,g,b),G=lum(22,20,18);
      if((L+.05)/(G+.05)>=3){np.style.setProperty('--accent-live',`rgb(${r},${g},${b})`);np.style.setProperty('--on-live',L>.32?'#161412':'#fff')}
    }catch(e){}};
  img.src='/art/'+h;
}
const esc=s=>String(s??'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const fmt=s=>{s=+s;const h=Math.floor(s/3600),m=Math.floor(s%3600/60),x=s%60;return h?`${h}h ${m}m`:m?`${m}m ${x}s`:`${x}s`};
function move(key,dir){
  const p=[...ST.priority];const i=p.indexOf(key);const j=dir==='top'?0:i+dir;
  if(j<0||j>=p.length)return; p.splice(i,1); p.splice(j,0,key); cmd('set_priority',{priority:p});
}
async function test(key,btn){btn.disabled=true;btn.textContent='Testing…';
  const r=await fetch('/api/cmd',{method:'POST',headers:{'Content-Type':'application/json','X-CSRF':CSRF},body:JSON.stringify({action:'test_source',source:key})}).then(r=>r.json());
  alert((r.ok?'Works: ':'Problem: ')+(r.msg||r.error||''));btn.disabled=false;btn.textContent='Test';}
async function castStop(b){
  b.disabled=true;
  const r=await fetch('/cast/stop',{method:'POST',headers:{'X-CSRF':CSRF}}).then(x=>x.json()).catch(()=>({ok:false}));
  b.disabled=false;if(!r.ok&&r.error)alert(r.error);refresh()}
function renderCast(c){
  const b=document.getElementById('cast-banner');
  if(!c||!c.active){b.hidden=true;return}
  b.hidden=false;
  document.getElementById('cast-who').textContent='Casting from '+(c.device||'a phone')+' over '+(c.kind==='bluetooth'?'Bluetooth':'AirPlay');
  const t=c.track&&(c.track.title||c.track.artist)?[c.track.title,c.track.artist].filter(Boolean).join(' — '):'';
  document.getElementById('cast-what').textContent=c.grace_left!=null?('Cast ended. The music comes back in '+c.grace_left+' s.'):t}
const OUTAGE_COPY={riding:'Internet down — switching to offline music soon',fading:'Internet down — playing offline music',
  on_local:'Internet down — playing offline music',waiting:'Internet down — waiting to resume'};
function renderOutage(o){
  const n=document.getElementById('outage-note');
  let t=o?OUTAGE_COPY[o.phase]:'';
  if(o&&o.phase==='returning')t='Internet back — returning to '+(o.returning_to||'your music')+' after this song';
  n.textContent=t||'';n.hidden=!t}
function renderAd(a){
  const n=document.getElementById('ad-note');
  let t='';
  if(a&&a.ad)t='Ad: '+a.ad;
  else if(a&&a.enabled&&a.enabled_count>0&&a.next_in!=null)t='Next ad in ~'+Math.max(1,Math.ceil(a.next_in/60))+' min';
  n.textContent=t;n.hidden=!t}
function render(st){
  ST=st;
  renderCast(st.cast);
  renderOutage(st.outage);
  renderAd(st.ads);
  if(st.error){document.getElementById('np-src').textContent='The playback engine isn\'t answering';document.getElementById('np-dot').className='dot bad';return}
  const live=st.cast&&st.cast.active;
  const src=st.sources.find(x=>x.key===st.current);
  let state,dot;
  if(!st.playing){state='Stopped';dot='off'}
  else if(st.paused){state='Paused';dot='cool'}
  else if(st.current&&st.starting){state='Starting';dot='cool'}
  else if(st.current){state='Playing';dot='play'}
  else{state='Looking for a source that works';dot='bad'}
  const where=st.current?(st.current_label+(src&&src.playlist?' · '+src.playlist:'')):'';
  document.getElementById('np-dot').className='dot '+(live?'play':dot);
  document.getElementById('np-src').textContent=live?'Casting overrides the music right now':(where?state+' · '+where:state);
  const t=splitTitle(live&&st.cast.track?[st.cast.track.artist,st.cast.track.title].filter(Boolean).join(' – '):st.now_playing, src&&src.playlist);
  document.getElementById('np-title').textContent=t.title||(st.current?(src&&src.playlist)||st.current_label:'Nothing playing');
  document.getElementById('np-artist').textContent=t.artist;
  document.getElementById('reason').textContent=st.current&&!live?('On '+st.current_label+' for '+fmt(st.since)+(st.last_reason?'. '+st.last_reason:'')):(live?'':st.last_reason||'');
  setArt(live?st.cast.art:st.art, live?(st.cast.device||'Phone'):((src&&src.playlist)||st.current_label||BOX), live?'i-cast':(ICONS[st.current]||'i-note'));
  const radio=st.current==='radio'&&!live;
  PREV=!!st.can_prev&&!live;                        // sources that can go back: Previous replaces Stop
  document.querySelector('.np-ctl').classList.toggle('radio',radio);
  const L=document.getElementById('ctl-left'),R=document.getElementById('ctl-right');
  const lname=radio?'Previous station':PREV?'Previous':'Stop';
  L.setAttribute('aria-label',lname);L.title=lname;
  document.getElementById('ctl-left-icon').setAttribute('href',PREV?'#i-prev':'#i-stop');
  document.getElementById('ctl-left-cap').textContent=radio?'Previous station':'';
  R.setAttribute('aria-label',radio?'Next station':'Next');R.title=radio?'Next station':'Next';
  document.getElementById('ctl-right-cap').textContent=radio?'Next station':'';
  const playing=st.playing&&st.current&&!st.paused;
  const pp=document.getElementById('ppbtn');pp.setAttribute('aria-label',playing?'Pause':'Play');pp.title=playing?'Pause':'Play';
  document.getElementById('pp-icon').setAttribute('href',playing?'#i-pause':'#i-play');
  const v=document.getElementById('vol'); if(document.activeElement!==v){v.value=st.volume;volLbl.value=st.volume}
  const m=st.monitor; document.getElementById('meter').style.width=Math.min(100,m.level/30)+'%';
  document.getElementById('mon').textContent=m.available?(m.silent_for!=null&&m.silent_for>3?'Silent for '+fmt(m.silent_for):'Output'):'Output monitor off, so silence won\'t switch sources';
  const tb=document.getElementById('srcs');
  const ae=document.activeElement;
  if(!(ae && ae.tagName==='SELECT' && tb.contains(ae))){   // only hold off while a dropdown is open
    tb.innerHTML=st.sources.map((x,i)=>{
      let pill;
      if(st.current===x.key) pill=st.starting?'<span class="pill warn">starting</span>':'<span class="pill ok">playing</span>';
      else if(!x.enabled) pill='<span class="pill">disabled</span>';
      else if(!x.ready) pill=`<span class="pill err" title="${esc(x.reason)}">not ready</span><div class="small mut">${esc(x.reason)}</div>`;
      else if(x.cooling) pill=`<span class="pill warn">retry in ${fmt(x.cooling)}</span>`;
      else pill='<span class="pill">standby</span>';
      const sel=x.playlists.length?`<select onchange="cmd('set_playlist',{source:'${x.key}',index:+this.value})">${x.playlists.map((n,j)=>`<option value="${j}" ${j===x.active?'selected':''}>${esc(n)}</option>`).join('')}</select>`
        :(IS_ADMIN?`<a href="/sources#${x.key}" class="small">add a playlist</a>`:'<span class="small mut">none yet</span>');
      return `<tr><td><span class="rank">${i+1}</span></td><td><a href="/sources#${x.key}" style="color:inherit;text-decoration:none"><b>${esc(x.label)}</b></a></td><td>${pill}</td><td style="min-width:180px">${sel}</td>
        <td data-l="Shuffle">${x.shuffle_na?'<span class="mut">—</span>':x.shuffle_locked?'<input type="checkbox" checked disabled title="Offline music always plays shuffled">':`<input type="checkbox" ${x.shuffle?'checked':''} onchange="cmd('set_shuffle',{source:'${x.key}',shuffle:this.checked})">`}</td>
        <td data-l="On"><input type="checkbox" ${x.enabled?'checked':''} ${IS_ADMIN?'':'disabled title="Admins only"'} onchange="cmd('set_enabled',{source:'${x.key}',enabled:this.checked})"></td>
        <td class="td-r">${IS_ADMIN?`<button aria-label="Move ${esc(x.label)} up" title="Move up" onclick="move('${x.key}',-1)" ${i===0?'disabled':''}>Up</button>
          <button aria-label="Move ${esc(x.label)} down" title="Move down" onclick="move('${x.key}',1)" ${i===st.sources.length-1?'disabled':''}>Down</button>
          ${i>0?`<button onclick="move('${x.key}','top')">Make primary</button>`:''}
          <button onclick="test('${x.key}',this)">Test</button>`:''}</td></tr>`}).join('');
  }
  document.getElementById('events').innerHTML=st.events.map(e=>`<tr><td class="small mut" style="white-space:nowrap">${new Date(e.t*1000).toLocaleString()}</td><td class="${e.level==='error'?'err':e.level==='warning'?'warn':''}">${esc(e.msg)}</td></tr>`).join('')||'<tr><td class="mut">Nothing yet.</td></tr>';
}
async function refresh(){try{render(await fetch('/api/status').then(r=>{if(r.status===401)location='/login';return r.json()}))}catch(e){render({error:1})}}
refresh(); setInterval(refresh,2000);
document.addEventListener('visibilitychange',()=>{ if(!document.hidden) refresh(); });
</script>
{% endblock %}
STREAMER_EOF_DASHBOARD_HTML

cat > /opt/streamer/templates/login.html <<'STREAMER_EOF_LOGIN_HTML'
{% extends "base.html" %}{% block title %}Log in{% endblock %}
{% block body %}
<style>
.login{max-width:400px;margin:24px auto 0}
.login-tile{aspect-ratio:1;max-width:200px;border-radius:6px;background:var(--accent);display:grid;place-items:center;padding:24px;margin:0 0 20px}
.login-tile img{max-width:100%;max-height:100%;object-fit:contain}
.login form{display:grid;gap:14px}
.login form label{margin:0 0 6px}
</style>
<div class="login">
  <div class="login-tile"><img src="{{ brand.logo }}" alt=""></div>
  <h1>{{ brand.name }}</h1>
  {% if no_users %}
    <div class="flash err">No accounts exist yet. On the box, run <code>sudo streamer-passwd</code> to create the admin account.</div>
  {% endif %}
  <form method="post">
    <div><label for="u">Username</label>
    <input id="u" type="text" name="username" autofocus required autocapitalize="none" autocomplete="username" spellcheck="false"></div>
    <div><label for="pw">Password</label>
    <input id="pw" type="password" name="password" required autocomplete="current-password"></div>
    <div><button class="primary">Log in</button></div>
  </form>
  <p class="small mut" style="margin-top:14px">Forgot your password? Ask an admin to reset it on the Users page.</p>
  {% if addr %}
  <div class="addr-box">
    <h2>Control the music from any phone or computer</h2>
    <p class="small mut">Join this network, then type one of these into the browser:</p>
    {% for n in addr.names %}<div class="addr">{{ n }}</div>{% endfor %}
    {% if addr.ip_url %}<p class="small mut" style="margin:10px 0 2px">Or the IP address (it changes if the router hands out a new one):</p>
    <div class="addr">{{ addr.ip_url }}</div>{% endif %}
  </div>
  {% endif %}
</div>
{% endblock %}
STREAMER_EOF_LOGIN_HTML

cat > /opt/streamer/templates/logs.html <<'STREAMER_EOF_LOGS_HTML'
{% extends "base.html" %}{% block title %}Logs{% endblock %}
{% block body %}
{% if not r.ok %}<div class="flash err">{{ r.error }}</div>{% else %}
<div class="card">
  <h2>Engine events</h2>
  <div style="max-height:420px;overflow:auto"><table><tbody>
  {% for e in r.events or [] %}<tr><td class="small mut" style="white-space:nowrap">{{ e.t|ts }}</td><td class="{{ 'err' if e.level=='error' else 'warn' if e.level=='warning' }}">{{ e.msg }}</td></tr>
  {% else %}<tr><td class="mut">No events yet.</td></tr>{% endfor %}
  </tbody></table></div>
</div>
{% for k, txt in (r.sources or {}).items() %}
<div class="card"><h2>{{ LABELS[k] }} player output</h2><pre>{{ txt or '(no output yet)' }}</pre></div>
{% endfor %}
{% if r.pairing %}<div class="card"><h2>Spotify pairing output</h2><pre>{{ r.pairing }}</pre></div>{% endif %}
<p class="small mut">Full history: <code>journalctl -u streamer-engine -u streamer-ui</code></p>
{% endif %}
{% endblock %}
STREAMER_EOF_LOGS_HTML

cat > /opt/streamer/templates/sources.html <<'STREAMER_EOF_SOURCES_HTML'
{% extends "base.html" %}{% block title %}Sources{% endblock %}
{% import "_macros.html" as ui %}
{% macro pill(ok, yes, no) %}<span class="pill {{ 'ok' if ok else 'err' }}">{{ yes if ok else no }}</span>{% endmacro %}
{% macro csrf() %}<input type="hidden" name="csrf" value="{{ csrf_token() }}">{% endmacro %}
{% block body %}
{% set order = st.priority if st else SRC_KEYS %}
{% set cast = st.cast if st and st.cast else {} %}
{% set cd = 'play' if cast.active else ('ready' if cast.enabled else 'off') %}
{% set ns = namespace(items=[('cast', '#cast', '<span class="dot ' ~ cd ~ '" data-dot="cast"></span>Casting')]) %}
{% for key in order %}
  {% set src = (st.sources | selectattr('key','equalto',key) | first) if st else none %}
  {% if not src %}{% set d = '' %}
  {% elif st.current == key %}{% set d = 'play' %}
  {% elif not src.enabled %}{% set d = 'off' %}
  {% elif not src.ready %}{% set d = 'bad' %}
  {% elif src.cooling %}{% set d = 'cool' %}
  {% else %}{% set d = 'ready' %}{% endif %}
  {% set ns.items = ns.items + [(key, '#' ~ key, '<span class="dot ' ~ d ~ '" data-dot="' ~ key ~ '"></span>' ~ LABELS[key])] %}
{% endfor %}
{{ ui.tabs(ns.items, order[0], 'sources', mode='hash') }}

{% set hints = {
  'spotify': ('Spotify link or URI', 'https://open.spotify.com/playlist/… or spotify:playlist:…'),
  'pandora': ('Pandora station link or ID', 'https://www.pandora.com/station/play/1234567890'),
  'radio':   ('Stream URL (.mp3 / .aac / .pls / .m3u)', 'http://listen.181fm.com/181-…_128k.mp3'),
  'ytmusic': ('YouTube Music playlist URL', 'https://music.youtube.com/playlist?list=…'),
  'mediaserver': ('', ''),
  'local':   ('Folder or .m3u path on this machine', '/srv/music/offline')} %}
{% set listname = {'spotify':'Playlists','pandora':'Stations','radio':'Stations','ytmusic':'Playlists','mediaserver':'Playlists & mixes','local':'Folders & playlists'} %}

{% set ap = st.airplay if st and st.airplay else {} %}
{% set bt = st.bluetooth if st and st.bluetooth else {} %}
<section class="gpanel" id="p-cast">
  <div class="card">
    <h2>Casting</h2>
    <p class="mut">People can play music from their own phone through these speakers. It takes over whatever is playing, and the box goes back to it <span id="cast-grace">{{ st.settings.cast_grace_seconds if st and st.settings else 10 }}</span> seconds after they stop.</p>
    <p id="cast-state" role="status"></p>
    <div class="row">
      <button type="button" id="cast-stop" onclick="castDo('stop')" hidden>Stop cast</button>
      {% if is_admin %}
      <button type="button" id="cast-off" onclick="castDo('enable',{value:false})" hidden>Turn casting off</button>
      <button type="button" id="cast-on" class="primary" onclick="castDo('enable',{value:true})" hidden>Turn casting on</button>
      {% endif %}
    </div>
    <p id="cast-msg" class="small mut" role="status"></p>
  </div>

  <div class="card">
    <h2>AirPlay <span class="small mut">iPhone, iPad, Mac: Apple Music and any other app</span></h2>
    <p id="ap-status"></p>
    <p id="ap-help">In the app that's playing (or Control Center), tap the AirPlay button, then <b>AirPlay &amp; Bluetooth Devices</b> if the box isn't in the first list. Pick <b>{{ st.settings.device_name if st and st.settings else 'this box' }}</b> and enter the AirPlay password.</p>
    <div class="row" id="ap-pw-row">
      <span>AirPlay password: <b class="mono" id="ap-pw-text">not set</b></span>
      <button type="button" id="ap-pw-show" onclick="showPw(this)">Show</button>
    </div>
    {% if is_admin %}
    <form class="row" style="margin-top:12px" onsubmit="event.preventDefault();castDo('password',{password:this.pw.value}).then(ok=>{if(ok){this.reset();PW=null;hidePw()}})">
      <div style="flex:1;min-width:200px"><label for="ap-pw">New AirPlay password</label>
        <input id="ap-pw" name="pw" type="text" minlength="4" maxlength="64" autocomplete="off" spellcheck="false" required></div>
      <button class="primary" id="ap-pw-btn">Set password</button>
    </form>
    {% endif %}
  </div>

  <div class="card">
    <h2>Bluetooth <span class="small mut">any phone</span></h2>
    <div id="bt-box" hidden>
      <p>A paired phone connects by tapping <b>{{ st.settings.device_name if st and st.settings else 'this box' }}</b> in its Bluetooth settings while casting is on. When it plays, it takes over the speakers. A new phone needs an admin to open pairing first.</p>
      <div class="row">
        {% if is_admin %}<button type="button" id="bt-pair" onclick="castDo('pair')">Open pairing for a new phone (2 min)</button>{% endif %}
        <span id="bt-left" class="small" role="status"></span>
      </div>
      <table style="margin-top:8px"><thead><tr><th>Paired phones</th><th></th></tr></thead><tbody id="bt-devices"></tbody></table>
    </div>
    <p id="bt-none" class="mut" hidden></p>
  </div>
</section>
<script>
let CAST=null, CAST_AT=0, PW=null;
const escH=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
function hidePw(){const t=document.getElementById('ap-pw-text'),b=document.getElementById('ap-pw-show');
  t.textContent=CAST&&CAST.airplay&&CAST.airplay.password_set?'••••••••':'not set';b.textContent='Show';b.hidden=!(CAST&&CAST.airplay&&CAST.airplay.password_set)}
async function showPw(b){
  if(b.textContent==='Hide'){hidePw();return}
  if(PW===null){const r=await fetch('/cast/airplay-password').then(x=>x.json()).catch(()=>({ok:false}));if(!r.ok)return;PW=r.password}
  document.getElementById('ap-pw-text').textContent=PW||'not set';b.textContent='Hide'}
function left(s){return s>0?Math.max(0,Math.round(s-(Date.now()-CAST_AT)/1000)):0}
function renderCast(st){
  if(!st||!st.cast)return;
  CAST=st;CAST_AT=Date.now();
  const c=st.cast,ap=st.airplay||{},bt=st.bluetooth||{},on=!!c.enabled;
  let line='<b>'+(on?'Casting is on':'Casting is off')+'</b>';
  if(c.active){line+=c.grace_left!=null?' · cast ended, music comes back in '+c.grace_left+' s'
    :' · now casting from <b>'+escH(c.device||'a phone')+'</b> over '+(c.kind==='bluetooth'?'Bluetooth':'AirPlay')}
  document.getElementById('cast-state').innerHTML=line;
  document.getElementById('cast-stop').hidden=!c.active;
  const off=document.getElementById('cast-off'),onb=document.getElementById('cast-on');
  if(off){off.hidden=!on;onb.hidden=on;onb.disabled=!ap.password_set;onb.title=ap.password_set?'':'Set an AirPlay password first'}
  document.getElementById('ap-status').innerHTML=!ap.available?'<span class="warn">AirPlay isn\'t available on this box'+(ap.error?': '+escH(ap.error):'')+'. Re-run the installer to set it up.</span>'
    :!on?'Ready, but casting is off.':ap.running?'<span class="ok">On.</span> Phones can see this box.':'Starting…';
  document.getElementById('ap-help').hidden=!ap.available;
  if(document.getElementById('ap-pw-show').textContent!=='Hide')hidePw();
  const pb=document.getElementById('ap-pw-btn');if(pb)pb.textContent=ap.password_set?'Change password':'Set password';
  const box=document.getElementById('bt-box'),none=document.getElementById('bt-none');
  box.hidden=!bt.available;none.hidden=!!bt.available;
  none.textContent=(bt.error?'Bluetooth: '+bt.error:'No Bluetooth adapter found on this box.')+' AirPlay still works.';
  if(bt.available){
    const p=document.getElementById('bt-pair');if(p)p.disabled=!on;
    const rows=(bt.devices||[]).map(d=>`<tr><td>${escH(d.name)}${d.connected?' <span class="pill ok">connected</span>':''}${c.active&&c.kind==='bluetooth'&&c.device===d.name?' <span class="pill ok">playing</span>':''}</td><td class="td-r">${IS_ADMIN?`<button type="button" class="danger" data-addr="${escH(d.address)}" onclick="castDo('forget',{address:this.dataset.addr})">Forget</button>`:''}</td></tr>`);
    document.getElementById('bt-devices').innerHTML=rows.join('')||`<tr><td colspan="2" class="mut">None yet.${IS_ADMIN?' Open pairing, then pair the phone from its Bluetooth settings.':''}</td></tr>`;
  }
  tickCast();
}
function tickCast(){
  if(!CAST||!CAST.bluetooth||!CAST.bluetooth.available)return;
  const w=CAST.bluetooth.windows||{},p=left(w.pair),k=left(w.connect),el=document.getElementById('bt-left');
  const on=!!(CAST.cast&&CAST.cast.enabled);
  el.innerHTML=p>0?`<span class="ok">Pairing open: ${p} s left</span>`:on?'<span class="mut">Paired phones can connect</span>':'<span class="mut">Casting is off</span>';
}
async function castPoll(){
  if(!document.getElementById('p-cast').classList.contains('on'))return;
  try{renderCast(await fetch('/api/status').then(r=>r.json()))}catch(e){}
}
async function castDo(action,body){
  const m=document.getElementById('cast-msg');m.textContent='Working…';
  const r=await fetch('/cast/'+action,{method:'POST',headers:{'Content-Type':'application/json','X-CSRF':CSRF},body:JSON.stringify(body||{})}).then(x=>x.json()).catch(()=>({ok:false,error:'No answer from the box.'}));
  m.textContent=r.ok?'Done.':(r.error||'That didn\'t work.');
  if(r.ok)setTimeout(()=>m.textContent='',3000);
  castPoll();setTimeout(castPoll,800);
  return r.ok}
document.addEventListener('DOMContentLoaded',()=>{
renderCast({{ {'cast': st.cast, 'airplay': st.airplay, 'bluetooth': st.bluetooth} | tojson if st and st.cast else 'null' }});
setInterval(castPoll,2000);
setInterval(tickCast,1000);
});
</script>

{% for key in order %}
{% set src = (st.sources | selectattr('key','equalto',key) | first) if st else none %}
{% set rank = loop.index %}
<section class="gpanel" id="p-{{ key }}">

  {# ---------- status header #}
  <div class="card">
    <div class="row between">
      <div>
        <div class="lbl">{{ 'Primary source' if rank == 1 else 'Fallback #' ~ (rank - 1) }}</div>
        <div style="font-size:22px;font-weight:700;margin:2px 0" class="row">
          {{ LABELS[key] }}
          {% if src %}
            {% if st.current == key %}<span class="pill ok">playing{{ ' · ' ~ src.playlist if src.playlist }}</span>
            {% elif not src.enabled %}<span class="pill">turned off</span>
            {% elif not src.ready %}<span class="pill err">not ready</span>
            {% elif src.cooling %}<span class="pill warn">retry in {{ src.cooling }}s</span>
            {% else %}<span class="pill">standby</span>{% endif %}
          {% endif %}
        </div>
        {% if src and not src.ready and src.enabled %}<div class="small err">{{ src.reason }}</div>{% endif %}
        {% if src and src.playlist and st.current != key %}<div class="small mut">Selected: <b>{{ src.playlist }}</b></div>{% endif %}
      </div>
      {% if is_admin and src %}<div class="row">
        <label class="small row" style="margin:0;color:var(--fg)"><input type="checkbox" {{ 'checked' if src.enabled }} onchange="cmd('set_enabled',{source:'{{ key }}',enabled:this.checked}).then(()=>location.reload())"> Use this source</label>
        <button onclick="testSrc('{{ key }}',this)">Test</button>
      </div>{% endif %}
    </div>
    <div class="small mut" style="margin-top:8px">Play order (primary and fallbacks) is set on <a href="/">Now Playing</a>.</div>
  </div>

  {# ---------- account / setup #}
  {% if key == 'spotify' and st %}{% set sp = st.spotify %}
  <div class="card">
    <h2>Account {{ pill(sp.paired, 'linked as ' ~ (sp.username or '?'), 'not linked') }}{% if sp.pairing %} <span class="pill warn">pairing…</span>{% endif %}</h2>
    {% if is_admin %}
    {% if not sp.installed %}<div class="flash err">go-librespot isn't installed — re-run the installer.</div>{% endif %}
    <p class="small mut">One-time setup. This box saves its own Spotify login (Premium account required) — no developer app, nothing that expires on a schedule.
      It only needs redoing if the account's password is changed or "Sign out everywhere" is used.</p>
    {% if sp.pairing and sp.pair and sp.pair.mode == 'device_auth' %}
      <div class="card inset" style="text-align:center">
        {% if sp.pair.code %}
          <div class="small mut">On your phone or computer, go to</div>
          <div style="font-size:20px;margin:6px 0"><a href="{{ sp.pair.url or 'https://spotify.com/pair' }}" target="_blank">{{ (sp.pair.url or 'https://spotify.com/pair').split('?')[0] }}</a></div>
          <div class="small mut">log in with the <b>Premium</b> account and enter this code:</div>
          <div class="mono" style="font-size:34px;margin:10px 0">{{ sp.pair.code }}</div>
          <div class="small mut">This page refreshes by itself; it'll say <b>linked</b> as soon as you approve.</div>
        {% else %}
          <div class="mut">Getting a pairing code from Spotify…</div>
        {% endif %}
      </div>
      <script>setTimeout(()=>location.reload(),4000)</script>
    {% elif sp.pairing %}
      <div class="card inset">
        <b>Pairing via Spotify Connect.</b>
        <ol class="small mut">
          <li>On a phone on the <b>same network as this box</b>, open Spotify (Premium account) and start any song.</li>
          <li>Tap the devices icon and choose <b>{{ st.settings.device_name }}</b>. The login is saved here automatically.</li>
        </ol>
      </div>
      <script>setTimeout(()=>location.reload(),4000)</script>
    {% endif %}
    <div class="row" style="margin-top:8px">
      {% if not sp.pairing and not sp.paired %}
      <form method="post" action="/accounts/spotify/pair">{{ csrf() }}<button class="primary" {{ 'disabled' if not sp.installed }}>Link Spotify account</button></form>
      {% endif %}
      {% if sp.paired %}<form method="post" action="/accounts/spotify/forget" onsubmit="return confirm('Remove the saved Spotify login from this box? (To switch accounts: remove, then link again.)')">{{ csrf() }}<button class="danger">Remove Spotify login</button></form>{% endif %}
    </div>
    <p class="small mut" style="margin-top:12px">This is not Bluetooth — the box plays through its own audio output. If someone plays this same Spotify account on another device, Spotify moves playback there; the box hears silence, fails over, and takes Spotify back on the next retry. The Spotify player (go-librespot) updates itself weekly.</p>
    {% else %}<p class="small mut">An admin links the Spotify account.</p>{% endif %}
  </div>
  {% endif %}

  {% if key == 'pandora' and st %}{% set pd = st.pandora %}
  <div class="card">
    <h2>Account {{ pill(pd.email and pd.has_password, 'login saved for ' ~ pd.email, 'not set up') }}</h2>
    {% if is_admin %}
    {% if not pd.installed %}<div class="flash err">pydora isn't installed — re-run the installer.</div>{% endif %}
    <p class="small mut">Uses your normal Pandora email and password (kept only on this box, in a file only the streamer service can read). Pandora works from US internet connections only.
      <b>Plus or Premium</b> is recommended for background music — on a free account Pandora's audio ads play through the speakers like any other track.</p>
    <form method="post" action="/accounts/pandora" class="row" style="align-items:flex-end">
      {{ csrf() }}
      <div style="flex:2;min-width:200px"><label>Email</label><input type="email" name="email" required autocomplete="off" value="{{ pd.email }}"></div>
      <div style="flex:2;min-width:200px"><label>Password</label><input type="password" name="password" autocomplete="new-password" {{ '' if pd.has_password else 'required' }}
        placeholder="{{ '•••••••• saved — leave blank to keep' if pd.has_password else '' }}"></div>
      <div style="flex:1;min-width:120px"><label>Quality</label><select name="quality">
        {% for q, n in [('high','High (192k)'),('medium','Medium (128k)'),('low','Low (64k)')] %}<option value="{{ q }}" {{ 'selected' if pd.quality == q }}>{{ n }}</option>{% endfor %}</select></div>
      <button class="primary" {{ 'disabled' if not pd.installed }}>Save &amp; test login</button>
    </form>
    {% if pd.email %}<div class="row" style="margin-top:10px">
      <form method="post" action="/accounts/pandora/forget" onsubmit="return confirm('Remove the saved Pandora login from this box?')">{{ csrf() }}<button class="danger">Remove Pandora login</button></form>
    </div>{% endif %}
    {% if pd.error %}<p class="small err">Last problem: {{ pd.error }}</p>{% endif %}
    <p class="small mut">Pandora isn't a Connect-style speaker: this box streams the station itself. Listening on the same account elsewhere at the same time can make Pandora stop one of them; the box then fails over and comes back on the next retry. The Pandora library (pydora) updates itself weekly.</p>
    {% else %}<p class="small mut">An admin sets up the Pandora login.</p>{% endif %}
  </div>
  {% endif %}

  {% if key == 'mediaserver' and st and st.mediaserver %}{% set ms = st.mediaserver %}
  <div class="card">
    <h2>Server {{ pill(ms.configured, 'connected to ' ~ ((ms.server_name ~ ' ' ~ ms.server_version)|trim or 'server'), 'not set up') }}{% if ms.configured %} <span class="pill">{{ 'on this network' if ms.lan else 'over the internet' }}</span>{% endif %}</h2>
    {% if is_admin %}
    <p class="small mut">Plays music from your own music server: Navidrome, or any server with the Subsonic API (Gonic, Airsonic, Nextcloud Music, Ampache and others).
      The login is kept only on this box, in a file only the streamer service can read. Tip: create a separate user on your server for this box, without admin rights.</p>
    <form method="post" action="/accounts/mediaserver" class="row" style="align-items:flex-end">
      {{ csrf() }}
      <div style="flex:1;min-width:150px"><label for="ms-type">Server type</label><select id="ms-type" name="type">
        {% for t, n in ms.types.items() %}<option value="{{ t }}" {{ 'selected' if ms.type == t }}>{{ n }}</option>{% endfor %}</select></div>
      <div style="flex:3;min-width:240px"><label for="ms-url">Server address</label><input id="ms-url" type="text" name="url" required autocomplete="off" spellcheck="false"
        value="{{ ms.url }}" placeholder="http://192.168.1.10:4533 or https://music.example.com"></div>
      <div style="flex:2;min-width:150px"><label for="ms-user">Username</label><input id="ms-user" type="text" name="username" required autocomplete="off" spellcheck="false" value="{{ ms.username }}"></div>
      <div style="flex:2;min-width:150px"><label for="ms-pw">Password</label><input id="ms-pw" type="password" name="password" autocomplete="new-password" {{ '' if ms.has_password else 'required' }}
        placeholder="{{ '•••••••• saved — leave blank to keep' if ms.has_password else '' }}"></div>
      <button class="primary" onclick="this.textContent='Testing…'">Test &amp; save</button>
    </form>
    {% if ms.configured %}
    <form method="post" action="/accounts/mediaserver/options" class="row" style="align-items:flex-end;margin-top:12px">
      {{ csrf() }}
      <div style="flex:2;min-width:160px"><label for="ms-lib">Library</label><select id="ms-lib" name="library">
        <option value="">All libraries</option>
        {% for l in ms.libraries %}<option value="{{ l.id }}" {{ 'selected' if ms.library == (l.id|string) }}>{{ l.name }}</option>{% endfor %}</select></div>
      <div style="flex:2;min-width:160px"><label for="ms-q">Stream quality</label><select id="ms-q" name="quality">
        {% for q, n in [('original','Original (as stored)'),('320','320 kbps MP3'),('192','192 kbps MP3'),('128','128 kbps MP3')] %}<option value="{{ q }}" {{ 'selected' if ms.quality == q }}>{{ n }}</option>{% endfor %}</select></div>
      <label class="small row" style="margin:0 0 10px;color:var(--fg)"><input type="checkbox" name="report_plays" {{ 'checked' if ms.report_plays }}> Report plays to the server</label>
      <button>Save</button>
    </form>
    <p class="small mut">The library applies to random mixes and starred songs; playlists play as they are on the server. Original quality suits a server on this network; pick a lower one if the server is reached over a slow internet upload.</p>
    <div class="row" style="margin-top:10px">
      <form method="post" action="/accounts/mediaserver/forget" onsubmit="return confirm('Remove the media server login and its playlists from this box?')">{{ csrf() }}<button class="danger">Remove media server login</button></form>
    </div>
    {% if ms.password_sent and not ms.lan and ms.url.startswith('http://') %}<p class="small warn">This server doesn't accept login tokens, so the box sends the password itself. Use an https:// address for a server reached over the internet.</p>{% endif %}
    {% endif %}
    {% if ms.error %}<p class="small err">Last problem: {{ ms.error }}</p>{% endif %}
    <p class="small mut">A server on this network keeps playing when the internet goes down. One reached over the internet fades to offline music like the streaming services.</p>
    {% else %}<p class="small mut">An admin sets up the media server login.</p>{% endif %}
  </div>
  {% endif %}

  {% if key == 'ytmusic' and st %}
  <div class="card">
    <h2>Account {{ pill(st.ytmusic.cookies, 'cookies loaded', 'no cookies — public playlists only, may show ads') }}</h2>
    {% if is_admin %}
    <p class="small mut">For Premium (no ads) and private playlists, export <b>cookies.txt</b> (Netscape format) from a browser logged into YouTube Music —
      e.g. with the "Get cookies.txt LOCALLY" extension, using a private/incognito window you then close, so the cookies don't get rotated. Cookies expire eventually; re-upload if YouTube Music starts failing.</p>
    <form method="post" action="/accounts/yt/cookies" enctype="multipart/form-data" class="row">
      {{ csrf() }}<input type="file" name="cookies" accept=".txt,text/plain"><button class="primary">Upload</button>
    </form>
    <div class="row" style="margin-top:10px">
      {% if st.ytmusic.cookies %}<form method="post" action="/accounts/yt/cookies/delete">{{ csrf() }}<button class="danger">Remove cookies</button></form>{% endif %}
      <form method="post" action="/accounts/yt/update">{{ csrf() }}<button {{ 'disabled' if st.ytmusic.updating }}>{{ 'Updating…' if st.ytmusic.updating else 'Update yt-dlp now' }}</button></form>
    </div>
    <p class="small mut">yt-dlp also updates itself weekly. When YouTube changes something, an update is usually the fix.</p>
    {% else %}<p class="small mut">An admin manages the YouTube login cookies.</p>{% endif %}
  </div>
  {% endif %}

  {% if key == 'local' %}
  <div class="grid">
    <div class="card">
      <div class="lbl">Library</div>
      <div style="font-size:22px;font-weight:700;margin:4px 0">{{ tracks|length }} songs <span class="mut small">· {{ total|mb }}</span></div>
      <div class="small mut">{{ uploaded }} uploaded from the browser · {{ tracks|length - uploaded }} from the install USB</div>
      <div class="small mut" style="margin-top:6px">Free disk space: <b class="gold">{{ free|mb }}</b> (uploads stop 1 GB short of full)</div>
      <div class="small mut" style="margin-top:6px">Always plays on random shuffle and needs no internet — the last-resort fallback.</div>
    </div>
    <div class="card">
      <div class="lbl">Upload songs</div>
      <label id="drop" for="pick" class="drop">
        <b>Drop audio files here</b> or click to choose<br>
        <span class="small mut">{{ exts|join(', ') }} — they're added to the shuffle right away</span>
      </label>
      <input id="pick" type="file" multiple accept="{{ exts|join(',') }},audio/*" style="display:none">
      <div id="queue" class="small" style="margin-top:8px"></div>
    </div>
  </div>
  {% endif %}

  {# ---------- playlists / stations #}
  <div class="card">
    <div class="row between">
      <h2 style="margin:0">{{ listname[key] }}</h2>
      <div class="row">
        {% if is_admin and key == 'spotify' and st and st.spotify.paired %}<a class="btn" href="/playlists/spotify-import">Import from my Spotify…</a>{% endif %}
        {% if is_admin and key == 'pandora' and st and st.pandora.email %}<a class="btn" href="/playlists/pandora-import" onclick="this.textContent='Loading stations…'">Import my Pandora stations…</a>{% endif %}
        {% if is_admin and key == 'radio' %}<a class="btn" href="/playlists/radio-test" onclick="this.textContent='Testing every station…'">Test all stations</a>{% endif %}
        {% if is_admin and key == 'mediaserver' and st and st.mediaserver and st.mediaserver.configured %}<a class="btn" href="/playlists/mediaserver-import" onclick="this.textContent='Loading from the server…'">Add from server…</a>{% endif %}
      </div>
    </div>
    <table style="margin-top:8px">
      <thead><tr><th>Name</th><th>{{ 'Link / path' if is_admin }}</th><th></th></tr></thead>
      <tbody>
      {% for p in cfg.get(key, []) %}
        <tr>
          <td><b>{{ p.name }}</b>{% if src and src.active == loop.index0 %} <span class="pill ok">selected</span>{% endif %}</td>
          <td class="small mut" style="word-break:break-all">{{ p.ref if is_admin }}</td>
          <td class="td-r">
            {% if not (src and src.active == loop.index0) %}
            <form class="inline" method="post" action="/playlists/activate">{{ csrf() }}<input type="hidden" name="source" value="{{ key }}"><input type="hidden" name="index" value="{{ loop.index0 }}"><button>Use</button></form>{% endif %}
            {% if is_admin %}<form class="inline" method="post" action="/playlists/delete" data-confirm="Remove {{ p.name }}?">{{ csrf() }}<input type="hidden" name="source" value="{{ key }}"><input type="hidden" name="index" value="{{ loop.index0 }}"><button class="danger">Remove</button></form>{% endif %}
          </td>
        </tr>
      {% else %}
        <tr><td colspan="3" class="mut">None yet.{% if key == 'pandora' and is_admin and not (st and st.pandora.email) %} Save the Pandora login above, then import your stations.{% endif %}{% if key == 'spotify' and is_admin and not (st and st.spotify.paired) %} Link the account above, then import playlists or paste a link below.{% endif %}{% if key == 'mediaserver' and is_admin %} {{ 'Use "Add from server" to pick playlists or a random mix.' if st and st.mediaserver and st.mediaserver.configured else 'Log in to the server above, then pick playlists or a random mix.' }}{% endif %}</td></tr>
      {% endfor %}
      </tbody>
    </table>
    {% if is_admin and key != 'mediaserver' %}<form method="post" action="/playlists/add" class="row" style="margin-top:12px;align-items:flex-end">
      {{ csrf() }}<input type="hidden" name="source" value="{{ key }}">
      <div style="flex:1;min-width:160px"><label>Name</label><input type="text" name="name" required placeholder="Lobby – daytime"></div>
      <div style="flex:2;min-width:240px"><label>{{ hints[key][0] }}</label><input type="text" name="ref" required placeholder="{{ hints[key][1] }}"></div>
      <button class="primary">Add</button>
    </form>{% endif %}
    {% if key == 'ytmusic' %}<p class="small mut">Private playlists need the cookies above. Playlists are re-read every time the source starts.</p>{% endif %}
    {% if key == 'pandora' %}<p class="small mut">Pandora picks the songs, so there's no shuffle setting; <b>Skip</b> goes to the next song.</p>{% endif %}
    {% if key == 'mediaserver' %}<p class="small mut">A <b>random mix</b> keeps drawing new songs from the server, so it doesn't repeat. Playlists and starred songs are re-read every time the source starts. On Now Playing, <b>Previous</b> goes back a song (or to the start of the song after 3 seconds) and <b>Next</b> skips.</p>{% endif %}
    {% if key == 'radio' %}<p class="small mut">Free internet radio — no account, nothing to expire. If the selected station is down, the box tries the next ones in this list. On Now Playing, <b>Skip</b> changes station.</p>{% endif %}
    {% if key == 'local' %}<p class="small mut">Normally just the library folder <code>/srv/music/offline</code>. Admins can add another folder or an .m3u file on this machine.</p>{% endif %}
  </div>

  {% if key == 'radio' %}
  <section class="card" id="find-stations">
    <h2>Find stations</h2>
    <form class="row" onsubmit="findStations(event)">
      <div style="flex:3;min-width:200px"><label for="fs-q">Name or genre</label><input id="fs-q" type="text" placeholder="classic rock, jazz, KSHE…" minlength="2" required></div>
      <div style="flex:1;min-width:90px"><label for="fs-c">Country</label><input id="fs-c" type="text" value="US" maxlength="2"></div>
      <button class="primary">Search</button>
    </form>
    <p id="fs-msg" class="small mut" role="status"></p>
    <table id="fs-res" hidden><thead><tr><th>Station</th><th>Genre</th><th>Quality</th><th></th></tr></thead><tbody></tbody></table>
    <p class="small mut">Station list from radio-browser.info. Added stations are saved on the box and keep working without it.</p>
  </section>
  <script>
  const FS_ADMIN={{ 'true' if is_admin else 'false' }};
  function fsCell(tr,text){const td=document.createElement('td');td.textContent=text;tr.appendChild(td);return td}
  async function findStations(ev){
    ev.preventDefault();
    const msg=document.getElementById('fs-msg'),tbl=document.getElementById('fs-res'),body=tbl.querySelector('tbody');
    msg.textContent='Searching…';body.replaceChildren();tbl.hidden=true;
    const q=encodeURIComponent(document.getElementById('fs-q').value),c=encodeURIComponent(document.getElementById('fs-c').value);
    let r;try{r=await fetch(`/radio/search?q=${q}&country=${c}`).then(x=>x.json())}catch(e){r={ok:false,error:'No answer from the box.'}}
    if(!r.ok){msg.textContent=r.error;return}
    if(!r.results.length){msg.textContent='No stations found. Try a shorter name or another genre.';return}
    msg.textContent=`${r.results.length} station(s), most popular first.`;
    for(const s of r.results){
      const tr=document.createElement('tr');
      fsCell(tr,s.name);fsCell(tr,s.tags.slice(0,3).join(', '));fsCell(tr,[s.codec,s.bitrate?s.bitrate+' kbps':''].filter(Boolean).join(' · '));
      const td=fsCell(tr,'');
      const t=document.createElement('button');t.type='button';t.textContent='Test';
      t.onclick=async()=>{t.textContent='Testing…';const p=await fetch('/radio/probe',{method:'POST',headers:{'Content-Type':'application/json','X-CSRF':CSRF},body:JSON.stringify({url:s.url})}).then(x=>x.json()).catch(()=>({ok:false}));t.textContent=p.ok?'Works':'No sound'};
      td.appendChild(t);
      if(FS_ADMIN){const a=document.createElement('button');a.type='button';a.className='primary';a.textContent='Add';
        a.onclick=async()=>{a.disabled=true;const p=await fetch('/radio/add-found',{method:'POST',headers:{'Content-Type':'application/json','X-CSRF':CSRF},body:JSON.stringify({name:s.name,url:s.url,favicon:s.favicon})}).then(x=>x.json()).catch(()=>({ok:false,error:'no answer'}));a.textContent=p.ok?'Added':(p.error||'Failed');if(p.ok)setTimeout(()=>location.reload(),800);else a.disabled=false};
        td.appendChild(a)}
      body.appendChild(tr)}
    tbl.hidden=false}
  </script>
  {% endif %}

  {% if key == 'local' %}
  <form method="post" action="/music/delete" class="card" onsubmit="return confirmDel()">
    {% set ro = not is_admin %}
    {{ csrf() }}
    <div class="row between">
      <h2 style="margin:0">Songs</h2>
      <div class="row">
        <input id="filter" type="text" placeholder="Filter…" style="width:220px" oninput="filt()">
        {% if not ro %}<button class="danger" id="delbtn" disabled>Remove selected</button>{% endif %}
      </div>
    </div>
    {% if ro %}<p class="small mut">Only an admin can remove songs.</p>{% endif %}
    <p class="small mut">Songs marked <span class="pill">USB</span> came from the stick's <b>Music Offline</b> folder: removing one here works now, but it comes back the next time the installer runs unless you delete it from the USB too. <span class="pill ok">uploaded</span> songs are kept across installer runs.</p>
    <table>
      <thead><tr><th>{% if not ro %}<input type="checkbox" onchange="all_(this.checked)" title="select all shown">{% endif %}</th><th>Song</th><th>Folder</th><th class="td-r">Size</th></tr></thead>
      <tbody id="songs">
      {% for t in tracks %}
        <tr data-s="{{ (t.name ~ ' ' ~ t.folder)|lower }}">
          <td>{% if not ro %}<input type="checkbox" name="f" value="{{ t.id }}" onchange="cnt()">{% endif %}</td>
          <td>{{ t.name }}</td>
          <td class="small">{% if t.uploaded %}<span class="pill ok">uploaded</span>{% else %}<span class="pill">USB</span> <span class="mut">{{ t.folder }}</span>{% endif %}</td>
          <td class="td-r small mut">{{ t.size|mb }}</td>
        </tr>
      {% else %}<tr><td colspan="4" class="mut">No offline songs yet — upload some above.</td></tr>{% endfor %}
      </tbody>
    </table>
  </form>
  {% endif %}
</section>
{% endfor %}
<style>
.drop{display:block;margin:10px 0 0;padding:26px 14px;text-align:center;border:2px dashed var(--line);border-radius:12px;cursor:pointer;color:var(--fg);background:color-mix(in srgb,var(--a) 5%,transparent)}
.drop.over{border-color:var(--accent);background:color-mix(in srgb,var(--a) 15%,transparent)}
.qrow{display:flex;justify-content:space-between;gap:8px;padding:3px 0;border-bottom:1px solid var(--line)}
</style>
{% endblock %}
{% block script %}
<script>
const esc=s=>String(s??'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
async function testSrc(key,btn){btn.disabled=true;btn.textContent='Testing…';
  const r=await fetch('/api/cmd',{method:'POST',headers:{'Content-Type':'application/json','X-CSRF':CSRF},body:JSON.stringify({action:'test_source',source:key})}).then(r=>r.json()).catch(()=>({ok:false,error:'no response'}));
  alert((r.ok?'Works: ':'Problem: ')+(r.msg||r.error||''));btn.disabled=false;btn.textContent='Test';}

// keep the status dots on the tabs live
async function dots(){
  try{const st=await fetch('/api/status').then(r=>r.json()); if(!st.sources) return;
    st.sources.forEach(x=>{const d=document.querySelector(`[data-dot="${x.key}"]`); if(!d) return;
      d.className='dot '+(st.current===x.key?'play':!x.enabled?'off':!x.ready?'bad':x.cooling?'cool':'ready');});
  }catch(e){}
}
setInterval(dots,5000);

// offline library: upload / filter / remove
const drop=document.getElementById('drop'), pick=document.getElementById('pick'), q=document.getElementById('queue');
if(drop){
  ['dragenter','dragover'].forEach(e=>drop.addEventListener(e,ev=>{ev.preventDefault();drop.classList.add('over')}));
  ['dragleave','drop'].forEach(e=>drop.addEventListener(e,ev=>{ev.preventDefault();drop.classList.remove('over')}));
  drop.addEventListener('drop',ev=>send([...ev.dataTransfer.files]));
  pick.addEventListener('change',()=>send([...pick.files]));
}
let busy=false;
async function send(files){
  if(busy||!files.length)return; busy=true; let ok=0;
  q.innerHTML=files.map((f,i)=>`<div class="qrow"><span>${esc(f.name)}</span><span id="q${i}" class="mut">waiting</span></div>`).join('');
  for(let i=0;i<files.length;i++){
    const st=document.getElementById('q'+i);
    try{
      const r=await up(files[i],p=>st.textContent=p+'%');
      if(r.ok){st.textContent='Added';st.className='ok';ok++}
      else{st.textContent='Not added: '+(r.errors||[r.error]).join('; ');st.className='err'}
    }catch(e){st.textContent='Not added: '+e;st.className='err'}
  }
  busy=false; pick.value='';
  if(ok) q.insertAdjacentHTML('beforeend',`<div style="margin-top:8px">${ok} song(s) added. <a href="#local" onclick="location.reload();return false">Refresh the list</a></div>`);
}
function up(file,prog){return new Promise((res,rej)=>{
  const fd=new FormData(); fd.append('files',file);
  const x=new XMLHttpRequest(); x.open('POST','/music/upload');
  x.setRequestHeader('X-CSRF',CSRF); x.setRequestHeader('X-Requested-With','fetch');
  x.upload.onprogress=e=>{if(e.lengthComputable)prog(Math.round(e.loaded*100/e.total))};
  x.onload=()=>{if(x.status===401){location='/login';return}
    if(x.status===413){res({ok:false,errors:['file too large (max 500 MB)']});return}
    try{res(JSON.parse(x.responseText))}catch(e){rej('HTTP '+x.status)}};
  x.onerror=()=>rej('network error'); x.send(fd);
})}
function rows(){return [...document.querySelectorAll('#songs tr[data-s]')]}
function filt(){const v=document.getElementById('filter').value.toLowerCase();rows().forEach(r=>r.style.display=r.dataset.s.includes(v)?'':'none')}
function all_(c){rows().forEach(r=>{if(r.style.display!=='none')r.querySelector('input').checked=c});cnt()}
function cnt(){const n=document.querySelectorAll('#songs input:checked').length;const b=document.getElementById('delbtn');if(!b)return;b.disabled=!n;b.textContent=n?`Remove selected (${n})`:'Remove selected'}
function confirmDel(){const n=document.querySelectorAll('#songs input:checked').length;return confirm(`Delete ${n} song(s) from the box? USB songs come back on the next installer run unless removed from the stick.`)}
</script>
{% endblock %}
STREAMER_EOF_SOURCES_HTML

cat > /opt/streamer/templates/branding.html <<'STREAMER_EOF_BRANDING_HTML'
{% extends "base.html" %}{% block title %}Theme{% endblock %}
{% macro csrf() %}<input type="hidden" name="csrf" value="{{ csrf_token() }}">{% endmacro %}
{% block body %}
{% set psfx = '' if ui_port == 80 else ':' ~ ui_port %}
{% if port_st and port_st.pending %}
<div class="card" id="port-keep" style="border-color:var(--warn)">
  <h2>Keep port {{ port_st.port }}?</h2>
  <p>The web page moved from port {{ port_st.old_port }} to port {{ port_st.port }}. If you can see this, it works.
  Press <b>Keep</b>, or it goes back to port {{ port_st.old_port }} in <b id="port-left" data-left="{{ port_st.seconds_left }}" data-old="{{ port_st.old_port }}">{{ port_st.seconds_left }}</b> seconds.</p>
  <button class="primary" id="port-keep-btn">Keep port {{ port_st.port }}</button>
</div>
{% endif %}
<p class="small mut" style="margin:0 0 16px">Make the page look like your business: its name, logo, colors and the easy web address. Changes apply to everyone right away.</p>

<div class="grid">
  {# ---------- name #}
  <form method="post" action="/theme/name" class="card" id="name">
    {{ csrf() }}
    <h2>Device name</h2>
    <label>Name</label>
    <input type="text" name="name" value="{{ brand.name }}" maxlength="40" required>
    <p class="small mut">Shown at the top of every page, on the login page and in the browser tab — and it's the speaker name people see in Spotify. Spotify reconnects for a few seconds when it changes.</p>
    <button class="primary">Save name</button>
  </form>

  {# ---------- address #}
  <form method="post" action="/theme/address" class="card" id="address">
    {{ csrf() }}
    <h2>Web page address</h2>
    <label>Friendly name</label>
    <div class="row" style="flex-wrap:nowrap">
      <span class="mut">http://</span><input type="text" name="mdns" value="{{ mdns }}" placeholder="music" pattern="[a-zA-Z0-9]([a-zA-Z0-9\-]{0,30}[a-zA-Z0-9])?" style="min-width:0"><span class="mut">.local/</span>
    </div>
    <div class="small" style="margin-top:8px">
      {% set ms = mdns_state %}
      {% if not mdns %}<span class="pill">extra name off</span>
      {% elif ms and ms.name == mdns and ms.ok %}<span class="pill ok">Announcing {{ ms.name }}.local at {{ ms.ip }}</span>
      {% elif ms and ms.name == mdns and not ms.ok %}<span class="pill err">{{ ms.msg }}</span>
      {% else %}<span class="pill warn">updating… refresh in a few seconds</span>{% endif %}
    </div>
    <p class="small mut">Use a different name for each box on the same network. <b>http://{{ host }}.local{{ psfx }}/</b> always works too.</p>
    <div class="row">
      <button class="primary">Save address</button>
      {% if mdns %}<button name="none" value="1" onclick="return confirm('Turn off the extra name? http://{{ host }}.local{{ psfx }}/ keeps working.')">Turn off</button>{% endif %}
    </div>
  </form>

  {# ---------- port #}
  <form class="card" id="port" onsubmit="return false">
    <h2>Web page port</h2>
    <label>Port</label>
    <div class="row" style="flex-wrap:nowrap;align-items:center">
      <input type="number" name="port" id="port-in" value="{{ ui_port }}" min="1" max="65535" style="max-width:9em">
      <span class="pill" id="port-pill">current</span>
    </div>
    <p class="small mut">Port 80 gives the plain address <b>http://{{ mdns or host }}.local/</b>. Pick another port (such as 8090) only if this computer already runs a website on 80.
    After you apply, the page moves to the new address and you have 3 minutes to press <b>Keep</b>; if the new address doesn't work, the old port comes back by itself.</p>
    <button class="primary" id="port-apply">Change port</button>
  </form>
</div>

{# ---------- logo #}
<div class="card" id="logo">
  <h2>Logo {% if brand.custom_logo %}<span class="pill ok">custom</span>{% else %}<span class="pill">default</span>{% endif %}</h2>
  <div class="grid" style="align-items:start">
    <div>
      <div class="lbl">Login page</div>
      <div class="logo-prev"><img src="{{ brand.logo }}" alt="current logo"></div>
      <div class="lbl" style="margin-top:12px">Header</div>
      <div class="hdr-prev"><img src="{{ brand.logo }}" alt=""><span>{{ brand.name }}</span></div>
      {% if brand.custom_logo %}
      <form method="post" action="/theme/logo-reset" style="margin-top:12px" onsubmit="return confirm('Go back to the default logo?')">{{ csrf() }}<button>Use the default logo</button></form>
      {% endif %}
    </div>
    <div>
      <form method="post" action="/theme/logo" enctype="multipart/form-data">
        {{ csrf() }}
        <label>Upload from this computer</label>
        <div class="row"><input type="file" name="logo" accept="image/png,image/jpeg,image/webp,image/gif" required style="flex:1;min-width:0"><button class="primary">Upload</button></div>
      </form>
      <form method="post" action="/theme/logo-url" style="margin-top:14px" onsubmit="this.querySelector('button').textContent='Downloading…'">
        {{ csrf() }}
        <label>Or use an image link</label>
        <div class="row"><input type="text" name="url" required placeholder="https://example.com/logo.png" style="flex:1;min-width:0"><button class="primary">Use link</button></div>
      </form>
      <div class="card inset small" style="margin-top:14px;padding:12px 14px">
        <b>Recommended logo</b>
        <ul class="mut" style="margin:6px 0 0;padding-left:18px">
          <li>PNG with a <b>transparent background</b> (JPG, WEBP and GIF also work)</li>
          <li>Square, about <b>400 × 400 px</b>, or wide, about <b>600 × 200 px</b> — no wider than 3 : 1</li>
          <li>At least <b>200 px tall</b> so it stays sharp; <b>5 MB</b> max</li>
          <li>The whole logo with a little space around it — not a cropped thumbnail</li>
        </ul>
        <div class="mut" style="margin-top:6px">It's shown 44 px tall in the header and up to 160 px tall on the login page. Bigger files are scaled down automatically and empty transparent edges are trimmed.</div>
      </div>
      <p class="small mut" style="margin-top:10px">Need to find it?
        <a href="https://www.google.com/search?tbm=isch&q={{ (brand.name ~ ' logo png transparent')|urlencode }}" target="_blank" rel="noopener">Search images for “{{ brand.name }} logo”</a>,
        open the one you want, right-click it and choose <b>Copy image address</b>, then paste it above. Only use a logo you have the right to use.</p>
    </div>
  </div>
</div>

{# ---------- theme #}
<form method="post" action="/theme/theme" class="card" id="theme">
  {{ csrf() }}
  <h2>Colors</h2>
  <p class="small mut">Pick a preset or make your own. The page previews it as you click. <b>Save theme</b> keeps it.</p>
  <div class="themes">
    {% for key, t in themes.items() %}
    <label class="theme-opt">
      <input type="radio" name="theme" value="{{ key }}" {{ 'checked' if b.theme == key }} data-p="{{ t.p }}" data-a="{{ t.a }}" data-base="{{ t.base }}">
      <span class="sw" style="--sp:{{ t.p }};--sa:{{ t.a }};--sb:{{ t.base }}"><i></i><i></i><i></i></span>
      <b>{{ t.label }}</b>{% if key == 'gunmetal' %}<span class="small mut"> default</span>{% endif %}
    </label>
    {% endfor %}
    <label class="theme-opt">
      <input type="radio" name="theme" value="custom" id="t-custom" {{ 'checked' if b.theme == 'custom' }}>
      <span class="sw" id="sw-custom" style="--sp:{{ b.custom.p }};--sa:{{ b.custom.a }};--sb:{{ b.custom.base }}"><i></i><i></i><i></i></span>
      <b>Custom</b><span class="small mut"> your colors</span>
    </label>
  </div>

  <div id="custom-box" class="card inset" style="margin-top:14px">
    <div class="grid" style="grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:12px">
      {% for k, lbl, hint in [('p','Primary','buttons, artwork tiles, active tab'),('a','Highlight','small highlights'),('base','Background tint','mixed into the dark background')] %}
      <div>
        <label>{{ lbl }} <span class="mut">({{ hint }})</span></label>
        <div class="row" style="flex-wrap:nowrap">
          <input type="color" data-k="{{ k }}" value="{{ b.custom[k] }}" class="cpick">
          <input type="text" name="{{ k }}" data-k="{{ k }}" value="{{ b.custom[k] }}" class="chex" maxlength="7" pattern="#[0-9a-fA-F]{6}" spellcheck="false">
        </div>
      </div>
      {% endfor %}
    </div>
    <p class="small mut" style="margin-bottom:0">Enter your company's hex codes (like <code>#1f6feb</code>). The background always stays dark so text is easy to read; the tint just shades it.</p>
  </div>

  <div class="theme-prev" aria-label="Preview">
    <div class="art-mini"><span>{{ brand.name }}</span></div>
    <div><p class="small mut" style="margin:0 0 8px">Preview</p><span class="btn primary" aria-hidden="true">Play</span> <span class="btn" aria-hidden="true">Next</span></div>
  </div>

  <div class="row" style="margin-top:14px">
    <button class="primary">Save theme</button>
    <button type="button" onclick="location.reload()">Undo preview</button>
  </div>
</form>

<style>
.logo-prev{display:grid;place-items:center;height:180px;padding:10px;border-radius:8px;border:1px solid var(--line);
  background:repeating-conic-gradient(rgba(255,255,255,.04) 0 25%,transparent 0 50%) 0 0/18px 18px,var(--field)}
.logo-prev img{max-height:160px;max-width:300px;width:auto;height:auto;object-fit:contain}
.hdr-prev{display:flex;align-items:center;gap:12px;padding:12px 14px;border-radius:8px;border:1px solid var(--line);background:var(--ground)}
.hdr-prev img{height:40px;width:auto;max-width:180px;object-fit:contain}
.hdr-prev span{font-weight:700;font-size:17px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.themes{display:grid;gap:10px;grid-template-columns:repeat(auto-fit,minmax(170px,1fr))}
.theme-opt{display:flex;flex-wrap:wrap;align-items:center;gap:6px 10px;margin:0;padding:12px;min-height:52px;border-radius:8px;cursor:pointer;color:var(--fg);
  border:1px solid var(--line);background:var(--ground)}
.theme-opt:hover{border-color:var(--mut)}
.theme-opt:has(input:checked){border-color:var(--accent);box-shadow:0 0 0 1px var(--accent) inset}
.theme-opt:has(input:focus-visible){outline:2px solid var(--accent);outline-offset:2px}
.theme-opt input{position:absolute;opacity:0;pointer-events:none}
.sw{display:flex;flex:none}
.sw i{width:22px;height:22px;border-radius:50%;border:2px solid var(--ground);margin-left:-6px}
.sw i:first-child{margin-left:0;background:var(--sp)}.sw i:nth-child(2){background:var(--sa)}.sw i:nth-child(3){background:var(--sb)}
.cpick{width:44px;height:38px;padding:2px;border:1px solid var(--line);border-radius:8px;background:var(--field);flex:none;cursor:pointer}
.chex{font-family:var(--mono)}
#custom-box{display:none}
.theme-prev{display:flex;align-items:center;gap:18px;margin-top:16px}
.art-mini{width:96px;height:96px;border-radius:6px;background:var(--accent);color:var(--on-accent);padding:10px;display:flex;align-items:flex-end;font-weight:700;font-size:15px;line-height:1.05;overflow:hidden}
#theme:has(#t-custom:checked) #custom-box{display:block}
</style>
{% endblock %}
{% block script %}
<script>
// live preview: put the chosen colours on the page itself
const root=document.documentElement;
function preview(c){ ['p','a','base'].forEach(k=>{ if(c[k]) root.style.setProperty('--'+k,c[k]); }); if(c.p){ root.style.setProperty('--accent',c.p); root.style.setProperty('--on-accent',canopyOn(c.p)); } }
function customCols(){ const o={}; document.querySelectorAll('.chex').forEach(i=>o[i.dataset.k]=i.value); return o; }
document.querySelectorAll('input[name=theme]').forEach(r=>r.addEventListener('change',()=>{
  preview(r.value==='custom'?customCols():{p:r.dataset.p,a:r.dataset.a,base:r.dataset.base});
}));
const okHex=v=>/^#[0-9a-f]{6}$/i.test(v);
function syncCustom(k,v){
  document.querySelectorAll(`[data-k="${k}"]`).forEach(i=>{ if(i.value.toLowerCase()!==v.toLowerCase()) i.value=v; });
  const sw=document.getElementById('sw-custom'); sw.style.setProperty({p:'--sp',a:'--sa',base:'--sb'}[k],v);
  document.getElementById('t-custom').checked=true; preview(customCols());
}
document.querySelectorAll('.cpick').forEach(i=>i.addEventListener('input',()=>syncCustom(i.dataset.k,i.value)));
document.querySelectorAll('.chex').forEach(i=>i.addEventListener('input',()=>{
  let v=i.value.trim(); if(v && v[0]!=='#') v='#'+v;
  if(/^#[0-9a-f]{3}$/i.test(v)) v='#'+v.slice(1).split('').map(c=>c+c).join('');
  i.style.borderColor=okHex(v)?'':'var(--err)';
  if(okHex(v)){ i.value=v; syncCustom(i.dataset.k,v); }
}));

// web page port: live check, apply + move, Keep countdown
const pjson=(url,opt)=>fetch(url,Object.assign({headers:{'Content-Type':'application/json','X-CSRF':CSRF,'X-Requested-With':'fetch'}},opt||{})).then(r=>r.json()).catch(()=>({ok:false,error:"couldn't reach the box"}));
const portIn=document.getElementById('port-in'), portPill=document.getElementById('port-pill'), portBtn=document.getElementById('port-apply');
const pill=(cls,txt)=>{ portPill.className='pill'+(cls?' '+cls:''); portPill.textContent=txt; };
let portT=null;
function portCheck(){
  const v=portIn.value.trim();
  pjson('/api/port/check?p='+encodeURIComponent(v)).then(r=>{
    if(portIn.value.trim()!==v) return;
    if(!r.ok){ pill('err',r.error); portBtn.disabled=true; return; }
    if(r.current){ pill('','current'); portBtn.disabled=true; }
    else if(r.free){ pill('ok','free'); portBtn.disabled=false; }
    else { pill('err','used by '+r.owner); portBtn.disabled=true; }
  });
}
if(portIn){
  portBtn.disabled=true;
  portIn.addEventListener('input',()=>{ clearTimeout(portT); pill('','checking…'); portBtn.disabled=true; portT=setTimeout(portCheck,400); });
  portBtn.addEventListener('click',()=>{
    const p=parseInt(portIn.value,10);
    if(!confirm('Move the web page to port '+p+'?\n\nThis page will move to the new address. You then have 3 minutes to press Keep, or the old port comes back.')) return;
    portBtn.disabled=true; portBtn.textContent='Changing…';
    pjson('/api/port/apply',{method:'POST',body:JSON.stringify({port:String(p)})}).then(r=>{
      if(!r.ok){ pill('err',r.error); portBtn.textContent='Change port'; return; }
      portBtn.textContent='Moving to the new address…';
      const origin=location.protocol+'//'+location.hostname+(r.port===80?'':':'+r.port);
      // wait until the web page answers on the new port (it restarts a couple of seconds after Apply)
      const t0=Date.now(), go=()=>{ location.href=origin+'/theme'; };
      const probe=()=>fetch(origin+'/login',{mode:'no-cors',cache:'no-store'}).then(go,()=>{ Date.now()-t0>25000?go():setTimeout(probe,1000); });
      setTimeout(probe,3000);
    });
  });
}
const keepBtn=document.getElementById('port-keep-btn'), leftEl=document.getElementById('port-left');
if(keepBtn){
  let left=parseInt(leftEl.dataset.left,10)||0;
  const old=parseInt(leftEl.dataset.old,10);
  const back=()=>{ location.href=location.protocol+'//'+location.hostname+(old===80?'':':'+old)+'/theme'; };
  const tick=setInterval(()=>{ left=Math.max(0,left-1); leftEl.textContent=left;
    if(!left){ clearInterval(tick); keepBtn.disabled=true; keepBtn.textContent='Going back to port '+old+'…'; setTimeout(back,12000); } },1000);
  keepBtn.addEventListener('click',()=>{ keepBtn.disabled=true;
    pjson('/api/port/keep',{method:'POST'}).then(r=>{ if(r.ok) location.reload(); else { keepBtn.disabled=false; alert(r.error); } }); });
}
</script>
{% endblock %}
STREAMER_EOF_BRANDING_HTML

cat > /opt/streamer/templates/network.html <<'STREAMER_EOF_NETWORK_HTML'
{% extends "base.html" %}{% block title %}Network{% endblock %}
{% block body %}
{% set pend = st.pending if st and st.ok else none %}
{% if pend %}
<div class="card inset" id="pending">
  <h2>Keep the new IP settings?</h2>
  <p>New settings were applied to <b>{{ pend.device }}</b>. If this page can't reach the box anymore, nothing is lost —
    they undo themselves in <b id="cd">{{ pend.remaining }}</b> seconds unless you keep them.</p>
  {% if pend.new_ip and pend.new_ip != pend.old_ip %}
  <p class="small mut">The address changed to <b class="gold">{{ pend.new_ip }}</b>. If you opened this page by IP, go to
    <a id="newurl" data-ip="{{ pend.new_ip }}" href="#">http://{{ pend.new_ip }}/network</a>
    {% if addr.names %}or <b>{{ addr.names[0] }}network</b>{% endif %}, log in, and press Keep there.</p>
  {% endif %}
  <div class="row">
    <button class="primary" onclick="netcmd('confirm')">Keep these settings</button>
    <button onclick="netcmd('revert')">Undo now</button>
  </div>
</div>
{% endif %}

{% if not st or not st.ok %}
  <div class="flash err">Couldn't read the network settings: {{ st.error if st else 'no answer' }}</div>
{% else %}

{% if not st.nm %}
<div class="card">
  <h2>Network settings are managed outside Canopy</h2>
  <p class="small mut">This computer's network is set up by its operating system's own tools, so this page only shows it.
    To change DHCP/static and Wi-Fi from here, run the installer again and answer <b>Yes</b> to
    <i>"Manage network settings from the web page"</i>.</p>
</div>
{% endif %}

<p class="small mut" style="margin:0 0 14px">Computer name: <b>{{ st.hostname }}</b>
  {% if addr.names %} · reachable at {% for n in addr.names %}<code>{{ n }}</code>{{ ', ' if not loop.last }}{% endfor %}{% endif %}</p>

{% for d in st.devices %}
<div class="card {{ 'accent' if d.default }}" data-dev="{{ d.device }}">
  <div class="row between">
    <h2 style="margin:0">{{ 'Wi-Fi' if d.type == 'wifi' else 'Ethernet' }} <span class="mut small">{{ d.device }}</span>
      {% if d.state == 'connected' %}<span class="pill ok">connected{{ ' · ' ~ d.ssid if d.ssid }}</span>
      {% elif d.state == 'unavailable' %}<span class="pill">{{ 'no cable' if d.type == 'ethernet' else 'off' }}</span>
      {% else %}<span class="pill">{{ d.state }}</span>{% endif %}
      {% if d.default %}<span class="pill warn">internet</span>{% endif %}
    </h2>
    {% if st.nm and d.uuid and not pend %}<button onclick="toggle('{{ d.device }}')">Change IP settings</button>{% endif %}
  </div>
  <table style="margin-top:8px"><tbody>
    <tr><td class="mut" style="width:150px">Address type</td><td>{{ {'auto':'DHCP (automatic)','manual':'Static (fixed)'}.get(d.method, '—' if not d.method or d.method == 'unknown' else d.method) }}</td></tr>
    <tr><td class="mut">IP address</td><td>{% for a in d.ip4 %}<b class="addr" style="font-size:15px">{{ a.split('/')[0] }}</b> <span class="mut small">subnet <span class="mask" data-p="{{ a.split('/')[1] }}"></span> (/{{ a.split('/')[1] }})</span><br>{% else %}<span class="mut">none</span>{% endfor %}</td></tr>
    <tr><td class="mut">Gateway (router)</td><td>{{ d.gateway or '—' }}</td></tr>
    <tr><td class="mut">DNS servers</td><td>{{ d.dns|join(', ') or '—' }}</td></tr>
    {% if d.type == 'wifi' and d.signal is not none %}<tr><td class="mut">Signal</td><td>{{ d.signal }}%</td></tr>{% endif %}
    <tr><td class="mut">MAC address</td><td class="small">{{ d.mac or '—' }}</td></tr>
  </tbody></table>

  {% if st.nm and d.uuid and not pend %}
  {% set cur = d.ip4[0] if d.ip4 else '' %}
  <form class="ipform card inset" id="f-{{ d.device }}" style="display:none;margin-top:14px" onsubmit="return applyIp(event,this)" data-uuid="{{ d.uuid }}" data-default="{{ '1' if d.default }}">
    <div class="row" style="gap:18px">
      <label class="row" style="margin:0;color:var(--fg)"><input type="radio" name="method" value="auto" {{ 'checked' if d.method != 'manual' }} onchange="modeChg(this.form)"> DHCP (automatic from the router)</label>
      <label class="row" style="margin:0;color:var(--fg)"><input type="radio" name="method" value="manual" {{ 'checked' if d.method == 'manual' }} onchange="modeChg(this.form)"> Static (fixed address)</label>
    </div>
    <div class="static grid" style="grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:0 12px">
      <div><label>IP address</label><input type="text" name="address" value="{{ cur.split('/')[0] if cur }}" placeholder="192.168.1.50" inputmode="decimal"></div>
      <div><label>Subnet mask</label><select name="prefix">{% for p, m in masks.items() %}<option value="{{ p }}" {{ 'selected' if (cur and cur.split('/')[1]|int == p) or (not cur and p == 24) }}>{{ m }} (/{{ p }})</option>{% endfor %}</select></div>
      <div><label>Gateway (router)</label><input type="text" name="gateway" value="{{ d.gateway }}" placeholder="192.168.1.1" inputmode="decimal"></div>
    </div>
    <div class="grid" style="grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:0 12px">
      <div><label>DNS server 1 <span class="mut dnshint">(optional)</span></label><input type="text" name="dns1" value="{{ d.dns[0] if d.method == 'manual' and d.dns }}" placeholder="router or 1.1.1.1" inputmode="decimal"></div>
      <div><label>DNS server 2 <span class="mut">(optional)</span></label><input type="text" name="dns2" value="{{ d.dns[1] if d.method == 'manual' and d.dns|length > 1 }}" placeholder="8.8.8.8" inputmode="decimal"></div>
    </div>
    <p class="small mut">After you apply, you have 3 minutes to press <b>Keep</b>. If the box becomes unreachable, the old settings come back by themselves.
      Pick a static address outside your router's DHCP range (or reserve it in the router) so no other device gets it.</p>
    <div class="row"><button class="primary">Apply</button><button type="button" onclick="toggle('{{ d.device }}')">Cancel</button></div>
  </form>
  {% endif %}
</div>
{% else %}
<div class="card"><p class="mut">No network adapters found.</p></div>
{% endfor %}

{# ---------- Wi-Fi #}
{% if st.nm %}
<div class="card" id="wifi">
  <div class="row between">
    <h2 style="margin:0">Wi-Fi networks</h2>
    {% if st.wifi_hw %}<button class="primary" id="scanbtn" onclick="scan()">Scan</button>{% endif %}
  </div>
  {% if not st.wifi_hw %}
    <p class="small mut">This computer has no Wi-Fi adapter. Use Ethernet, or plug in a USB Wi-Fi adapter that Linux supports and reload this page.</p>
  {% else %}
    <div id="nets" style="margin-top:10px"><p class="small mut">Press <b>Scan</b> to look for networks.</p></div>
    <details style="margin-top:10px"><summary class="small" style="cursor:pointer">Hidden network…</summary>
      <div class="row" style="margin-top:8px;align-items:flex-end">
        <div style="flex:1;min-width:160px"><label>Network name (SSID)</label><input type="text" id="h-ssid" maxlength="32"></div>
        <div style="flex:1;min-width:160px"><label>Password</label><input type="password" id="h-pw" maxlength="64" autocomplete="new-password"></div>
        <button onclick="connect(document.getElementById('h-ssid').value,document.getElementById('h-pw').value,true,this)">Connect</button>
      </div>
    </details>
    {% if st.saved_wifi %}
    <h2 style="margin-top:18px">Saved networks</h2>
    <table><tbody>
      {% for w in st.saved_wifi %}<tr><td><b>{{ w.name }}</b>{% if w.active %} <span class="pill ok">connected</span>{% endif %}</td>
        <td class="td-r"><button class="danger" onclick="forget('{{ w.uuid }}','{{ w.name|e }}',{{ 'true' if w.active else 'false' }})">Forget</button></td></tr>{% endfor %}
    </tbody></table>
    {% endif %}
    <p class="small mut">Home and business Wi-Fi with a password (WPA/WPA2/WPA3) and open networks are supported. Networks that ask for a username (enterprise / 802.1X) and captive-portal guest Wi-Fi are not.</p>
  {% endif %}
</div>
{% endif %}
{% endif %}
<style>
.netrow{display:flex;align-items:center;gap:12px;padding:10px 6px;border-bottom:1px solid var(--line);cursor:pointer}
.netrow:hover{background:rgba(255,255,255,.03)}
.bars{display:inline-flex;align-items:flex-end;gap:2px;height:14px;flex:none}
.bars i{width:4px;background:var(--line);border-radius:1px}.bars i.on{background:var(--a)}
.bars i:nth-child(1){height:4px}.bars i:nth-child(2){height:7px}.bars i:nth-child(3){height:10px}.bars i:nth-child(4){height:14px}
.netpw{display:none;gap:8px;padding:8px 6px 12px 36px;border-bottom:1px solid var(--line);align-items:center;flex-wrap:wrap}
.netpw.on{display:flex}
</style>
{% endblock %}
{% block script %}
<script>
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
async function napi(action,body){
  const r=await fetch('/api/net/'+action,{method:'POST',headers:{'Content-Type':'application/json','X-CSRF':CSRF},body:JSON.stringify(body||{})});
  if(r.status===401){location='/login?next=/network';return {ok:false}}
  return r.json().catch(()=>({ok:false,error:'bad response'}));
}
// subnet masks from prefix
document.querySelectorAll('.mask').forEach(el=>{const p=+el.dataset.p;const m=p?(0xffffffff<<(32-p))>>>0:0;el.textContent=[24,16,8,0].map(s=>(m>>>s)&255).join('.')});
function toggle(dev){const f=document.getElementById('f-'+dev);f.style.display=f.style.display==='none'?'block':'none';modeChg(f)}
function modeChg(f){const st=f.method.value==='manual';f.querySelector('.static').style.display=st?'grid':'none';
  f.querySelector('.dnshint').textContent=st?'(blank = use the gateway)':'(blank = from the router)'}
async function applyIp(ev,f){
  ev.preventDefault();
  const body={uuid:f.dataset.uuid,method:f.method.value,address:f.address.value.trim(),prefix:+f.prefix.value,gateway:f.gateway.value.trim(),
    dns:[f.dns1.value.trim(),f.dns2.value.trim()].filter(Boolean)};
  const willMove=body.method==='manual'&&body.address&&location.hostname===f.closest('.card').querySelector('.addr')?.textContent&&body.address!==location.hostname;
  if(!confirm((body.method==='auto'?'Switch to DHCP?':'Set a static address of '+body.address+'?')+
     '\n\nThe connection blips for a few seconds. You then have 3 minutes to press Keep, or the old settings come back.'+
     (willMove?'\n\nYou opened this page by IP, so it will move to the new address.':''))) return false;
  const b=f.querySelector('button.primary'); b.disabled=true; b.textContent='Applying…';
  const r=await napi('ipv4_set',body);
  if(!r.ok){alert(r.error||'failed');b.disabled=false;b.textContent='Apply';return false}
  const port=location.port?':'+location.port:'';
  if(willMove){ setTimeout(()=>location.href='http://'+body.address+port+'/network',6000); b.textContent='Moving to the new address…'; }
  else setTimeout(()=>location.reload(),6000);
  return false;
}
async function netcmd(a){const r=await napi(a);if(!r.ok&&r.error)alert(r.error);setTimeout(()=>location.reload(),a==='revert'?6000:300)}
const nu=document.getElementById('newurl');if(nu){nu.href='http://'+nu.dataset.ip+(location.port?':'+location.port:'')+'/network';nu.textContent=nu.href}
const cdEl=document.getElementById('cd');
if(cdEl){let n=+cdEl.textContent;setInterval(()=>{n=Math.max(0,n-1);cdEl.textContent=n;if(n===0)setTimeout(()=>location.reload(),8000)},1000)}

// ---- Wi-Fi
const bars=s=>{const n=s>75?4:s>50?3:s>25?2:1;return '<span class="bars">'+[1,2,3,4].map(i=>`<i class="${i<=n?'on':''}"></i>`).join('')+'</span>'};
async function scan(){
  const btn=document.getElementById('scanbtn'), box=document.getElementById('nets');
  btn.disabled=true; btn.textContent='Scanning…'; box.innerHTML='<p class="small mut">Looking for networks (takes up to 15 seconds)…</p>';
  const r=await napi('scan'); btn.disabled=false; btn.textContent='Scan again';
  if(!r.ok){box.innerHTML=`<p class="err small">${esc(r.error)}</p>`;return}
  if(!r.networks.length){box.innerHTML='<p class="small mut">No networks found.</p>';return}
  box.innerHTML=r.networks.map((n,i)=>`
    <div class="netrow" onclick="pick(${i})">${bars(n.signal)}<b style="flex:1">${esc(n.ssid)}</b>
      ${n.in_use?'<span class="pill ok">connected</span>':n.saved?'<span class="pill">saved</span>':''}
      ${n.enterprise?'<span class="pill err" title="needs a username">enterprise</span>':''}
      <span class="small mut">${n.secure?'🔒 ':''}${n.signal}%</span></div>
    <div class="netpw" id="pw${i}">
      ${n.enterprise?'<span class="small err">This network needs a username and password (802.1X), which isn\'t supported.</span>':
        `${n.secure?`<input type="password" placeholder="Wi-Fi password" maxlength="64" style="flex:1;min-width:180px" autocomplete="new-password" onkeydown="if(event.key==='Enter')this.nextElementSibling.click()">`:'<span class="small mut" style="flex:1">Open network — no password</span>'}
         <button class="primary" onclick="connect(${JSON.stringify(n.ssid).replace(/"/g,'&quot;')},this.previousElementSibling&&this.previousElementSibling.tagName==='INPUT'?this.previousElementSibling.value:'',false,this)">Connect</button>`}
    </div>`).join('');
}
function pick(i){document.querySelectorAll('.netpw').forEach((e,j)=>e.classList.toggle('on',j===i&&!e.classList.contains('on')));
  const inp=document.querySelector('#pw'+i+' input'); if(inp) inp.focus()}
async function connect(ssid,pw,hidden,btn){
  if(!ssid){alert('Enter the network name');return}
  const onWifi={{ 'true' if st and st.ok and (st.devices|selectattr('type','equalto','wifi')|selectattr('state','equalto','connected')|list) and not (st.devices|selectattr('type','equalto','ethernet')|selectattr('state','equalto','connected')|list) else 'false' }};
  if(onWifi && !confirm('This box is on Wi-Fi right now. Switching networks may disconnect this page; if it joins a different network, find it there at its .local name.\n\nContinue?')) return;
  btn.disabled=true; btn.textContent='Connecting…';
  const r=await napi('wifi_connect',{ssid,password:pw,hidden});
  btn.disabled=false; btn.textContent='Connect';
  alert(r.ok?r.msg:('That didn\'t work: '+(r.error||'no answer')));
  if(r.ok) location.reload();
}
async function forget(uuid,name,active){
  if(!confirm(`Forget "${name}"?`+(active?'\n\nThis box is connected to it now and will disconnect from it.':'')))return;
  const r=await napi('wifi_forget',{uuid}); if(!r.ok) alert(r.error); location.reload();
}
document.querySelectorAll('.ipform').forEach(modeChg);
</script>
{% endblock %}
STREAMER_EOF_NETWORK_HTML

cat > /opt/streamer/templates/radio_test.html <<'STREAMER_EOF_RADIO_TEST_HTML'
{% extends "base.html" %}{% block title %}Station test{% endblock %}
{% block body %}
<h1>Internet Radio — station test</h1>
{% if not r.ok %}<div class="flash err">{{ r.error }}</div>{% else %}
{% set good = r.results | selectattr('ok') | list %}
<div class="card">
  <p><b>{{ good|length }} of {{ r.results|length }}</b> stations are streaming right now.</p>
  <table>
    <thead><tr><th></th><th>Station</th><th>Result</th></tr></thead>
    <tbody>
    {% for s in r.results %}
      <tr><td>{% if s.ok %}<span class="pill ok">OK</span>{% else %}<span class="pill err">down</span>{% endif %}</td>
          <td><b>{{ s.name }}</b><div class="small mut" style="word-break:break-all">{{ s.ref }}</div></td>
          <td class="small mut">{{ s.detail }}</td></tr>
    {% endfor %}
    </tbody>
  </table>
  <div style="margin-top:12px"><a class="btn" href="/sources#radio">Back to Internet Radio</a></div>
</div>
{% endif %}
{% endblock %}
STREAMER_EOF_RADIO_TEST_HTML

cat > /opt/streamer/templates/updates.html <<'STREAMER_EOF_UPDATES_HTML'
{% extends "base.html" %}{% block title %}Updates{% endblock %}
{% block body %}
<section class="sect" id="upd-main">
  <h2>Software version</h2>
  <p>Canopy Audio <b class="mono">{{ installed }}</b></p>
  <p class="small mut" id="upd-checked">{% if r and r.checked %}Last checked {{ r.checked|ts }}{% else %}Not checked yet{% endif %}</p>

  <div id="upd-result">
  {% if r and not r.ok %}
    <div class="flash err" role="status">{{ r.error }}</div>
  {% elif r and r.available and r.available.rollback %}
    <h2>You're on a beta release</h2>
    <p><b class="mono">{{ installed }}</b> is a beta, and beta releases are turned off on this box. The latest stable release is <b class="mono">{{ r.available.version }}</b>{% if r.available.published %} (published {{ r.available.published }}){% endif %}.</p>
    <p class="small mut">Switching back installs that stable release. Settings, logins, accounts, theme and songs are kept, but features that are newer than it stop showing until you update again. Music stops for a moment while it restarts.</p>
    {% if r.available.notes %}<details><summary class="small">What's in {{ r.available.version }}</summary><div class="upd-notes">{{ r.available.notes }}</div></details>{% endif %}
    <div class="row" style="margin-top:12px"><button class="primary" id="upd-go" data-v="{{ r.available.version }}" data-rollback="1">Switch to stable {{ r.available.version }}</button></div>
    <p class="small mut">Or turn <b>Include beta releases</b> back on below to stay on betas.</p>
  {% elif r and r.available %}
    <h2>{{ r.available.version }} is available</h2>
    <p class="small mut">{% if r.available.published %}Published {{ r.available.published }}{% endif %}{% if r.available.prerelease %} · <span class="pill warn">beta</span>{% endif %}</p>
    {% if r.available.notes %}<div class="upd-notes">{{ r.available.notes }}</div>{% endif %}
    <p class="small mut">Settings, logins, accounts, theme and songs are kept. Music stops for a moment while it restarts.</p>
    <div class="row" style="margin-top:12px"><button class="primary" id="upd-go" data-v="{{ r.available.version }}">Update to {{ r.available.version }}</button></div>
  {% elif r %}
    <p>You're running the current version, {{ installed }}.</p>
  {% endif %}
  </div>

  <div class="row" style="margin-top:16px"><button id="upd-check">Check for updates</button><span class="small mut" id="upd-msg" role="status"></span></div>
</section>

<section class="sect" id="upd-chan">
  <h2>Beta releases</h2>
  <label><input type="checkbox" id="upd-beta" {{ 'checked' if channel == 'beta' }}> Include beta releases</label>
  <p class="small mut">Beta releases are early versions for trying out new features. Leave this off on boxes people rely on.</p>
</section>

<section class="sect" id="upd-progress" hidden>
  <h2 id="upd-ptitle"></h2>
  <p class="small mut" id="upd-pstate"></p>
  <pre id="upd-log" hidden></pre>
  <div class="row" id="upd-retry" hidden><button id="upd-again">Try again</button></div>
</section>

<style>
.upd-notes{white-space:pre-wrap;background:var(--ground-2);border:1px solid var(--line);border-radius:8px;padding:12px 14px;margin:10px 0;max-height:320px;overflow:auto;font-size:15px}
.mono{font-family:var(--mono);font-weight:500}
</style>
<script>
(function(){
const CSRF=document.querySelector('meta[name=csrf]').content;
const $=id=>document.getElementById(id);
const post=(url,body)=>fetch(url,{method:'POST',headers:{'Content-Type':'application/json','X-CSRF':CSRF,'X-Requested-With':'fetch'},body:JSON.stringify(body||{})});
$('upd-check').onclick=async()=>{
  $('upd-check').disabled=true; $('upd-msg').textContent='Checking…';
  try{ await post('/system/update/check'); }catch(e){}
  location.reload();
};
$('upd-beta').onchange=async e=>{
  $('upd-msg').textContent='Saving…';
  try{ const r=await (await post('/system/update/channel',{beta:e.target.checked})).json();
       if(!r.ok){ $('upd-msg').textContent=r.error||'That didn’t work.'; e.target.checked=!e.target.checked; return; }
       $('upd-msg').textContent='Saved. Checking for updates…';
       try{ await post('/system/update/check'); }catch(err){}
       location.reload();
  }catch(err){ $('upd-msg').textContent='That didn’t work.'; e.target.checked=!e.target.checked; }
};
const go=$('upd-go');
if(go) go.onclick=async()=>{
  const v=go.dataset.v;
  if(go.dataset.rollback && !confirm('Switch this box back to stable '+v+'?')) return;
  go.disabled=true; $('upd-msg').textContent='Starting…';
  let r; try{ r=await (await post('/system/update/apply',{version:v})).json(); }catch(e){ r={ok:false,error:'That didn’t work. Try again.'}; }
  if(!r.ok){ $('upd-msg').textContent=r.error||'That didn’t work.'; go.disabled=false; return; }
  watch(v);
};
$('upd-again').onclick=()=>location.reload();
function watch(v){
  $('upd-main').hidden=true; $('upd-chan').hidden=true; $('upd-progress').hidden=false;
  $('upd-ptitle').textContent=(go&&go.dataset.rollback?'Switching back to ':'Updating to ')+v+'… this can take up to 30 minutes on small boxes';
  const started=Date.now(), LABEL={downloading:'Downloading…',verifying:'Checking the download…',installing:'Installing…'};
  const tick=async()=>{
    if(Date.now()-started>45*60*1000){ $('upd-pstate').textContent='Still working — check System → Logs'; return; }
    let s=null;
    try{ const res=await fetch('/system/update/status',{headers:{'X-Requested-With':'fetch'},cache:'no-store'});
         if(res.status===401){ location.href='/login?next=/updates'; return; }
         s=await res.json(); }catch(e){ s=null; }
    if(!s){ $('upd-pstate').textContent='Restarting… this page reconnects on its own.'; return setTimeout(tick,3000); }
    if(s.state==='done' && s.installed===v){ $('upd-ptitle').textContent='Updated to '+v; $('upd-pstate').textContent=''; return setTimeout(()=>location.reload(),2000); }
    if(s.state==='failed'){
      $('upd-ptitle').textContent='The update didn’t finish';
      $('upd-pstate').textContent=s.error||'';
      if(s.log_tail && s.log_tail.length){ $('upd-log').textContent=s.log_tail.join('\n'); $('upd-log').hidden=false; }
      $('upd-retry').hidden=false; return;
    }
    $('upd-pstate').textContent=LABEL[s.state]||'Restarting… this page reconnects on its own.';
    setTimeout(tick,3000);
  };
  tick();
}
})();
</script>
{% endblock %}
STREAMER_EOF_UPDATES_HTML

cat > /opt/streamer/templates/settings.html <<'STREAMER_EOF_SETTINGS_HTML'
{% extends "base.html" %}{% block title %}Settings{% endblock %}
{% block body %}
{% if st %}{% set s = st.settings %}
<form method="post" class="card">
  <input type="hidden" name="csrf" value="{{ csrf_token() }}">
  <h2>Playback</h2>
  <div class="grid">
    <div><label>After power loss / reboot</label>
      <select name="boot_behavior">
        <option value="always" {{ 'selected' if s.boot_behavior=='always' }}>Always start playing</option>
        <option value="resume" {{ 'selected' if s.boot_behavior=='resume' }}>Resume last state (stay stopped if it was stopped)</option>
        <option value="stopped" {{ 'selected' if s.boot_behavior=='stopped' }}>Stay stopped</option>
      </select></div>
    <div><label>Output device</label>
      <select name="sink">
        {% for k in sinks.get('sinks', []) %}<option value="{{ k }}" {{ 'selected' if k==sinks.get('default') }}>{{ k }}</option>{% else %}<option value="">(none found)</option>{% endfor %}
      </select></div>
  </div>
  <h2 style="margin-top:20px">Failover</h2>
  <div class="grid">
    <div><label>Fail over after this many seconds of silence</label><input type="number" min="5" max="600" name="silence_timeout" value="{{ s.silence_timeout }}"></div>
    <div><label>Silence threshold (RMS; raise if hiss counts as "sound")</label><input type="number" min="1" max="5000" name="silence_threshold" value="{{ s.silence_threshold }}"></div>
    <div><label>Start-up grace period (seconds)</label><input type="number" min="10" max="300" name="startup_grace" value="{{ s.startup_grace }}"></div>
    <div><label>Retry higher-priority source every (minutes)</label><input type="number" min="1" max="1440" name="retry_minutes" value="{{ s.retry_minutes }}"></div>
    <div><label>Skip a failed source for (seconds)</label><input type="number" min="10" max="3600" name="cooldown_seconds" value="{{ s.cooldown_seconds }}"></div>
    <div><label>Resume after a cast (seconds)</label><input type="number" min="3" max="120" name="cast_grace_seconds" value="{{ s.cast_grace_seconds or 10 }}"></div>
    <div><label><input type="checkbox" name="outage_enabled" {{ 'checked' if s.outage_enabled is not defined or s.outage_enabled }}> Fade to offline music when the internet drops</label></div>
    <div><label>Check the internet every (seconds)</label><input type="number" min="2" max="60" name="outage_check_seconds" value="{{ s.outage_check_seconds or 5 }}"></div>
    <div><label>Internet must be back for (seconds) before returning</label><input type="number" min="10" max="600" name="outage_stable_seconds" value="{{ s.outage_stable_seconds or 60 }}"></div>
    <div><label>Crossfade length (seconds)</label><input type="number" min="1" max="30" name="outage_fade_seconds" value="{{ s.outage_fade_seconds or 5 }}"></div>
    <div><label>Start the fade with this much buffered audio left (seconds)</label><input type="number" min="3" max="60" name="outage_buffer_margin" value="{{ s.outage_buffer_margin or 10 }}"></div>
    <div><label>Fade in after silence (seconds)</label><input type="number" min="1" max="30" name="outage_fadein_seconds" value="{{ s.outage_fadein_seconds or 8 }}"></div>
    <div><label>Fade in when returning (seconds)</label><input type="number" min="1" max="30" name="outage_return_fade_seconds" value="{{ s.outage_return_fade_seconds or 3 }}"></div>
    <div><label><input type="checkbox" name="radio_art_lookup" {{ 'checked' if s.radio_art_lookup is not defined or s.radio_art_lookup }}> Look up album art for radio songs</label>
      <div class="small mut">Sends the artist and song name to Apple's iTunes search to find the cover.</div></div>
    <div><label><input type="checkbox" name="update_daily_check" {{ 'checked' if s.update_daily_check is not defined or s.update_daily_check }}> Check for updates once a day</label>
      <div class="small mut">Shows a dot on System when a new version is out. It never installs anything on its own.</div></div>
  </div>
  <div style="margin-top:16px"><button class="primary">Save settings</button></div>
</form>
{% endif %}
<div class="card">
  <h2>Name, logo, colors &amp; address</h2>
  <p class="small mut">The device name (also the Spotify speaker name), logo, theme colors and the easy web address are on the <a href="/theme">Theme</a> tab.</p>
</div>
{% endblock %}
STREAMER_EOF_SETTINGS_HTML

cat > /opt/streamer/templates/ads.html <<'STREAMER_EOF_ADS_HTML'
{% extends "base.html" %}{% block title %}Ads{% endblock %}
{% import "_macros.html" as ui %}
{% macro csrf() %}<input type="hidden" name="csrf" value="{{ csrf_token() }}">{% endmacro %}
{% block body %}
{% set a = ads_settings %}
{% set live = st.ads if st and st.ads else none %}
<div class="card">
  <h2>Store ads</h2>
  <p class="small mut">Short announcements that play between the music. The music fades down, one ad plays, and the music fades back up where it left off. Ads are never played over a cast, and never while the box is stopped or paused.</p>
  {% if live and live.enabled and not live.enabled_count %}<div class="flash err" role="status">Ads are on, but no ads are enabled.</div>{% endif %}
  <form method="post" action="/ads/settings">
    {{ csrf() }}
    <div class="grid">
      <div><label><input type="checkbox" name="ads_enabled" {{ 'checked' if a.enabled }}> Play ads</label>
        <div class="small mut">Off by default. Turning ads on starts the timer fresh, so no ad plays right away.</div></div>
      <div><label for="ads_interval">Play an ad every (minutes)</label>
        <input id="ads_interval" type="number" min="1" max="240" name="ads_interval_minutes" value="{{ a.interval }}" required></div>
      <div><label for="ads_order">Order</label>
        <select id="ads_order" name="ads_order">
          <option value="in_order" {{ 'selected' if a.order == 'in_order' }}>In order</option>
          <option value="shuffle" {{ 'selected' if a.order == 'shuffle' }}>Shuffle</option>
        </select></div>
      <div><label for="ads_timing">When</label>
        <select id="ads_timing" name="ads_timing">
          <option value="song_end" {{ 'selected' if a.timing == 'song_end' }}>At the end of a song</option>
          <option value="interval" {{ 'selected' if a.timing == 'interval' }}>Exactly on time</option>
        </select></div>
    </div>
    <div style="margin-top:16px"><button class="primary">Save ad settings</button></div>
  </form>
  <p class="small mut" style="margin-top:12px">The interval counts only music that is actually playing. "At the end of a song" waits for the song to finish (up to 3 minutes), so the music is never cut off mid-line.</p>
</div>

<div class="grid">
  <div class="card">
    <div class="lbl">Upload ads</div>
    <label id="drop" for="pick" class="drop">
      <b>Drop audio files here</b> or click to choose<br>
      <span class="small mut">{{ exts|join(', ') }}. New ads are turned on and go to the end of the order.</span>
    </label>
    <input id="pick" type="file" multiple accept="{{ exts|join(',') }},audio/*" style="display:none">
    <div id="queue" class="small" style="margin-top:8px"></div>
    <div class="small mut" style="margin-top:6px">Free disk space: <b class="gold">{{ free|mb }}</b> (uploads stop 1 GB short of full)</div>
  </div>
  <div class="card">
    <div class="lbl">Loudness</div>
    <p class="small mut">Every ad is levelled to about the same loudness as the music, whatever its mastering. If one still sounds too loud or too quiet, adjust its trim below. The uploaded file is never changed.</p>
  </div>
</div>

<div class="card">
  <h2>Ads in the library</h2>
  <table class="stack">
    <thead><tr><th>Ad</th><th>On</th>{% if a.order == 'in_order' %}<th>Order</th>{% endif %}<th>Volume trim</th><th class="td-r">Plays</th><th>Last played</th><th></th></tr></thead>
    <tbody>
    {% for ad in ads %}
      <tr>
        <td><b>{{ ad.name }}</b></td>
        <td data-l="On"><form class="inline" method="post" action="/ads/update">{{ csrf() }}<input type="hidden" name="name" value="{{ ad.name }}">
          <input type="hidden" name="enabled" value="{{ '0' if ad.enabled else '1' }}">
          <button aria-label="{{ 'Turn off ' if ad.enabled else 'Turn on ' }}{{ ad.name }}" aria-pressed="{{ 'true' if ad.enabled else 'false' }}">{{ 'On' if ad.enabled else 'Off' }}</button></form></td>
        {% if a.order == 'in_order' %}<td data-l="Order"><form class="inline" method="post" action="/ads/update">{{ csrf() }}<input type="hidden" name="name" value="{{ ad.name }}">
          <button name="move" value="up" aria-label="Move {{ ad.name }} up" title="Move up" {{ 'disabled' if loop.first }}>Up</button>
          <button name="move" value="down" aria-label="Move {{ ad.name }} down" title="Move down" {{ 'disabled' if loop.last }}>Down</button></form></td>{% endif %}
        <td data-l="Trim"><form class="inline" method="post" action="/ads/update">{{ csrf() }}<input type="hidden" name="name" value="{{ ad.name }}">
          <select name="trim_db" aria-label="Volume trim for {{ ad.name }}" onchange="this.form.submit()">
            {% for v in range(-6, 7) %}<option value="{{ v }}" {{ 'selected' if v == ad.trim_db }}>{{ '%+d dB'|format(v) if v else '0 dB' }}</option>{% endfor %}
          </select><noscript><button>Set</button></noscript></form></td>
        <td class="td-r" data-l="Plays">{{ ad.plays }}</td>
        <td class="small mut" data-l="Last">{{ ad.last_played or 'never' }}</td>
        <td class="td-r"><form class="inline" method="post" action="/ads/delete" data-confirm="Delete {{ ad.name }} from the box?">{{ csrf() }}<input type="hidden" name="name" value="{{ ad.name }}"><button class="danger" aria-label="Delete {{ ad.name }}">Delete</button></form></td>
      </tr>
    {% else %}<tr><td colspan="7" class="mut">No ads yet. Upload some above.</td></tr>{% endfor %}
    </tbody>
  </table>
</div>
<style>
.drop{display:block;margin:10px 0 0;padding:26px 14px;text-align:center;border:2px dashed var(--line);border-radius:12px;cursor:pointer;color:var(--fg);background:color-mix(in srgb,var(--a) 5%,transparent)}
.drop.over{border-color:var(--accent);background:color-mix(in srgb,var(--a) 15%,transparent)}
.qrow{display:flex;justify-content:space-between;gap:8px;padding:3px 0;border-bottom:1px solid var(--line)}
</style>
{% endblock %}
{% block script %}
<script>
const esc=s=>String(s??'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const drop=document.getElementById('drop'), pick=document.getElementById('pick'), q=document.getElementById('queue');
['dragenter','dragover'].forEach(e=>drop.addEventListener(e,ev=>{ev.preventDefault();drop.classList.add('over')}));
['dragleave','drop'].forEach(e=>drop.addEventListener(e,ev=>{ev.preventDefault();drop.classList.remove('over')}));
drop.addEventListener('drop',ev=>send([...ev.dataTransfer.files]));
pick.addEventListener('change',()=>send([...pick.files]));
let busy=false;
async function send(files){
  if(busy||!files.length)return; busy=true; let ok=0;
  q.innerHTML=files.map((f,i)=>`<div class="qrow"><span>${esc(f.name)}</span><span id="q${i}" class="mut">waiting</span></div>`).join('');
  for(let i=0;i<files.length;i++){
    const st=document.getElementById('q'+i);
    try{
      const r=await up(files[i],p=>st.textContent=p+'%');
      if(r.ok){st.textContent='Added';st.className='ok';ok++}
      else{st.textContent='Not added: '+(r.errors||[r.error]).join('; ');st.className='err'}
    }catch(e){st.textContent='Not added: '+e;st.className='err'}
  }
  busy=false; pick.value='';
  if(ok) q.insertAdjacentHTML('beforeend',`<div style="margin-top:8px">${ok} ad(s) added. <a href="/ads">Refresh the list</a></div>`);
}
function up(file,prog){return new Promise((res,rej)=>{
  const fd=new FormData(); fd.append('files',file);
  const x=new XMLHttpRequest(); x.open('POST','/ads/upload');
  x.setRequestHeader('X-CSRF',CSRF); x.setRequestHeader('X-Requested-With','fetch');
  x.upload.onprogress=e=>{if(e.lengthComputable)prog(Math.round(e.loaded*100/e.total))};
  x.onload=()=>{if(x.status===401){location='/login';return}
    if(x.status===413){res({ok:false,errors:['file too large (max 500 MB)']});return}
    try{res(JSON.parse(x.responseText))}catch(e){rej('HTTP '+x.status)}};
  x.onerror=()=>rej('network error'); x.send(fd);
})}
</script>
{% endblock %}
STREAMER_EOF_ADS_HTML

cat > /opt/streamer/templates/spotify_import.html <<'STREAMER_EOF_SPOTIFY_IMPORT_HTML'
{% extends "base.html" %}{% block title %}Import Spotify playlists{% endblock %}
{% block body %}
<h1>Import from Spotify</h1>
<form method="post" class="card">
  <input type="hidden" name="csrf" value="{{ csrf_token() }}">
  <table>
    <thead><tr><th></th><th>Playlist</th><th>Owner</th></tr></thead>
    <tbody>
    {% for p in items %}
      <tr><td>{% if p.ref in existing %}<span class="pill">added</span>{% else %}<input type="checkbox" name="pick" value="{{ p.name }}&#9;{{ p.ref }}">{% endif %}</td>
          <td>{{ p.name }}</td><td class="mut small">{{ p.owner }}</td></tr>
    {% else %}<tr><td colspan="3" class="mut">No playlists found on this account.</td></tr>{% endfor %}
    </tbody>
  </table>
  <div class="row" style="margin-top:12px"><button class="primary">Import selected</button><a class="btn" href="/sources#spotify">Cancel</a></div>
</form>
{% endblock %}
STREAMER_EOF_SPOTIFY_IMPORT_HTML

# Playlists / Accounts / Offline Music pages were merged into Sources (sources.html)
rm -f /opt/streamer/templates/accounts.html /opt/streamer/templates/playlists.html /opt/streamer/templates/music.html

cat > /opt/streamer/templates/pandora_import.html <<'STREAMER_EOF_PANDORA_IMPORT_HTML'
{% extends "base.html" %}{% block title %}Import Pandora stations{% endblock %}
{% block body %}
<h1>Import from Pandora</h1>
<form method="post" class="card">
  <input type="hidden" name="csrf" value="{{ csrf_token() }}">
  <div class="row" style="justify-content:space-between"><span class="small mut">Tick the stations you want available on the box. The first one you import becomes the selected station.</span>
    <label class="small"><input type="checkbox" onchange="document.querySelectorAll('input[name=pick]').forEach(c=>c.checked=this.checked)"> select all</label></div>
  <table style="margin-top:8px">
    <thead><tr><th></th><th>Station</th><th></th></tr></thead>
    <tbody>
    {% for p in items %}
      <tr><td>{% if p.ref in existing %}<span class="pill">added</span>{% else %}<input type="checkbox" name="pick" value="{{ p.name }}&#9;{{ p.ref }}">{% endif %}</td>
          <td>{{ p.name }}</td><td class="mut small">{{ 'Shuffle (mix of your stations)' if p.shuffle }}</td></tr>
    {% else %}<tr><td colspan="3" class="mut">No stations on this account yet — create one in the Pandora app, then come back.</td></tr>{% endfor %}
    </tbody>
  </table>
  <div class="row" style="margin-top:12px"><button class="primary">Import selected</button><a class="btn" href="/sources#pandora">Cancel</a></div>
</form>
{% endblock %}
STREAMER_EOF_PANDORA_IMPORT_HTML

cat > /opt/streamer/templates/mediaserver_import.html <<'STREAMER_EOF_MEDIASERVER_IMPORT_HTML'
{% extends "base.html" %}{% block title %}Add from your media server{% endblock %}
{% block body %}
<h1>Add from your media server</h1>
<form method="post" class="card">
  <input type="hidden" name="csrf" value="{{ csrf_token() }}">
  <div class="row" style="justify-content:space-between"><span class="small mut">Tick what you want to be able to play on the box. The first one you add becomes the selected one.</span>
    <label class="small"><input type="checkbox" onchange="document.querySelectorAll('input[name=pick]').forEach(c=>c.checked=this.checked)"> select all</label></div>
  <table style="margin-top:8px">
    <thead><tr><th></th><th>Name</th><th>Kind</th><th class="td-r">Songs</th></tr></thead>
    <tbody>
    {% for p in items %}
      <tr><td>{% if p.ref in existing %}<span class="pill">added</span>{% else %}<input type="checkbox" name="pick" value="{{ p.name }}&#9;{{ p.ref }}" aria-label="Add {{ p.name }}">{% endif %}</td>
          <td>{{ p.name }}</td>
          <td class="mut small">{{ {'random':'Random songs from the whole library, never repeating','starred':'Songs you starred on the server','genre':'Random songs from one genre','playlist':'Playlist'}[p.kind] }}</td>
          <td class="td-r small mut">{{ p.count if p.count is not none }}</td></tr>
    {% endfor %}
    </tbody>
  </table>
  <div class="row" style="margin-top:12px"><button class="primary">Add selected</button><a class="btn" href="/sources#mediaserver">Cancel</a></div>
</form>
{% endblock %}
STREAMER_EOF_MEDIASERVER_IMPORT_HTML

cat > /opt/streamer/templates/password.html <<'STREAMER_EOF_PASSWORD_HTML'
{% extends "base.html" %}{% block title %}My password{% endblock %}
{% block body %}
<h1>My password</h1>
<form method="post" class="card" style="max-width:420px">
  <input type="hidden" name="csrf" value="{{ csrf_token() }}">
  <p class="small mut">Signed in as <b class="gold">{{ me }}</b> ({{ 'admin' if is_admin else 'user' }}). Changing your password signs you out on your other devices.</p>
  <label>Current password</label><input type="password" name="current" required autocomplete="current-password">
  <label>New password ({{ min_pw }}+ characters)</label><input type="password" name="new" required minlength="{{ min_pw }}" autocomplete="new-password">
  <label>Confirm new password</label><input type="password" name="confirm" required minlength="{{ min_pw }}" autocomplete="new-password">
  <div style="margin-top:14px"><button class="primary">Change password</button></div>
</form>
{% endblock %}
STREAMER_EOF_PASSWORD_HTML

cat > /opt/streamer/templates/users.html <<'STREAMER_EOF_USERS_HTML'
{% extends "base.html" %}{% block title %}Users{% endblock %}
{% block body %}
<div class="card">
  <h2>Who can log in</h2>
  <p class="small mut"><span class="pill warn">admin</span> can do everything: accounts, playlists, settings, source order and users.
    <span class="pill">user</span> can run the music — play, stop, skip, volume, pick a playlist or station — and upload offline songs.</p>
  <div style="overflow-x:auto"><table class="stack">
    <thead><tr><th>Username</th><th>Role</th><th>Reset password</th><th></th></tr></thead>
    <tbody>
    {% for u in users %}
      <tr>
        <td><b>{{ u.name }}</b>{% if u.name == me %} <span class="small mut">(you)</span>{% endif %}</td>
        <td data-l="Role">
          <form class="inline" method="post" action="/users/role">
            <input type="hidden" name="csrf" value="{{ csrf_token() }}"><input type="hidden" name="username" value="{{ u.name }}">
            {% if u.admin %}<span class="pill warn">admin</span>
              {% if u.name != me and admins > 1 %}<input type="hidden" name="admin" value="0"><button class="small" title="Make a regular user">Make user</button>{% endif %}
            {% else %}<span class="pill">user</span>
              <input type="hidden" name="admin" value="1"><button class="small">Make admin</button>{% endif %}
          </form>
        </td>
        <td data-l="Reset">
          <form class="row" method="post" action="/users/reset" style="flex-wrap:nowrap">
            <input type="hidden" name="csrf" value="{{ csrf_token() }}"><input type="hidden" name="username" value="{{ u.name }}">
            <input type="text" name="password" required minlength="{{ min_pw }}" placeholder="new password" autocomplete="off" style="min-width:150px">
            <button>Set</button>
          </form>
        </td>
        <td class="td-r">
          {% if u.name != me and not (u.admin and admins <= 1) %}
          <form class="inline" method="post" action="/users/delete" data-confirm="Delete {{ u.name }}? They lose access right away.">
            <input type="hidden" name="csrf" value="{{ csrf_token() }}"><input type="hidden" name="username" value="{{ u.name }}">
            <button class="danger">Delete</button></form>
          {% endif %}
        </td>
      </tr>
    {% endfor %}
    </tbody>
  </table></div>
  <p class="small mut">Resetting a password signs that person out everywhere; tell them the new one and they can change it by clicking their name (top right) after logging in.</p>
</div>

<form method="post" action="/users/add" class="card" style="max-width:560px">
  <input type="hidden" name="csrf" value="{{ csrf_token() }}">
  <h2>Add a user</h2>
  <div class="grid" style="grid-template-columns:1fr 1fr;gap:0 12px">
    <div style="grid-column:1/-1"><label>Username (lowercase letters, numbers, . - _)</label><input type="text" name="username" required pattern="[a-z0-9][a-z0-9._\-]{1,31}" autocapitalize="none" autocomplete="off" spellcheck="false"></div>
    <div><label>Password ({{ min_pw }}+ characters)</label><input type="password" name="password" required minlength="{{ min_pw }}" autocomplete="new-password"></div>
    <div><label>Confirm password</label><input type="password" name="confirm" required minlength="{{ min_pw }}" autocomplete="new-password"></div>
  </div>
  <label style="display:flex;gap:8px;align-items:center;margin-top:12px;color:var(--fg)"><input type="checkbox" name="admin" value="1"> Make this person an admin (full control)</label>
  <div style="margin-top:14px"><button class="primary">Add user</button></div>
</form>
{% endblock %}
STREAMER_EOF_USERS_HTML

cat > /opt/streamer/users_cli.py <<'STREAMER_EOF_USERS_CLI_PY'
#!/usr/bin/env python3
"""Web UI account helper used by the installer and `streamer-passwd`.
   users_cli.py list                 -> one "name role" line per account
   users_cli.py has-users            -> exit 0 if any account exists
   users_cli.py legacy               -> exit 0 if only an old (pre-2.0) single password exists
   users_cli.py set NAME [--admin]   -> password from $P; creates NAME if new"""
import json
import os
import re
import secrets
import sys
import time

from werkzeug.security import generate_password_hash

F = os.path.join(os.environ.get("STREAMER_DATA", "/var/lib/streamer"), "ui.json")
NAME_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{1,31}$")


def load():
    try:
        with open(F) as f:
            ui = json.load(f)
    except (OSError, ValueError):
        ui = {}
    if ui.get("password_hash") and not ui.get("users"):
        ui["users"] = {"admin": {"hash": ui.pop("password_hash"), "admin": True, "v": secrets.token_hex(8),
                                 "created": time.time()}}
    ui.setdefault("users", {})
    return ui


def save(ui):
    tmp = F + ".tmp"
    with open(tmp, "w") as f:
        json.dump(ui, f, indent=1)
    os.chmod(tmp, 0o600)
    os.replace(tmp, F)


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "legacy":
        try:
            with open(F) as f:
                raw = json.load(f)
        except (OSError, ValueError):
            raw = {}
        sys.exit(0 if raw.get("password_hash") and not raw.get("users") else 1)
    ui = load()
    if cmd == "list":
        for n, r in sorted(ui["users"].items()):
            print(n, "admin" if r.get("admin") else "user")
    elif cmd == "has-users":
        sys.exit(0 if ui["users"] else 1)
    elif cmd == "set":
        name = sys.argv[2].strip().lower()
        pw = os.environ.get("P", "")
        if not NAME_RE.match(name):
            sys.exit("username must be 2-32 characters: lowercase letters, numbers, dot, dash or underscore")
        if len(pw) < 8:
            sys.exit("password must be at least 8 characters")
        rec = ui["users"].get(name)
        if rec:
            rec.update(hash=generate_password_hash(pw), v=secrets.token_hex(8))
            if "--admin" in sys.argv:
                rec["admin"] = True
            print(f"Password updated for '{name}'.")
        else:
            ui["users"][name] = {"hash": generate_password_hash(pw), "admin": "--admin" in sys.argv,
                                 "v": secrets.token_hex(8), "created": time.time()}
            print(f"Created {'admin' if '--admin' in sys.argv else 'user'} '{name}'.")
        save(ui)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
STREAMER_EOF_USERS_CLI_PY

# Canopy Audio app mark ("Powered by"); the header logo stays the admin's / the default J
cat > /opt/streamer/static/canopy-mark.svg <<'CANOPY_MARK_EOF'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" width="128" height="128"><title>Canopy Audio</title><defs><linearGradient id="cg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#F6C04A"/><stop offset=".55" stop-color="#EE8A3C"/><stop offset="1" stop-color="#E2483A"/></linearGradient></defs>
<g fill="none" stroke-linecap="round">
  <path d="M84.64 38.29 A40 40 0 1 0 84.64 89.71" stroke="url(#cg)" stroke-width="14"/>
  <path d="M66.93 47.45 A21 21 0 1 0 66.93 80.55" stroke="url(#cg)" stroke-width="10" opacity=".72"/>
  <path d="M106.28 84.07 A56 56 0 0 0 106.28 43.93" stroke="#E9EBEE" stroke-width="6.5" opacity=".9"/>
  <path d="M120.94 84.47 A70 70 0 0 0 120.94 43.53" stroke="#E9EBEE" stroke-width="6.5" opacity=".5"/>
</g>
<circle cx="54" cy="64" r="7.5" fill="#E9EBEE"/>
</svg>
CANOPY_MARK_EOF

# ----------------------------------------------------------------------------- cast hooks folder
install -d -m 755 /opt/streamer/hooks
install -d -m 755 /opt/streamer/static/fonts
base64 -d > /opt/streamer/static/fonts/InterTight-400.woff2 <<'CANOPY_B64_INTERTIGHT_400_WOFF2'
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
/HcZUqK3/1tNyQMAAAA=
CANOPY_B64_INTERTIGHT_400_WOFF2
base64 -d > /opt/streamer/static/fonts/InterTight-500.woff2 <<'CANOPY_B64_INTERTIGHT_500_WOFF2'
d09GMgABAAAAAFhYABAAAAAA5FgAAFf2AAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGoEkG/42HNRC
BmA/U1RBVEQAhTIRCAqBsjyBlkkLh0YAATYCJAOPCAQgBYRqB5xPDAcbhNFHmG667xFEuhOcZXq1
6g9RIt72h0DtVArP/bY0zsyo3eCk6Nn///95SccYDrIBpGr1+v8OamYGp7AIDyIQ4RlGD7rYAhE1
UVOagRbNOgLDJ7fuFI5sRBUJalywqywxlZ7aMU+Xrz22uMaNFPch0uU2cLqIRL5jIBIt4HpFpaCg
Quon1Z3qoBagRjFx1Fh2n7ZhF5/1ZiYyxXedb/krf5R/1vvrTTT8Hkzl0TtVUuUKKqbG9V1F/lz0
lS4pvdClDsqJVtKX+/LPg79mqpF6TNFLHOoqwG6JD5EyDj/yPKT3/7/2ZJI84otsIVSQO6P+HYgO
8rk5R7xu/ex7LyGkkQYECOERKU0MISBNxEatgq0FpIk0OQwgLacBMZbjKzZEVERFRbyPiA2xnCJG
8BAxh55yiKVhwwYVLvu3qqXZ3ZOcEzKPKCZkFjOBBsjYBBtwM2D+f753+gH0/P9DjZbYHdrN7qJm
hZA1RYQsIlJiRYyYiRhJrKBKW0rVWF0oLbt1W6rajUa779Ax3++4a/x7+Ydchr4vae/cKu3IiBgQ
A9hqGuaBMDzDtf9Pl9xV8Dvfu6qOIr5BQl9+BBJvOk/V2lZapUnCzp0RBNxvrxSEf74/WFEcN3/u
qf+iIEogoBqPbWFtTZcK/p7N8Y/LAi+UQDykgMK3/2urbXnI66l0SsTKQXQQnwq1YFMF0SAexMNe
mUP0I/7PzGbdeP7jPr3ZNaHQslom+os7hf54tVPBgpQrtlvE2vF6x2Odd0BVpXwQKbdFMvw0Tu/7
M7d8McHAhXsYrlhKGxafqxHg+57lDWdYr29CZRjmbiq8S+Vvr/NLSuyAZIg/trt7VX1FZwjDJ/Cz
DpLWaXe2AsLqGONk2La1JlGtD8ds7PdUwbfoqVyiWAYADERCIKBsLJWjMEsOlsfIvmtvMtlsrIlQ
YWAMz3+oN7MEvRvR/Jsua+czzNMIJ80msLOeU9TF1o+9yEUu5f78+j///9Gfr69ZRtLqWWg2CNg0
wAbhRHBgGIkVLDjgKJwT50tJOILx84JDjNVdGXOXqpTqKynKbddFd02XQ1FVV5R+10WLlk7/D+Uy
URO1QsnfW8rll1YPuoxCg5Moh4vxEh7+f63ldy5mg1dSmxBpcXfBHyKSTEIhfpiQqAEe/n+/fvVu
dIg/tH8i+ISI1PDmzUfOPGxQaxefhnoSb1E1ssg0/GraG53WU9efDQ5TskvfznISoYYfLoPamd7a
L4/aKY1DiChFVZkZLTQ3IIa+O3TY+NABfAShowfd43TXvJyccJpt3RfQ1IIxGiMkEugfl01f96co
ToFVu29+tlw2oXfVis9SmkOCxFngazYefTNgLl9oCHYRWcISgqceC4/zleRJnSuYw2eCaoQRxjUm
t9Lxf+urd+L/93fS1ey+l0OPVVVH1YgRIyIixoiIo7qf37KcNejEs14QL0xeJ/6z30wdLqoUA3lK
lLHtfg+ez9qctwTR3FYFtRQOZ5of2j9ABIYNwPUwRpBISLQaiEYTpNk1yA13IHe9hXz0EfIjAAmG
MEAJkQ5KmKGgLDAGFKVl4Cm3HJRKVaCoVYOiUQPKdreDctCDoJzwBCiddoJy29sgCAImQVA2gIAp
bPjBdvjo9hWxT/iptIiNAIwTILDjf8stEvzqeBrcjqWhWGN/49Q51p9J0l+4ppP+hLnj103rSzdC
+AtlimY5y53+MvrdSNYX1SkbEHgHyezX2i3+i21vq+diBtL8eA+3vnXdAdbZNd2Iv6zKKsory1XQ
PGv0hCZWDMaOamSZwBUPzDauqLoLJVtah1oRxBZXWB4esVZmszeZ3R9Brf8N0hzX5ehAyX7ikPdB
WL3exN9lp39OtYvazuxYf1r7kM02Wg2q1j53in+b1aqkbZLKv6E6C1XROVXhup1rplLcEs07lQwP
Glj7yFbGkLXTEGsbA8Uv11m7jGguUaSRHOlgFhDdLvwLxvoDHz1xkD7MMIP05UQP14UkTaI+w0/0
jhXOdhstNEmNNEMbKQmNNHrZQy1uYKRavwY1FYHFFJBDOskIOw4hXBA2CxoEEHYIHshwA/e09mBT
WiSmCgQbs+ukWrS8RDNKKB6Qd3rGcKi6AoN8MCV14/qUloGRdwZ4TXghxnVFmynv91TJLbZxtCzL
aDPvq5KL7E4mQUq7yFWzHGyWYbNcKYtWOES97/DvzVHBxthp3NiyzEZ+5tyRLx0ie0Uz9lchSOWu
6Ksaceq6LIHkJKcSipxhmt8EKqVZWCFQof7iXm1b3IC0yH3nxlhR71/AdhAdnPR7o8J7N8Z7NyVi
pnKhL0uELIDM5cRlI1ApZVZdMUt7uOhBiOSsHheFWWjl5Hq3AnLstPyAXK59ywEbCOlF0IjmfuUA
CL1qKdcrXO+DngkQOVdVlLLsWJWLVQUAFmPRvAi1v3HdVljDqN8gdLjrgBhlSHVAsPDmRNvotQMl
WI+S2QF6njosPe9/AVtkPj5Wj0CxkwBmxpMhFfkBCMkw4JEj5AhcSM6dj1QaqH3/PrDxAODVE4Zl
0p0fgMhh888uh3W75lL/x5W82e0xli86PF7iFd5sfwsDZkHo0MQl4M4jJfc3lg2Woo8GW/EvT5A8
5VI92pTv/eXeWiBghraCt+XFZukF+yION6FtvvntwborpuzyUY1194rqQLsfPTFTvWeRhdbjZkvS
Z4g1S5ZNITfIklrFGTt56nYWN/Mouf9epT/L666dAn4fajinDrPaQQSDsIs7nol6uZE2AqIwfSBg
gcYP+AUWs+AMorN3pQOYxbAzRzv9BqhzYXeYz4DWPOWhfS8+jnlCp6VmxqVqVktAj77EGcr3tWyk
JDY96zaTpwWrGpMcDgW0KpdzNzxrRtOLbTLHLfQFj55dSxE8d9236N5lnNoFrQn6GUlrSyneG8su
pUaLZdVXzIYz1EWw48adEma0aXT253qYeovVyGnjUat8MKfnUFwCYisAELIm/NrhsnLqJUaxSScP
wD2XPG1elLhHfFaBQnvi5bWxeRHj1N/VJXALIG0Og/Eyv/5PacLBx3XrnFhxxluwGT+wsUvd0qdf
zTJa/ZpduDG0GVadU3PoCgEqsitGwFWTGfUUKGKz6NREevtDxRz9CAumc/p05h4p7BlobXAc1nT/
9Ta18bz0zW96VmFKo/PgvWdeJgKWfsS+FQ9GWC1LZ1ijzfBA8Pnjfr+qkKxvhIilQglNvL171ULv
+lPbmzVZVmhCHxQZPt/qN7PCPraMwPL8OaqknjEc/J/xv7UidXrcuarKh9K7XOSYU/9aqsbt7ax3
OdCLV6bs9VoV3NjfmPqetigaKlWDk/kx2B3ytdM0GGadydv2HuvNcAD7ulQIybqmOKp7a8hSNXGN
MDOnLrDHQCVSU3AXdu3Nsr4Htcoc9EyTTVXj5EmdeS+rDwWS/ZtIH6jss+apGLeIBFKWQ2noUQXf
ZAfa15PRqDfszb7/19QBXFR7xtslBXSp8S7ljHWspxEBviQRZ1n2RsDTphhYls5dCL3zocKW/Iif
gG7khTPIPR6E16w6/jiHVTT0GAVJr4SAX9darPg7VecooQLUAdm/bXT+u22F9XYQ0SF7avbN8CCp
v6H5oOL6ssIfLCVTj6FH8HGwQ9pBiUV8hsiDTkZypWWtnRWGSldt3cGnMsvso3cEhrCu7TvcJPc9
4IFJyPfrXvEWy2w7yzcrJiqwhLky1RMsP70cBX0cSEYdcc8c/wZHxJvLkOnwypja9xb+Lnns9ORd
BS++nGeGJDPXfSuyt/pKdjBIfz85dkoqDtQea20C+509UJQFsTO7XPk/5SxdeR2yrDwCPlZmQz5W
SG54LNALVnIuH4N3OULcQS5ExtijfU6EifzIR4ZeMITD19ARG76F3xVA8xWEhIEYEmkujiwDKchK
B6nISWEh50A2kuqtAfINNNNPvFv0V3YYqDgYojgadvM6GSVbZ2Pl6OpcBbo7T6G7XGise1xinB6u
MNF9phyKt+mKj2sUX3MUP9cp/v6m7FcT6OF+6/X0oOLtIcXHpuGmecw2fe3wqoEuH0q0P4w9Bszv
EDYKAxwIFx9BcCiIoe3KiOUbKGGFYM0+0IETvsmcI9cU0rUL2y3IuEM8TIf4Cd9VhKh1NJMVI+6f
It5cPImSMCmkMLFaBpFMa3BlycOQr4CR3/wGKbQeQUmJochGejZRQ6rshNllF0t19sDstR9S7yCO
Ro3EDjmM44gmYkc1EzrmNKRVO9w5V2G6XYO77jrkhhswN92Cu+0OA716IXfdQ9dnEM1DD+GGDNH3
yCM0OsP0PfaMmRH/MTXqFX2vvWXonffMffCBxLhxzj76yMsnn8h89pmDr76ShBAC93CEg2d0xAC7
mIgFZGzEBrv48mFFoABBhhpilbHGTE2oEJP4BpmpZgiESVgF1oSwTtjklq22stNO9to3RwzbJhu2
TXG+SnVBmgzDJVfDPrkjN92aO4ZjUw2nPBx56rnx0ptJki9MnmQQmWFMaaZh3izDKn8DJega1nd1
AJt5KvCpxdgQFGuwEmewM9fvx0Sj1ObJsGr+FTR1uNpi+a6WeEBLjdMKE7TSxKbAYCXVrQwzWhb+
Ktsc5ZnfCplcVUM475jXIMOtxis8tHOF3BAqMfY7lIdhH8MiKoKxxjQ9nBB8NEIwRlZrlnBI8ZQi
vRAF/UHOhBtBVh7ICFsLd+jNj2TJiPFXA/OsQlcQazaEmKUFBPOhEkZF0GLz2pZeIVs/I9vsRFPT
IAkzGAY7DHbBmDjBPLCHLshVrmm6gRk2Hg59OAwLjsXKpDqLbcp0xJf9qdyEKh/fKnvfK5kfY25h
++CnLKZcSLkkV1PppKakKAgX12RTTDbF5Na76tBncc6pwrkWCxNPXlx5ceVuKndTS0ft8GC77tQ/
9uGqBmKcXL3g4gd/QgCXEzy5SsHFx1ebud2FcAmX8AmXcAmfMIgtmU68B441AtPZFO7hfsfVCmXg
d18/7HqiE61VV27k1k6s5haeNS7nK+edk9rTw1ZYgqPkyAw+8xYyqLufzf0b1mQP3LfDkw+kSUUM
N7MhQKLAHL2/RawLL+/IJF639lz1NnHhdQ+ZAqbotBGVnwbu1ZyO08TEfWenVOjJ234hyFQSj7gQ
909I4PE/om/Pm/qavxSQR42h97zv38zX95U+E8+Zx/+RKtLuNrG1FawQIYtboCUk94h1feAqKo0k
o2UE/JhKQZLp4Bm91+OmEhfM2M/XbGJxf/iksYE7I8IEMxXCAGYzwmh1nDskcN54MDZjLsKYiBDN
XSIlL+VdWaxGWUIz3FK77LFMvdNWaT+UdTqVAl3n/JsbbinU657iJnFpyug8U27UuCqfTdipdL5H
3Xzv0ObbF6eEg2VU+CMzLkvTzMrSPLJNTkzWcctJ9Z39mXl2vNO2aR3f/H9cK3GuxIURXFzkYl1a
/OJ1a2riuHa+yHUd5W3t6HEne1Xjbmr1ki1wb/8BfRpZ/O81r9nA2x+sZz3+nXb3PFXK60dgfji0
O+VCTw7k+Izv4u/QxrnWmH2H+rfDBfboWLGJcEdzr3krdH6mUcQaNld08ihurzV5fDkzhhNFmo8k
X5ZVRkxOBpFRiBZbE4Ilkkk7FuYicomtpJAhO45l3XEntDjplNNandEWHRbsvE4XXHTJZVd0uere
9HA5e3yMHZT7ADgCBZUeGn10DEws7Ehsl6RQRCRLsVqqNOkyIjNuTWSlWStbjlx5kR+zTkEqc51A
JmRaRp28D0tiXFIoAslSIitprWw5cuUV5eDj+UBPvTkOoMFBh8rh3jR9RLgN4uGTmMSKnxlmmmW2
OfwFCBQkWIhQYcJFK7T+jZ/JkeimwfHd654BhjWK1YFUadK7jKwQBEEQpCGGQjr/GPbYE/966plR
z4154aVX0++A96+ZEJuMNvkRXnDedUb1m1nnftRHR3Lndbrgoksuu6LL1XJvqJsRy3HwxAThWzLm
VPkcjIfOiOVR3chcffBN07kJqUtMbv7YjghOHmlcNIvzmSTcAE/4JIQ7cYaBhYNHQERCRkFFQ8cQ
iom9rgIZ/aZQYojEEjsgTjyJBImSIvm/uhTSKPzvBRXdisAmoB/mYYAYhRgYM27CpCkXXXfDbXfc
RbYPY6hddP4xbNRzY1546dWGD78J4xSfIj7jvuRX+Va+f2aG6IR2TQYmP9J3Tj/lrCrnuVXBhciE
KhyodgPBESio9NDoo2NgYmFLlJTkA9oCed5ISqzunlRp0mXEUILOP4aNem7MCy/Lq4VGp6gxsF/P
xcaHE3o+s+iXeT9XfHJuo4SW9BouMQpUyZJitVRp0kvGQtsBY2CncL4PV+mLYVGCwy7JZnhdi5Jp
Tc1KWDtky5Erryjb4g/bVbI+MRtLsVqqNOklozfh2p4zB9vIE1AMJjgCBZUeGn10DEws7IUNJEYl
hSKULCWyotbKliNXXlEOLtjG3Y8YNc8cy/v7L0wT2n1T5TvXqDBngPAci1Z5VEick4ugFBhwBAoq
PTT66BiYWNj9LqmKkjxW09AqVaZchUo6Vaqj9j9Bh9Spd9gRRzVodEyTZse1aNWmPVC4UbsjmvIc
OpzPTlxw0SWXXdHlqhtxO9Djzuc/6PVJt8/u+MLha15xIna+GfB9YnRYLuIGHCvZxB2fSY+sKq1u
Lpxwx+bRaj8nF5JYQtqOdWzHcUKLk045rdWZ0jYUvuwG7CDJSYvLGFGqbMCuMwrCJ2XKurKmPmol
XwWtA5jmN6J1qJzz9RwU5YgF+5XMGD/37FqCxktSoudEMWxtXJqkCEWFNrqsEahlGHFOE4ZI6IZ/
DBvxn1HPjXnhZXl1XfAwJaLR9wmG5nBUz8mCkZmj8maLvpdilXujHLAGB7vGxi2qIY6Yo8lRzXUi
7dNUD2QEXEvOBZui5kd1RDdweOMRpA9dsjlSpLeBouEoKlpYZORgkcrVI+FQlAr1cJQN6boWaSBn
QCwCa5GhBIWbXK7NaCjXJdNn5NHlMeSx1Y16MTPQaWOLKQmcWa8KdHKztWZq4iXZnprN1GuB4zGb
2GdstLFuXxfnuQTHhkCXh4T1Kawng9lGKxY+bVDGVIOP25eUyfrgOxUwe1JWjk079Kqr9oX6cd/f
Bjww6FH+u64jcf+RY3jtjbfXlXC9TgcOvl0zbrXamY3/+8+OHHNgU5X5TyZIJP8e+UhtxG4swqbf
Zb9XZ1wtDHsVAAAAAAAAAABwLwyjBDEl5FuXBa50zBpjYPcLiUlZXt27677CEZ10qP4OL0srmHaa
4sqyVrYcufI6ZbFOsRmSOU2KuYK5jZw1jxK1fOS0Vd6npsewk0n3ablWflrNfZ7laCGDIqMkWmwm
zvuSOs093kIsyiW2kkKGbMPl8cP0I2BaHmifaByhBoCc6sPAGmCegLchWiJFH4kIACzIcgOtVcSo
Q3iMgZ+YnxxJKzlfUSto+3dfF4AOxjmAwOC/BYT+RH3VjpL5ZqId/lNcotz3XpKi9A/WJUjxKVce
Cv7hvBjN/lUlOfL9428SefzzictC+WwQZ4mkFP5vpqOioWNi4+ARMCJkSkQMhCVQ5j+vJCaxYWvO
GzO7a5K7JYslGMkOkm5xtnhHl9pDgSQeRbCg17rVyXT6V5K/OEBsJKaZ/2uewnSfzVMzM0+PMj+7
rJmn5luZCRPfX7qpISBoMBLsbHWb293hH9b6P3e6yzr3uNu97gOD+eA7yBTEAnqQWg417qNPPvvi
qwnftrxhMGYTsAGy1X0A/R0028Bi5uLTmozQzslBR52crLNTPJ8YLYZaaa2Nttppbwz5k+yESDLR
VEslTgpqCPYHH99wiWIrXon9wuSYa575KlS6YoEqCy1ie7sXalKLrY1hGOk+yLQyQBGEuNOTRfjF
WkDI9ug+1MFM4F1FQ5QCDG4UzoqwFLMxKQxOSjILO0IrIzGRoSK+iNYA6uPLra+zd/edTR3vBjf1
lr/FbbT6ox2q69Vae6q6Ciu5uIXrv9SnXdu7emuv79Iu7nR8vHnSetqfbV+raFlN2AhtV2NjX8pw
utMUdWbGNRy/5Ik3bbFWpXFS9NZUAl7SardPGRzeppT0tAdk4DU0WAcOa8NP1iAd8FODQLA2HJr0
idVXlrzkYIG1mPyiEh06ayPMISeuqWC0rnAmYCeuAZrtubA6BnJFq2+u9vW+Y4c1E3JJsJorqx2H
Un05MhZYNRwoDAH4wSoQH+Hwq7v6CM8deFlgO54ZmYd3ZvBBEzbitsVCs8Z3bCywDVOjb/c9YEI7
hqKt/dVqH4EABrDVZNT3cCYkwZZgNp/69P5PwFsSbAHrNLp9H4Yk2BxK+o0ENKjHYmgMOUqMzqkr
AYfVO9HBKS0F0REDsRD7lzSWvIFQT3TvILs5Om9nS5RktFXgQEoueoPMcosLm5SxmScxF6rRJDdC
zBZc2jThA0VQcrMLWxNjEzQhgbDZ2I6h5Zi08QI64OUTsYS64o1SGUcdxCTKsALI2BBPDEAxmurS
pSkqbZDohBBUXZoETFo/0QiuumgYddJ6O60BK4VoZ2ndRCEUkTlGJyqtk1gKIWRiNGDS2olgcKnN
UMueINVyMPNcJ625mARZKvUEnom+F5FQ2ACwRyxP8YJ8mcBq1YjNKT3lqxLszuSDhvqMgAAoDCBK
0OrPXulnAC7PAPHY1BbL2JxljC1i4Nuus/nOi+yh6gqWzu7CZLG3BY5woLUu4lhbreNs65zOpdRr
LIaPhYv7B5wS4TB27KML9IUyCGgCpaTdApECfoy4dklcjdJ0imyroLdbEUQkYiIuUkSGyBTZovF5
/Z0QjnC9TIUmgqwQv23dbtkTR/8aJH4Q6gvW/5k/fC3OVCcJScpwgqi6wqTPho4IRG8je5eKLBs3
Nr3vYbzEB1n3HzMMZ2OdeabL7a0Nx+NsyvVQkH64a9HYttDxSvBRFQz1wuaGNgRoaGuK4Y9KPV8L
R6V43l4oFrojmEQRaW7784EkyBmClxakbGoU0j4jwrsgMuWaIm+dr0TYf4cKpRzIZf5uuZusVjW+
PK1WY79VPTfezc5VWLogAM14EOuEBGKLyHILC3beP5jEwQ1KbV/a/BwTmUSAsxiRf46fsdYRpXVa
6cEu2tgFFObvZDoSpVfDJ4Nuh5vN66Mx+gtM1BSAZdmq8Qa5yHuIEMncsfrf42lWr1a1MgUyrbRQ
vHD+fLlzZmNQT/ngw4hsBVcVx0UOpnE+juM4itOiVnQofmfuIc6ZOYfiKEtxS3FZ3G+DS7FUPD0e
pOxIiBjhZB2H84sZELMf5xWmpQR50w5ls7SUjy+ShHiYyStTJjthYbZ+ozhkVVwQWsurfyZRarq5
KqtieCNFp5xo6foir6qmRCQFJeo/qSLJkNhwoPAhBwKseNoYL5JXSEIc2UUQjRNpeR5lucfZIIkz
H6i94gIkFNHaS0jo8OwXuTRjz31kX773+r2Z/yvPGYwCxp1zx1TPDTN/pk/JjJqsSZqoKZt2UzwF
k84A+l9TXo4nY2D0jK7RPlpG46gbmqEaypEzpEM8uIMxcCNgOA+rYTo4g3ogp3OWur6bF9ua62ur
ywoyE4VsSsjntDA5Cclxyz8d7O3uGD7T3lCtzpPF8ZmEwMduUtOk1A8bWNsO7/29tZf3zz2+Dbtz
a7ZiCzdrk1e0kUtbzPqv00pWuOy+dv/V0+EOVdvr7Wxrm7qvO6ruhuY3vZJGlVVSUZXVruIKSu+0
f+nwiQP22GW7LTZap0aVSnOUKpYrQ5wBOmulqRypdYSPUXT0cZOLtNFMPbVUU0YBmSQihA2FEOQ4
QGIEs5bmn7jyNIPpTXc6ciqHsyfbsjHFyY0sceGHGUICI4tDJDENL/Qmdhg2Ud6XsTzJYLS5mctp
z6k0pT47o8nGbEhBsiJNXKLCDi24BEYWh0hiGkHYGA3D0DqwXCcAg6MN3zeY0ddWabq5O2pVVSVJ
0jRN0zRd13Vd17Zt2479fpyP57UL49pTmCQJAIwxxhjnnHPOWmtteyqxJEmSJEmSJEmSJEmSJAAA
AAAAAAAAANoBAAAAAAAAAABUVVVVVVVVVVV5BQAAAAAAAAAAuPmV7fxqdYROsRxSYlwMOAEebs5O
joeRTNLpc9NFbZrV20ljow0KZEmxVJJY4aWHtQ7PYW1tNe2wqmQ4r/669ruW5y4JptXoLqO3kQTT
ktxl9DaS4OP64zr/c/NlF5y4cPaUQ35+/3IqZ+IY9jpP05vudORUDmdPtmVjciMLP8wERhqbiMIL
Df3MeJ465C27bLVZCY4zuGHaniZpbJzAJsrbMpKhaHM9rWnKjqiTn/RIEhVWSEFFFnEEAfRXnjhg
j1222yKjH7Vl539MptBIKXiM7+V9GY0ufbmZi2lLc+pTm+qUpSCZSYww7FASEnkcQsYoTAxDX/La
pw7aa7cdnvKwe9zmRovNVWacfJkSRCnXSStFCmQiAr7Ll9UKWJaZAZZ4PIYyOZFGHG4YwSUgzrGK
aTihou95n1F19nnTi7bZbL21VltmgZkmKpQtxRDlOkhqJBNh8MVrTw3q1a0T5DbHNdpjh2oVlJFn
zmfyFcBYGdfHNtbMeGHtqibDfjHc7+9u2TI5K2yuTYWv9/limOvlkSFns879mmyZnMJmm7rvtxn7
CVdCkmSMMcYAABRfpONLuUN+SO7Obp8Vqv4MGnLeBcNGjBoz7qJLJkyaQi0wxCWMbwWt8c88hJk/
IdSew7LD/em3b4wdnrfTC170kpe9YpdXveFNu73mdRCuemdvRBEzmuFJGSFAYlAPLXEofSCCADts
sDT0ilRMfaWcokXGi6XhaIMlYR38GBhyj20g0rsOkgLo8QGeHdbd4rRTCkc/HMMDXXmLMquny4iJ
JaaUs3BA3+npBP7JlTd/8X1UtcB7XXlzF55CkQ282ZU3u6EGIRr4RlfeTDsTTgZPceVN32k0jEDo
3DAVBvtu+oEhr9oHvW792RgI4sJq+BEwWUF+hJGsaMimqBit4e9urNDQl7zNFxgwi2GXbVBlqmwD
JKXBe0Oua1WvRrFMS8UK5MMJelbBdzqgrwAAQpgI4MSCpgMrEsSC2qGVKMSC1sV6qMSCztV69IJW
7F2tRHNYzyQX69F3WM9kVwvorhZMydgChrvNDA0jKIkxvfhVs9oAhtAqImeDt+2UMBUWvlu2m89z
qrQFldOvmQGPYV94C0kCdMgH9Sy65bTsu2mHcT0arksvjUeJik709I7e1Gt7bl+N//x+AXTpeXWX
NlbzaFZ5X4ZzPHXRRBVlGAmMXcSOs7DXTutGX0a4bJLXhtTYQin1Qt7rrVLKG1acoK+dDZIpAbZX
sJQwBMsGXsJSxAsaGLOUPCejPMY+/ztuELcN9+ie0Tz1ryeLsXKYMdb/D7+Vgu8889QTj8uH4bmM
0S9OuXgqF/zubt9JcPvG3jSXp2tmzbjisulv2eVFYj6nmConTY6f6mNG6hcMGXw2BmcQ37bsQx9r
nk3BmTh1XQy9icfpzVIGXWVnCbI9qKktOy2Oa9bk2HYDtyOdffvQuTwYL6uDm6rYVSpXppSWevGR
BY8mJchXLE+unO3sZH6Ty02GdGl1GamU/81BCJHAAAKgwB2k4FD4XOlPSVTx4ogIT5JgFe2IhDmt
QTEcWCveTTFMlEDsYnJlVLmS/yp5ySTnFJGLxG3WjvYTced47QGyAmVIikiICPCwiiothIZmk5Ey
SosghzYLodSWMNDnGlBxCimDIYNO9UABdX++fNZMU+F8E7kPUub0TJuHvXbbGXu2ix/cwrW7OJwn
tAwXJv2l8a3fOQ9pmRMxY0q4aVGAbvEbQjASfC+vzsFuZmWEQR+NHgoM1bf2k1QL4gphMsAlYEzC
mh0ZN558+AkSIUa8RPMorJYpS74iKptUqbFVnb3qHXBMi1ZnnXNZt5tuu6uPzmMjRr0enpmCvR5I
Q3P9UJHzjhZOxg4FWPAkXckIaCONlrKNIdRLIRxSMEd9KPvbgMOA+GDJjk4XTdQdjqOAdv1+G3Dz
NnB5HfXYy6KfDzhaPg6YdKnt9u7uBV1E7l+jpy48MOnDVP8I0c+zHlR6wDKYUPoWmLcKK7Q57Y+g
7FgD/7BcpLOJegECPu8hZgDytUHmO34CBTR8HgVtClH2PDp34IeCMIUnpV8ryMWYTKc7gxlqCCdw
Gj6p2b+AkSdyko+QpqSYlJA2pCvpRc4mBywlllsst0p4P38ZwzKkvOxjmBydS5UBbzZ8mBSSohcn
Iz1v7mcB441PBBieHU4O54eSoXjIG8RD9Kf48BoeHk8F4JP/h795YZvTH171i/znv3+ZYTBjQGYD
hxgF5G4b+ITxl+xaNSN1yAB5aWSYMQbr/VbFDNs5myORdGQsE7FQwvcULLbRByRww9LmutgXEyF6
Obkr1N557rCSIrkbu+z2j76Ybjf+HZ2N/rqZqCniGGKYDFmSRVuuH+/ibpJbnWGts+RriHCkcr4h
8q0WwftM5ZdLAM2BBkNgoKBj4hMRMmHKmT0HjgxNN8cMM4WYVQRBlplvgYXWitKrTLESlTaooLJZ
rW222+GwBgc12qLdRR3O69JZLJc90O++vz133ZhwV6vRTbluSpXpqgsIGo/dD8hnAM1zQPYF5rwH
WOoAmPYUMOkTAAU2Ho/H2nhph+ybR2B3IRl6p65zJuA8dJu4GDScMB0dDgtyT8GF2UGkIJl5ZIwB
MbjEogUDZpTxMwLHO0V4THuyo+idnmdMniIyMGvgEbDFkwdysYUDGiGfgLLt4hHBenAoE4FgJpoE
wJIEyoEiHBE4FS/G8QsDadLYLJsSQXtiTjIV4Q5CBkKg5ZEQ3VyDOphdS5uFy4LFFWjOBv6chgm0
utbnmRgzK7L3O4MI+4MAbMGpqLSFycAlTBoYEVQL3mTGexY79XTWWZZtii4HQ6+HAyNtq3LfrsMQ
wK4MeOml5+MFWspmaMlipYpa0eLj3XalBDvgLg00uQnOYDVbayA7pZyhbSJgAM3x12/glxZ5rSEr
IR0C7RqYscwnE28Q5sKELk0RmOE9nqSoq+NZ7YZgRgfMITnhEcZEHNCjMhtgREaJPpbLo/7i3Woe
aCYyiyCqamajwfUXz4CGXSdK4qg9WywmMRVFNHSgcBlRfJewwiVgWQcrZW9gxaawgrYqYM8tgikC
A+FwUNc258IZY2egRSGE1G6833j1/KfBmkhoeTJdvDNhGunEIVeMF+EcbJrwgv9XmPpPWpGwOMU6
LjkRZcVObzQy9fipgXaWOqkCmq2zIt3SZA5Jf1onK7MV3zEbkVGTPOemCP2WfG6eKGPspoJ0ZYOY
ivGcKE8hRZQjUSO1viPnQWilCGu1KC1ZRVX58fHxxQtjTssJqk0wUpkT1XUhnlE5dXE8TlfCisQs
V8TJe+eYPa9Evu8Wm1GuS9hjHu3GLqoMRHtlqo+QoFc/G4Rof+akl2hPvcd1MKRhciZK/3HxjjG7
0pJn8IIqgSlKp3NoRGbEFm+QVC48lBFPzOHIGNPQmIyFr8891EhnlAKuQ+jIOzRTRLg279AiUJEW
P8ZatARohPRU4Won8DJUrOKH2dJIQgW7SMXUBuY8ULSZakC1Iu3eHd2m0/ZcSKakSi8Z4nttEwGp
LH/xEonOE6gOFlGTRtfbtoKN0vE22sj2Qqvj1NXUgX8chjwGgOOhqzlB8r+SLF5VzEtS6f133LBT
cCg3dypgocrPBjWV7pXU1wZyhzE1eBRwBG445hGQHI17v5vz0sTONLaR6AbQSJ89r6U85zbtiEGP
zCZKyKwLG5R5YA5pKKzMcXDqUtTOMOQQlj3Nh85Uq080xaGRtOxZS849igLkXg2SRcyjrQiDmnCn
PX1rk+Lws6yUKp7SmUx6mt+XGk8oa+ZelXCFEUlxX5+QkhueW0HCIyh3Vn+EScg4Os4QL0a4CPOI
Tlj+SClqKpybbmvPvbztF0LROUdIC2ggx6hrC8z6M3nWzsXEQnIuHft6aQFuUlQukji30g+sCjYT
WRC9HXqBQChooQMnYIOkN02mFgB/hs6BU9eskK5zDaocUGiuJ/SeonLGTarK4FCmCxo2zWPHJVU/
hHfwNfGM6Rv5tmngJnYYJyu25xDXoDzmLthQTxPeUez+mVZ8vtg1FE7REBzopoM8q/Tt0+xxwG84
YBX563QYKg4dLcBRHPh7KC7NC2ZZPNy12JjhwQHEPU23W5YA14Q9OwZHZe00+uaW1FrTpDAt1cVl
CocTnVwMONPAgSYtEprJGLehCyZM2C2BEFNhJPG6LZkLCd+RKCwgdNK1iMPi7YIVYRXZaOlNOHXl
t3VU2kxEoP8R7wcgJU+AofBJ7a05uqj93YLwCg7RqfDRU8rz63NWafqddtAqc7HjNVtuu2QLh1Gw
7oaHVhKStCJW/ywZKLCGAhE6l6gxm+/GC3+B6fsqtPxWVlMB696UE+dfxg2cI0JQ2rAEpGQqpGKe
cNPF0bW3TU2NzpDh/JWQLmYAoTBtcVqIi2A4T8glMYEUQwk5bGIqaXB1M8p96iMPuoSDYMDQjbgH
JHU+Q8Vb81BnBmlCMbopaxIw4pqJYR8NoiuULRr9PlrV3sfWwhlS3YwEf9coOoUFRWdLbc1tdn19
yNPUwOWQ53ne0Ahrp2YorIRyLjpP9bbuGUvnmwgdG38+QaOVs2NCNFTXte/fKNud2dP4H6kl12/k
x772Y72Zkps227rHzopxWVld8EMxJ1ETfsIdz8pKPHT4cIjD6gCL8aOc6eYHdyvfu4W6k1TgkV+T
HZYT8rGPUu9bV3Y4WJ1LFa4aOmsm7rGQ5lQfTZA5dQPCz89SdAeJFbWoX+8qrJFopKuzc6/7JXzR
+9wffIFf9oNTU1j5HZpswHk5mesHXrgBdb6baSd3ZmvcQqAYpMVfMZ5YQpDnvBz3rTJUQQGdvoV2
v5aA/Q+rmUX1JbBpDGh4r9xICYdBhrK7UECFLfeznDlCB8Q/gUSBCn3x+Mi6W03+bCW3kP7BL6E5
2xoLhbiXMsTjDdw8QlVBgYNt2DqEAB1bbjzQWasUvF35s3T+LOWkiVtQ/6o1X0imVyRFaWGg7oRH
VOZiSVjjCW061eHZpInSa/oabLvCaB/T0lEvxJCUWII+FVG9c22cfNc/P3X7OeUP1nC9H5xKbuCd
nAW9vPTr1mGtd2QC+smyHkVwdDtnwWmI4kaG56uLNSenfT+XA8E9Bn0qhDBRR6mDmAC6QF5Tl7So
RH354f9aq4dz9zie6+vnd+DLXJIKFz8eeWzBgBi3kEFr5hnjRPsxj9BcrZu3l86KE8etkW8uaH7M
aQEPFgZ84Ue3PoI/F96gyoK2lGUA09RTdGNs6lrh1S6K6JL3xT4mSVG6keVMFI/i60/3uw7TlkOV
BH5TtAnaEmY/3zFINeNiIhSKQc2iwNL/oBTFCo6FloV8TZRkvNZKRTcAkOxoV+ITM5wwUBFsaOIn
OmdaLSovnz5ljV+xwXD5Bd+xYYKSQtejEey4zfkmzZueF94ymuCPf3j4u4Y7ELGyO+QhiDdDgqCI
Ft9GjSXXbO1nmJjt6q+QdkNX4WsmvewlGXGJRop/yYqu59jrrLXRBgELBW04uDTOZPyN5SdGackb
p2D6vrYxxzi/Fj5D2ShgtwUWRj57HljYQBsir6Ve4tbtR7Dema1cFeVM2FdyLr29slGH1uc8Xqn4
1stpKeCZiyX616QALBG33R103ZrGt0S4nuKYcfn1ZyHPUxz3wuuvRIMlKqhHAnWcnptjUmkJn2DN
cV/czL2EZFj95Mvx9y+W5Xojh1z9502SOYRKZTxt/Dhqh5w7jVcbrs4j/vWd+H9fBKx2TNA3zF67
Ab+kG27emx0EY0h19oMl1dPXpkEBxlqn9sWkxPPpMYQSOZ1gY0lbVcsTduZkSUe/SxkUXCF01xSJ
yKScUmJU6JAHXYkkSclCdWG5Lzyzm/GcOMf99GWQ6zExk7eA79FIL9nkvURQSOmJjGJXsvquOuev
sfHcP+4UlZCLXJLoJJkF+aV1etJ4V9kiBaIz5+P7XhRn/HZ+KP3n58oe5Xzlc+SF04z3H86Eoke2
cfRgrH0BxloKP0SnZ6/PNsw0LN6bvR50bR638erRq9cR/2l6pTjipm+bnX6lnFGmwye72/um+rj/
+zzA3Ts5q1gidZdKh21lb9fiiMkHaAWu9OJb6tw/x8bw0twrLlWOxMWPqPr6LtL6pttt7BuzqX+h
e6t7cdhV1dsqWNcIp/1iv0alRV/X53Ylt6Jyh4q3/rA1OCBasg9Hjg/yyeE4/OBQJ7t9Q5rhRd60
ld/YyGtzGfG1etE8eHvhxRjAmNszC6bletutvRU2W0cr1k8X+q2/5eYG3+HNBD/L/Y+B/ZBkE72n
L8GKQLjVkqeEZEmCd2IAQ74hrmfzq3snBrlfPg9yqPnsXc2tkpw/x8Z3EApo1LdLcv8aH8v9kzo7
fr4Np02nPuauw+SzsQn/KiKcOUukC/zvtufkGebKqzOh/Mvjjve8R/WCNvMXaIazmb/e21DlMZ8i
72Zrz70qlj+rqsIhXhcPyi7zMnT0kLJITkivj5qxuRkXqB/1/4Ix/DjWpLdPc/J1bt41KABl3vzr
7JOaS5r40iB8Gj0Un1mKjtdA68vvTtwmC37Hv+19HMA8Owpdo6ZwnlxfrZMvvpYPHp4pnHzokNy1
0QU63AdKRnLnnxmdIN1w+pfkqjnTipcmrCjpYR9ebGNQpIyKo0WU+IetHfQc8Vy8fEJTfeWztLH5
rbRi0jDvmXniKbkmqiKAEo8lcXmF3h31riSbxiC1mHkooUhz7ddMMHxmM6udXQJj7gobCmbl6l88
aD3ydY1qZNhMR4VbH7y4msBv7RXIs3oE1LuEt/kWvSTBplud0W/85RtrvJl+csjVGzmU66Fz47z+
/2ydtZa2r7UfbR+UWtmuLf288Vf9E7uGaMQ0CrDh6ONJCAnJaPGD/p1JQghCXGXjZ+8efwDg6P8r
V+vSkwYOy1XUF1QIb/QyKlw/u+vYUVD9cz7o3yDtZ8Y3pcVSFCpyk1PYGomZykrrZhwrTUpJKxap
7no4JxwsHEdK8I3bytgRxwvePjy+OiAyvNRv77noEhI+G3v4ItYuwiLMrPt9knMIKTA8PzzD/LXO
DEP/IS+sc8P5r6cdqm1CUap75YdjzwcfLA9/2MTk9BRziOUqBkdYwafWRxRnMlsPRYjQEicq2fee
6wZBSeU0Dcki0cT7XNo5poTuLShVpGYnptda8wYpSVJZyT8KEj3TbKQePN56MnLeqlYp6UNC9boE
NYES7W07qAdj7ZNdCG9SdAkhqVJfqTQYH8031FePTx7QJOGGMzOwQ5qEuFiNGDeYm4u/oI0H1Pqu
D0eLVp3pVxu9P9Kmvi4sOGuW+aA3hJfgQ4quENGHFErqiE4cLSpLshU8MJPlnp0/AKaGuuXqfMPR
caXBcmVFSjGBFO1osesJGGuXB20dqdHFBP9JkSYedyE3FzuoEcfGaRKwQxmZ2GFtEiATyjJ83PIy
vNe62jbDS13Bj7ALWnK+3NGVhCl8OKFV1s6x9Xd/mGmnoyp1/saXllcVkWbHCg1fVDWNiqE0Gt8W
HxPcp8lIBjFo49EnJWJUjyYOKOt7v9SqDc8NFBu/PdIaeyG4tpz9sImp7Fkj8UtCtxXzRaIyAfEo
PyM7rONQRGyISATnt0t7QVHlZVrK/fr+aUJLul0TDeUPmc0fLCvJwupjBB4+Zh3PZ+j1/5zCiEz6
LCCnbr5p3J04xUDjyHKvKFVXXulzK1sqtwSdVKYvLPxpeLjg3+XKymQ1gRztbT2+nF9fNvGKX19S
e+zqOTm2TyMWx2kl2IHUNOypsmhAH2vi+bV9uMfKNapTqs3ujxFfOnj92UBhcaWcmY8jqiBZ9EQ0
zjdseAnRNCkrXPPTkBF+vI2ZveeSExMfDgzwLDBc7Tb91Oivzc61WDDWZnxe7+tsGpuN+2Ctsf7h
3oBk0eKklaOwPTk981iysxDhFnVOqmievTzz6dnTLJWEK83RSm49exedkRYdkowJyaJfAGmK9Hfc
FC5RXdKSrD6R6FLN9ScDypLqdHoeDq8C1Pq2j3XqVQODaiMq1Nb+oU5jNDigWfXBFxhPKk/FDEtl
mBEokJRYloodkUmxw9TZ8fOtenGGPLovGAXbi1CqYG/JiWr7WK82HBhSr2IF2to/1GtWDQ1oDOm8
2iaSyqWYEakMM5wPGP6Qj5RJIakLTEA/bmtqYZ0tHicEazvB5rC94ugT8AmYZvsNfvJuloWJLSPR
Bt9DtuPLYAK/E2zv/5Ymi+6PILYJWpLj1sYZLM3hTB1DFRhCJu0sBM4xrjm4JcYkCgvYmAA2MWrt
sFuzY1NjbkJ26z1+5fT/ujYdWdpuF14QESdVCzDSNufpna1ODS158emNV9lF4wttoGAVZ4/dO6Ar
1UerBlWqor5EB6s6xPn5VmXG1K3EisErnRmlJQmph8uKiy7z8GKcryz4QElZpqyqOAELbkaiobih
7jVPd4SiSWSbeB/3EbNQc7fD57p14D27UP9E9OAqwo1/Or8IZL0xwks1N54MyksqJRCsCGKp3ueb
2GUJ/mrhnEUbCaKPGyNFH2zmRAibHhEI1paJVixG/BDY8oXFUW9zix7vldz+zhLvagW/awDXV/TL
yB8jX6I9Y/Z++qfrj64vUXu5nvCmC5iWVN/zr9hrszxcUzZRN5alfbDpkSBsRiQftlz7aTvvgEKH
gsgGl2VDc+o3/E7ir+ZJ34DjUVFkCBLTiQOql9c5y4T+0rqyzmrQBVquEfwz3IVg7ablHuWxcLt3
FofsjHTO2WiTm5ETk6LQFiZl9OefAzAm1jKTIztao1O7L948wWyZvN4F3TB9fegdU8DL4fMicoDP
BG5kPg84wMuHFLuBX0bUkT//VML9ZbR/YFqg5v70c1H8j9GRc1dS6srpMDZOh7qKlBNn9tiM0aG+
HNze6MFY+/1XsyXvn8h/guXdv5tHRCSrfbOxdGJqPpLBysVg8liPdIV3nmVW1z7MyL+siEC1NV+t
1Ln5IdpnQGrX9CGxcmKV4qURNixW6xvOrwxmyCh0etZhdFLJZAm7KIiUQiEGJ2YEMKhFPkyxAeGp
oaJifCWxqm4pXT6ZVlIzkLPN/Oj67m9qVbrZ/8sAouOYu89fdQjhnceI7CutjlEGbJdHYKyFMLuq
J8mayVW5z0xFx1UybmkYvToqKvSQLlxAqPRoWNga8dlnNt+jc3VfvX+k7oFa+X394dKXbzWQZBc/
SzzRLbK7N8f0OLK0KNOW30tWT1jlfrteWJ6T2ju+5V/z9Iyoas8wjb6o8Nu6Q+o378tbp7kVEWGH
+FxGTRmby6nisGojIkLrKjhwzP2kifnX2cFb7o1rQGDX+jm1YloZw+yoTIm0XJO+qWIyP7tg5FFi
te5RYsFIdn7FpGzTmgjLypSwjhhl5fTn1JYJYSWKmkFjMvMqCTy+Dh+az6RRMypRwhFaVhAuhUzC
JGUhGaHZSHQSiYxNyQoCqzfv4mGG1NoVY3tvLtTzyP1FmaZ8MaVk0jr/+3WiirzUnvGt8KsEBWs8
mdrlItW3UAu1erTvKlovcyojQmt5PFpNOZvD1XHDD0WwmQq2FGOsH8THiWD2332TlaOnPx4/Uwz+
77R8NxKKJtgfLCIS6QI6YM5pLzcfhYRGcoSSifJKTk4Nx5w9ZDpwBOq+S+rGivKBMe6UEEIPSyQG
7JeRhMAuZzMgHrffl4MlkuLRrv0GodE5LThx3FEsO5MSlioORZhILbIy2UAX5Z7EwRpWcGREsDc0
DHwLP//6FuG/Jn1ER7KDQyaAlkOCRwknlAbObncMfN1MG18EcTgIM05kEGoyzRD+gQPOnKXO+4iY
i9uJdeXlsDFBMQk+IfsT9uLFqxjfrtIoR28KCypvxKdfyFNl9ImDHoSSHSWRlgn385fQ16jysGWl
z9FYDn4XxpWfw8agYiQ+6P2SvfgDRvQ8tjNyM0ZVfjM+Qy7MXCvwDZ00KfF+iBRSEH6y4R/mcA7z
BZx6KuML6jllAj7ncCE4UWPhbXAqrMqm5pwKqzE4FfH2kVhTVDUK2G7F0Q9aEfV+DnVbz6VsORfM
IcMPw1q+atgymLRpEHa+td9m8sdVnAUPfzgN80XfcWwaMIbL0zAN6lVEDfo3UvnU8BS0irqxkhw6
rWCB3prGDqQd1XojUj054wvFD7WzsHM9ZzzV0wuhPRpIS2UzWhfoBdl0rKT7e+1s8UOI02aqxJKc
hxlezUlRbe6ywRKIzlSYBewQ88i97tt7WmRt7klRXs0Zy7niBFVmRa87j7pDHLBaES1Xl9QuLSzB
dW15rzufvF0cYKYQZpbAIPb1ephzQFLgbmQ2oBbKFasDtov51F738syCAwm5y6QurwM+cGFpAU6u
B73ZfUPPwHjk2RCQ1p/Y2UprMF1b00tq45HGcNY/+rEBumPOZcTy/oZLG+buW7qMQXjHhlmWGkH4
FBeFsT9OwfxKzQbSDxtIEOLQ8FKo/PxJxfvucRH380/ckmdLaO2TV+luJ7O2PmddOJas2J/pwKTq
Vq+hk3J2h1ZcKhO/OVqf9fxqQYGkghhvzh7uCQwKQ+JoB7bdas8IuprZfjJrOaRkyCJ18kbshsEx
sf3lK/bxk+wTWwqcn3p1jBx1O7exOTo2m+7dKM/wL5UjBexsFqoykr/veIYY1q9tfCLLuaSIZlZX
5nPQX8+eJXDwvgIxw5fpvYe5xzsgmS8z3+0T+FtQB5mjOkY/HpUU034mKjOnVyA4yk9J6YzG7/6W
i8YVOmKxsnxsOLuNUlLB+Cb3Wj3mulCVdSfvDp3+iALBufbsr5wO+E4pX66skOu/K+g8vaYpYHfw
ZyAgfWW3gcVLFQUw3dJd3D2JRF8D++OX6T4k5h6pAXkDMp5P+g9LfAtp6alHzlNTlBeFyf15t0V5
8UKgygkUL088weOrfdMCw4cYtldmQHLzi+dTPIwhMI8ujj3aF5mW1y8W9Uke2nl0460OL5G3+NJs
zRjhh4xqLjM2Icnw/F2efGYmKwcSYYCf2YSIvYzAK7mhuHQMNh3wgNU3YToGxwAZ1wL/jXls6rGT
/KTcGbl8prO6fX3+sj5vXQe056/X69fltXcC3Efy1idy3jq4MJqOWcWSoK2Vt5ivECy2ti0KFHl8
kLY2wVI+5PIX29lNDBeO21uIw1z9GMjA/exw911XhG31KA8P3Ibkb+79rfm7uuhvU2+FPqqjQ6BX
KAAS9PtSKG997R3LBeoLrufkXgcFKGZoowWKm6hS2b9LwMfn4psNyS2FxwuTX21A2kvtD9jL7Hve
y95bXBKeF8Km0n2iE9HRJyAGRNEtJ4Si2BYh6bEwyhMt0aKTELbXk2UFnmFhnl77WJ4eYbuxebBY
e4HAB3xdVlQuYMIbhjWaOTU8nGi8MXgDkfex/0Y/+Io3nzq11mpvzNtSAKYn0J0S2DyBzY8whD1p
8DdQtPl4IH1P/T6+iGHdgaHm7Aqfinr6Yl6Xl8e86jnrWWFsnjwLKvhen+y7G1VnFbMF2UtQBCXZ
i7NKRf6cMmsRSqAoa2muwDHCSKW+tVCsMf2l4NY9VfHd22RrrUpz63ZJccl3chDNvQXwnAJT/zxc
0QK7/oj5+YdZvkFo+Ma/wVfjRmxC+jeR9cOcidLY/WmOX7NhrDjpj6mLSb+PFeaImylF3HEG8TYp
c8J+ooP76VMHz35yIvcGA/h/zU7sK1+YXYi1Wic3EgUcoe2a2q91p1kmblybb9RceO9+okI2QMpV
erdZce/vMCUHxSR5BoWkIwn5YDlHv97HuTt6s516m4/jerzjj5t91EbTVj9YbdreENvg9+OO/VWB
LaLHc49DdfNP5oH48tz8lXkInon3xRN01SKN5Iup0unWMFAbZt+VU6Hv5ajIyOCgyIjznWiaIfyc
VSPG5x9WRQVdLei/faX3SiB2ZqZ3BkgOf6LkD7+/RUjdLruFX4EaaPmjZ6uv7BOF21W13w++hxbM
lRtXUFns6RvThE0/zb2H/AHDIlZXJSOCWhAcRjR7zaoncw24U4ZF4V06RjgVVCFMwu55FyQl3EAI
QT6uA4wB3xmm+K4YNq0j+zJ8i+/uVTzaq5j54YPV9x8gqQ2Mvz+pgXBykZrI52pI5EJ2/TPRo14z
d3YTnw9RcIy/k22GA/8X9kwOsaYy8kB8eQT+IIfJIRwsj4iLq4wgHDzTzUQHJdCoyAQ0E71fQqei
JMi4G0wO6WBFhDi+oncJiGRCBFELkd6KyKKuORSgwuB8EuhABlSCCeHP7lIzimJkrFR7rOFkarV2
CAVg1Ju16vkbedN58/NZWu8pwPjp22KZotGOtrc7tQdeG8AHs6Yh8YKxkcQdANA4r0l+tU4uTk7D
IWI0tlMsFlycJHSlTNFeqkG+sqC4uLg0njqV9NPpfGEIs4KtdlOT+fUwPilzSLFesdpBuEaxAtMI
DU7uuEO5OACt35IJo2w0VIH2KJk0zRJMae6LY8jbB/+nKVFnYFv2zoDusBTJ22EOCacwfl+tbJq9
/V+9nZqShpW7ZlcezO2Zt9wDgpMW+0IZBsahFF9/CsXfm8LIhh0Mhrc/g+Kzn0oxNqAywOKMGTKM
7uePm0EGsOj+fkPAZsLH+c0rNZuB9fRjDReu5Vv/8vL78Gw3ja7UXWgtHsGEMjGBOVIcjQ5sHzyh
5GIJaUQiQZ5LIAMFsgk2BQQg5IWzsZQcNTXUy4fKQiL5Q87Hi8oEl97f3MmblpFrt3TbVBsm8FWR
OwmbGmgbt/QFVRomxyjAe52+5UILXDOuu/Q0lhUR16fsMlIyRLu8rKhuLFOwfeTDh6JC4ANPM74s
Ky4EHoR/zPLT9/Sbrenfs7t/jVk/GC9bmcbvOcQuyywK3U3wagThZbD039Z9shs839kP2xuXKtxv
mZhMqjOb3Hc2gcXThbfn7c9qTNtzaCyQQ+1RDeL8ZzorAgd44PIh26YbLj2FqzBz6WE39MDFhzAD
Vy8+7almi3RVpSIdO1xcWaYTV8FK2uorhT13ynrtwbkAafALmr7XPzI4JCQCt7o7d6BGB9VwshYS
/fcIY2IZgXWZpkU6SDCvn9Kl9CMESCwQQBC810uEDAO6ko4DQYCFOSMIjeIh9/Ya4MNTDqL4UA6n
S0AEuBg+Y43pAbMkCZnAkTaigKerUK7OniD+STO20lnrhjft7rCHRebCg8FhaQbEXi8uCkWMZiIA
E8OkuDJ2oE5s291jW1Vuv2BYL94ZyCzC0rIZirFWSDPHq3YdECIbpKCOuNKWkqE+VWUef7qf5ukf
HVujND1VFEKGsAIcKQsoEBpeeJgcpyXEhAcFCsPwe2kubcab+OFAyNOZjFUlVufVQrJ5XEsQLwFN
SU9nm5vQEJxEC/Ow2Bp/HnChyj8sFmXBSaQhTDgWqelARPMTmoLEShLwcVaGQjyeKMKtsorCUcSd
rGAEIgyFCmGi9u5lBoPhiCuhgMZHTmNKSeRMuzS9tKfaPO50C32fvzDmoMJkXoGmAVOFIWZTFMMt
9Vq8kIVCRrEIPtSdrhjrde0kF+CVxjvUOWTdquXVws7RqeAhbywfrEZWBxjWIGvAqCv9YOTPnJSu
MXKr+0Qsz2WE3PWxi5fC/h0EDemVEb9xU7oekjp2ToAABO5jpM73XdzUiC9g4xLpOO8IkqTqBx/e
/f4BTzl+4Thsq6z+/cPIowQPb/qYpqa2Jtjq0iHZTI2V0fwIznN7VoaNJJvI0XIqzJAciY47d8xu
WrREYwODsGhg42iCkBj03T37MDgUEo21tAzGBqHYAwpkUvvSu1er3rkJd9BpYBRC8vEnk/y8yLR0
2EGjefnRSD5+FJIRUGhgR4xqH243XbBA4zs7MTjL/IS9VxWNCgrGWFr9qz6PCQHH6wnqxzWTj9N3
WGGw6k4s1orgkC8IjS3kicV2qtE4C0QwgUOvUT9JJKN7Rw2nxMjJu/m+07V9rB3ebYHxdyfa65F2
Ww5bp21V2NIvmudFvEmpp4nZYa8ybPnXJVrz30P3ltZ9VdELHQjN8gBbCQT0UbnCnHIqXngjn25D
ynI25CtPi4dVPBij9YcVdt/OlYuVHHQH19tSbzYbqNTcqhjMpGo3EYqq5qsG4ShT7qhoEqmq7V9f
IKgHljfL5guy2BhsoSzH0buWVvjxEcHG/Q3U9zsGUP/ddEChJheSRZUHtajSRK07o5mt8RZ2x1TL
nslk+eXW7sFsA0LLSliTlZdPk1WLTOolALJS5WzfGfXsRkendMMub10NNsRFrtzTZsqcVJEtmvuM
3J77rPRToea7+km/Wcpybvg4sIXFSl5qWSXpDwR7c79RL/xaUHitVmBxreslQPWgcjyhES2QaEyx
ZOWnwV6NVzhqvO023z6giRq3u3ge1MJkOUfqwZ4N7B2qONv9rS4/MhJ4Xnp9exUCbgmTVUL9sOKc
adBxW+bHkp7iljwvVB2H1YuqVDJZbkNdkdHbRanSa6qZM2KxZs2POM7SLJXOaBMuVrLd9mOgI88/
oZ28czqoTwv61W9tfAMk/B4+qhy7YrXqOtcVcZ23oLjepfzeV6EHgsQcV74kzeVyMLlJGKq/hOo7
VfwoiipbdVMwqrVqAPwUKap10JqPUOhWF330EkbNHuKtiM+3Zq/x1n6yf6j+FnXXVfKR4EGl7j2J
aDRICMZiHLhYcQfyWPWP+E+O0XaljdA0XhOzU0ufVIVlJjA+8NpNAl1zfHZLj51SqB0fE2eHaYtt
dhjGLaMIvzovffFFW48Ckq5VRinNz474kZ8du0iWlf3G5wDdudVnz/I5LM3PZe/yOWR/7XLzNvWf
4Kqtcw7a7YEHbp5QfZbDRPia3/ZGKGQA2MW77C5fwHPBHtGgfS2Y6PqmyB7nPqzO+7LXuQ/p3Vkz
e4tGTdf7PGao/pl18O10ZB/o49nwTIqyXMwfC+YIqVIbupEh4/8dZ+NjKB/t3TLriiTfZo4rnwn9
6f0xrxN/KWZjGvun2PpRgk+SqgEoj/zoYA8HrI2H2gB01aGeCmhj7Zbb6vif8FC63641s7A1QknC
6cJg7cruLB13iZlAca7PUHybvvH68Y9CRQLghuH+Iohh4axYAGvYwBZ2ZP+qKXID/vuG7WujN7Am
2SQf4LbcHUAit2AH4FF42A3PwtNr8C68zcPsNNuPozgfwEUBLhpwMYCLBWLcB8QjAXORCAVSsNql
shBpLh1AZlxjxaytW3t9OnaXlgrVeaVQ331+rupu21Hbc9+Uh1uu1v+7/TwKZ1WF6sOMZeOu3NH5
uPY2/DRr+NnwywrDr4sMJ3YbflsifV/o2E2TLQmoxzY6Xjl8xrjVGK52o2IgjYWVjZ2DkycXr+oG
/0t+6KUVfbTnv2LQ/bGwsrFzcPLk4kVMXxZWNnYOTp5cWA04/ksnaP6/r1wj/ezIrCoYn0s5q6dx
86E2XWb2I6uI4cVPzU4XFZ46yEqCDwyGf0w/Wf9rPHr+H+QHMAm0m+8FcEautEe7Hc77Vmk97K86
aH6Cfv+ap2E1/8ug9u0MPB1taCO7Ay7X27WTsyuXVkUugboSMw4orYb30/lTHtkEYmQ0JQURz/F2
mYhGgs1fdj05XLaqfrFegrLdUcGilY18sB7SvvSo2m4nrV9nl9wjZVP9ty/YoK5fbTOyFBxvhtGb
LNjuKE8Twrhds2GOjEiVIkZpd8m3asTq/Fl5ZPdzajyfK2LiiHSdF3rJr45u7px2jlZNg90pl2sE
54rOm3zbCmfkyjVHBeOm3W75+73sr/PkUGQrd+d1RJVNgP6iLyQJSnm4Aq6o+tmg/mpTQLt0xoqQ
h/P6Kq0mIglBrmdBy7uk/YrJCox2MWZ69+iP7Bxt7m1UBLq8i/roqVa8tKV0o2go0vWtsKrYil1S
49is/DQrjUqVt59MpKqV5AnsCJwOc185CXoiNaSkf/UWlCBtViFQF+zKHmD9JQ0BOWizAAXIZxv1
1zlAWW2jz4zE++tFsA04+6LXLO3qAmWNGlqnBlGELXV1g70gCviq2ZtP/CmgPKQHe9UIa7u9NhMP
jFiXtYSnlVBB4L+KR2YB4KTNJpGphcnNKXFLtE+LqN2iGheZAuVxUG8YqZ6Ou+XmMgQaAhlklY3f
pWLrgb0KrCgFitPbCSKcPlI/RsRCC89ARrYNhgOrYybKhhDOM/tCZKBSywXdykkS6HAld97U8pOg
+Q1HBKNwyfcWh4XUHwmat/RIwVABQuvH0gIevLQi0G9Rj4je9dnGffmnz7puXbJW9AJSpVNQyX01
G1+yizeif3A6XnNtGuaOg01ZepaNDfla7iUBVu1QdGx39+mftK0aB69/sWUGr1gA4AZoDLPw+rVp
3s7OFO2UNNQtzZoWUXoQFJhg36ISYqIBpjdU3kzYfnOgTeeqeuzU3qOa0Fi0pN2fvY32hTlHrWUr
oXtb5vEF7DE0xyAiWzW7WK2lXQ6YMRYpuVV0VTOl/3zWHStX9oaYt+Dz6WpZVl6ziraoxrVVJ2/2
3ssQ9kIgyKOCkacz7oEzr2X+fKKj/3iiji2Hjvr97Prb8EU7dGZRPC6drfb8fThvsPx14QRnsJmY
GH8JvU2t5Le7iPjTUXfWCJ9As23p0YB6TM70yu/hD+o9qSZznYulwgYHWJEqfWnRaa9lNUrork81
94+4556ZdLRbE+48ye8J9qfSF0eEZ1pUIZGcaWVvrqL9vbSSfKI3JNbZCH49HWeolVSCPLeTxmg7
e/Z5tezygHtCf4sHYs7KojaR0D2c2pStH1GCfgHBuJ++jQHCMapqA1guxtmbq2gMpZXkE70bwIrZ
iLn19MYGaiXVvDi3McBYW6NPHU5fPUI42lWVFonG2UsVjeNpJflkb5XWZKPx6+kahiqpBHluJ40p
be0R9uYFjekPRf8PAU2oc/77lnRwH3WdhtMA8N43AxzAx/+GvJHFz9nzimgXAR0MIOCe6cbzny3K
DWj5gHz5GJLPOsBRBw7a99L+JGvVZ+Svfxwk0JdBfnRZ00GxChGi1j/OEDilmfzVu+9dVUDD/shg
EXgIavZ6pvIwX9/kI+1N+lGgsy/fQ0XHyZf5IoHydWLtdZ18+z4Zx5LBcpDSRaZN0OH8Oj1qyHeu
vd8KCNaqP7BfbWsFZb3aTYhjVmwfLm9kUnolYO31B4pSJHLwh5GUejGXpxp7oNT/IfetRxFdF6jp
DCEUK7xrXXj9PrKuYRf6v9VF6BTrVXMUQX/ZkJOSIvhyWUGpaOW81Crk8nUPmZOysXycR7FJ8PyJ
+3ZWM/mjB3Z03Ujoz3xmAnIsbwwyUk1eZTcL7tqLD4nrbkzhE3kzTiGKGUXEekjg+I18aVi27rNw
vcZ/taBY4wSuAKSr1ep7O/X8sqOngfByBuE1CNFwwWrSYfK0wgZQgbwkwtQWUOaRv8OjVdgz7GUP
BWM3G4YtJVOHjUIe9oizntPzPnPX1fU+O9d32lu1U8gy/AvApKM1+6yGsqbcwG78DtOBZSwA0Niz
AMveR96cUfh6QoqkwEogYSUSPTqkstno2U7DsL3Xrgo8lg75KsRveTD98t36YxV4r73YzgiiasBv
FuM3ktEOgFufimHvUzH0twietUc10bfnYQ86MKqWxLVl+ftPGoG9Rm0Czbm7+OzOXRtYNfOQrMso
LjRK/KkrQ2vi9Kt/763l7C3q18jvv9uUcc3V16GnBozmDJW6K5h4IvJsTP/8CDaxZw3mem1EzwBe
H7+vm9vImHxSRhQOs4n9s4bMsY7teW98K5zrxPQOE7q+MMAnmpq+PuMPtcW5AStiUZ8InV1wzv8R
njXWI1zT1HmMIuj1n8+mSEYPovEnk/2/ZjdcrYQ6M8G79xh7rGFmf9/sD8TUSOgKv360DVsSYWD0
K5iY1ySy0GA2bxJRtlhmm/xf4aNA161PDgL5jPmoFqFAvvCmTM5w/CJS9dvkWyM3Rqx8Z9haer0x
zkPb9omNKUzVbUwlUbAxm7vZG3MYcd6Ii0kSQRwko1xDC5hKdGb2Gw7sJkOaJdIFyY7AVMmWSbAi
fRWFbGFmyxvL2QFBLPtanIUUW0XfoVtmWsvLFFOCLTNLnlh2Y86jOllqsIyCrVqdJIK/0Jj2r7pO
7sTjK2BteoZ0JFczac+VXwR6ixYjTEyWYSCareK0pFoia5KupLvpLBkyrftIa9Uy0sFlDXACKxwh
LPLeaYYUKyxzWjPkrIdnzNE/yW5V1irJ1eocS3982WHwKU4YbG2rSg5mkxUcYbY97FloetTOfxd/
zQNWcCMMrlnaKkTAsSiwzHE1UZEeWEcDGz8sZ+t5+mBnhetuRoe/YiAmYiE22HPIAHFwjCsPJ7fc
1hNfAXcy1IjJnDNWyJRMNNUMaSLNcUmsBSvJ9LprVTu4l6USJ7ElK05krQ0tXLPlFTm37LTHPQcd
mZoTHvr0Uzxfg1lS7j8yfQTP9pe1O15N1UNPvfDOGx8vnMvHafoyren6iRUnXgKzJVstNSIpkUiX
Zl8BUpgTFX8/ZQgwVjCBMmVZG501MQwlSHBMwwiJZTih/pYtV15scoowkrA4hMeVR0R8BUYRWbRC
oopRRL5o6/ymsFgKErO/Jax3UkxxvBYrrnglxJdgIr9LKMlk5lIqVlIyRUlNVWYaiaWbQVKZys0y
m3nlMN9L7eWYZz4LUqhktz34BAwZMSZkwpQZkQ7jPvr0PBb+BWcxeIpUWwKXAXNiRxEOkKh3RSUW
Kp7pbbDUMjiVc8ppM6uwUhUMTAst5suvKje6SbVVVtPlqlZntDnriCadLqCgm0SfSoVNNlIrbbM1
LDLaFjVupcx5etlGuR3Y3njrTyRLFrZaosGMGqE9ewm2u6ngx+z5cj5ggwdt9JCHPWKTR21+TCD8
eED4kYG+vDqoNmSWKgMeeuSBQbpH/sGP+oMf/+cX1l/e8rY93rHXu2q9Z5/93vdvB3zgoA8d8pG6
TwAQYUIZF1JpY50PMeVSWx9z7XPf90eStPRUtuw5csrIzD25N/dFec5QdW5qgysLGzRm2uXmrBvp
KPmfHcEQzuJVWVt1chyV4j63HaQzL5Y4uWge0FCrsco4o0ouafGc04/wVdTO569KiH3zIi4oFsPt
QAtnb31X7g2X4qnrWrzXLhsemneCH4aMG6d3gvuHIlZF4Dc6xqxbCs8/0y6/cIWXuLNqc8ZHILWw
Icwub92PGhXe5otHVmlaHT705PTDB7OmkwHJ6Og5w4fbKbVVVs39qGsHvsr0NZD7vYeg4KvAMzOZ
a1Dc48JXf/JmUs+mjCSSSaPSYTLxdroLrUucqSeFVjW3H2O4yiJo+2AEBgUzBOKr7Ylps7GA0MUi
xaRT7Prk7uoezQzy9As3KAw/zXgJTwOOQEY87fSMssd5AtVVlNaMAc3VK6+pVKCRRqVdaCsdwt+/
6h/ZOGvWvv+0IGXjQs+sa9GQjZ5tIY6gy5lYq5gNxfvWdn8RhlxoGbk730gqyZZLI0qGgVvy8eBB
mwamY0aVL0KQjJKm5/ArCWxh3OsjusXqJtoamFEMCd3BQWTKYRjmkrmfswCn4bJfSCa9jpL7e/8o
z12zdR4k2dWklprMSlq249huthUVw+CMJWDjKOXMN+0JmUU01gKb6ntxEKJvUBMqaMaOSmtjPeZl
uOrBQ4y3jNVh7FQpCzg4T7WEyJjSCRiyaaYnd3wdd4sio3Ju2x+x7HSUrixEMMiDslL7q6fXodyh
pcvtwufRru02tPYAgjiIVmpOjLJo0a+FEZxbV6T0QW9/yU1P73IinT/gpt0X1I3vSktwfvRj+N+5
totKLzvBrvJZ/V+ewP3WSFMQL5fDtcslGZALfbZ+93nDka9ZBp7M8vkEi9UhWIG6aVzAL6J85GFj
j6ZjCzaSr5WV01DxOtKYU86VKEwCqe15WPulOCvz1vdsH/QxOcs/VFskDZ5rSzzTNkFbN2kD7RK0
a4k2yh1FoiJRH5haoGqBqkjUB6Y+MLVAFcZEBG6KyUDyo0C6hbLsH+dFEAowmAMRANAFwGAKAETg
pgAJpFsoa+jTfwShAIM5EAEAXQAMpgB6TGe3MKhmqanN0XfCY9DZ88QqpBOt8olZFMYj88gbwiRr
by9X0kzfUS9qh8k5/GiN1tXN/DCfLH75X8YvW57jL8YvIorzTKzV3X/lkWc=
CANOPY_B64_INTERTIGHT_500_WOFF2
base64 -d > /opt/streamer/static/fonts/InterTight-600.woff2 <<'CANOPY_B64_INTERTIGHT_600_WOFF2'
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
CANOPY_B64_INTERTIGHT_600_WOFF2
base64 -d > /opt/streamer/static/fonts/InterTight-700.woff2 <<'CANOPY_B64_INTERTIGHT_700_WOFF2'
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
SgEAAAA=
CANOPY_B64_INTERTIGHT_700_WOFF2
base64 -d > /opt/streamer/static/fonts/IBMPlexMono-500.woff2 <<'CANOPY_B64_IBMPLEXMONO_500_WOFF2'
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
dzqEoQjAzaBbAgA=
CANOPY_B64_IBMPLEXMONO_500_WOFF2
cat > /opt/streamer/static/fonts/OFL-InterTight.txt <<'CANOPY_EOF_OFL_INTERTIGHT_TXT'
Copyright 2022 The Inter Project Authors (https://github.com/rsms/inter-tight) InterTight-Italic[wght].ttf: Copyright 2022 The Inter Project Authors (https://github.com/rsms/inter-tight)

This Font Software is licensed under the SIL Open Font License, Version 1.1.
This license is copied below, and is also available with a FAQ at:
http://scripts.sil.org/OFL


-----------------------------------------------------------
SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007
-----------------------------------------------------------

PREAMBLE
The goals of the Open Font License (OFL) are to stimulate worldwide
development of collaborative font projects, to support the font creation
efforts of academic and linguistic communities, and to provide a free and
open framework in which fonts may be shared and improved in partnership
with others.

The OFL allows the licensed fonts to be used, studied, modified and
redistributed freely as long as they are not sold by themselves. The
fonts, including any derivative works, can be bundled, embedded,
redistributed and/or sold with any software provided that any reserved
names are not used by derivative works. The fonts and derivatives,
however, cannot be released under any other type of license. The
requirement for fonts to remain under this license does not apply
to any document created using the fonts or their derivatives.

DEFINITIONS
"Font Software" refers to the set of files released by the Copyright
Holder(s) under this license and clearly marked as such. This may
include source files, build scripts and documentation.

"Reserved Font Name" refers to any names specified as such after the
copyright statement(s).

"Original Version" refers to the collection of Font Software components as
distributed by the Copyright Holder(s).

"Modified Version" refers to any derivative made by adding to, deleting,
or substituting -- in part or in whole -- any of the components of the
Original Version, by changing formats or by porting the Font Software to a
new environment.

"Author" refers to any designer, engineer, programmer, technical
writer or other person who contributed to the Font Software.

PERMISSION & CONDITIONS
Permission is hereby granted, free of charge, to any person obtaining
a copy of the Font Software, to use, study, copy, merge, embed, modify,
redistribute, and sell modified and unmodified copies of the Font
Software, subject to the following conditions:

1) Neither the Font Software nor any of its individual components,
in Original or Modified Versions, may be sold by itself.

2) Original or Modified Versions of the Font Software may be bundled,
redistributed and/or sold with any software, provided that each copy
contains the above copyright notice and this license. These can be
included either as stand-alone text files, human-readable headers or
in the appropriate machine-readable metadata fields within text or
binary files as long as those fields can be easily viewed by the user.

3) No Modified Version of the Font Software may use the Reserved Font
Name(s) unless explicit written permission is granted by the corresponding
Copyright Holder. This restriction only applies to the primary font name as
presented to the users.

4) The name(s) of the Copyright Holder(s) or the Author(s) of the Font
Software shall not be used to promote, endorse or advertise any
Modified Version, except to acknowledge the contribution(s) of the
Copyright Holder(s) and the Author(s) or with their explicit written
permission.

5) The Font Software, modified or unmodified, in part or in whole,
must be distributed entirely under this license, and must not be
distributed under any other license. The requirement for fonts to
remain under this license does not apply to any document created
using the Font Software.

TERMINATION
This license becomes null and void if any of the above conditions are
not met.

DISCLAIMER
THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL THE
COPYRIGHT HOLDER BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL
DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM
OTHER DEALINGS IN THE FONT SOFTWARE.
CANOPY_EOF_OFL_INTERTIGHT_TXT
cat > /opt/streamer/static/fonts/OFL-IBMPlexMono.txt <<'CANOPY_EOF_OFL_IBMPLEXMONO_TXT'
Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-ThinItalic.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-ExtraLight.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-ExtraLightItalic.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-Light.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-LightItalic.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-Regular.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-Italic.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-Medium.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-MediumItalic.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-SemiBold.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-SemiBoldItalic.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-Bold.ttf: Copyright 2017 IBM Corp. All rights reserved. IBMPlexMono-BoldItalic.ttf: Copyright 2017 IBM Corp. All rights reserved.

This Font Software is licensed under the SIL Open Font License, Version 1.1.
This license is copied below, and is also available with a FAQ at:
http://scripts.sil.org/OFL


-----------------------------------------------------------
SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007
-----------------------------------------------------------

PREAMBLE
The goals of the Open Font License (OFL) are to stimulate worldwide
development of collaborative font projects, to support the font creation
efforts of academic and linguistic communities, and to provide a free and
open framework in which fonts may be shared and improved in partnership
with others.

The OFL allows the licensed fonts to be used, studied, modified and
redistributed freely as long as they are not sold by themselves. The
fonts, including any derivative works, can be bundled, embedded,
redistributed and/or sold with any software provided that any reserved
names are not used by derivative works. The fonts and derivatives,
however, cannot be released under any other type of license. The
requirement for fonts to remain under this license does not apply
to any document created using the fonts or their derivatives.

DEFINITIONS
"Font Software" refers to the set of files released by the Copyright
Holder(s) under this license and clearly marked as such. This may
include source files, build scripts and documentation.

"Reserved Font Name" refers to any names specified as such after the
copyright statement(s).

"Original Version" refers to the collection of Font Software components as
distributed by the Copyright Holder(s).

"Modified Version" refers to any derivative made by adding to, deleting,
or substituting -- in part or in whole -- any of the components of the
Original Version, by changing formats or by porting the Font Software to a
new environment.

"Author" refers to any designer, engineer, programmer, technical
writer or other person who contributed to the Font Software.

PERMISSION & CONDITIONS
Permission is hereby granted, free of charge, to any person obtaining
a copy of the Font Software, to use, study, copy, merge, embed, modify,
redistribute, and sell modified and unmodified copies of the Font
Software, subject to the following conditions:

1) Neither the Font Software nor any of its individual components,
in Original or Modified Versions, may be sold by itself.

2) Original or Modified Versions of the Font Software may be bundled,
redistributed and/or sold with any software, provided that each copy
contains the above copyright notice and this license. These can be
included either as stand-alone text files, human-readable headers or
in the appropriate machine-readable metadata fields within text or
binary files as long as those fields can be easily viewed by the user.

3) No Modified Version of the Font Software may use the Reserved Font
Name(s) unless explicit written permission is granted by the corresponding
Copyright Holder. This restriction only applies to the primary font name as
presented to the users.

4) The name(s) of the Copyright Holder(s) or the Author(s) of the Font
Software shall not be used to promote, endorse or advertise any
Modified Version, except to acknowledge the contribution(s) of the
Copyright Holder(s) and the Author(s) or with their explicit written
permission.

5) The Font Software, modified or unmodified, in part or in whole,
must be distributed entirely under this license, and must not be
distributed under any other license. The requirement for fonts to
remain under this license does not apply to any document created
using the Font Software.

TERMINATION
This license becomes null and void if any of the above conditions are
not met.

DISCLAIMER
THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL THE
COPYRIGHT HOLDER BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL
DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM
OTHER DEALINGS IN THE FONT SOFTWARE.
CANOPY_EOF_OFL_IBMPLEXMONO_TXT
cat > /opt/streamer/hooks/cast-hook <<'CANOPY_EOF_CAST_HOOK'
#!/bin/sh
# Canopy Audio: shairport-sync session hook. Tells the engine a phone started/stopped casting.
#   cast-hook <airplay|bluetooth> <start|end>
case "$1" in airplay|bluetooth) ;; *) echo "usage: cast-hook airplay|bluetooth start|end" >&2; exit 2 ;; esac
case "$2" in start|end) ;; *) echo "usage: cast-hook airplay|bluetooth start|end" >&2; exit 2 ;; esac
API=${CANOPY_API:-http://127.0.0.1:8701}
exec curl -s -m 3 -o /dev/null -H 'Content-Type: application/json' \
     -d "{\"action\":\"cast_event\",\"kind\":\"$1\",\"state\":\"$2\"}" "$API/cmd"
CANOPY_EOF_CAST_HOOK
# ----------------------------------------------------------------------------- AirPlay 2 (Canopy 3.0 casting)
# shairport-sync + nqptp, built from source at pinned releases (distro packages are too old or lack
# AirPlay 2 on some of our targets). The engine runs shairport-sync itself, only while casting is on.
# A failed build is not fatal: the box works as before and the web page shows AirPlay as unavailable.
type warn >/dev/null 2>&1 || warn() { printf "!!  %s\n" "$*" >&2; }
SHAIRPORT_TAG=5.6.3
NQPTP_TAG=1.2.9

canopy_lan_nets() {    # stdin: `ip -o -f inet addr show scope global`; stdout: one network per line
    python3 -c '
import ipaddress, re, sys
seen = []
for line in sys.stdin:
    m = re.search(r"inet (\S+)", line)
    if m:
        n = str(ipaddress.ip_interface(m.group(1)).network)
        if n not in seen:
            seen.append(n)
print("\n".join(seen))'
}

canopy_cast_preset() {    # canopy_cast_preset yes|no PASSWORD   (unattended: CAST=yes AIRPLAY_PASSWORD=...)
    [ "$1" = yes ] || return 0
    local pw=$2
    if [ "${#pw}" -lt 4 ] || [ "${#pw}" -gt 64 ]; then
        warn "AIRPLAY_PASSWORD must be 4-64 characters; casting left off"
        return 1
    fi
    ( umask 077; printf '%s' "$pw" > "$DATA_DIR/airplay-password" )
    chown "$SVC_USER:$SVC_USER" "$DATA_DIR/airplay-password"
    chmod 600 "$DATA_DIR/airplay-password"
    python3 - "$DATA_DIR/config.json" <<'PY'
import json, os, sys
p = sys.argv[1]
try:
    c = json.load(open(p))
except (OSError, ValueError):
    c = {}
c["cast_enabled"] = True
tmp = p + ".tmp"
with open(tmp, "w") as f:
    json.dump(c, f, indent=2)
os.replace(tmp, p)
PY
    chown "$SVC_USER:$SVC_USER" "$DATA_DIR/config.json" 2>/dev/null || true
}

canopy_build_airplay() {
    if /usr/local/bin/shairport-sync -V 2>/dev/null | grep -q "^$SHAIRPORT_TAG" &&
       /usr/local/bin/nqptp -V 2>/dev/null | grep -q "$NQPTP_TAG"; then
        echo "AirPlay $SHAIRPORT_TAG is already built"
        return 0
    fi
    local deps=(build-essential git autoconf automake libtool pkg-config xxd libpopt-dev libconfig-dev
                libssl-dev libsoxr-dev libavahi-client-dev libplist-dev libplist-utils libsodium-dev uuid-dev
                libgcrypt20-dev libavutil-dev libavcodec-dev libavformat-dev libswresample-dev
                libpipewire-0.3-dev libpulse-dev libglib2.0-dev)
    local added=() p
    for p in "${deps[@]}"; do dpkg -s "$p" >/dev/null 2>&1 || added+=("$p"); done
    apt-get install -y -q --no-install-recommends "${deps[@]}" || return 1
    local b rc
    b=$(mktemp -d)
    echo "Building AirPlay (nqptp $NQPTP_TAG + shairport-sync $SHAIRPORT_TAG); this takes a few minutes, up to 15 on small boxes…"
    ( set -e; cd "$b"
      git clone -q --depth 1 --branch "$NQPTP_TAG" https://github.com/mikebrady/nqptp
      cd nqptp && autoreconf -fi && ./configure && make -j"$(nproc)" && install -m 755 nqptp /usr/local/bin/nqptp
      cd "$b"
      git clone -q --depth 1 --branch "$SHAIRPORT_TAG" https://github.com/mikebrady/shairport-sync
      cd shairport-sync && autoreconf -fi
      ./configure --sysconfdir=/etc --with-pipewire --with-pulseaudio --with-avahi --with-ssl=openssl \
                  --with-soxr --with-airplay-2 --with-metadata --without-configfiles
      make -j"$(nproc)" && install -m 755 shairport-sync /usr/local/bin/shairport-sync
    ) > /var/log/canopy-airplay-build.log 2>&1
    rc=$?
    rm -rf "$b"
    if [ $rc -eq 0 ]; then       # keep the libraries the two programs use, even after the -dev packages go
        ldd /usr/local/bin/shairport-sync /usr/local/bin/nqptp 2>/dev/null | awk '/=> \//{print $3}' |
            xargs -r dpkg -S 2>/dev/null | cut -d: -f1 | sort -u | xargs -r apt-mark manual >/dev/null 2>&1 || true
    fi
    local purge=()
    for p in "${added[@]}"; do case $p in *-dev|build-essential|autoconf|automake|libtool|xxd) purge+=("$p") ;; esac; done
    [ ${#purge[@]} -gt 0 ] && apt-get purge -y -q "${purge[@]}" >/dev/null 2>&1
    return $rc
}

canopy_setup_nqptp() {
    cat > /etc/systemd/system/nqptp.service <<'NQEOF'
[Unit]
Description=NQPTP - AirPlay 2 timing (Canopy Audio)
Wants=network-online.target
After=network.target network-online.target

[Service]
ExecStart=/usr/local/bin/nqptp
DynamicUser=yes
LimitRTPRIO=6
AmbientCapabilities=CAP_NET_BIND_SERVICE
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
NQEOF
    systemctl daemon-reload
    systemctl enable nqptp >/dev/null 2>&1
    systemctl restart nqptp
}

canopy_airplay_firewall() {    # only when ufw is on; only from the box's own local networks
    command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active" || return 0
    local net
    for net in $(ip -o -f inet addr show scope global | canopy_lan_nets); do
        ufw allow from "$net" to any port 7000 proto tcp comment 'Canopy AirPlay' >/dev/null
        ufw allow from "$net" to any port 319:320 proto udp comment 'Canopy AirPlay timing' >/dev/null
        ufw allow from "$net" to any port 6101:6110 proto udp comment 'Canopy AirPlay audio' >/dev/null
        ufw allow from "$net" to any port 32768:60999 proto tcp comment 'Canopy AirPlay 2 streams' >/dev/null
        ufw allow from "$net" to any port 32768:60999 proto udp comment 'Canopy AirPlay 2 streams' >/dev/null
    done
    echo "ufw is on: allowed AirPlay from this box's local network(s) only"
}

if [ -z "${CANOPY_SOURCE_ONLY:-}" ]; then
    chmod 755 /opt/streamer/hooks/cast-hook
    log "AirPlay 2 receiver"
    if systemctl is-active --quiet shairport-sync 2>/dev/null; then
        warn "A separate shairport-sync service is already running on this computer; Canopy's AirPlay will clash with it on port 7000. Stop it with: sudo systemctl disable --now shairport-sync"
    fi
    if canopy_build_airplay; then
        canopy_setup_nqptp && canopy_airplay_firewall && echo "AirPlay ready (turn it on from the web page: Sources -> Casting)"
    else
        warn "AirPlay unavailable: the build failed (details in /var/log/canopy-airplay-build.log). Everything else works as before; re-run the installer to try again."
    fi
    canopy_cast_preset "${CAST:-no}" "${AIRPLAY_PASSWORD:-}" || true
fi

# ----------------------------------------------------------------------------- Bluetooth (Canopy 3.0 casting)
# A2DP audio sink only (no phone calls). Phones connect only while a window opened from the web page is
# running; the engine's agent enforces that. Skipped when the computer has no Bluetooth adapter.
type warn >/dev/null 2>&1 || warn() { printf "!!  %s\n" "$*" >&2; }

canopy_bt_wanted() {      # canopy_bt_wanted HARDEN BT HAS_ADAPTER -> 0 = set up Bluetooth casting
    # Canopy takes over the adapter (power, pairing agent), so only on a dedicated music box, or when asked (BT=yes)
    [ "$2" = yes ] && return 0
    [ "$1" = yes ] && [ "$3" = yes ]
}

canopy_bt_main_conf() {    # set our keys in /etc/bluetooth/main.conf, keep everything else
    python3 - "$1" <<'PY'
import os, re, sys
p = sys.argv[1]
want = {"General": {"Class": "0x240414", "DiscoverableTimeout": "0", "PairableTimeout": "0",
                    "JustWorksRepairing": "never"},
        "Policy": {"AutoEnable": "true"}}
try:
    lines = open(p).read().splitlines()
except FileNotFoundError:
    lines = []
out, sect, done = [], None, set()
def flush(s):
    for k, v in want.get(s, {}).items():
        if (s, k) not in done:
            out.append(f"{k} = {v}")
            done.add((s, k))
for line in lines:
    m = re.match(r"^\s*\[(\w+)\]\s*$", line)
    if m:
        if sect:
            flush(sect)
        sect = m.group(1)
        out.append(line)
        continue
    m = re.match(r"^\s*(\w+)\s*=", line)
    if m and sect in want and m.group(1) in want[sect]:
        k = m.group(1)
        if (sect, k) not in done:
            out.append(f"{k} = {want[sect][k]}")
            done.add((sect, k))
        continue
    out.append(line)
if sect:
    flush(sect)
for s in want:
    if not any(d[0] == s for d in done):
        out += ["", f"[{s}]"]
        flush(s)
os.makedirs(os.path.dirname(p) or ".", exist_ok=True)
open(p, "w").write("\n".join(out).strip("\n") + "\n")
PY
}

canopy_bt_wireplumber() {  # canopy_bt_wireplumber HOME VERSION: Bluetooth for a user with no seat, sink only
    local home=$1 ver=$2
    if [ "${ver%%.*}" -gt 0 ] || [ "$(echo "$ver" | cut -d. -f2)" -ge 5 ]; then
        mkdir -p "$home/.config/wireplumber/wireplumber.conf.d"
        cat > "$home/.config/wireplumber/wireplumber.conf.d/51-canopy-bt.conf" <<'WP5'
# Canopy Audio: Bluetooth audio for the headless "streamer" user, music in only (no headset/calls)
wireplumber.profiles = {
  main = {
    monitor.bluez.seat-monitoring = disabled
  }
}
monitor.bluez.properties = {
  bluez5.roles = [ a2dp_sink ]
  bluez5.hfphsp-backend = "none"
}
WP5
    else
        mkdir -p "$home/.config/wireplumber/bluetooth.lua.d"
        cat > "$home/.config/wireplumber/bluetooth.lua.d/51-canopy-bt.lua" <<'WP4'
-- Canopy Audio: Bluetooth audio for the headless "streamer" user, music in only (no headset/calls)
bluez_monitor.enabled = true
bluez_monitor.properties["with-logind"] = false
bluez_monitor.properties["bluez5.roles"] = "[ a2dp_sink ]"
bluez_monitor.properties["bluez5.hfphsp-backend"] = "none"
WP4
    fi
}

if [ -z "${CANOPY_SOURCE_ONLY:-}" ]; then
    have_bt=no; ls /sys/class/bluetooth/hci* >/dev/null 2>&1 && have_bt=yes
    if canopy_bt_wanted "${HARDEN:-no}" "${BT:-}" "$have_bt"; then
        log "Bluetooth receiver"
        pkgs=(bluez)
        apt-cache show libspa-0.2-bluetooth >/dev/null 2>&1 && pkgs+=(libspa-0.2-bluetooth)
        if apt-get install -y -q --no-install-recommends "${pkgs[@]}"; then
            usermod -aG bluetooth "$SVC_USER"
            canopy_bt_main_conf /etc/bluetooth/main.conf
            wp_ver=$(wireplumber --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1)
            canopy_bt_wireplumber "$DATA_DIR" "${wp_ver:-0.4.0}"
            chown -R "$SVC_USER:$SVC_USER" "$DATA_DIR/.config"
            systemctl enable bluetooth >/dev/null 2>&1
            systemctl restart bluetooth
            # the service user's session must restart to pick up the new group (PipeWire talks to BlueZ)
            systemctl restart "user@${SVC_UID}.service" || true
            for _ in $(seq 20); do [ -S "/run/user/${SVC_UID}/bus" ] && break; sleep 1; done
            echo "Bluetooth ready (turn casting on from the web page: Sources -> Casting)"
        else
            warn "Bluetooth packages didn't install; Bluetooth casting is unavailable"
        fi
    elif [ "$have_bt" = yes ]; then
        echo "Not a dedicated music box: leaving Bluetooth alone (AirPlay still works; re-run with BT=yes to use it)"
    else
        echo "No Bluetooth adapter found: skipping Bluetooth casting (AirPlay still works)"
    fi
fi

base64 -d > /opt/streamer/static/favicon.png <<'STREAMER_B64_FAVICON_PNG'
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
STREAMER_B64_FAVICON_PNG

base64 -d > /opt/streamer/static/logo.png <<'STREAMER_B64_LOGO_PNG'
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
STREAMER_B64_LOGO_PNG


# ----------------------------------------------------------------------------- files from the install USB
# The installer looks next to itself (e.g. the USB stick) for:
#   - a logo PNG  (logo.png, or any *Logo*.png / *logo*.png)   -> web UI header, login page, browser icon
#   - a "Music Offline" folder of audio files                  -> /srv/music/offline (always-shuffled fallback)
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
log "Looking for logo and offline music next to the installer ($SRC_DIR)"

LOGO_SRC="${LOGO:-}"
if [ -z "$LOGO_SRC" ]; then
    for f in "$SRC_DIR/logo.png" "$SRC_DIR"/*[Ll]ogo*.png; do
        [ -f "$f" ] && { LOGO_SRC="$f"; break; }
    done
fi
if [ -n "$LOGO_SRC" ] && [ -f "$LOGO_SRC" ]; then
    "$APP_DIR/venv/bin/python" - "$LOGO_SRC" "$APP_DIR/static" <<'PY' && echo "logo: using $LOGO_SRC"
import sys
from PIL import Image
src, out = sys.argv[1], sys.argv[2]
im = Image.open(src).convert("RGBA")
bbox = im.getbbox() or (0, 0, im.width, im.height)
im = im.crop(bbox)
s = max(im.size)
sq = Image.new("RGBA", (s, s), (0, 0, 0, 0))
sq.paste(im, ((s - im.width) // 2, (s - im.height) // 2))
sq.resize((320, 320), Image.LANCZOS).save(f"{out}/logo.png", optimize=True)
sq.resize((64, 64), Image.LANCZOS).save(f"{out}/favicon.png", optimize=True)
PY
else
    echo "logo: none found next to installer — using the built-in logo"
fi

MUSIC_SRC="${MUSIC_SRC:-$SRC_DIR/Music Offline}"
OFFLINE_DIR="$MUSIC_DIR/offline"
ADS_DIR="$MUSIC_DIR/ads"                  # store ads (web UI uploads); same owner/mode as offline/ via the chown below
mkdir -p "$OFFLINE_DIR" "$ADS_DIR"
if [ -d "$MUSIC_SRC" ]; then
    NEED_KB=$(du -sk "$MUSIC_SRC" | cut -f1)
    FREE_KB=$(df -Pk "$MUSIC_DIR" | awk 'NR==2{print $4}')
    if [ "$NEED_KB" -gt $((FREE_KB - 1048576)) ]; then
        warn "not enough disk space for offline music (${NEED_KB} KB needed, ${FREE_KB} KB free, keeping 1 GB spare) — skipped"
    else
        log "Copying offline music: $MUSIC_SRC -> $OFFLINE_DIR"
        # mirror: only audio files, songs removed from the USB are removed here; nothing outside offline/ is touched
        # Uploaded/ holds songs added from the web UI: protected from --delete so re-installs keep them
        rsync -rt --delete --prune-empty-dirs --info=stats1 \
            --filter='P /Uploaded/***' \
            --include='*/' \
            --include='*.[mM][pP]3' --include='*.[fF][lL][aA][cC]' --include='*.[mM]4[aA]' \
            --include='*.[oO][gG][gG]' --include='*.[oO][pP][uU][sS]' --include='*.[wW][aA][vV]' \
            --exclude='*' "$MUSIC_SRC/" "$OFFLINE_DIR/"
        # FAT sticks mounted without iocharset=utf8 can hand over non-UTF-8 names; repair them
        "$APP_DIR/venv/bin/python" - "$OFFLINE_DIR" <<'PY'
import os, sys
# Rename files/folders whose names aren't valid UTF-8 (FAT stick mounted without iocharset=utf8).
root = os.fsencode(sys.argv[1]); fixed = []
for dirpath, dirs, files in os.walk(root, topdown=False):
    for name in files + dirs:
        try:
            name.decode("utf-8"); continue
        except UnicodeDecodeError:
            pass
        new = name.decode("cp1252", errors="replace").encode("utf-8")
        dst = os.path.join(dirpath, new)
        if not os.path.exists(dst):
            os.rename(os.path.join(dirpath, name), dst)
            fixed.append(new.decode())
for n in fixed:
    print("  renamed (bad characters):", n)
print(f"file names fixed: {len(fixed)}")
PY
        echo "offline music: $(find "$OFFLINE_DIR" -type f | wc -l) tracks, $(du -sh "$OFFLINE_DIR" | cut -f1)"
    fi
else
    warn "no 'Music Offline' folder next to the installer — offline fallback stays as-is ($(find "$OFFLINE_DIR" -type f | wc -l) tracks)"
fi
chown -R "$SVC_USER:$SVC_USER" "$MUSIC_DIR"

# keep a copy of this installer: the web page's updater saves it as installer-previous.sh before an update
install -d -m 0755 -o root -g root /var/lib/canopy-update
SELF="$SRC_DIR/$(basename "${BASH_SOURCE[0]}")"
if [ -f "$SELF" ] && [ "$(readlink -f "$SELF")" != /var/lib/canopy-update/installer-current.sh ]; then
    install -m 0644 -o root -g root "$SELF" /var/lib/canopy-update/installer-current.sh
fi

chown -R root:root "$APP_DIR"
find "$APP_DIR" -path "$APP_DIR/venv" -prune -o -type f -exec chmod 0644 {} +
chmod 755 "$APP_DIR/hooks/cast-hook"                 # shairport-sync runs it when a phone starts/stops casting
chown -R "$SVC_USER:$SVC_USER" "$APP_DIR/venv"     # lets the service self-update yt-dlp

# admin password helper
cat > /usr/local/sbin/streamer-passwd <<'EOF'
#!/bin/bash
# Reset a forgotten password, or create a login, for the Canopy Audio web control page.
#   sudo streamer-passwd          -> shows the logins and asks which one
#   sudo streamer-passwd NAME     -> sets NAME's password (creates NAME if it doesn't exist)
set -e
[ "$(id -u)" -eq 0 ] || { echo "run with sudo:  sudo streamer-passwd"; exit 1; }
PY=/opt/streamer/venv/bin/python; CLI=/opt/streamer/users_cli.py
echo
echo "  Canopy Audio — web control page logins"
echo "  (these are only for the music box's web page; not Spotify/Pandora, not Linux logins)"
echo
EXIST=$($PY $CLI list || true)
if [ -n "$EXIST" ]; then echo "  Current logins:"; echo "$EXIST" | sed 's/^/    /'; echo; fi
NAME="${1:-}"
if [ -z "$NAME" ]; then
    DEF=$(echo "$EXIST" | awk '$2=="admin"{print $1; exit}'); DEF=${DEF:-admin}
    read -rp "  Which username? [$DEF]: " NAME </dev/tty; NAME=${NAME:-$DEF}
fi
NAME=$(echo "$NAME" | tr '[:upper:]' '[:lower:]')
FLAG=""
if ! echo "$EXIST" | awk '{print $1}' | grep -qx "$NAME"; then
    echo "  '$NAME' doesn't exist yet — it will be created."
    DEFA=Y; echo "$EXIST" | grep -q ' admin$' && DEFA=N
    read -rp "  Make '$NAME' an admin (full control)? [$( [ $DEFA = Y ] && echo Y/n || echo y/N )]: " A </dev/tty
    A=${A:-$DEFA}; case "$A" in [Yy]*) FLAG=--admin ;; esac
fi
while true; do
    read -rsp "  New password for '$NAME' (8+ characters, hidden): " P1 </dev/tty; echo
    read -rsp "  Type it again: " P2 </dev/tty; echo
    [ ${#P1} -ge 8 ] || { echo "  too short"; continue; }
    [ "$P1" = "$P2" ] || { echo "  doesn't match — try again"; continue; }
    break
done
P="$P1" $PY $CLI set "$NAME" $FLAG
chown streamer:streamer /var/lib/streamer/ui.json
echo "  Done. '$NAME' can log in now (anyone already logged in as '$NAME' is signed out)."
EOF
chmod 0750 /usr/local/sbin/streamer-passwd

# ----------------------------------------------------------------------------- systemd units
log "Installing systemd services"
cat > /etc/systemd/system/streamer-engine.service <<'EOF'
[Unit]
Description=Canopy Audio - playback engine
Wants=network-online.target user@__UID__.service
After=network-online.target user@__UID__.service
StartLimitIntervalSec=0

[Service]
Type=notify
NotifyAccess=main
User=streamer
Group=streamer
Environment=XDG_RUNTIME_DIR=/run/user/__UID__
Environment=PULSE_SERVER=unix:/run/user/__UID__/pulse/native
Environment=STREAMER_DATA=/var/lib/streamer
Environment=PYTHONUNBUFFERED=1
Environment=PATH=/opt/streamer/venv/bin:/usr/local/bin:/usr/bin:/bin
RuntimeDirectory=streamer
ExecStartPre=/bin/sh -c 'for i in $$(seq 60); do [ -S /run/user/__UID__/pulse/native ] && exit 0; sleep 1; done; echo "pipewire-pulse socket missing, starting anyway"'
ExecStart=/opt/streamer/venv/bin/python /opt/streamer/engine.py
Restart=always
RestartSec=5
TimeoutStartSec=120
WatchdogSec=300

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/streamer-ui.service <<'EOF'
[Unit]
Description=Canopy Audio - web UI
After=network-online.target streamer-engine.service
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
User=streamer
Group=streamer
Environment=STREAMER_DATA=/var/lib/streamer
Environment=STREAMER_UI_PORT=__PORT__
Environment=STREAMER_MDNS_NAME=__MDNS__
Environment=PYTHONUNBUFFERED=1
AmbientCapabilities=CAP_NET_BIND_SERVICE
ExecStart=/opt/streamer/venv/bin/python /opt/streamer/ui.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/streamer-ytdlp-update.service <<'EOF'
[Unit]
Description=Update yt-dlp + pydora for the streamer
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=streamer
ExecStart=/opt/streamer/venv/bin/pip install -q --upgrade "yt-dlp[default]" pydora
EOF

cat > /etc/systemd/system/streamer-ytdlp-update.timer <<'EOF'
[Unit]
Description=Weekly yt-dlp + pydora update

[Timer]
OnCalendar=Mon 03:30
RandomizedDelaySec=20min
Persistent=true

[Install]
WantedBy=timers.target
EOF

cat > /etc/systemd/system/streamer-golibrespot-update.service <<'EOF'
[Unit]
Description=Update go-librespot (Spotify player) for the streamer
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/streamer-update-golibrespot
EOF

cat > /etc/systemd/system/streamer-golibrespot-update.timer <<'EOF'
[Unit]
Description=Weekly go-librespot update

[Timer]
OnCalendar=Mon 03:45
RandomizedDelaySec=20min
Persistent=true

[Install]
WantedBy=timers.target
EOF

cat > /etc/systemd/system/streamer-nightly-reboot.service <<'EOF'
[Unit]
Description=Nightly reboot to keep the streamer fresh

[Service]
Type=oneshot
ExecStart=/bin/systemctl reboot
EOF

cat > /etc/systemd/system/streamer-nightly-reboot.timer <<'EOF'
[Unit]
Description=Nightly streamer reboot at 04:00

[Timer]
OnCalendar=*-*-* 04:00:00

[Install]
WantedBy=timers.target
EOF

sed -i "s/__UID__/${SVC_UID}/g" /etc/systemd/system/streamer-engine.service
sed -i "s/__PORT__/${UI_PORT}/g" /etc/systemd/system/streamer-ui.service
sed -i "s/__MDNS__/${MDNS_NAME}/g" /etc/systemd/system/streamer-ui.service

# ----------------------------------------------------------------------------- easy address (mDNS)
log "Setting up the network name (mDNS): ${MDNS_NAME}.local"
# files from before the rename to Canopy Audio
rm -f /etc/issue.d/building-audio.issue /etc/avahi/services/building-audio.service /etc/update-motd.d/60-building-audio
# the friendly name lives in a file the web page (System -> Theme) can change; this service re-reads it
echo "$MDNS_NAME" > "$DATA_DIR/mdns-name"
chown "$SVC_USER:$SVC_USER" "$DATA_DIR/mdns-name"; chmod 0644 "$DATA_DIR/mdns-name"

cat > /usr/local/sbin/streamer-mdns-alias <<'EOF'
#!/bin/bash
# Announces NAME.local -> this box's current IPv4 on the LAN (mDNS). Re-reads NAME from the file every 10 s
# (the web page's System -> Theme tab writes it) and re-announces when the name or the DHCP address changes.
# avahi-daemon already announces <hostname>.local by itself.
FILE=/var/lib/streamer/mdns-name
FALLBACK="${1:-music}"
PORT="${2:-80}"
STATE=/run/streamer-mdns/state.json
HOST=$(hostname -s | tr '[:upper:]' '[:lower:]')
pid=""; cur_ip=""; cur_name=""; backoff=0
state() { printf '{"name":"%s","ip":"%s","ok":%s,"msg":"%s","t":%s}\n' "$1" "$2" "$3" "$4" "$(date +%s)" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"; }
banner() {
    local sfx=""; [ "$PORT" = 80 ] || sfx=":$PORT"
    { echo "Canopy Audio web page:  http://\\4${sfx}/"
      [ -n "$1" ] && echo "                     or:  http://$1.local${sfx}/"
      echo "                     or:  http://${HOST}.local${sfx}/"; echo; } > /etc/issue.d/canopy-audio.issue 2>/dev/null || true
}
stop() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; }; pid=""; }
trap 'stop; exit 0' TERM INT
while true; do
    name=$(head -1 "$FILE" 2>/dev/null | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]'); name=${name:-$FALLBACK}
    [[ "$name" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]] || name=none
    ip=$(ip -4 route get 192.0.2.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
    alive=0; [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=1
    if [ "$name" != "$cur_name" ] || [ "$ip" != "$cur_ip" ]; then
        stop; backoff=0; cur_name="$name"; cur_ip="$ip"
        if [ "$name" = none ] || [ "$name" = "$HOST" ]; then
            echo "no extra name (${HOST}.local is announced by avahi-daemon)"; state "$name" "$ip" true "using ${HOST}.local only"; banner ""
        elif [ -n "$ip" ]; then
            echo "announcing ${name}.local -> $ip"; avahi-publish -a -R "${name}.local" "$ip" & pid=$!
            state "$name" "$ip" true "announcing"; banner "$name"
        else
            state "$name" "" false "no network address yet"
        fi
    elif [ -n "$pid" ] && [ "$alive" = 0 ]; then
        pid=""
        msg="another device on this network is already called ${name}.local — pick a different name"
        echo "avahi-publish stopped: $msg"; state "$name" "$ip" false "$msg"
        backoff=12                                         # retry in ~2 min (12 x 10 s)
    elif [ -z "$pid" ] && [ "$backoff" -gt 0 ]; then
        backoff=$((backoff-1))
        if [ "$backoff" = 0 ] && [ -n "$ip" ] && [ "$name" != none ] && [ "$name" != "$HOST" ]; then
            avahi-publish -a -R "${name}.local" "$ip" & pid=$!; state "$name" "$ip" true "announcing"
        fi
    fi
    sleep 10
done
EOF
chmod 0755 /usr/local/sbin/streamer-mdns-alias

cat > /etc/systemd/system/streamer-mdns.service <<EOF
[Unit]
Description=Canopy Audio - announce the friendly .local name on the LAN
After=avahi-daemon.service network-online.target
Wants=avahi-daemon.service network-online.target

[Service]
ExecStart=/usr/local/sbin/streamer-mdns-alias ${MDNS_NAME} ${UI_PORT}
Restart=always
RuntimeDirectory=streamer-mdns
RuntimeDirectoryMode=0755
ReadWritePaths=/etc/issue.d
RestartSec=10
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

# a web page port change nobody pressed Keep on before a reboot is undone at boot (its timer died with the reboot)
cat > /etc/systemd/system/canopy-port-boot.service <<'EOF'
[Unit]
Description=Canopy Audio - undo a web page port change that wasn't kept
Before=streamer-ui.service streamer-mdns.service
ConditionPathExists=/var/lib/canopy-port/pending.json

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/canopy-port _boot

[Install]
WantedBy=multi-user.target
EOF

# ----------------------------------------------------------------------------- network settings helper
log "Installing the network settings helper"
cat > /usr/local/sbin/canopy-net <<'CANOPY_NET_EOF'
#!/usr/bin/python3
"""canopy-net — the only way the Canopy Audio web page changes network settings.

Runs as root through a single sudoers rule. It accepts a fixed set of actions with JSON on stdin,
checks every value, and does the work with NetworkManager's nmcli. Prints JSON.

  status                       interfaces, addresses, gateway, DNS, Wi-Fi, pending change
  scan                         nearby Wi-Fi networks
  wifi_connect {ssid,password,hidden}
  wifi_forget  {uuid}
  ipv4_set     {uuid,method,address,prefix,gateway,dns:[...]}   applied 2 s later, undone after 180 s unless confirmed
  confirm                      keep the pending IP change
  revert                       undo the pending IP change now
  _apply / _revert             internal (run by systemd timers)
"""
import ipaddress
import json
import os
import shutil
import subprocess
import sys
import time

RUN = "/run/canopy-net"
PENDING = os.path.join(RUN, "pending.json")
CONFIRM_SECONDS = 180
NMCLI = shutil.which("nmcli") or "/usr/bin/nmcli"


def out(obj, code=0):
    print(json.dumps(obj))
    sys.exit(code)


def fail(msg):
    out({"ok": False, "error": msg}, 0)


def run(args, timeout=30, check=False):
    r = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError((r.stderr or r.stdout).strip() or f"{args[0]} failed")
    return r


def nm_running():
    if not os.path.exists(NMCLI):
        return False
    r = run([NMCLI, "-t", "-f", "RUNNING", "general"], timeout=10)
    return r.returncode == 0 and r.stdout.strip() == "running"


def split_terse(line):
    """nmcli -t output: fields split by ':'; a literal ':' or '\\' inside a value is backslash-escaped."""
    fields, cur, esc = [], [], False
    for ch in line:
        if esc:
            cur.append(ch)
            esc = False
        elif ch == "\\":
            esc = True
        elif ch == ":":
            fields.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
    fields.append("".join(cur))
    return fields


def kv_terse(text):
    d = {}
    for line in text.splitlines():
        if ":" in line:
            k, v = line.split(":", 1)
            d.setdefault(k, v.replace("\\:", ":"))
    return d


def con_ipv4(uuid):
    r = run([NMCLI, "-t", "-f", "ipv4.method,ipv4.addresses,ipv4.gateway,ipv4.dns,ipv4.ignore-auto-dns",
             "connection", "show", uuid], timeout=10)
    d = kv_terse(r.stdout)
    split = lambda v: [x for x in v.replace(";", ",").replace(" ", ",").split(",") if x and x != "--"]
    return {"method": d.get("ipv4.method", ""), "addresses": split(d.get("ipv4.addresses", "")),
            "gateway": "" if d.get("ipv4.gateway", "--") == "--" else d.get("ipv4.gateway", ""),
            "dns": split(d.get("ipv4.dns", "")), "ignore_auto_dns": d.get("ipv4.ignore-auto-dns", "no")}


def pending():
    try:
        with open(PENDING) as f:
            p = json.load(f)
        p["remaining"] = max(0, int(p["deadline"] - time.time()))
        return p
    except (OSError, ValueError, KeyError):
        return None


# ------------------------------------------------------------------ status
def status_ip_only():
    """Fallback when NetworkManager isn't running: read-only view from `ip`."""
    devs = []
    try:
        addrs = json.loads(run(["ip", "-j", "-4", "addr"], timeout=5).stdout or "[]")
        routes = json.loads(run(["ip", "-j", "-4", "route", "show", "default"], timeout=5).stdout or "[]")
    except Exception:
        addrs, routes = [], []
    gw = {r.get("dev"): r.get("gateway", "") for r in routes}
    dns = []
    try:
        for line in open("/etc/resolv.conf"):
            if line.startswith("nameserver") and not line.split()[1].startswith("127."):
                dns.append(line.split()[1])
    except (OSError, IndexError):
        pass
    for a in addrs:
        name = a.get("ifname", "")
        if name == "lo":
            continue
        typ = "wifi" if os.path.isdir(f"/sys/class/net/{name}/wireless") else "ethernet"
        ips = [f"{x['local']}/{x['prefixlen']}" for x in a.get("addr_info", []) if x.get("family") == "inet"]
        devs.append({"device": name, "type": typ, "state": "connected" if ips else "disconnected",
                     "connection": "", "uuid": "", "mac": a.get("address", ""), "ip4": ips,
                     "gateway": gw.get(name, ""), "dns": dns if name in gw else [], "method": "unknown",
                     "ssid": "", "signal": None})
    return devs


def status():
    hostname = os.uname().nodename
    if not nm_running():
        return {"ok": True, "nm": False, "hostname": hostname, "devices": status_ip_only(),
                "wifi_hw": any(os.path.isdir(f"/sys/class/net/{d}/wireless") for d in os.listdir("/sys/class/net")),
                "pending": None}
    devs = []
    r = run([NMCLI, "-t", "-f", "DEVICE,TYPE,STATE,CON-UUID,CONNECTION", "device"], timeout=10)
    default_dev = ""
    try:
        routes = json.loads(run(["ip", "-j", "-4", "route", "show", "default"], timeout=5).stdout or "[]")
        default_dev = routes[0].get("dev", "") if routes else ""
    except Exception:
        pass
    wifi_hw = False
    for line in r.stdout.splitlines():
        f = split_terse(line)
        if len(f) < 5:
            continue
        dev, typ, state, uuid, con = f[:5]
        if typ not in ("ethernet", "wifi"):
            continue
        wifi_hw = wifi_hw or typ == "wifi"
        d = kv_terse(run([NMCLI, "-t", "-f", "GENERAL.HWADDR,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS", "device", "show", dev],
                         timeout=10).stdout)
        ip4 = [v for k, v in d.items() if k.startswith("IP4.ADDRESS")]
        dns = [v for k, v in d.items() if k.startswith("IP4.DNS")]
        info = {"device": dev, "type": typ, "state": state.split(" ")[0], "connection": con if con != "--" else "",
                "uuid": uuid if uuid != "--" else "", "mac": d.get("GENERAL.HWADDR", ""), "ip4": ip4,
                "gateway": "" if d.get("IP4.GATEWAY", "--") in ("--", "") else d["IP4.GATEWAY"], "dns": dns,
                "method": "", "ssid": "", "signal": None, "default": dev == default_dev}
        if info["uuid"]:
            info["method"] = con_ipv4(info["uuid"])["method"]
        if typ == "wifi" and state.startswith("connected"):
            for wl in run([NMCLI, "-t", "-f", "IN-USE,SSID,SIGNAL", "device", "wifi", "list", "--rescan", "no",
                           "ifname", dev], timeout=10).stdout.splitlines():
                w = split_terse(wl)
                if len(w) >= 3 and w[0] == "*":
                    info["ssid"], info["signal"] = w[1], int(w[2] or 0)
        devs.append(info)
    devs.sort(key=lambda x: (not x.get("default"), x["type"] != "ethernet", x["device"]))
    return {"ok": True, "nm": True, "hostname": hostname, "devices": devs, "wifi_hw": wifi_hw,
            "pending": pending(), "saved_wifi": saved_wifi()}


def saved_wifi():
    out_ = []
    r = run([NMCLI, "-t", "-f", "NAME,UUID,TYPE,ACTIVE", "connection", "show"], timeout=10)
    for line in r.stdout.splitlines():
        f = split_terse(line)
        if len(f) >= 4 and f[2] in ("802-11-wireless", "wifi"):
            out_.append({"name": f[0], "uuid": f[1], "active": f[3] == "yes"})
    return out_


# ------------------------------------------------------------------ Wi-Fi
def wifi_dev():
    for line in run([NMCLI, "-t", "-f", "DEVICE,TYPE", "device"], timeout=10).stdout.splitlines():
        f = split_terse(line)
        if len(f) >= 2 and f[1] == "wifi":
            return f[0]
    return None


def scan():
    dev = wifi_dev()
    if not dev:
        fail("this computer has no Wi-Fi adapter")
    run([NMCLI, "radio", "wifi", "on"], timeout=10)
    r = run([NMCLI, "-t", "-f", "IN-USE,SSID,SIGNAL,SECURITY", "device", "wifi", "list", "--rescan", "yes",
             "ifname", dev], timeout=40)
    if r.returncode != 0:      # "scanning not allowed right after a scan" -> use the cached list
        r = run([NMCLI, "-t", "-f", "IN-USE,SSID,SIGNAL,SECURITY", "device", "wifi", "list", "--rescan", "no",
                 "ifname", dev], timeout=20)
    best = {}
    for line in r.stdout.splitlines():
        f = split_terse(line)
        if len(f) < 4 or not f[1]:
            continue
        inuse, ssid, sig, sec = f[0] == "*", f[1], int(f[2] or 0), f[3].strip()
        enterprise = "802.1X" in sec
        cur = best.get(ssid)
        if not cur or sig > cur["signal"] or inuse:
            best[ssid] = {"ssid": ssid, "signal": sig, "secure": bool(sec and sec != "--"),
                          "security": sec if sec != "--" else "open", "in_use": inuse or (cur or {}).get("in_use", False),
                          "enterprise": enterprise}
    known = {w["name"] for w in saved_wifi()}
    nets = sorted(best.values(), key=lambda n: (not n["in_use"], -n["signal"]))
    for n in nets:
        n["saved"] = n["ssid"] in known
    return {"ok": True, "device": dev, "networks": nets}


def wifi_connect(a):
    ssid = a.get("ssid", "")
    pw = a.get("password", "")
    if not ssid or len(ssid.encode()) > 32:
        fail("Wi-Fi name must be 1-32 characters")
    if pw and not (8 <= len(pw) <= 63 or (len(pw) == 64 and all(c in "0123456789abcdefABCDEF" for c in pw))):
        fail("Wi-Fi password must be 8-63 characters")
    dev = wifi_dev()
    if not dev:
        fail("this computer has no Wi-Fi adapter")
    run([NMCLI, "radio", "wifi", "on"], timeout=10)
    # an old saved profile with a wrong password would be reused, so replace it
    for w in saved_wifi():
        if w["name"] == ssid and pw:
            run([NMCLI, "connection", "delete", w["uuid"]], timeout=15)
    cmd = [NMCLI, "--wait", "45", "device", "wifi", "connect", ssid, "ifname", dev]
    if pw:
        cmd += ["password", pw]
    if a.get("hidden"):
        cmd += ["hidden", "yes"]
    r = run(cmd, timeout=60)
    if r.returncode != 0:
        msg = (r.stderr or r.stdout).strip().replace("Error: ", "")
        if "Secrets were required" in msg or "802-1X" in msg:
            msg = "wrong password (or this network needs a username — enterprise Wi-Fi isn't supported)"
        elif "No network with SSID" in msg:
            msg = "that network isn't in range — scan again"
        for w in saved_wifi():          # don't leave a broken profile behind
            if w["name"] == ssid and not w["active"]:
                run([NMCLI, "connection", "delete", w["uuid"]], timeout=15)
        fail(f"couldn't connect to {ssid}: {msg}")
    return {"ok": True, "msg": f"Connected to {ssid}"}


def wifi_forget(a):
    uuid = a.get("uuid", "")
    if uuid not in {w["uuid"] for w in saved_wifi()}:
        fail("no such saved Wi-Fi network")
    run([NMCLI, "connection", "delete", uuid], timeout=15, check=True)
    return {"ok": True}


# ------------------------------------------------------------------ IPv4 (with automatic undo)
def nm_args(cfg):
    if cfg["method"] == "auto":
        ign = cfg.get("ignore_auto_dns") or ("yes" if cfg.get("dns") else "no")
        return ["ipv4.method", "auto", "ipv4.addresses", "", "ipv4.gateway", "", "ipv4.dns", " ".join(cfg.get("dns", [])),
                "ipv4.ignore-auto-dns", ign]
    return ["ipv4.method", "manual", "ipv4.addresses", ",".join(cfg["addresses"]), "ipv4.gateway", cfg.get("gateway", ""),
            "ipv4.dns", " ".join(cfg.get("dns", [])), "ipv4.ignore-auto-dns", "yes"]


def timer(unit, delay, action):
    run(["systemctl", "stop", f"{unit}.timer", f"{unit}.service"], timeout=15)
    run(["systemctl", "reset-failed", f"{unit}.timer", f"{unit}.service"], timeout=15)
    run(["systemd-run", f"--unit={unit}", f"--on-active={delay}", "--timer-property=AccuracySec=1s",
         sys.argv[0], action], timeout=15, check=True)


def ipv4_set(a):
    if pending():
        fail("an IP change is already waiting — keep it or undo it first")
    uuid = a.get("uuid", "")
    st = status()
    dev = next((d for d in st["devices"] if d["uuid"] == uuid), None)
    if not dev:
        fail("that network connection isn't active")
    method = a.get("method")
    dns = []
    for x in a.get("dns", []):
        x = (x or "").strip()
        if x:
            try:
                dns.append(str(ipaddress.IPv4Address(x)))
            except ValueError:
                fail(f"DNS server {x} isn't a valid IPv4 address")
    if method == "auto":
        new = {"method": "auto", "dns": dns}
    elif method == "manual":
        try:
            iface = ipaddress.IPv4Interface(f"{a.get('address', '').strip()}/{int(a.get('prefix', 24))}")
        except (ValueError, TypeError):
            fail("IP address or subnet mask isn't valid")
        if iface.ip in (iface.network.network_address, iface.network.broadcast_address) and iface.network.prefixlen < 31:
            fail(f"{iface.ip} is the network/broadcast address of {iface.network} — pick another")
        gw = (a.get("gateway") or "").strip()
        if gw:
            try:
                gwa = ipaddress.IPv4Address(gw)
            except ValueError:
                fail("gateway isn't a valid IPv4 address")
            if gwa not in iface.network:
                fail(f"gateway {gw} isn't inside {iface.network} — check the address and subnet mask")
        elif dev.get("default"):
            fail("this is the connection to the internet — it needs a gateway (usually your router's address)")
        if not dns and gw:
            dns = [gw]
        new = {"method": "manual", "addresses": [str(iface)], "gateway": gw, "dns": dns}
    else:
        fail("choose DHCP or static")
    prev = con_ipv4(uuid)
    os.makedirs(RUN, exist_ok=True)
    p = {"uuid": uuid, "device": dev["device"], "prev": prev, "new": new,
         "old_ip": (dev["ip4"][0].split("/")[0] if dev["ip4"] else ""),
         "new_ip": new["addresses"][0].split("/")[0] if method == "manual" else "",
         "deadline": time.time() + CONFIRM_SECONDS + 2}
    with open(PENDING, "w") as f:
        json.dump(p, f)
    timer("canopy-net-apply", "2s", "_apply")               # after this request has answered
    timer("canopy-net-rollback", f"{CONFIRM_SECONDS + 2}s", "_revert")
    return {"ok": True, "pending": pending()}


def apply_(which):
    p = pending()
    if not p:
        return {"ok": True}
    cfg = p["new"] if which == "new" else p["prev"]
    if which == "prev" and cfg.get("method") not in ("auto", "manual"):
        cfg = {"method": "auto", "dns": []}
    run([NMCLI, "connection", "modify", p["uuid"]] + nm_args(cfg), timeout=20, check=True)
    run([NMCLI, "--wait", "20", "connection", "up", p["uuid"]], timeout=40)
    return {"ok": True}


def finish(revert):
    p = pending()
    run(["systemctl", "stop", "canopy-net-rollback.timer"], timeout=15)
    if p and revert:
        apply_("prev")
    try:
        os.unlink(PENDING)
    except FileNotFoundError:
        pass
    return {"ok": True, "reverted": bool(p and revert)}


def main():
    if os.geteuid() != 0:
        fail("must run as root")
    action = sys.argv[1] if len(sys.argv) > 1 else "status"
    args = {}
    if not sys.stdin.isatty() and action not in ("_apply", "_revert"):
        try:
            args = json.loads(sys.stdin.read() or "{}")
        except ValueError:
            fail("bad input")
    try:
        if action == "status":
            out(status())
        if not nm_running():
            fail("network settings aren't managed by Canopy on this computer (NetworkManager isn't running)")
        handlers = {"scan": lambda: scan(), "wifi_connect": lambda: wifi_connect(args),
                    "wifi_forget": lambda: wifi_forget(args), "ipv4_set": lambda: ipv4_set(args),
                    "confirm": lambda: finish(False), "revert": lambda: finish(True),
                    "_apply": lambda: apply_("new"), "_revert": lambda: finish(True)}
        if action not in handlers:
            fail("unknown action")
        out(handlers[action]())
    except subprocess.TimeoutExpired:
        fail("timed out talking to NetworkManager")
    except RuntimeError as e:
        fail(str(e))


if __name__ == "__main__":
    main()
CANOPY_NET_EOF
chmod 0755 /usr/local/sbin/canopy-net; chown root:root /usr/local/sbin/canopy-net
cat > /usr/local/sbin/canopy-update <<'CANOPY_UPDATE_EOF'
#!/usr/bin/env python3
"""canopy-update — the only way the Canopy Audio web page installs an update.

Runs as root through one sudoers rule that allows exactly:
    canopy-update apply <version>     download, verify and start installing that GitHub release
    canopy-update status              report progress (JSON)
It never takes a URL or a file from its caller: it looks the version up on GitHub itself, checks the
checksum and the version inside the file, then runs the installer detached with systemd-run so the
update survives the web page restarting. Prints one JSON line.
"""
import fcntl
import hashlib
import json
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

sys.path.insert(0, "/opt/streamer")
import updates  # noqa: E402

SELF = "/usr/local/sbin/canopy-update"
MIN_FREE = 200 * 1024 * 1024
MAX_DOWNLOAD = 50 * 1024 * 1024
NO_MUSIC = "/var/lib/canopy-update/no-music-folder"      # never exists: the installer skips its music mirror
DEFAULT_REPO = "dijon-tech/canopyaudio"
ACTIVE = ("downloading", "verifying", "installing")
FILE_VERSION = re.compile(rb'^CANOPY_VERSION="([^"\n]*)"$', re.M)

E_VERSION = "that isn't a valid version"
E_RUNNING = "an update is already running"
E_TESTS_OFF = "beta releases are off on this box"
E_ROLLBACK = "a beta can only go back to the newest stable release"
E_MISSING = "this release is missing its installer"
E_CHECKSUM = "download didn't match its checksum"
E_DISK = "not enough disk space for the update"
E_NET = "couldn't reach GitHub — try again"
E_INTERRUPTED = "update was interrupted, try again"


class _UrlResponse:
    def __init__(self, status, headers, fp):
        self.status_code, self.headers, self._fp = status, headers, fp

    def json(self):
        return json.loads(self._fp.read().decode("utf-8"))

    def iter_content(self, chunk_size=65536):
        while True:
            chunk = self._fp.read(chunk_size)
            if not chunk:
                return
            yield chunk


class UrllibSession:
    """The small part of requests' API that updates.py and the downloads use, on the standard library only.
    The helper runs as root under the system python3, which doesn't have requests (that lives in the venv)."""

    def get(self, url, headers=None, timeout=15, stream=False, **kw):
        req = urllib.request.Request(url, headers=headers or {})
        try:
            r = urllib.request.urlopen(req, timeout=timeout)
            return _UrlResponse(r.status, r.headers, r)
        except urllib.error.HTTPError as e:
            return _UrlResponse(e.code, e.headers, e)


def _unit_active(prefix):
    try:
        r = subprocess.run(["systemctl", "list-units", "--plain", "--no-legend", "--state=active", prefix + "*"],
                           capture_output=True, text=True, timeout=15)
        return bool(r.stdout.strip())
    except (OSError, subprocess.SubprocessError):
        return False


@dataclass
class Env:
    work: Path = Path("/var/lib/canopy-update")
    status_file: Path = Path("/var/lib/canopy-update/status.json")      # root-owned dir: never one streamer can write
    lock: Path = Path("/run/canopy-update.lock")
    version_file: Path = Path("/opt/streamer/VERSION")
    repo_file: Path = Path("/opt/streamer/REPO")
    config_file: Path = Path("/var/lib/streamer/config.json")
    log: Path = Path("/var/log/canopy-update.log")
    session: object = field(default_factory=UrllibSession)
    run: Callable = subprocess.run
    free_bytes: Callable = field(default=lambda p: shutil.disk_usage(p).free)
    unit_active: Callable = _unit_active


class Fail(Exception):
    pass


# --------------------------------------------------------------------------- small helpers
def _read(path, default=""):
    try:
        return Path(path).read_text().strip()
    except OSError:
        return default


def installed_version(env):
    v = _read(env.version_file, "unknown")
    return v if updates.VERSION_RE.fullmatch(v) else "unknown"


def repo(env):
    r = _read(env.repo_file)
    return r if re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", r) else DEFAULT_REPO


def channel(env):
    try:
        c = json.loads(Path(env.config_file).read_text()).get("update_channel")
    except (OSError, ValueError, AttributeError):
        c = None
    return "beta" if c in updates.BETA_CHANNELS else "stable"


def read_status(env):
    try:
        fd = os.open(env.status_file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return {"state": "idle"}
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return {"state": "idle"}
        with os.fdopen(fd, "rb", closefd=False) as f:
            s = json.loads(f.read(65536).decode("utf-8", "replace"))
        return s if isinstance(s, dict) and s.get("state") else {"state": "idle"}
    except (OSError, ValueError):
        return {"state": "idle"}
    finally:
        os.close(fd)


def write_status(env, state, **kw):
    s = {"state": state, "ts": int(time.time()), **kw}
    p = Path(env.status_file)
    p.parent.mkdir(parents=True, exist_ok=True)
    tmp = str(p) + ".tmp"
    try:
        os.unlink(tmp)                    # a leftover (or planted symlink) is removed, never written through
    except FileNotFoundError:
        pass
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
    with os.fdopen(fd, "w") as f:
        os.fchmod(f.fileno(), 0o644)
        f.write(json.dumps(s))
    os.replace(tmp, p)
    return s


def log_line(env, msg):
    try:
        with open(env.log, "a") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")
    except OSError:
        pass


def log_tail(env, n=20):
    try:
        return Path(env.log).read_text(errors="replace").splitlines()[-n:]
    except OSError:
        return []


def lock_is_free(env):
    try:
        with open(env.lock, "a") as f:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
    except BlockingIOError:
        return False
    except OSError:
        return True


def _download(env, url, dest):
    s = env.session or UrllibSession()
    try:
        r = s.get(url, headers={"User-Agent": "CanopyAudio-updater"}, timeout=60, stream=True)
        if r.status_code != 200:
            raise Fail(E_NET)
        size = 0
        with open(dest, "wb") as f:
            for chunk in r.iter_content(65536):
                size += len(chunk)
                if size > MAX_DOWNLOAD:
                    raise Fail(E_MISSING)
                f.write(chunk)
    except Fail:
        raise
    except Exception as e:
        raise Fail(E_NET) from e


# --------------------------------------------------------------------------- actions
def apply(version, env):
    if not updates.VERSION_RE.fullmatch(version or ""):
        raise Fail(E_VERSION)
    installed = installed_version(env)
    last = read_status(env)
    retry = (version == installed and last.get("version") == version and
             (last.get("state") == "failed" or
              (last.get("state") == "installing" and not env.unit_active("canopy-update-"))))
    rollback = (not updates.is_newer(version, installed) and not retry and updates.is_prerelease(installed)
                and channel(env) == "stable" and not updates.is_prerelease(version))
    if not (updates.is_newer(version, installed) or retry or rollback):
        raise Fail(f"already on {installed} — nothing newer to install")
    lockf = open(env.lock, "a")
    try:
        try:
            fcntl.flock(lockf, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Fail(E_RUNNING)
        if read_status(env).get("state") == "installing" and env.unit_active("canopy-update-"):
            raise Fail(E_RUNNING)
        return _apply_locked(version, installed, env, rollback=rollback)
    finally:
        lockf.close()


def _apply_locked(version, installed, env, rollback=False):
    rp = repo(env)
    if rollback:                     # going back from a beta: only ever to the newest finished release
        try:
            rb = updates.pick_rollback(updates.fetch_releases(rp, installed, env.session), installed, "stable")
        except updates.UpdateCheckError as e:
            raise Fail(E_NET) from e
        if rb is None or rb.version != version:
            raise Fail(E_ROLLBACK)
    try:
        rel = updates.find_release(rp, installed, version, env.session)
    except updates.UpdateCheckError as e:
        raise Fail(E_MISSING if e.kind == "incomplete" else
                   f"couldn't find {version} on GitHub" if e.kind == "not_found" else E_NET)
    prefix = f"https://github.com/{rp}/releases/download/{rel.tag}/"
    if not (rel.installer_url.startswith(prefix) and rel.sha_url.startswith(prefix)):
        raise Fail(E_MISSING)
    if rel.prerelease and channel(env) != "beta":
        raise Fail(E_TESTS_OFF)
    work = Path(env.work)
    work.mkdir(parents=True, exist_ok=True)
    if env.free_bytes(str(work)) < MIN_FREE:
        raise Fail(E_DISK)

    log_line(env, f"== {'back to stable' if rollback else 'update'} {installed} -> {version} ({rp})")
    write_status(env, "downloading", version=version)
    try:
        for p in work.iterdir():
            if p.is_file() and not p.name.startswith("installer-"):
                p.unlink()
        inst, sha = work / updates.INSTALLER, work / updates.CHECKSUM
        _download(env, rel.installer_url, inst)
        _download(env, rel.sha_url, sha)

        write_status(env, "verifying", version=version)
        want = (sha.read_text(errors="replace").split() or [""])[0].lower()
        if hashlib.sha256(inst.read_bytes()).hexdigest() != want:
            raise Fail(E_CHECKSUM)
        m = FILE_VERSION.search(inst.read_bytes())
        got = m.group(1).decode(errors="replace") if m else "an unknown version"
        if got != version:
            raise Fail(f"the downloaded installer is for {got}, not {version}")
        if env.run(["bash", "-n", str(inst)], capture_output=True, timeout=60).returncode != 0:
            raise Fail(E_CHECKSUM)
        os.chmod(inst, 0o644)

        cur = work / "installer-current.sh"
        if cur.exists():
            shutil.copy2(cur, work / "installer-previous.sh")

        script = (f"bash {shlex.quote(str(inst))} && {SELF} _finish ok || {SELF} _finish fail")
        argv = ["systemd-run", f"--unit=canopy-update-{int(time.time())}", "--collect", "--quiet",
                f"--property=StandardOutput=append:{env.log}", f"--property=StandardError=append:{env.log}",
                "--setenv=ASSUME_YES=1", "--setenv=CANOPY_UPDATE=1", f"--setenv=MUSIC_SRC={NO_MUSIC}",
                f"--setenv=CANOPY_REPO={rp}",
                "/bin/bash", "-c", script]
        # "installing" goes first: an installer that dies at once runs "_finish fail" before systemd-run returns
        write_status(env, "installing", version=version)
        if env.run(argv, capture_output=True, timeout=60).returncode != 0:
            raise Fail("couldn't start the installer")
    except Fail as e:
        write_status(env, "failed", version=version, error=str(e), log_tail=log_tail(env))
        log_line(env, f"!! {e}")
        raise
    log_line(env, f"installer started for {version}")
    return {"ok": True, "status": "installing", "version": version}


def status(env):
    s = read_status(env)
    st = s.get("state")
    if (st == "installing" and not env.unit_active("canopy-update-")) or \
            (st in ("downloading", "verifying") and lock_is_free(env)):
        s = write_status(env, "failed", version=s.get("version", ""), error=E_INTERRUPTED, log_tail=log_tail(env))
    return {"ok": True, **s}


def finish(result, env):
    s = read_status(env)
    v = s.get("version", "")
    if result == "ok":
        log_line(env, f"== update to {v} finished")
        return write_status(env, "done", version=v)
    tail = log_tail(env)
    log_line(env, f"!! installer for {v} stopped with an error")
    return write_status(env, "failed", version=v, error="the installer stopped with an error", log_tail=tail)


def main(argv, env=None):
    env = env or Env()
    try:
        if argv[:1] == ["status"] and len(argv) == 1:
            out = status(env)
        elif argv[:1] == ["apply"] and len(argv) == 2:
            out = apply(argv[1], env)
        elif argv[:1] == ["_finish"] and len(argv) == 2 and argv[1] in ("ok", "fail") and not os.environ.get("SUDO_USER"):
            out = {"ok": True, **finish(argv[1], env)}
        else:
            raise Fail("usage: canopy-update apply <version> | status")
    except Fail as e:
        out = {"ok": False, "error": str(e)}
    print(json.dumps(out))
    return 0 if out.get("ok") else 1


if __name__ == "__main__":
    if os.geteuid() != 0:
        print(json.dumps({"ok": False, "error": "canopy-update must run as root"}))
        sys.exit(1)
    sys.exit(main(sys.argv[1:]))
CANOPY_UPDATE_EOF
chmod 0755 /usr/local/sbin/canopy-update; chown root:root /usr/local/sbin/canopy-update
install -d -m 0755 -o root -g root /var/lib/canopy-update
cat > /usr/local/sbin/canopy-port <<'CANOPY_PORT_EOF'
#!/usr/bin/env python3
"""canopy-port — the only way the Canopy Audio web page changes its own port (System -> Theme).

Runs as root through one sudoers rule that allows exactly:
    canopy-port check <port>    is that port usable? (free, or ours)
    canopy-port apply <port>    move the web page there; undone after 3 minutes unless kept
    canopy-port keep            keep the new port
    canopy-port status          current port and any change waiting for Keep
Internal (timers and boot only, not in sudoers): _revert, _boot.
Prints one JSON line: {"ok": true, ...} or {"ok": false, "error": "..."}.
"""
import fcntl
import json
import os
import re
import subprocess
import sys
import time
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

RESERVED = {3678: "Spotify (go-librespot)", 7000: "AirPlay", 8701: "the Canopy engine"}
AIRPLAY_STREAMS = range(32768, 61000)        # TCP range Canopy opens for AirPlay 2 streams
# Ports web browsers refuse to open (Chrome/Edge/Safari/Firefox "unsafe port" lists).
BROWSER_BLOCKED = frozenset([
    1, 7, 9, 11, 13, 15, 17, 19, 20, 21, 22, 23, 25, 37, 42, 43, 53, 69, 77, 79, 87, 95, 101, 102, 103, 104,
    109, 110, 111, 113, 115, 117, 119, 123, 135, 137, 139, 143, 161, 179, 389, 427, 465, 512, 513, 514, 515,
    526, 530, 531, 532, 540, 548, 554, 556, 563, 587, 601, 636, 989, 990, 993, 995, 1719, 1720, 1723, 2049,
    3659, 4045, 4190, 5060, 5061, 6000, 6566, 6665, 6666, 6667, 6668, 6669, 6679, 6697, 10080])


class Fail(Exception):
    pass


# --------------------------------------------------------------------------- validation
def parse_port(s):
    s = str(s).strip()
    if not re.fullmatch(r"[0-9]{1,5}", s) or not 1 <= int(s) <= 65535:
        raise Fail("Port must be a number from 1 to 65535.")
    p = int(s)
    if p in RESERVED:
        raise Fail(f"Port {p} is used by {RESERVED[p]}.")
    if p in AIRPLAY_STREAMS:
        raise Fail(f"Ports 32768-60999 are kept for AirPlay; pick another (such as 8090).")
    if p in BROWSER_BLOCKED:
        raise Fail(f"Web browsers refuse to open port {p}; pick another (such as 8090).")
    return p


def port_owner(port, run):
    """Name of the program listening on TCP <port> ('' if free)."""
    r = run(["ss", "-Hltnp", f"sport = :{port}"], capture_output=True, text=True, timeout=15)
    line = next((ln for ln in (r.stdout or "").splitlines() if ln.strip()), "")
    if not line:
        return ""
    m = re.search(r'users:\(\("([^"]+)"', line)
    return m.group(1) if m else "another program"


# --------------------------------------------------------------------------- rewrites
UI_RE = re.compile(r"^(Environment=STREAMER_UI_PORT=)[0-9]+$", re.M)
MDNS_RE = re.compile(r"^(ExecStart=/usr/local/sbin/streamer-mdns-alias \S+ )[0-9]+$", re.M)
AVAHI_RE = re.compile(r"(<port>)[0-9]+(</port>)")


def _sub(rx, text, repl, what):
    out, n = rx.subn(repl, text, count=1)
    if n != 1:
        raise Fail(f"Couldn't find the port in {what}; re-run the installer.")
    return out


def set_ui_port(text, port):
    return _sub(UI_RE, text, rf"\g<1>{int(port)}", "the web page service")


def set_mdns_port(text, port):
    return _sub(MDNS_RE, text, rf"\g<1>{int(port)}", "the .local name service")


def set_avahi_port(text, port):
    return _sub(AVAHI_RE, text, rf"\g<1>{int(port)}\g<2>", "the Bonjour service file")


def read_ui_port(text):
    m = UI_RE.search(text)
    if not m:
        raise Fail("Couldn't find the port in the web page service; re-run the installer.")
    return int(m.group(0).rsplit("=", 1)[1])


# --------------------------------------------------------------------------- actions

SELF = "/usr/local/sbin/canopy-port"
ROLLBACK_UNIT = "canopy-port-rollback"
ROLLBACK_GRACE = 5            # the timer fires a few seconds after the countdown the page shows


@dataclass
class Env:
    ui_unit: Path = Path("/etc/systemd/system/streamer-ui.service")
    mdns_unit: Path = Path("/etc/systemd/system/streamer-mdns.service")
    avahi: Path = Path("/etc/avahi/services/canopy-audio.service")
    pending: Path = Path("/var/lib/canopy-port/pending.json")      # root-owned dir; survives a reboot
    lock: Path = Path("/run/canopy-port.lock")
    lock_timeout: float = 60.0
    run: Callable = subprocess.run
    now: Callable = time.time
    confirm_seconds: int = 180


def _sh(env, *argv):
    return env.run(list(argv), capture_output=True, text=True, timeout=60)


def current_port(env):
    return read_ui_port(env.ui_unit.read_text())


@contextmanager
def _locked(env):
    """One change at a time: Keep, the undo timer and a second Apply never interleave."""
    env.lock.parent.mkdir(parents=True, exist_ok=True)
    with open(env.lock, "a") as f:
        deadline = time.monotonic() + env.lock_timeout
        while True:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise Fail("The box is busy with another port change; try again in a minute.")
                time.sleep(0.1)
        try:
            yield
        finally:
            fcntl.flock(f, fcntl.LOCK_UN)


def _pending(env):
    try:
        return json.loads(env.pending.read_text())
    except (OSError, ValueError):
        return None


def _atomic_write(path, text):
    tmp = path.with_name(path.name + ".canopy-tmp")
    tmp.write_text(text)
    try:
        os.chmod(tmp, path.stat().st_mode & 0o777)
    except OSError:
        pass
    os.replace(tmp, path)


def _ufw_active(env):
    try:
        return "Status: active" in (_sh(env, "ufw", "status").stdout or "")
    except (OSError, subprocess.SubprocessError):
        return False


def _write_port(port, env, booting=False):
    """Point the web page, the .local announcer and the Bonjour record at <port>, then reload them.

    booting: called from canopy-port-boot, which runs before streamer-ui/streamer-mdns start; they pick
    the new files up when they start, and waiting on them from here would hang the boot."""
    _commit_port(_prepare_port(port, env), env, booting)


def _prepare_port(port, env):
    """New text for all three files; raises Fail before anything is written if a pattern is missing."""
    return {f: fn(f.read_text(), port) for f, fn in
            ((env.ui_unit, set_ui_port), (env.mdns_unit, set_mdns_port), (env.avahi, set_avahi_port))}


def _commit_port(new, env, booting=False):
    for f, text in new.items():
        _atomic_write(f, text)
    _sh(env, "systemctl", "daemon-reload")
    if booting:
        _sh(env, "systemctl", "--no-block", "reload-or-restart", "avahi-daemon")
        return
    _sh(env, "systemctl", "restart", "streamer-mdns")      # also rewrites the console login banner
    _sh(env, "systemctl", "reload-or-restart", "avahi-daemon")


def _restart_ui_soon(env):
    """Restart the web page a moment from now, so the request that asked for it gets its answer first."""
    _sh(env, "systemd-run", f"--unit=canopy-port-ui-{int(env.now())}", "--collect", "--quiet",
        "--on-active=2s", "systemctl", "restart", "streamer-ui")


def check(port_s, env):
    p = parse_port(port_s)
    if p == current_port(env):
        return {"ok": True, "port": p, "current": True, "free": True, "owner": ""}
    owner = port_owner(p, env.run)
    return {"ok": True, "port": p, "current": False, "free": not owner, "owner": owner}


def apply(port_s, env):
    p = parse_port(port_s)
    with _locked(env):
        return _apply(p, env)


def _apply(p, env):
    if _pending(env):
        raise Fail("A port change is waiting for Keep. Press Keep or wait for it to undo itself first.")
    old = current_port(env)
    if p == old:
        raise Fail(f"Already on port {p}.")
    owner = port_owner(p, env.run)
    if owner:
        raise Fail(f"Port {p} is in use by {owner}.")
    env.pending.parent.mkdir(parents=True, exist_ok=True)
    _atomic_write(env.pending, json.dumps({"old_port": old, "new_port": p, "since": env.now()}))
    # arm the undo before anything changes; no safety timer, no change
    _sh(env, "systemctl", "reset-failed", f"{ROLLBACK_UNIT}.timer", f"{ROLLBACK_UNIT}.service")
    r = _sh(env, "systemd-run", f"--unit={ROLLBACK_UNIT}", "--collect", "--quiet",
            f"--on-active={env.confirm_seconds + ROLLBACK_GRACE}s", SELF, "_revert")
    if r.returncode != 0:
        env.pending.unlink(missing_ok=True)
        raise Fail("Couldn't start the safety timer that undoes the change, so nothing was changed. "
                   "Try again in a minute.")
    try:
        new = _prepare_port(p, env)
    except Exception:
        _sh(env, "systemctl", "stop", f"{ROLLBACK_UNIT}.timer")
        env.pending.unlink(missing_ok=True)
        raise
    # from here on a failure leaves pending.json + the timer in place, so the change is still undone
    _commit_port(new, env)
    if _ufw_active(env):
        _sh(env, "ufw", "allow", f"{p}/tcp", "comment", "Canopy Audio web page")
    _restart_ui_soon(env)
    return {"ok": True, "port": p, "old_port": old, "seconds": env.confirm_seconds}


def keep(env):
    with _locked(env):
        return _keep(env)


def _keep(env):
    pend = _pending(env)
    if pend:
        _sh(env, "systemctl", "stop", f"{ROLLBACK_UNIT}.timer")
        if _ufw_active(env):
            _sh(env, "ufw", "delete", "allow", f"{int(pend['old_port'])}/tcp")
        env.pending.unlink(missing_ok=True)
    return {"ok": True, "port": current_port(env)}


def revert(env, booting=False):
    with _locked(env):
        return _revert(env, booting)


def _revert(env, booting=False):
    pend = _pending(env)
    if not pend:
        return {"ok": True, "port": current_port(env), "reverted": False}
    old, new = int(pend["old_port"]), current_port(env)
    _write_port(old, env, booting=booting)
    if _ufw_active(env) and new != old:
        _sh(env, "ufw", "delete", "allow", f"{new}/tcp")
    env.pending.unlink(missing_ok=True)
    if not booting:
        _restart_ui_soon(env)
    return {"ok": True, "port": old, "reverted": True}


def status(env):
    pend = _pending(env)
    left = 0
    if pend:
        left = max(0, int(env.confirm_seconds - (env.now() - float(pend.get("since", 0)))))
    return {"ok": True, "port": current_port(env), "pending": bool(pend),
            "old_port": int(pend["old_port"]) if pend else None, "seconds_left": left}


def boot(env):
    """At boot: a change nobody kept before the reboot is undone (its timer didn't survive)."""
    with _locked(env):
        if not _pending(env):
            return {"ok": True, "reverted": False}
        return _revert(env, booting=True)


ACTIONS = {"check": (check, 1), "apply": (apply, 1), "keep": (keep, 0), "status": (status, 0),
           "_revert": (revert, 0), "_boot": (boot, 0)}


def main(argv, env=None):
    try:
        if not argv or argv[0] not in ACTIONS or len(argv) - 1 != ACTIONS[argv[0]][1]:
            raise Fail("usage: canopy-port check <port> | apply <port> | keep | status")
        fn, _ = ACTIONS[argv[0]]
        out = fn(*argv[1:], env or Env())
    except Fail as e:
        out = {"ok": False, "error": str(e)}
    except Exception as e:                                   # never leave the page without an answer
        out = {"ok": False, "error": f"port helper failed ({e.__class__.__name__}: {e})"[:300]}
    print(json.dumps(out))
    return 0


if __name__ == "__main__":
    if os.geteuid() != 0:
        print(json.dumps({"ok": False, "error": "canopy-port must run as root"}))
        sys.exit(1)
    sys.exit(main(sys.argv[1:]))
CANOPY_PORT_EOF
chmod 0755 /usr/local/sbin/canopy-port; chown root:root /usr/local/sbin/canopy-port
install -d -m 0755 -o root -g root /var/lib/canopy-port
cat > /usr/local/sbin/canopy-nm-takeover <<'CANOPY_TAKEOVER_EOF'
#!/bin/bash
# canopy-nm-takeover — hand this computer's network to NetworkManager so the Canopy Audio web page can manage it
# (DHCP/static, Wi-Fi). Run once by the installer. Converts the existing setup, keeps backups, never deletes them:
#   Debian / ifupdown : /etc/network/interfaces  -> /etc/network/interfaces.canopy-bak
#   Ubuntu / netplan  : adds /etc/netplan/99-canopy-networkmanager.yaml (delete it + `netplan apply` to undo)
# Interfaces it can't convert safely (e.g. wpa-conf files, bonds, bridges, VLANs) are left exactly as they are.
set -u
LOG=/var/log/canopy-nm-takeover.log
exec >>"$LOG" 2>&1
echo "=== $(date) canopy-nm-takeover"
NM_CONF=/etc/NetworkManager/conf.d

mkdir -p "$NM_CONF"
# Ubuntu ships a default that leaves wired devices unmanaged unless netplan hands them over; neutralise it
[ -f /usr/lib/NetworkManager/conf.d/10-globally-managed-devices.conf ] && : > "$NM_CONF/10-globally-managed-devices.conf"
systemctl enable NetworkManager >/dev/null 2>&1
systemctl start NetworkManager

# ---------------------------------------------------------------- Ubuntu: netplan
if ls /etc/netplan/*.yaml >/dev/null 2>&1 && command -v netplan >/dev/null; then
    if ! grep -rqsE '^\s*renderer:\s*NetworkManager' /etc/netplan/; then
        echo "netplan: switching renderer to NetworkManager"
        cat > /etc/netplan/99-canopy-networkmanager.yaml <<'EOF'
# Added by Canopy Audio so its web page can manage the network. Delete this file and run `netplan apply` to undo.
network:
  version: 2
  renderer: NetworkManager
EOF
        chmod 600 /etc/netplan/99-canopy-networkmanager.yaml
        if netplan generate; then
            netplan apply
        else
            echo "netplan generate failed - undoing"; rm -f /etc/netplan/99-canopy-networkmanager.yaml
        fi
    fi
fi

# ---------------------------------------------------------------- Debian: ifupdown
IFF=/etc/network/interfaces
if [ -f "$IFF" ] && grep -qE '^\s*iface\s+[^l][^ ]*\s+inet\s+(dhcp|static)' "$IFF"; then
    echo "ifupdown: converting $IFF"
    python3 - "$IFF" <<'PY'
import ipaddress, re, subprocess, sys, shutil
path = sys.argv[1]
lines = open(path).read().splitlines()
blocks, cur = [], None          # parse "iface" stanzas (with their indented options)
for i, line in enumerate(lines):
    s = line.strip()
    m = re.match(r"iface\s+(\S+)\s+inet\s+(\S+)", s)
    if m:
        cur = {"name": m.group(1), "method": m.group(2), "start": i, "end": i, "opts": {}}
        blocks.append(cur)
    elif cur and s and not re.match(r"(auto|allow-hotplug|allow-|iface|mapping|source|source-directory)\b", s) and not s.startswith("#"):
        k, _, v = s.partition(" ")
        cur["opts"][k] = v.strip()
        cur["end"] = i
    elif s and not s.startswith("#"):
        cur = None
nm = lambda *a: subprocess.run(["nmcli", *a], capture_output=True, text=True)
convert = []
for b in blocks:
    n, o = b["name"], b["opts"]
    if n == "lo" or b["method"] not in ("dhcp", "static"):
        continue
    if any(k in o for k in ("wpa-conf", "bond-slaves", "bridge_ports", "vlan-raw-device", "pre-up", "up")):
        print(f"  {n}: custom options, left to ifupdown"); continue
    wifi = "wpa-ssid" in o or "wireless-essid" in o
    if wifi and "wpa-psk" not in o and "wireless-essid" not in o:
        print(f"  {n}: Wi-Fi without wpa-psk, left to ifupdown"); continue
    args = ["connection", "add", "con-name", f"{'Wi-Fi' if wifi else 'Wired'} {n}", "ifname", n]
    if wifi:
        ssid = (o.get("wpa-ssid") or o.get("wireless-essid")).strip('"')
        args = ["connection", "add", "type", "wifi", "con-name", ssid, "ifname", n, "ssid", ssid]
        if "wpa-psk" in o:
            args += ["wifi-sec.key-mgmt", "wpa-psk", "wifi-sec.psk", o["wpa-psk"].strip('"')]
    else:
        args = ["connection", "add", "type", "ethernet"] + args[1:]
    if b["method"] == "static":
        try:
            addr = o["address"]
            if "/" not in addr:
                addr = str(ipaddress.IPv4Interface(f"{addr}/{o.get('netmask', '255.255.255.0')}"))
        except (KeyError, ValueError):
            print(f"  {n}: unreadable static address, left to ifupdown"); continue
        args += ["ipv4.method", "manual", "ipv4.addresses", addr]
        if o.get("gateway"):
            args += ["ipv4.gateway", o["gateway"]]
        if o.get("dns-nameservers"):
            args += ["ipv4.dns", o["dns-nameservers"]]
    else:
        args += ["ipv4.method", "auto"]
    r = nm(*args)
    if r.returncode != 0:
        print(f"  {n}: nmcli failed ({r.stderr.strip()}), left to ifupdown"); continue
    print(f"  {n}: converted ({b['method']}{', wifi' if wifi else ''})")
    convert.append(b)
if convert:
    shutil.copy2(path, path + ".canopy-bak")
    drop = set()
    names = {b["name"] for b in convert}
    for b in convert:
        drop.update(range(b["start"], b["end"] + 1))
    out = []
    for i, line in enumerate(lines):
        s = line.strip()
        m = re.match(r"(auto|allow-hotplug)\s+(.*)", s)
        if i in drop:
            out.append("# [moved to NetworkManager by Canopy Audio] " + line)
        elif m and set(m.group(2).split()) <= names:
            out.append("# [moved to NetworkManager by Canopy Audio] " + line)
        else:
            out.append(line)
    open(path, "w").write("\n".join(out) + "\n")
    open("/run/canopy-nm-converted", "w").write(" ".join(sorted(names)))
PY
    if [ -f /run/canopy-nm-converted ]; then
        for dev in $(cat /run/canopy-nm-converted); do
            pkill -f "dhclient.*[[:space:]]$dev\$" 2>/dev/null
            pkill -f "wpa_supplicant.*-i *$dev" 2>/dev/null
            ip addr flush dev "$dev" 2>/dev/null
        done
        systemctl restart NetworkManager
        sleep 3
        for dev in $(cat /run/canopy-nm-converted); do
            nmcli --wait 30 device connect "$dev" || true
        done
        rm -f /run/canopy-nm-converted
    fi
fi
# make sure wired ports with a cable get an address even if nothing was converted
systemctl restart NetworkManager
sleep 3
nmcli -t -f DEVICE,TYPE,STATE device
echo "=== done"
CANOPY_TAKEOVER_EOF
chmod 0755 /usr/local/sbin/canopy-nm-takeover
# the web page (user streamer) may run exactly this one program as root; it validates everything itself
printf 'Defaults:%s !requiretty, !syslog\n%s ALL=(root) NOPASSWD: /usr/local/sbin/canopy-net\n' "$SVC_USER" "$SVC_USER" > /tmp/canopy-net.sudoers
if visudo -cf /tmp/canopy-net.sudoers >/dev/null; then
    install -m 0440 -o root -g root /tmp/canopy-net.sudoers /etc/sudoers.d/canopy-net
else
    warn "sudo rule for the network page failed validation — the Network page will be read-only"
fi
rm -f /tmp/canopy-net.sudoers
printf 'Defaults:%s !requiretty, !syslog\n%s ALL=(root) NOPASSWD: /usr/local/sbin/canopy-update apply *, /usr/local/sbin/canopy-update status\n' "$SVC_USER" "$SVC_USER" > /tmp/canopy-update.sudoers
if visudo -cf /tmp/canopy-update.sudoers >/dev/null; then
    install -m 0440 -o root -g root /tmp/canopy-update.sudoers /etc/sudoers.d/canopy-update
else
    warn "sudo rule for updates failed validation — System -> Updates can check but not install"
fi
rm -f /tmp/canopy-update.sudoers
printf 'Defaults:%s !requiretty, !syslog\n%s ALL=(root) NOPASSWD: /usr/local/sbin/canopy-port check *, /usr/local/sbin/canopy-port apply *, /usr/local/sbin/canopy-port keep, /usr/local/sbin/canopy-port status\n' "$SVC_USER" "$SVC_USER" > /tmp/canopy-port.sudoers
if visudo -cf /tmp/canopy-port.sudoers >/dev/null; then
    install -m 0440 -o root -g root /tmp/canopy-port.sudoers /etc/sudoers.d/canopy-port
else
    warn "sudo rule for the web page port failed validation — System -> Theme can't change the port"
fi
rm -f /tmp/canopy-port.sudoers

# advertise the web page as a service too (shows up in network/Bonjour browser apps)
mkdir -p /etc/avahi/services
cat > /etc/avahi/services/canopy-audio.service <<EOF
<?xml version="1.0" standalone='no'?>
<!DOCTYPE service-group SYSTEM "avahi-service.dtd">
<service-group>
  <name replace-wildcards="yes">Canopy Audio on %h</name>
  <service><type>_http._tcp</type><port>${UI_PORT}</port><txt-record>path=/</txt-record></service>
</service-group>
EOF

# the box's own firewall (not the router): only matters if ufw is turned on
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow 5353/udp comment 'mDNS (Canopy Audio name)' >/dev/null
    ufw allow "${UI_PORT}/tcp" comment 'Canopy Audio web page' >/dev/null
    echo "ufw is on: allowed mDNS (5353/udp) and the web page (${UI_PORT}/tcp) on this computer"
fi

# show the address on this computer's text-console login screen and at SSH login
PORT_SFX=""; [ "$UI_PORT" = 80 ] || PORT_SFX=":$UI_PORT"
mkdir -p /etc/issue.d   # streamer-mdns rewrites this file when the name changes
{
    echo "Canopy Audio web page:  http://\4${PORT_SFX}/"
    [ "$MDNS_NAME" != none ] && echo "                     or:  http://${MDNS_NAME}.local${PORT_SFX}/"
    echo
} > /etc/issue.d/canopy-audio.issue
mkdir -p /etc/update-motd.d
cat > /etc/update-motd.d/60-canopy-audio <<'CANOPY_MOTD_EOF'
#!/bin/sh
# reads the port at login, so a change made on System -> Theme shows here too
unit=${CANOPY_UI_UNIT:-/etc/systemd/system/streamer-ui.service}
p=$(sed -n 's/^Environment=STREAMER_UI_PORT=//p' "$unit" 2>/dev/null | head -1)
sfx=""; [ -n "$p" ] && [ "$p" != 80 ] && sfx=":$p"
ip=$(ip -4 route get 192.0.2.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
echo
echo "  Canopy Audio web page:  http://${ip:-<this-ip>}${sfx}/"
n=$(head -1 "${CANOPY_MDNS_FILE:-/var/lib/streamer/mdns-name}" 2>/dev/null | tr -d '[:space:]')
[ -n "$n" ] && [ "$n" != none ] && echo "                       or:  http://$n.local${sfx}/"
echo "                       or:  http://$(hostname -s | tr '[:upper:]' '[:lower:]').local${sfx}/"
CANOPY_MOTD_EOF
chmod 0755 /etc/update-motd.d/60-canopy-audio

# ----------------------------------------------------------------------------- appliance hardening
log "Hardening for unattended operation"
if [ "$HARDEN" = "yes" ]; then
# never sleep / suspend, ignore laptop lid
mkdir -p /etc/systemd/logind.conf.d
cat > /etc/systemd/logind.conf.d/streamer.conf <<'EOF'
[Login]
HandleLidSwitch=ignore
HandleLidSwitchExternalPower=ignore
HandleLidSwitchDocked=ignore
HandleSuspendKey=ignore
HandleHibernateKey=ignore
IdleAction=ignore
EOF
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null

# hardware watchdog: reboot if the kernel hangs (used only if the board has one)
mkdir -p /etc/systemd/system.conf.d
cat > /etc/systemd/system.conf.d/streamer-watchdog.conf <<'EOF'
[Manager]
RuntimeWatchdogSec=30
RebootWatchdogSec=2min
EOF

# keep logs from filling the disk
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/streamer.conf <<'EOF'
[Journal]
Storage=persistent
SystemMaxUse=200M
EOF
else
    # not a dedicated box (or changed to "no" on upgrade): undo anything an earlier run set
    rm -f /etc/systemd/logind.conf.d/streamer.conf /etc/systemd/system.conf.d/streamer-watchdog.conf \
          /etc/systemd/journald.conf.d/streamer.conf
    systemctl unmask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1 || true
    echo "skipped (not a dedicated box)"
fi

# ----------------------------------------------------------------------------- web page logins
LEGACY=0
"$APP_DIR/venv/bin/python" "$APP_DIR/users_cli.py" legacy && LEGACY=1
if [ "$HAS_ACCOUNTS" = 0 ]; then
    log "Creating the admin login '$ADMIN_USER'"
    P="$ADMIN_PASSWORD" "$APP_DIR/venv/bin/python" "$APP_DIR/users_cli.py" set "$ADMIN_USER" --admin
    chown "$SVC_USER:$SVC_USER" "$DATA_DIR/ui.json"
fi
unset ADMIN_PASSWORD

# ----------------------------------------------------------------------------- start
log "Starting services"
systemctl daemon-reload
systemctl enable streamer-engine.service streamer-ui.service streamer-ytdlp-update.timer streamer-golibrespot-update.timer >/dev/null
systemctl enable --now avahi-daemon.service >/dev/null 2>&1 || warn "avahi-daemon didn't start — the .local name won't work (the IP address still does)"
systemctl reload avahi-daemon.service >/dev/null 2>&1 || true
systemctl enable streamer-mdns.service canopy-port-boot.service >/dev/null
# the version is recorded last, just before the restart, so a failed or interrupted update can be retried
printf '%s\n' "$CANOPY_VERSION" > "$APP_DIR/VERSION"
printf '%s\n' "$CANOPY_REPO" > "$APP_DIR/REPO"
systemctl restart streamer-engine.service streamer-ui.service streamer-mdns.service
systemctl start streamer-ytdlp-update.timer streamer-golibrespot-update.timer
if [ "$NIGHTLY_REBOOT" = "yes" ]; then
    systemctl enable --now streamer-nightly-reboot.timer >/dev/null
else
    systemctl disable --now streamer-nightly-reboot.timer >/dev/null 2>&1 || true
fi

sleep 3
IP=$(ip -4 route get 192.0.2.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p'); IP=${IP:-$(hostname -I | awk '{print $1}')}
HOSTL=$(hostname -s | tr '[:upper:]' '[:lower:]')
PORT_SUFFIX=""; [ "$UI_PORT" = 80 ] || PORT_SUFFIX=":$UI_PORT"
systemctl --no-pager --lines=0 status streamer-engine.service streamer-ui.service | grep -E '●|Active:' || true
[ -e /dev/watchdog ] || warn "no hardware watchdog device found (/dev/watchdog) — kernel-hang auto-reboot unavailable"
ADMINS=$("$APP_DIR/venv/bin/python" "$APP_DIR/users_cli.py" list | awk '$2=="admin"{print $1}' | paste -sd, -)

cat <<EOF

  ┌──────────────────────────────────────────────────────────────────────┐
     Canopy Audio $CANOPY_VERSION $( [ "$UPGRADE" = 1 ] && echo upgraded || echo installed ).

     Web page:      $( [ "$MDNS_NAME" != none ] && [ "$MDNS_NAME" != "$HOSTL" ] && echo "http://${MDNS_NAME}.local${PORT_SUFFIX}/   or   " )http://${HOSTL}.local${PORT_SUFFIX}/
                    http://${IP}${PORT_SUFFIX}/   (the IP can change; the .local names follow it)
                    (open it from any phone or PC on this network)
     Admin login:   ${ADMINS:-?}
EOF
[ -n "$GEN_PW" ] && printf '     Password:      %s   <-- write this down, then change it\n' "$GEN_PW"
[ "$LEGACY" = 1 ] && echo "     NOTE: logins now have usernames — your existing password belongs to 'admin'."
cat <<EOF
     Network settings:    $( [ "$NET_MANAGE" = yes ] && echo "web page -> System -> Network" || echo "managed outside Canopy (re-run and answer Yes to change)" )
     Forgot a password?   sudo streamer-passwd
     Logs:                journalctl -u streamer-engine -u streamer-ui -f

     Next steps:
       1. BIOS/UEFI: set "Restore on AC power loss" = Power On
       2. Reboot once:  sudo reboot
       3. Web page -> Sources: link Spotify / Pandora on their tabs (optional —
          internet radio and the offline music play without any account)
       4. Web page -> System -> Users: add logins for anyone else who runs the music
       5. Web page -> Sources -> Casting: set an AirPlay password and turn casting on
          to let people play from their phones (AirPlay / Bluetooth)
  └──────────────────────────────────────────────────────────────────────┘
EOF

# ----------------------------------------------------------------------------- hand the network to NetworkManager (last!)
if [ "$NET_MANAGE" = yes ] && [ "$NM_ALREADY" = no ] && command -v nmcli >/dev/null 2>&1; then
    hdr "Switching network management to NetworkManager" \
        "The network may drop for a few seconds and the IP address can change." \
        "If you're on SSH and it disconnects, reconnect at  ${MDNS_NAME}.local  (or $(hostname -s).local)." \
        "Log: /var/log/canopy-nm-takeover.log   Backups: /etc/network/interfaces.canopy-bak"
    # detached, so it finishes even if this SSH session drops
    systemd-run --unit=canopy-nm-takeover --collect --quiet /usr/local/sbin/canopy-nm-takeover \
        || /usr/local/sbin/canopy-nm-takeover
fi
