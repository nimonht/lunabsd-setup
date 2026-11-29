# Hardware

FreeBSD-setup detects the hardware at install time and picks drivers itself.
This page explains the rules it follows, so you can judge a machine before
buying or installing, and lists machines people have tried.

Run the check yourself on an installed FreeBSD 15:

```sh
fetch -qo- https://raw.githubusercontent.com/nimonht/lunabsd-setup/main/bootstrap.sh | sh -s -- --report
# or, when FreeBSD-setup is already installed:
freebsd-setup --report
```

From the Live System of the install USB stick, run the same line with
`--dry-run` instead of `--report`. The installer's first screen is the
hardware report. You can quit there, or go through the questions: nothing is
written to disk.

## Graphics: what decides whether the desktop runs

KDE Plasma 6 (6.8 on the "latest" package branch, 6.7 on "quarterly") and Hyprland are
Wayland desktops: they need a graphics driver with kernel mode setting (KMS).

| GPU | Driver chosen | Desktop |
|---|---|---|
| Intel HD/UHD/Iris/Iris Xe/Arc integrated (Sandy Bridge 2011 → Meteor Lake, Arrow Lake) | `i915kms` (drm-kmod) | Yes |
| Intel Arc (DG2) desktop cards | `i915kms` | Experimental |
| Intel Lunar Lake, Battlemage, Panther Lake | `i915kms` is installed but does not drive them; they need the `xe` driver, which FreeBSD does not have yet | No |
| AMD Radeon GCN 1.2 and newer (R9 285/Fury, RX 400 to 7000, Vega, Ryzen APUs) | `amdgpu` | Yes |
| AMD Radeon RX 9000 (RDNA 4) | `amdgpu` (installed, with a warning) | Probably not yet: newer than FreeBSD's driver. The desktop is still set up, so you can try it |
| AMD Radeon HD 2000 to R9 290 (TeraScale, GCN 1.0/1.1) | `radeonkms` | Yes, slower |
| NVIDIA GeForce 16/20/30/40/50 series (Turing and newer) | `nvidia-driver` (current) | Yes |
| NVIDIA GeForce GTX 750/900/10 series, Titan V (Maxwell, Pascal, Volta) | `nvidia-driver-580` (legacy, last for these GPUs) | Yes |
| NVIDIA Kepler (GTX 600/700) and older | `nvidia-driver-470/390/340/304`; cards older than that get no driver | No, when this card drives the screen (X11-only drivers). On a laptop whose Intel/AMD GPU drives the screen, the desktop runs there and the NVIDIA card stays unused |
| VirtualBox, VMware, QEMU/KVM, Hyper-V, bhyve | none | No: console only |

