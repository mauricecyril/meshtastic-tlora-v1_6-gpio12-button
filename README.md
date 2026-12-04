# Meshtastic for LILYGO T-LoRa V2.1-1.6 (T3 V1.6.1) with a user button on GPIO12

> [!WARNING]
> **AI-assisted / "vibe coded".** Everything here (the patch, the build, the helper
> script and these instructions) was produced with the help of an AI coding assistant.
> It may contain mistakes. The prebuilt firmware was flashed and booted on one
> T-LoRa 1.6.1 (button presses not yet confirmed at the time of writing), but the helper script `mtbutton.sh` is **untested beyond one
> machine**. This is **not** an official Meshtastic project. Use it at your own risk,
> and keep a way to reflash stock firmware handy.

Older Meshtastic firmware let you use a push button on the T-LoRa V2.1-1.6. Recent
releases do not define a user button for this board. This repo adds it back:

- a **momentary push button between GPIO12 and GND**
- internal pull-up, active low (pressed = connected to ground)
- no other changes to Meshtastic

## What's in this repo

| Path | What it is |
| --- | --- |
| `firmware/` | Prebuilt firmware for Meshtastic **2.8.3.65961e2 (alpha)**, env `tlora-v2-1-1_6`, with the button enabled. Also attached to the [Releases](../../releases) page. |
| `firmware/SHA256SUMS` | Checksums of the files above. |
| `patches/tlora-v2-1-1_6-gpio12-button.patch` | The source change (8 lines in one file). |
| `docs/wiring.png` | Wiring diagram (SVG source in `docs/wiring.svg`). |
| `mtbutton.sh` | Optional helper that downloads the newest Meshtastic release, applies the change, builds and flashes. **Vibe coded and only lightly tested.** |

The prebuilt firmware was compiled from the unmodified upstream source at tag
`v2.8.3.65961e2` plus the patch. It contains no settings: no Wi-Fi credentials,
channels, keys, node names or positions. Those live in a separate part of the
device's flash and are never part of a firmware file.

## Wiring

![Wiring diagram: push button between header pin R7 (IO12) and a GND pin (L2 or L4)](docs/wiring.png)

```
GPIO12 ──── [ push button ] ──── GND
```

