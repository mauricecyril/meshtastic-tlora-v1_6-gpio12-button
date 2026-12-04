#!/usr/bin/env bash
# mtbutton.sh - Build (and optionally flash) the latest Meshtastic firmware for the
# LILYGO TTGO T-LoRa V2.1-1.6 / T3 V1.6.1 with a user button on a GPIO pin (default GPIO12).
#
# Works on Debian, Ubuntu and Linux Mint (any recent x86_64 or arm64 Linux with
# bash, git, curl and python3). No sudo needed: it installs its own Python
# toolchain (uv + Python 3.12 + PlatformIO + esptool) under ~/.local/share.
#
# Run with --help for usage.
#
# DISCLAIMER: this script was written with an AI assistant ("vibe coded"). It has had
# only light testing on one machine and may contain mistakes. It is NOT an official
# Meshtastic tool. Read it before you run it, and use it at your own risk.

set -euo pipefail

# ---------------------------------------------------------------- defaults
CHANNEL="alpha"          # alpha | beta | <tag such as v2.8.3.65961e2>
PIO_ENV="tlora-v2-1-1_6" # use tlora-v2-1-1_6-tcxo for the TCXO board
BUTTON_GPIO=12
DO_FLASH=false
FULL_FLASH=false
ASSUME_YES=false
PORT=""
FLASH_BAUD=460800
REPO_URL="https://github.com/meshtastic/firmware.git"
API_URL="https://api.github.com/repos/meshtastic/firmware/releases?per_page=30"

DATA_DIR="${MTBUTTON_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/meshtastic-tlora-button}"
OUT_DIR="${MTBUTTON_OUT:-$PWD/mtbutton-out}"

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
cat <<EOF
Usage: $(basename "$0") [options]

Builds the newest Meshtastic firmware for the T-LoRa 1.6.1 with a user button
(momentary switch between GPIO${BUTTON_GPIO} and GND, internal pull-up, active low).

Options:
  -c, --channel CH   alpha (default), beta, or an exact tag like v2.8.3.65961e2
  -g, --gpio N       button GPIO (default 12)
  -e, --env NAME     PlatformIO env (default tlora-v2-1-1_6;
                     tlora-v2-1-1_6-tcxo for the TCXO version)
  -f, --flash        flash the board after building (update flash, keeps settings)
      --full         full flash: ERASES the whole chip and settings, then writes
                     the factory image (asks for confirmation unless --yes)
  -p, --port DEV     serial port (default: auto-detect /dev/ttyACM* / /dev/ttyUSB*)
  -o, --out DIR      where to copy the built .bin files (default ./mtbutton-out)
  -y, --yes          do not ask for confirmation
  -h, --help         this help

Examples:
  $(basename "$0")                 # build latest alpha
  $(basename "$0") --flash         # build latest alpha and update-flash it
  $(basename "$0") -c beta -f      # build latest beta and flash it
EOF
}

# ---------------------------------------------------------------- args
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--channel) CHANNEL="$2"; shift 2 ;;
        -g|--gpio)    BUTTON_GPIO="$2"; shift 2 ;;
        -e|--env)     PIO_ENV="$2"; shift 2 ;;
        -f|--flash)   DO_FLASH=true; shift ;;
        --full)       DO_FLASH=true; FULL_FLASH=true; shift ;;
        -p|--port)    PORT="$2"; shift 2 ;;
        -o|--out)     OUT_DIR="$2"; shift 2 ;;
        -y|--yes)     ASSUME_YES=true; shift ;;
        -h|--help)    usage; exit 0 ;;
        *) usage; die "unknown option: $1" ;;
    esac
done
[[ "$BUTTON_GPIO" =~ ^[0-9]+$ ]] || die "--gpio must be a number"

confirm() {
    $ASSUME_YES && return 0
    read -r -p "$1 [y/N] " ans
    [[ "$ans" =~ ^[Yy] ]]
}

# ---------------------------------------------------------------- prerequisites
for cmd in git curl python3; do
    command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' is missing. Install it with: sudo apt install git curl python3"
done

TOOLS="$DATA_DIR/tools"
UV="$TOOLS/uvboot/bin/uv"
VENV="$TOOLS/venv"
export UV_PYTHON_INSTALL_DIR="$TOOLS/python"
export UV_CACHE_DIR="$TOOLS/uv-cache"
export PLATFORMIO_CORE_DIR="$DATA_DIR/platformio"
mkdir -p "$TOOLS" "$PLATFORMIO_CORE_DIR"

