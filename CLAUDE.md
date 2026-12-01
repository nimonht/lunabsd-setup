# LunaBSD: lunabsd-setup, the core (split from nimonht/LunaBSD, formerly FreeBSD-setup)

LunaBSD lives in several repositories (docs/RESTRUCTURE.md), each owning one
place in a single tree that the live system and installations keep at
`/usr/local/share/freebsd-setup`:

| Repository | Place in the tree | What |
|---|---|---|
| `lunabsd-setup` (this one) | the root | `setup.sh`, `install.sh`, `bootstrap.sh`, `stages/`, `lib/`, `files/`, `distro.conf`, the fixture tests, the docs |
| `lunabsd-installer` | `installer/` | the graphical installer (PyQt6 + QML), `luna-wifi` |
| `lunabsd-branding` | `branding/` | all artwork (`make-art.py`) |
| `lunabsd-caelestia` | `caelestia/` | builds the Caelestia shell from source |
| `lunabsd-iso` | (builds the ISO from the tree) | the live ISO and its tests |

`components.conf` names the other repositories and versions;
`sh tools/compose.sh DEST` assembles the tree (from checkouts next to this one,
`../lunabsd-installer` etc., when there are any; otherwise from GitHub), and
`sh tools/compose.sh --in-place` adds the missing parts to this checkout.
Code here must keep working when a part is missing (say how to add it).
`lib/` is shared with the other parts at run time: its functions and
variables are an interface (`lib/wifi.sh`, `lib/redact.sh`, `lib/live.sh` are
used by `lunabsd-iso`; `install.sh --probe`, `--config`, `--run-id`,
`--consume-config`, `--status`, `--stop` and `--cleanup DISK` by
`lunabsd-installer`, `--stop` also by lunabsd-iso's `luna_live` at shutdown).
The run protocol (the state directory `/var/run/luna-install`: `status`,
`out`, `result`, `refused.ID`; the `busy` and `stale` probe lines) is written
down in lunabsd-installer's CLAUDE.md; tests/install-state-test.sh and the
installer's tests keep both sides in step.

The repository was renamed; the project's internal name was not. The
`freebsd-setup` command, `/usr/local/share/freebsd-setup`, the saved answers
and log, and the marker `Written by FreeBSD-setup` stay as they are: installed
systems depend on them.

LunaBSD is a desktop distribution of FreeBSD 15: a live ISO (KDE Plasma from
RAM, lunabsd-iso), a graphical installer (lunabsd-installer, PyQt6 + QML), and the setup
that turns FreeBSD into a desktop (`setup.sh`, `stages/`): KDE Plasma and/or
Hyprland with the Caelestia shell. Underneath it is stock FreeBSD: no kernel
or base patches, only packages, scripts and small compatibility shims. The
text installer (`install.sh`) still runs from FreeBSD's own install media
(`bootstrap.sh`); the graphical installer runs that same `install.sh`.

The goal is a friendly, preconfigured FreeBSD desktop that works out of the box
([docs/DISTRO.md](docs/DISTRO.md) is the roadmap). What does not work, and
why, is in the README's *Is LunaBSD right for you?* table and
[docs/HARDWARE.md](docs/HARDWARE.md); keep both true when behaviour changes.
Many desktop-side pieces (power profiles, Date & Time, lock before suspend,
the Caelestia lock screen) have run in a VM over D-Bus and SSH but not yet on
a real screen.

## Layout

| Path | What it is |
|---|---|
| `distro.conf` | The distribution's name, version, FreeBSD release, live package branch, ISO label. Everything reads it; renaming happens here. |
| `components.conf`, `tools/compose.sh` | The other repositories of the tree, and assembling it (above). |
| `lib/branding.sh` | Installs the artwork of `branding/` (lunabsd-branding; also `stages/branding.sh`). |
| `bootstrap.sh` | The one-liner entry: downloads the repo, runs `install.sh` on the live USB or `setup.sh` on an installed system. `FBS_REF=<branch>` picks a branch. |
| `install.sh` | Guided installer (ZFS, whole disk or next to other systems, optional GELI). Ends by running `setup.sh --chroot` inside the new system. |
| `setup.sh` | Runs the stages in `stages/` in order. `setup.sh STAGE...` runs only some. |
| `stages/*.sh` | One concern each (drivers, desktop, kde, hyprland, caelestia, ...). Sourced, not executed. |
| `lib/hw.sh` | Hardware detection (the `HW_*` variables) and the hardware report. |
| `lib/secureboot.sh`, `lib/secureboot.py`, `files/bin/secureboot` | Secure Boot ([docs/SECUREBOOT.md](docs/SECUREBOOT.md)): firmware state, this computer's keys, signing FreeBSD's loader (with an `.sbat` section), shim on the EFI partition, the MOK request, Setup Mode enrollment with Microsoft's certificates (`files/secureboot/microsoft/`). |
| `lib/common.sh` | Helpers: `pkg_install`, `pkg_try`, `svc`, `kld_add`, `loader_set`, `sysctl_set`, `say`, `warn`. |
| `lib/wizard.sh`, `lib/ui.sh` | Questions, and how answers resolve into `WANT_KDE`, `DISPLAY_MANAGER`, ... |
| `files/` | Files installed onto the system: helper commands in `files/bin`, rc scripts in `files/rc.d`, configs. |
| `caelestia/` | (lunabsd-caelestia) Builds the Caelestia shell from source for FreeBSD, with shims for Linux-only pieces. |
| `tests/` | Fixture-based tests (run anywhere), a QEMU end-to-end installer test and a development VM. |

## Rules that are easy to break

- **One installer backend.** The graphical installer only asks questions and
  shows progress; `install.sh --probe` tells it the facts and
  `install.sh --config FILE --yes` does the work. Never reimplement a disk,
  boot or encryption decision in Python or QML; extend `--probe` instead.
  Validation in `backend.py` mirrors `install.sh` (tests check it).
- **The live ISO decides hardware at boot** (lunabsd-iso: `live/luna_live`), like the
  installed system; nothing hardware-specific is baked into the image.
- **The name "FreeBSD" is a trademark**: user-facing identity is
  `$DISTRO_NAME` from `distro.conf`. FreeBSD's own technical names stay
  (`/EFI/freebsd`, the `FreeBSD` firmware entry, `freebsd-update`).
- **POSIX `sh` only** (FreeBSD `/bin/sh`), tabs for indentation. No bashisms;
  `local` is the one tolerated extension. CI runs ShellCheck with `-s sh`.
- **Two targets.** `FBS_TARGET=live` is a running system; `FBS_TARGET=chroot` is a
  system being installed, where nothing can be started or loaded. Use
  `is_live`/`is_chroot` and the helpers (`svc`, `kld_now`, `sysctl_set`) that
  already respect this. A stage that only works live is a bug: the normal path
  is the installer, which runs every stage in a chroot.
- **Every stage must be safe to run again**, and must end with `true` (the
  stages are sourced under `set -e`).
- **Never overwrite the user's own files.** Files this project writes carry the
  marker `Written by FreeBSD-setup`; only those are replaced or removed.
- **Decide from the hardware at run time, not at install time**, when the
  hardware can change (see `files/bin/gpu-xorg-config`, run at every boot).
- **Linux-only interfaces are bridged with shims, not patched out one caller at
  a time.** Existing examples: `files/bin/brightnessctl`,
  `caelestia/libsensors-shim/`. Prefer one shim at the interface the desktops
  already speak (a D-Bus name, a CLI) so KDE and Caelestia both work unmodified.
- **A control that cannot work must not be shown broken.** Make it work, replace
  it with the FreeBSD-native tool, or hide it.
- **User-facing text is for non-experts**: plain words, say what to do next.
- **Do not claim something works unless it ran.** Say what was tested and where
  (fixture, VM, real hardware). The project's worst bugs so far were code paths
  that had never run on real hardware.

## Testing

```sh
sh tests/run.sh                 # hardware detection against recorded machines
sh tests/config-test.sh         # wizard answers -> stages and login screen
sh tests/gpu-config-test.sh     # X11 graphics config per machine
sh tests/power-profiles-test.sh # power-profiles D-Bus service (needs python3-gobject, dbus)
sh tests/limine-test.sh         # never edit a checksum-protected limine.conf
sh tests/pkg-retry-test.sh      # broken package downloads are retried
sh tests/efiboot-test.sh        # reading efibootmgr -v (FreeBSD 15 and later layouts)
sh tests/timedate-test.sh       # timedate1 D-Bus service for KDE's Date & Time (needs python3-gobject, dbus)
sh tests/live-test.sh           # live USB: which graphics driver / why only the installer, per machine
sh tests/wifi-country-test.sh   # Wi-Fi country: from access points' Country IE, time zone; the per-country table
sh tests/wifi-menu-test.sh      # text installer's Wi-Fi menu on LunaBSD media (luna-wifi), scripted answers
sh tests/redact-test.sh         # reports hide MAC addresses, serials, Wi-Fi names, passwords (lib/redact.sh)
sh tests/install-state-test.sh  # install.sh: status file, --status, the lock, leftovers of unfinished installs (stand-in disk tools)
sh tests/lunapkg-test.sh        # LunaBSD.conf and the key, the switch of the tree to LunaBSD's packages (stand-in pkg)
sh tests/helper-test.sh         # lunabsd-helper (the apps' root half): fixed verbs, checked names, protected packages (stand-ins)
python3 tests/secureboot-test.py # PE .sbat, signature lists, MOK request, authenticated variables (vs efitools, sbsigntool)
sh tests/secureboot-sh-test.sh  # lib/secureboot.sh against a pretend firmware (keys, chain, MOK request, Setup Mode)
shellcheck -s sh -S warning -e SC1090,SC1091,SC2034,SC2154,SC3043 \
  setup.sh install.sh bootstrap.sh lib/*.sh stages/*.sh files/bin/* files/rc.d/* files/helper/lunabsd-helper \
  tests/*.sh tests/vm/*.sh tools/*.sh files/shell/fbs-terminal-greeting
shellcheck -s bash -S warning files/shell/bash.bashrc
sh tests/vm/run-iso-test.sh FreeBSD-15.1-RELEASE-amd64-disc1.iso tests/install-erase-kde.conf
```

Everything but the last line runs on Linux, as CI does. The last one installs
FreeBSD in QEMU through the serial console (slow: mostly package downloads); it
proves the installer and stages finish, not that the desktop works: a plain
QEMU guest has no KMS graphics. On a host whose OVMF files are in
`/usr/share/edk2/x64/`, pass
`OVMF_CODE=/usr/share/edk2/x64/OVMF_CODE.4m.fd OVMF_VARS=/usr/share/edk2/x64/OVMF_VARS.4m.fd`.

The other repositories have their own tests: the installer's logic and page
rendering (`lunabsd-installer`), the live ISO build, the live session in QEMU,
Secure Boot with OVMF and the live system's Intel Wi-Fi choice
(`lunabsd-iso`). They run against a composed tree (`tools/compose.sh`).

On FreeBSD only: `sh tests/ui-test.sh` (installer dialogs, real key presses)
and `sh tests/as-user-test.sh USER` (as root, from a terminal).

For work on stages and services, `tests/vm/dev-vm.sh` keeps an installed image
as a read-only base and boots throwaway overlays with SSH on 127.0.0.1:2222
(`base`, `start`, `ssh`, `sync`, `stop`, `reset`; see its header). On real
hardware, `tests/desktop-probe.sh`, run inside a desktop session, records what
the desktop can see (power, sensors, sleep, D-Bus services, logs) with
addresses and serials removed.

New hardware logic gets a fixture: `sh tests/collect-fixture.sh NAME` on the
machine records it into `tests/fixtures/NAME/`.

To try a branch on an installed FreeBSD machine:

```sh
fetch -qo- https://raw.githubusercontent.com/nimonht/lunabsd-setup/BRANCH/bootstrap.sh | FBS_REF=BRANCH sh -s -- STAGE...
```

## Facts worth knowing before changing things

- The live ISO boots a ramdisk that copies `luna/system.zfs` into a ZFS pool
  `lunalive` in memory and re-roots into it. Reading the
  system from the stick instead does not work: `reboot -r` force-unmounts
  everything except init's temporary copy (sys/kern/kern_shutdown.c,
  kern_reroot), so it needs RAM of about the image size (4 GB minimum).
  `install.sh` treats a `lunalive` root as live media and never offers the
  disk carrying the `iso9660/$ISO_LABEL` label.
  The ramdisk's and the start scripts' messages appear on the screen only
  (the video console is primary), never on a serial line: tests log in on
  the serial console and check the result (`/var/run/luna-live/`).