The NVIDIA branch comes from NVIDIA's own list of device IDs
([lib/nvidia-branches.txt](../lib/nvidia-branches.txt), generated from the
driver's README), so every card gets exactly the driver NVIDIA supports it with.

Laptops with two GPUs (Intel/AMD + NVIDIA/AMD): the desktop runs on the
integrated GPU, which drives the screen; `gpu-run <program>` runs a program on
the other one. On FreeBSD the extra GPU cannot be powered down completely, so
expect shorter battery life than on Windows or Linux. To leave the NVIDIA card
without a driver, set `GPU_DRIVERS="intel"` (or `amd`) in
`/usr/local/etc/freebsd-setup.conf` before installing (in the installer's
answers file) or before running the setup. If the NVIDIA driver is already
installed, also run `doas sysrc kld_list-="nvidia-modeset nvidia-drm"` and
restart. FreeBSD then powers the card down as far as it can; how much battery
that saves has not been measured.

## Other parts

| Part | Works | Doesn't |
|---|---|---|
| Wi-Fi | Intel (`iwlwifi`; the live USB prefers it to `iwm` for the cards both drive, see below), Realtek RTW88/RTW89, many USB adapters; newer MediaTek and Qualcomm chips in FreeBSD 15 | Broadcom (use [wifibox](https://github.com/pgj/freebsd-wifibox) or a USB adapter) |
| Ethernet | Intel, Realtek, most others. The newest Realtek chips need `doas pkg install realtek-re-kmod`, which is not installed automatically (the hardware report says when you need it) | a few very new chips |
| Sound | Intel HDA codecs (Realtek, Conexant, Cirrus...), HDMI/DP audio, USB audio | Intel "Smart Sound"/SOF DSP audio (many 2020+ thin laptops) |
| Touchpad | I2C HID (most laptops since 2015), PS/2 Synaptics/Elantech | |
| Webcam | most USB UVC webcams (`webcamd`) | IPU6 MIPI cameras (Intel 2021+ laptops) |
| Bluetooth | keyboards, mice (manual pairing) | headphones/speakers |
| Fingerprint, IR face login | none | all |
| Sleep | S3 suspend on many Intel laptops; closing the lid suspends | modern standby (S0ix)-only laptops; laptops with an NVIDIA driver installed (lid close does nothing, because resume is unreliable); hibernate |
| Storage | NVMe, SATA in AHCI mode | Intel RST/RAID mode (switch to AHCI) |

### Intel Wi-Fi: iwlwifi rather than iwm

FreeBSD has two drivers for Intel Wi-Fi 7260 to 9560 cards and gives them to
`iwm` by default. Many of these cards learn their channels from the country
they are in; `iwm` uses only the channels the card's own memory marks valid,
so networks on channels 12-13 (allowed in Europe and most of Asia) and on
5 GHz radar channels (52-144) never show up. The live USB stick therefore
uses `iwlwifi` for these cards (and `iwm` when `iwlwifi` cannot drive the
card), and an installation keeps the driver the live system connected with.

### Wi-Fi channels by country

Which Wi-Fi channels may be used depends on the country. FreeBSD uses the
United States' rules unless told otherwise: 2.4 GHz channels 1-11 and no
5 GHz radar channels (52-144), so a network on channel 12 or 13 (allowed
in Europe and most of Asia) or on a radar channel does not show up.

- The live USB stick reads the country that the access points around
  announce (most do) and uses its rules. Each channel counts once, so one
  router with many network names does not outvote the street; on a tie,
  the country that is not the United States wins (many routers are set to
  it at the factory, wherever they are sold).
- An installation keeps the country the live system found when Wi-Fi was
  set up there; otherwise it uses the country of the time zone chosen in
  the installer. Wi-Fi set up only after installing: run
  `doas freebsd-setup network` once, then restart.
- If no access point nearby announces a country, the United States' rules
  stay.

Which rules each country gets is in [lib/wifi-countries.txt](../lib/wifi-countries.txt):
FreeBSD's own, except where Linux's up-to-date list shows that the country
allows more channels (a country, for example, allows 12-13). On a real
card (an Intel Wi-Fi card, `iwlwifi`), networks on channels 13 and 52
appear once the country is set. Its first automatic detection there chose
the United States (one router's six network names outvoted the rest); the
vote per channel that fixes it is tested with recorded scan results
(`tests/wifi-country-test.sh`), not yet on the laptop. If your network is
missing, set the country by hand: on the installer's network page, or
`doas luna-wifi country XX` in a terminal on the live system.

## When the live USB stick starts only the installer

The installer's first page says why (for example, the graphics driver did
not start). Each start of the live system also saves a report on the stick
itself: the folder `LUNALOGS` on its small EFI partition (FAT, named
EFISYS), one file per start, hardware addresses, serial numbers and Wi-Fi
network names removed. Attach the newest file to a bug report. Computers
usually hide an EFI partition; on Linux, `sh tests/stick-logs.sh` in
[lunabsd-iso](https://github.com/nimonht/lunabsd-iso) copies the reports and
shows the newest.

## Machines reported

Add yours with a pull request or an issue (include `freebsd-setup --report`).

| Machine | FreeBSD | Desktop | Notes |
|---|---|---|---|
| QEMU/KVM virtual machine (q35, OVMF) | 15.1 | console only (as expected) | the automated test machine; installer and all setup stages pass |
| a test laptop (an Intel CPU, an Intel GPU + an NVIDIA GPU, an Intel Wi-Fi card Wi-Fi) | 15.1 | live USB: KDE Plasma runs | Intel graphics works (`i915kms`). KDE Plasma needed `plasma6-plasma-integration-qt6` (KWin crashed in Qt without it). Wi-Fi: `iwlwifi` works and finds a user's networks on channels 13 and 52 once the country is right; the automatic country chose US once (fixed: one vote per channel, unconfirmed). Connecting from the live system refused every password (`wpa_passphrase` reading a pipe, fixed; unconfirmed) |
