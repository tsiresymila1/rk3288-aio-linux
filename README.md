# Linux (Debian kiosk) for RK3288 "AIO" Android tablets

Mainline Linux 6.6 + Debian bookworm armhf + Chromium kiosk (cage/Wayland) for a family of
Chinese RK3288 tablets (board marking `20180EE0018F`, Android 6.0.1 build `rk3288x-xg-z02yl185`).
**Double boot**: Android is not modified. Linux starts from the `recovery` partition and
runs a Debian image stored as a file on the `userdata` partition. With `--default`, Linux is written to `boot` too.

> **Experimental.** You write to a partition (`recovery`) of your device. A backup is taken first
> and `scripts/restore.sh` puts it back. Use at your own risk.

## Hardware (as validated on 2 units)
| | |
|---|---|
| SoC | Rockchip RK3288, 2 GB RAM |
| Display | LVDS 1366×768, PWM backlight — works (capped at ~40 %, see *USB and power*) |
| GPU | Mali-T764 (Panfrost) — initialises |
| Touch | USB HID "WingCool" (27C6:0818) and I²C ILI2511 — USB works |
| Wi-Fi/BT | AP6212 (BCM43438) over SDIO/UART — needs per-unit firmware (see below) |
| PMIC | ACT8846 + SYR827/828, RTC HYM8563 |
| Audio | ES8323 — unstable (I2C bus wedges when a stream starts/stops); use a USB sound card |

## How it boots
The vendor loader only boots Android images whose header `id` matches a SHA-1 it computes itself
(kernel, ramdisk, second, then tags_addr, page_size, hdr[40:48], name, cmdline — see
`scripts/mkboot.py`). `mkboot.py` produces such an image from a plain `zImage` + dtb + initramfs.
The initramfs reads the Rockchip parameter block (LBA 0x2000) to locate `userdata` on any unit of the
family (offsets differ between units), loop-mounts `/data/linux/debian.img` and `switch_root`s into it.

## Build (GitHub Actions)
Every push to `main` builds `boot-linux.img` and `debian.img.zst`; a `v*` tag publishes them as a Release.
Local build: `scripts/build-kernel.sh`, `rootfs/build-rootfs.sh <dir>` (root, qemu-user-static), `scripts/assemble.sh`.

## Install on a tablet
Android with `adb root` is required. Connect **one tablet at a time** (they share one adb serial).
```bash
./scripts/deploy.sh --release latest      # checks, backup, firmware from the tablet, push, write, verify
adb reboot recovery                        # starts Linux; reboot normally for Android
```
### Windows
`scripts\deploy.cmd` (which runs `scripts\deploy.ps1`) is the Windows version of `deploy.sh`: same options, same safety checks.
**Experimental, not yet run on a real Windows machine.**