setup_toolchain() {
    # 1. uv, bootstrapped with get-pip so we never need python3-venv / python3-pip from apt
    if [[ ! -x "$UV" ]]; then
        log "Installing uv (one-time)"
        rm -rf "$TOOLS/uvboot"
        python3 -m venv --without-pip "$TOOLS/uvboot" \
            || die "python3 venv module missing. Install it with: sudo apt install python3-venv"
        curl -fsSL https://bootstrap.pypa.io/get-pip.py -o "$TOOLS/get-pip.py"
        "$TOOLS/uvboot/bin/python" "$TOOLS/get-pip.py" -q
        "$TOOLS/uvboot/bin/python" -m pip install -q uv
    fi
    # 2. a known-good Python 3.12 with PlatformIO, esptool and uv inside.
    #    (uv next to python lets the ESP32 platform build its own env without ensurepip.)
    if [[ ! -x "$VENV/bin/pio" ]]; then
        log "Installing Python 3.12 + PlatformIO + esptool (one-time)"
        "$UV" python install --no-bin 3.12
        rm -rf "$VENV"
        "$UV" venv -q --seed -p 3.12 "$VENV"
        "$UV" pip install -q --python "$VENV/bin/python" platformio esptool uv
    fi
    export PATH="$VENV/bin:$PATH"
}

# ---------------------------------------------------------------- release lookup
resolve_tag() {
    case "$CHANNEL" in
        v*) echo "$CHANNEL"; return ;;
        alpha|beta) ;;
        *) die "channel must be alpha, beta or a tag (v...)" ;;
    esac
    curl -fsSL -H "Accept: application/vnd.github+json" "$API_URL" | python3 -c '
import json, sys
chan = sys.argv[1]
for r in json.load(sys.stdin):
    name = (r.get("name") or "")
    if r.get("draft") or "revoked" in name.lower():
        continue
    if chan == "beta" and (r.get("prerelease") or "alpha" in name.lower()):
        continue
    # "alpha" = newest release of any kind (alphas are the newest builds)
    print(r["tag_name"]); break
' "$CHANNEL"
}

# ---------------------------------------------------------------- source + patch
fetch_source() {
    local tag="$1"
    local src="$DATA_DIR/src/$tag"
    if [[ ! -d "$src/.git" ]]; then
        log "Cloning meshtastic/firmware $tag"
        rm -rf "$src"; mkdir -p "$DATA_DIR/src"
        git clone -q --depth 1 --branch "$tag" --recurse-submodules --shallow-submodules "$REPO_URL" "$src"
    fi
    echo "$src"
}

patch_variant() {
    local src="$1" ini dir variant
    ini=$(grep -rl --include=platformio.ini "^\[env:${PIO_ENV}\]" "$src/variants" | head -n1) \
        || die "env $PIO_ENV not found in this firmware version"
    dir=$(dirname "$ini")
    # the env may point at another folder with -I variants/...
    local inc
    inc=$(awk -v env="[env:${PIO_ENV}]" '$0==env{f=1;next} /^\[/{f=0} f' "$ini" \
          | grep -o -- '-I *variants/[^ ]*' | head -n1 | sed 's/-I *//') || true
    [[ -n "$inc" && -f "$src/$inc/variant.h" ]] && dir="$src/$inc"
    variant="$dir/variant.h"
    [[ -f "$variant" ]] || die "variant.h not found for $PIO_ENV"

    # Idempotent: drop any previous block of ours, then append a fresh one.
    sed -i '/MTBUTTON-BEGIN/,/MTBUTTON-END/d' "$variant"
    cat >> "$variant" <<EOF

// MTBUTTON-BEGIN (added by mtbutton.sh)
// User button: momentary switch between GPIO${BUTTON_GPIO} and GND, active low, internal pull-up.
#ifdef BUTTON_PIN
#undef BUTTON_PIN
#endif
#define BUTTON_PIN ${BUTTON_GPIO}
#ifndef BUTTON_NEED_PULLUP
#define BUTTON_NEED_PULLUP
#endif
// MTBUTTON-END
EOF
    log "Button on GPIO${BUTTON_GPIO} added to ${variant#$src/}"
}