- Real-hardware starts of the live stick report themselves: the live system
  keeps nothing, so lunabsd-iso's `live/luna-live-report` writes a report (driver
  attempt, modules, Plasma's log, dmesg; addresses and serials removed) to
  `LUNALOGS/` on the EFI partition of the stick it started from, never to
  any other disk. Read it from Linux with `sh tests/stick-logs.sh` after
  rebooting. Every graphics module in the image loads (links) in QEMU
  (run-live-test.sh checks it); whether a driver attaches to a real card
  (firmware present, the right DRM version for the chip) only the
  hardware report shows.
- The live image's package list is hand-picked (lunabsd-iso: `packages.txt`), not
  the `plasma6-plasma` meta package installations get. It must include
  `plasma6-plasma-integration-qt6`: without KDE's platform theme plugin Qt
  falls back to its built-in KDE theme, which with Qt 6.11 crashes KWin
  before it prints a line (signal 11 in `QKdeTheme::createKdeTheme`). The
  fallback test in run-live-test.sh checks that KWin logged anything.
- Wi-Fi country (`lib/wifi.sh`): ifconfig gives every new wlan FCC/US
  (channels 1-11, no 5 GHz radar channels) unless `create_args_wlanN`
  says otherwise, so networks on 12-13 or 52-144 stay invisible abroad.
  The live system reads the country access points announce (Country IE,
  `ifconfig -v wlanN list scan`, on a temporary wlan99 with roaming
  manual; one vote per channel and country, since one router with six
  network names once outvoted the whole street; a tie goes to the country
  that is not US, many routers' factory setting) and creates wlan0 with
  `country XX regdomain YY`, country FIRST
  (the other order silently keeps the country's own domain). The probe
  listens with FreeBSD's default (FCC) channels: FreeBSD has no
  "listen-only everywhere" domain (its ROW is narrower than FCC), so access
  points on 12-13 cannot vote. Installations take the country from the time
  zone (`zone.tab`). The domain per country is `lib/wifi-countries.txt`
  (generated by `lib/wifi-countries.py` from the wireless-regdb regulatory
  database): FreeBSD's own unless another FreeBSD domain gives more channels
  while staying inside the country's rules in every mode and width, listening
  only where the country requires it, and with no more power than the country
  or stock FreeBSD allow ("-": FreeBSD's own). For
  example `BR` and `CA` get `APAC`, which allows channels 1-13.
- Wi-Fi passwords go to wpa_supplicant exactly as typed (`luna-wifi
  connect`, a quoted psk; 64 hex digits as the key): it knows WPA's rules.
  Never pre-check them, and never pipe them into `wpa_passphrase`: since
  hostap 2.11 (FreeBSD 15) it reads stdin only from a terminal and fails
  otherwise ("tcgetattr: Inappropriate ioctl"), which once refused every
  password with "must be 8 to 63 characters".
- Intel Wi-Fi 7260-9560: the live system blocks `if_iwm` in devmatch and
  uses `iwlwifi` (`luna_live_wifi`; `iwm` only when `iwlwifi` makes no
  device). `iwm` ignores the channels "LAR" cards get by country, so it
  never scans channels 12-13 or 5 GHz DFS channels. `stages/network.sh`
  keeps `iwlwifi` on installations whose rc.conf names `wlans_iwlwifi*`.
- `drm-kmod` and `nvidia-drm-kmod` are separate meta packages and have
  pointed at different DRM versions (6.12 and 5.15), which conflict. The ISO
  build and `stages/drivers.sh` install NVIDIA's module for drm-kmod's version
  (`nvidia-drm-612-kmod`).
- `lunabsd_osrelease` (rc.d) rewrites `/var/run/os-release` after FreeBSD's
  `os-release` script: `ID=lunabsd`, `ID_LIKE=freebsd`, FreeBSD's version in
  `FREEBSD_VERSION` and `PRETTY_NAME`.
- **An installation never runs unseen, and never leaves half a system.**
  install.sh takes a lock (lockf on /var/run/freebsd-install.lock, re-running
  itself under it); a second one is refused. Every way it can end (a stop,
  the graphical installer's window closing: SIGPIPE, a hang-up, shutdown)
  goes through `cleanup()`, which must survive a dead stdout (FreeBSD sh runs
  no EXIT trap when killed by an untrapped signal). The boot menus are changed
  last (`do_boot` after the desktop stage), so a stop never leaves an entry
  pointing at nothing; `PHASE=finished` (set at the end of `do_finish`) is
  what keeps a finished system from being removed. Leftovers of a run that
  was killed outright: `stale_parts` (only `fbsd-zfs*`/`fbsd-swap*` whose pool
  still has the user property `lunabsd:installing=yes`, set by `zpool create`
  and taken away by `do_finish`: never the `@installed` snapshot alone, which
  users delete; imported read-only to check; encrypted ones and pools with no
  mark are "unknown" and never touched). `fstyp` needs `-u` to report zfs and
  geli at all. Firmware changes that cannot be undone (Secure Boot keys in
  Setup Mode, shim's key request) come after `PHASE=finished` (`sb_firmware`).
  `--stop` signals only a process the status names that is running `install.sh`,
  and only waits when the run is already cleaning up (`cleaning=stop|failure`). "Busy" is
  the lock (asked three times: a check holds it for a moment) or that process
  alive: lockf can die (SIGHUP) before the installation it started.
  Tested on the live system in QEMU: stop, broken pipe, kill -9,
  a finished install left alone, an unmarked pool kept, `shutdown -p now`
  during the desktop stage (after the restart: the table as before, no
  `EFI/freebsd`, no FreeBSD firmware entry), and the power cut during it
  (the next start lists both partitions as unfinished; `--cleanup` removes them).
- FreeBSD's `py312-qt6-pyqt` 6.11.0 with Qt 6.11.2+ loses every
  `pyqtSlot(result=...)` value (QML gets undefined: PyQt6 6.11.0 carries an
  older copy of Qt's private QMetaMethodBuilder layout): the graphical
  installer must not use slot return values. pip's
  PyQt6 6.11.0 wheels do not show it (another compiler); only the ISO does.
- The installed copy of this repo lives in `/usr/local/share/freebsd-setup`;
  `freebsd-setup` is a symlink to its `setup.sh`. Saved answers:
  `/usr/local/etc/freebsd-setup.conf`. Log: `/var/log/freebsd-setup.log`.
- **LunaBSD's own packages** (nimonht/lunabsd-pkg, https://nimonht.github.io/lunabsd-pkg/:
  `lunabsd-setup`, which brings `lunabsd-branding` and `lunabsd-caelestia`):
  `lib/lunapkg.sh` writes `LunaBSD.conf` (marker; the branch follows
  FreeBSD.conf's) and `files/pkg/lunabsd.pub`, and switches the plain copy of
  the tree to the packages, in the finish stage and in `sysup` (systems set up
  before). Never during the stages: base.sh's `pkg update` would die when that
  repository is down. Measured with pkg 2.9.0: an unreachable repository makes
  `pkg update` exit 1 (install/upgrade go on); a bad signature drops the
  repository but `pkg update` exits 0 (check what it offers, `pkg rquery -r
  LunaBSD`); a file installed over one no package had is kept as FILE.pkgsave
  (so the copy is moved aside first). A copy newer than the package
  (`TREE_VERSION`, written by `tools/compose.sh` as lunabsd-pkg numbers
  versions: `DISTRO_VERSION.COMMITS COMMIT`) is never swapped for it.
  Nor is a copy pinned by hand (`TREE_PINNED`: bootstrap.sh with another
  `FBS_REF`/`FBS_REPO`). A shallow clone writes no `TREE_VERSION` (it would
  count 1). `sysup` re-runs `lunapkg_configure` every time, so a new key
  reaches systems: a key in `files/pkg/retired/` may be replaced, nobody
  else's. LunaBSD.conf is written only for an ABI in `DISTRO_PKG_ABIS`
  (elsewhere pkg update would fail every time). base.sh: only FreeBSD's
  repository must answer `pkg update`, and `lunapkg_hold` keeps lunabsd-*
  out of its `pkg upgrade` (setup.sh runs from that tree; sysup upgrades
  them). The switch happens only when finish is the run's last stage.
  tar's `--exclude` is not anchored (bsdtar drops `files/caelestia` for
  `--exclude ./caelestia`): pick paths with `find -path ... -prune`.
  Tested: tests/lunapkg-test.sh; the switch for real on the live ISO, and
  inside a full installation in QEMU (finish stage in the chroot: three
  packages, `pkg check` clean, no FILE.pkgsave); the version gate keeping a
  newer ISO tree in QEMU.
  The commands the stages copy
  (`sysup`, `snap`, ... in /usr/local/{s,}bin) are still copies: a package
  update reaches them only when their stage runs again.
- **LunaBSD's apps** (lunabsd-pkg builds them, per package branch, against
  that branch's Qt): the finish stage installs `lunabsd-hello` and
  `lunabsd-packageinstaller` on desktops (`lunapkg_apps`, whichever the
  repository offers; they bring `lunabsd-helper`, the package of
  `files/helper/`, which nothing else installs), and writes the XDG
  autostart entry `files/desktop/lunabsd-hello.desktop` (marker). Hyprland
  runs no XDG autostart: `hypr-user.lua` (Caelestia) runs `lunabsd-hello
  --autostart`, which quits at once when "Show at start" is off (the user's
  `~/.config/autostart` entry, `Hidden=true`, wins over ours). Plain
  Hyprland (no Caelestia) starts no polkit agent, so pkexec cannot ask for a
  password there (Hello says so). A service the helper switches on is a
  daemon that keeps whatever it was given as output open for as long as it
  runs: the helper sends service output through a file, and the apps stop
  reading at the helper's `done` line. `lunabsd-helper` must not depend on
  `lunabsd-setup`: installing the apps would then put the package over a
  plain copy newer than it.
- **Never change another system's boot files unless it is known to be safe.**
  Limine can enroll a checksum of `limine.conf` into its binary (some Linux
  systems do by default); any change then stops Limine from starting.
  `limine_locked` (lib/common.sh) checks this; test with
  `DISK_SETUP=dualboot LIMINE_ENROLL=yes ... tests/install-alongside-limine.conf`.
- KDE Plasma does not start from SDDM on FreeBSD (seen on real hardware):
  KWin gets the graphics card only through ConsoleKit2 (`kwin_core: Could
  not determine the active graphical session` otherwise), and ConsoleKit2
  gives devices only to the session of the console on screen; SDDM's
  sessions have no console. Installed KDE uses ly (a session on the console
  it shows); the live stick logs the user in on ttyv0 and starts Plasma
  from `~/.profile` (lunabsd-iso: `live/luna-plasma`, falling back to the installer).
- KDE Plasma in FreeBSD packages is Wayland-only (6.8 on "latest", 6.7.5 on
  "quarterly", which KDE-only installs from the text installer use; the
  graphical installer asks, "latest" by default). SDDM (X11) is still used
  for the live stick's installer-only session.
- Hyprland + Caelestia need the `latest` package branch; KDE alone uses
  `quarterly`. Kernel modules come from the `FreeBSD-ports-kmods` repository
  matching the minor release.
- There is no systemd, logind, NetworkManager, BlueZ, UPower power profiles,
  udev or cgroups. ConsoleKit2, seatd, devd, `libudev-devd` and UPower (battery
  only) exist. Most "missing feature" reports trace back to one of these.
- What the desktops actually call, read from source (Plasma 6.8.3, Quickshell
  0.3.2, Caelestia shell v2.5.0; recheck when these change):
  - Power profiles: PowerDevil and Quickshell read only
    `org.freedesktop.UPower.PowerProfiles` (our `files/power-profiles/`). Do
    not add a D-Bus activation file for it: PowerDevil treats an activatable
    name as supported, and dbus-daemon stalls 25 s when the service exits.
  - Caelestia's network panel runs `nmcli` (`services/Nmcli.qml`) and reads
    `/sys/class/net`; its Bluetooth panel uses BlueZ over D-Bus through
    Quickshell. Its session and launcher actions go to login1 unless the
    command is not one of the names it intercepts, which is why
    `files/caelestia/shell.json` uses full commands. A JSON array in
    `shell.json` replaces the whole default list.
  - KDE: `plasma-nm`, `bluez-qt` and `bluedevil` are not in ports, so Plasma
    has no network or Bluetooth applet (NetworkMgr is the tray tool).
    `networkmanager-shim` is a build-time stub with no daemon. System
    Monitor's Processes page uses sysctl and works; the Applications page
    needs cgroups and cannot. ksystemstats has no lm-sensors plugin, and its
    GPU page only sees NVIDIA cards (`nvidia-smi`). Discover has no AppStream
    catalogue for FreeBSD's package repositories.
- Secure Boot ([docs/SECUREBOOT.md](docs/SECUREBOOT.md)): a
  Microsoft-signed shim (shim 16.1-7, signed by the 2011 and 2023 UEFI CAs,
  pinned by SHA-256) starts FreeBSD's `loader.efi` as `grubx64.efi`, signed
  with the computer's own key (`/var/db/lunabsd-secureboot`) that the user
  confirms once in MokManager; the live USB's loader is signed with a
  one-time key per build (private half deleted after signing; `SB_KEY`/
  `SB_CERT` to keep one, never in the repository). shim refuses a
  second stage without an `.sbat` section. In Setup Mode the computer's keys
  are enrolled with Microsoft's, appended, never replacing what is there.
  FreeBSD's loader does not verify the kernel. Changing a signed loader
  needs `secureboot refresh` (`sysup` runs it).
- Hibernate (S4) does not exist on FreeBSD amd64 (only S4BIOS, which almost no
  machine has); never offer it. `zzz` is suspend to RAM.
- `dmesg` needs root: `stages/security.sh` sets
  `security.bsd.unprivileged_read_msgbuf=0`. Write `doas dmesg` in user docs.
- The login shell is never changed. fish as login shell breaks `as_user`
  (`su -c` with `PATH=...`); zsh as login shell drops `~/.profile` from
  desktop sessions. Terminal styles run inside the terminal app only.
- Caelestia is built from source; `pkg upgrade` does not update it.
  `doas freebsd-setup caelestia` rebuilds the newest release tag and
  refreshes the dotfiles (upstream `main`). `sysup` says when the packages it
  was built against have changed.