#### Requirements
| What | Needed for | Install |
|---|---|---|
| Windows 10 or 11, 64-bit | the downloaded `zstd` is 64-bit | |
| Windows PowerShell 5.1 | runs `deploy.ps1` | built into Windows |
| Android platform-tools (`adb`) | all communication with the tablet | `winget install Google.PlatformTools`, or unzip [platform-tools](https://developer.android.com/tools/releases/platform-tools) and add the folder to `PATH` |
| USB ADB driver | Windows must see the tablet | only if `adb devices` shows nothing: install the [Google USB Driver](https://developer.android.com/studio/run/win-usb) (Device Manager > Update driver) or Rockchip's DriverAssitant |
| These scripts | | `git clone https://github.com/tsiresymila1/rk3288-aio-linux` (Git: `winget install Git.Git`), or *Code > Download ZIP* and unzip |
| Internet access | Release images and `zstd` | |
| About 4 GB free disk | images (~400 MB), the decompressed Debian image (in `%TEMP%`, removed afterwards), backups | |

Nothing else: no `gh`, Python or WSL. `zstd` is downloaded into `tools\` on first run if it is not in `PATH`.

On the tablet: Android running, USB debugging enabled and authorised for this PC, `adb root` available, USB data cable.

#### Deploy
Open a **new** terminal (so `PATH` is up to date) in the repository folder:

    adb devices
    scripts\deploy.cmd --release latest --default --dry-run

`adb devices` must list exactly one device, the tablet. Unplug phones, or run `set ANDROID_SERIAL=<serial>` first.
The dry run downloads the images and checks the tablet without writing anything. If it passes, run the same command
without `--dry-run`. Leave out `--default` to keep Android as the default boot (start Linux with `adb reboot recovery`).

Backups go to `backups\<emmc serial>\`: **keep that folder**, it holds the only copy of the tablet's original partitions.
There is no Windows version of `restore.sh` yet. With `--default`, `android-boot --yes` on the tablet puts Android back.

### Linux as the default boot (optional)
`./scripts/deploy.sh --release latest --default` additionally writes Linux into `boot` (the original boot image is saved to
`backups/<serial>/boot.img` first, with its checksum, and a copy is kept on the tablet in `/data/linux`). The tablet then
starts Linux by itself and Android no longer starts.
To go back to Android: run `android-boot` as root on the tablet (it only shows its plan; `android-boot --yes` writes,
verifies and tells you to reboot), or `scripts/restore.sh <serial>` from a tablet that still boots Android.

Wi-Fi/Bluetooth firmware is **not** redistributed here: `deploy.sh` copies it from the tablet's own
Android into `/data/linux/firmware`, and the image installs it at boot.

## Storage
The Debian image is a sparse file on the tablet's `userdata` (shared with Android). `grow-rootfs` enlarges it at boot to
all the free space minus a 4 GiB margin kept for Android (never shrinks, never repartitions). E.g. a 32 GB tablet gets ~18 GiB.

## Boot mode
The image boots the **XFCE desktop** by default. Switch with `mode kiosk` or `mode desktop` (add `--now` to switch immediately).

## Kiosk
The kiosk opens `URL=` from `/etc/kiosk/kiosk.conf` (default `http://127.0.0.1:9100/`, the built-in device page).
The local bridge reads that file only at start, so after changing it:

```bash
echo 'URL=https://example.com' | sudo tee /etc/kiosk/kiosk.conf
sudo systemctl restart printer-bridge kiosk
```

## Printers and serial port (printer-bridge)
[printer-bridge](https://github.com/tsiresymila1/printer-bridge) runs on `127.0.0.1:9100`. A Chromium extension in the
image gives every page the same JavaScript API as the Flutter bridge app. Only the origin of `URL=` (plus the bridge's own
and `BRIDGE_ORIGINS` in `/etc/default/printer-bridge`) may call it.

| Address | What |
|---|---|
| `/` | device page: printers, then the serial console |
| `/serial` | serial console alone: port, speed, send text/hex, live received data |

```js
WebThermalPrinter.getPrinters();                       // USB, paired Bluetooth
WebThermalPrinter.print(address, JSON.stringify(doc)); // ESC/POS; printNetwork(host, port, doc) for TCP
WebSerial.list();                                      // ["/dev/ttyUSB0", ...]
WebSerial.write("CMD\r\n", { baud: 9600 });             // string or bytes; 8N1, no flow control
var stop = WebSerial.listen((bytes, text) => {}, { baud: 9600 }, status => {});
```

Without a `port`, serial uses `/dev/kiosque` if it exists, else the first `ttyUSB*`/`ttyACM*` adapter (FTDI, CP210x, CH340,
PL2303, CDC-ACM... drivers are included). For a stable name set the adapter's ids in
`/etc/udev/rules.d/90-kiosk-serial.rules`. The camera, photo and file buttons of the device page are **not** implemented.

## Access
- **Wi-Fi**: network icon in the desktop, or `sudo nmcli device wifi connect "SSID" password "..."`. **A redeploy replaces the
  whole system**: Wi-Fi networks and `kiosk.conf` must be set again.
- **Serial console**: the USB OTG port shows up as `/dev/cu.usbmodem*` (`screen /dev/cu.usbmodem* 115200`) and logs in as
  **root without password**. Anyone with physical access to that port owns the tablet.
- `root` and `kiosk` have no password (locked); `kiosk` has passwordless `sudo`. SSH runs but needs a key or a password you set.
- **Remote access (Tailscale)**: the image includes Tailscale. On a tablet with Internet run `sudo remote-access`, open the printed
  link signed in to your Tailscale account and approve; the tablet then stays in your private network and you can
  `ssh kiosk@<hostname>` from any computer on it (Tailscale checks your identity, no SSH key to copy; `remote-access status|off`).
  It is an outgoing connection, nothing to open on the customer's router. **Whoever may SSH in becomes root** (`kiosk` has
  passwordless `sudo`): keep the network private and restrict SSH to your own account in the Tailscale access rules.
  The tablet joins only when you run the command; nothing is joined by default. Terminal only (no screen sharing).

## USB and power
The on-board USB hub can drop its ports in a loop (`disabled by hub (EMI?)` in `dmesg`), also under Android. It is worst at
full backlight, so the image caps the backlight. It helps but does not remove it on every unit: the bridge retries a print for
20 s, and a power-hungry keyboard may still not work (a plain one does). A good power adapter is recommended.

## Status
Printing and the printer list: tested with a USB ESC/POS printer. Serial: tested with a simulated device only, not yet with
the real ticket machine.
Kernel, DTS, display, boot chain: validated on hardware. Debian/kiosk image: being validated.
Audio (ES8323): the codec holds I2C SCL low while its MCLK is absent, which wedged the bus on the first access after a reboot; `i2s-mclk` now opens the audio clock gates before the codec probe. Not yet done: suspend; a true power-on (cold) boot of the audio fix still to be validated.