# ---------------------------------------------------------------- build
build() {
    local src="$1" logf="$DATA_DIR/build-$PIO_ENV.log"
    log "Building $PIO_ENV (first build downloads ~1.5 GB of toolchains and takes a while)"
    # Strip local folder names (which contain your username) from file paths embedded in the binary.
    export PLATFORMIO_BUILD_FLAGS="-ffile-prefix-map=$PLATFORMIO_CORE_DIR=/pio -ffile-prefix-map=$src=/meshtastic -fmacro-prefix-map=$PLATFORMIO_CORE_DIR=/pio -fmacro-prefix-map=$src=/meshtastic"
    if ! (cd "$src" && pio run -e "$PIO_ENV") 2>&1 | tee "$logf"; then
        # pioarduino 6.2.0.post1 reports itself as 6.2.0-post.1 and fails the platform's
        # ">=6.2.0" check. Pin the plain release inside the platform's own env and retry.
        if grep -q "IncompatiblePlatform" "$logf" && [[ -x "$PLATFORMIO_CORE_DIR/penv/bin/python" ]]; then
            warn "Applying PlatformIO version workaround and retrying"
            "$UV" pip install -q --python "$PLATFORMIO_CORE_DIR/penv/bin/python" "pioarduino==6.2.0"
            (cd "$src" && pio run -e "$PIO_ENV") 2>&1 | tee "$logf" || die "build failed, see $logf"
        else
            die "build failed, see $logf"
        fi
    fi
}

# ---------------------------------------------------------------- flash
detect_port() {
    [[ -n "$PORT" ]] && { echo "$PORT"; return; }
    local p
    for p in /dev/ttyACM* /dev/ttyUSB*; do
        [[ -e "$p" ]] && { echo "$p"; return; }
    done
    die "no serial port found. Plug in the board or pass --port"
}

flash() {
    local build_dir="$1" port app factory
    port=$(detect_port)
    if [[ ! -r "$port" || ! -w "$port" ]]; then
        die "no permission on $port. Run: sudo usermod -aG dialout \$USER  (then log out and in),
       or for this session only: sudo chmod a+rw $port"
    fi
    app=$(ls "$build_dir"/firmware-*.bin | grep -v factory | head -n1)
    factory=$(ls "$build_dir"/firmware-*.factory.bin | head -n1)
    if $FULL_FLASH; then
        warn "Full flash ERASES all settings, channels and the node list on $port."
        confirm "Erase and flash $port?" || die "aborted"
        python -m esptool --port "$port" --baud "$FLASH_BAUD" erase-flash
        python -m esptool --port "$port" --baud "$FLASH_BAUD" write-flash 0x0 "$factory"
        local lfs
        lfs=$(ls "$build_dir"/littlefs-*.bin 2>/dev/null | head -n1 || true)
        [[ -n "$lfs" ]] && python -m esptool --port "$port" --baud "$FLASH_BAUD" write-flash 0x300000 "$lfs"
        warn "The Bluetooth/WiFi OTA updater app (mt-esp32-ota.bin) is not written by this script."
        warn "Meshtastic works without it; see the README if you want it."
    else
        log "Update flash to $port (settings are kept)"
        confirm "Flash $(basename "$app") to $port?" || die "aborted"
        python -m esptool --port "$port" --baud "$FLASH_BAUD" write-flash 0x10000 "$app"
    fi
    log "Flash done. The board is rebooting."
}

# ---------------------------------------------------------------- main
setup_toolchain
TAG=$(resolve_tag)
[[ -n "$TAG" ]] || die "could not find a $CHANNEL release on GitHub"
log "Firmware: $TAG  env: $PIO_ENV  button: GPIO$BUTTON_GPIO"
SRC=$(fetch_source "$TAG")
patch_variant "$SRC"
build "$SRC"

BUILD_DIR="$SRC/.pio/build/$PIO_ENV"
mkdir -p "$OUT_DIR"
cp "$BUILD_DIR"/firmware-*.bin "$BUILD_DIR"/littlefs-*.bin "$OUT_DIR"/ 2>/dev/null || true
log "Firmware files copied to $OUT_DIR"
ls -1 "$OUT_DIR" | grep -- "$PIO_ENV" | sed 's/^/    /'

if $DO_FLASH; then flash "$BUILD_DIR"; fi