On the board's two 13-pin headers (numbering from the LILYGO
[T3_V1.6.1 schematic](https://github.com/Xinyuan-LilyGO/LilyGo-LoRa-Series/blob/master/schematic/T3_V1.6.1.pdf)):

- **IO12** is pin 7 of the right header (JP2, labelled `IO12` on the board)
- **GND** is pin 2 or pin 4 of the left header (JP1); any GND pin works

Always check the labels printed on your board before soldering.

No resistor is needed (the ESP32 internal pull-up is used).

**About GPIO12:** it is an ESP32 *strapping pin* (MTDI). At power-on it selects the
flash voltage: LOW = 3.3 V (normal for this board), HIGH = 1.8 V (the board won't boot).
A button to GND can only pull it LOW, so pressing it during boot is harmless. Do **not**
connect anything that pulls GPIO12 HIGH at power-on (for example a button to 3.3 V or a
module with a pull-up on that line).

## What the button does

It's the standard Meshtastic "user button" on boards with a screen:

- **Short press:** next screen page
- **Long press (about 0.5 s):** select / open the menu for the current page
- **Very long hold:** shut down

If you ever set `device.button_gpio` in the app or CLI, that setting overrides the pin
built into the firmware. Leave it at `0` (the default) to use GPIO12.

---

## Option A: flash the prebuilt firmware

You need a computer with Python 3 and the board on USB. These steps are for Linux
(Debian, Ubuntu, Linux Mint); macOS and Windows work the same with a different port name.

### 1. Install esptool

```bash
python3 -m pip install --user esptool      # or: pipx install esptool
```

On newer Debian/Ubuntu releases pip may refuse ("externally managed environment").
Then use `pipx install esptool`, or a virtual env:
`python3 -m venv ~/esptool-venv && ~/esptool-venv/bin/pip install esptool` and run
`~/esptool-venv/bin/esptool` instead of `esptool` below.

### 2. Allow access to the serial port (once)

```bash
sudo usermod -aG dialout $USER
```

Log out and back in. Plug the board in and find its port:

```bash
ls /dev/ttyACM* /dev/ttyUSB*
```

The T-LoRa 1.6.1 usually shows up as `/dev/ttyACM0` (CH9102 chip) or `/dev/ttyUSB0`.

### 3a. Board already runs Meshtastic 2.x: update flash (keeps your settings)

This writes only the app partition, so your channels, settings and node list stay.

```bash
esptool --port /dev/ttyACM0 --baud 460800 write-flash 0x10000 \
  firmware/firmware-tlora-v2-1-1_6-2.8.3.65961e2.bin
```

(Older esptool versions spell it `esptool.py ... write_flash ...`.)

### 3b. New board, or a board with very old / other firmware: fresh install

The simplest safe route:

1. Go to the official web flasher, <https://flasher.meshtastic.org>, pick
   **LILYGO T-LoRa V2.1-1.6**, version **2.8.3.65961e2**, tick **Full Erase and Install**,
   and flash. This sets up the partition table, file system and OTA updater properly.
2. Then do the update flash from step 3a to swap in the button-enabled app.

If you'd rather do it all with esptool (this **erases everything** on the board):

```bash
esptool --port /dev/ttyACM0 erase-flash
esptool --port /dev/ttyACM0 --baud 460800 write-flash 0x0 \
  firmware/firmware-tlora-v2-1-1_6-2.8.3.65961e2.factory.bin
esptool --port /dev/ttyACM0 --baud 460800 write-flash 0x300000 \
  firmware/littlefs-tlora-v2-1-1_6-2.8.3.65961e2.bin
```

That leaves out the optional OTA updater app (`mt-esp32-ota.bin`, written at `0x260000`).
Meshtastic runs fine without it. You can get it from the official `firmware-esp32-*.zip`
on the [Meshtastic releases page](https://github.com/meshtastic/firmware/releases).

### 4. Check it

Open a serial monitor at 115200 baud (for example `python3 -m serial.tools.miniterm /dev/ttyACM0 115200`)
and reset the board. You should see a line like:

```
S:B:3,2.8.3.65961e2,tlora-v2-1-1_6,meshtastic/firmware
```

Then press the button: the screen should change page.

---

## Option B: build it yourself by hand

This is the reliable way to get the button on any future Meshtastic version.

### 1. Install the tools

```bash
sudo apt install git python3 python3-venv
python3 -m venv ~/pio-venv
~/pio-venv/bin/pip install platformio esptool
export PATH="$HOME/pio-venv/bin:$PATH"
```

### 2. Get the Meshtastic source at the release you want

Pick a tag from <https://github.com/meshtastic/firmware/releases> (alpha, beta or stable):

```bash
TAG=v2.8.3.65961e2
git clone --depth 1 --branch "$TAG" --recurse-submodules --shallow-submodules \
  https://github.com/meshtastic/firmware.git meshtastic-firmware
cd meshtastic-firmware
```

### 3. Add the button

Find the variant folder (it has moved between versions):

```bash
grep -rl '^\[env:tlora-v2-1-1_6\]' variants
# e.g. variants/esp32/tlora_v2_1_16/platformio.ini
```

Open `variant.h` in that folder and add these lines (anywhere at top level, the end of
the file is fine):

```c
// User button: momentary switch between GPIO12 and GND, active low, internal pull-up.
#ifdef BUTTON_PIN
#undef BUTTON_PIN
#endif
#define BUTTON_PIN 12
#define BUTTON_NEED_PULLUP
```

For `v2.8.3.65961e2` you can apply the patch instead:

```bash
git apply /path/to/this-repo/patches/tlora-v2-1-1_6-gpio12-button.patch
```

### 4. Build

```bash
pio run -e tlora-v2-1-1_6        # TCXO board version: -e tlora-v2-1-1_6-tcxo
```

The first build downloads about 1.5 GB of toolchains and takes 10+ minutes.
The files end up in `.pio/build/tlora-v2-1-1_6/`:

- `firmware-tlora-v2-1-1_6-<version>.bin` for an update flash at `0x10000`
- `firmware-tlora-v2-1-1_6-<version>.factory.bin` for a fresh install at `0x0`
- `littlefs-tlora-v2-1-1_6-<version>.bin` for the file system at `0x300000`

Flash them as in Option A, step 3.

**Known build problems (late 2026):**

- *"Development platform 'espressif32' is not compatible with PlatformIO Core v6.2.0-post.1"*:
  the ESP32 platform installs its own Python env and picks a package version that fails
  its own version check. Fix it, then run the build again:
  `~/.platformio/penv/bin/python -m pip install "pioarduino==6.2.0"`
- *"ensurepip is not available"*: install `python3-venv` (`sudo apt install python3-venv`,
  or the versioned package it names, such as `python3.14-venv`).

---

## Option C: the helper script `mtbutton.sh` (vibe coded, untested)

> [!CAUTION]
> This script was written by an AI assistant and has only been run on one machine.
> Read it before running it. If it fails, use Option B.

It does Option B for you: looks up the newest Meshtastic release on GitHub, clones it,
adds the button to the T-LoRa 1.6.1 variant, builds, and optionally flashes. It needs
only `bash`, `git`, `curl` and `python3`, and no sudo: it installs its own Python 3.12,
PlatformIO and esptool under `~/.local/share/meshtastic-tlora-button`.

```bash
chmod +x mtbutton.sh
./mtbutton.sh                  # build the newest alpha into ./mtbutton-out
./mtbutton.sh --flash          # build and update-flash (keeps settings)
./mtbutton.sh -c beta -f       # newest beta instead of alpha
./mtbutton.sh -c v2.8.3.65961e2  # an exact release
./mtbutton.sh --gpio 13        # a different button pin
./mtbutton.sh -e tlora-v2-1-1_6-tcxo   # TCXO board version
./mtbutton.sh --full           # ERASE the chip and do a fresh install (asks first)
./mtbutton.sh --help
```

Notes:

- "alpha" means the newest non-revoked release of any kind, since alphas are the newest builds.
- Flashing needs serial port access (see Option A, step 2).
- `--full` wipes all settings and does not write the OTA updater app.

---

## Reverting

Flash the official firmware from <https://flasher.meshtastic.org> (an update without
full erase keeps your settings).

## License and credits

The firmware is built from [Meshtastic](https://github.com/meshtastic/firmware), which
is licensed under the GPL-3.0. The binaries here are a derivative of it and are
distributed under the same license; the complete source is the upstream tag
`v2.8.3.65961e2` plus `patches/tlora-v2-1-1_6-gpio12-button.patch`. The helper script
and docs in this repo are also GPL-3.0 (see `LICENSE`).

Meshtastic® is a registered trademark of Meshtastic LLC. This project is not affiliated
with or endorsed by Meshtastic.
