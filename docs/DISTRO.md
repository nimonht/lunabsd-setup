# What makes a desktop distribution, and where LunaBSD stands

Linux, Linux, Linux and Linux are popular for much the same reasons.
This page lists those reasons, how LunaBSD does each one on FreeBSD, and
what is still missing. It is the project's roadmap.

| What people like | Who does it well | LunaBSD now | Still to do |
|---|---|---|---|
| **Try before installing**: the USB stick starts a full desktop | Linux, Linux, Linux, Linux | Live KDE Plasma from RAM; *Welcome* window with *Try* / *Install* (`iso/`) | Not yet tried on real hardware |
| **It always starts**: a fallback when the graphics driver fails | Linux ("safe graphics"), Linux ("basic graphics") | No driver or a VM: the installer on the firmware framebuffer, with the reason; boot menu *Troubleshooting* (basic graphics, text installer) | |
| **A graphical installer that cannot surprise you** | Linux/an installer, Linux, a setup wizard | Step list, hardware check first, *next to Windows* with a size slider, encryption, summary, explicit tick before erasing; the tested `install.sh` underneath (`installer/`) | Translations of the installer's own text |
| **"What works on my computer?"** before installing | (rare: most distros assume Linux works) | Hardware report on the installer's third page, the same as `freebsd-setup --report` | Report a working/failing machine from the live system in one click |
| **Drivers without thinking** | Linux (*Additional Drivers*), Linux (*Driver Manager*), Linux (`a driver tool`) | Decided from PCI IDs at every live start and in `stages/drivers.sh`; NVIDIA branch per GPU; firmware via `fwget`; `gpu-xorg-config` at every boot | A *Driver Manager* window for switching the NVIDIA branch by hand |
| **Safe updates and undo** | Linux, Linux (snapshots), Linux (Btrfs + Limine snapshots) | ZFS boot environments before each `sysup`, automatic snapshots, `snap files` | An *Update Manager* window (Linux) instead of the terminal command |
| **A welcome app after the first login** | Linux (*Welcome*), Linux (*Hello*), Linux | Live session only | First-login *Welcome*: tour, drivers, updates, help links |
| **Software centre** | All of them | KDE Discover has no catalogue for FreeBSD packages; `pkg` in the terminal | a package tool is in ports; or an AppStream catalogue for FreeBSD's packages |
| **Wi-Fi and Bluetooth in the panel** | All of them (NetworkManager, BlueZ) | Installer: own Wi-Fi page; desktop: NetworkMgr tray icon | A `nmcli`/NetworkManager D-Bus shim on top of `wpa_supplicant`, so Plasma's and Caelestia's own panels work (see CLAUDE.md: shims, not patches) |
| **A recognisable look** | All of them | Its own mark, wordmark and design language ([BRANDING.md](https://github.com/nimonht/lunabsd-branding/blob/main/docs/BRANDING.md)): boot menu art, installer, wallpapers, login screen, *About this System*, fastfetch logo, `os-release` | a boot splash-style boot splash (`boot_mute` + `splash` in loader.conf hides errors, so not yet); SDDM theme |
| **Starts with Secure Boot on** | Linux, Linux, Linux (own Microsoft-signed shim); Linux, another tool (the signed shim + MOK); Linux (a key tool, own keys) | Linux's Microsoft-signed shim starts FreeBSD's loader signed with the computer's own key, confirmed once in MokManager; own keys (with Microsoft's) in Setup Mode ([SECUREBOOT.md](SECUREBOOT.md)) | Not yet started on real hardware. A LunaBSD shim signed by Microsoft (no blue screen at all) needs an organisation and the shim review; FreeBSD's loader does not check the kernel |
| **Its own name** | All of them | LunaBSD. The FreeBSD Foundation's trademark policy does not allow a derived system to call itself FreeBSD | |
| **Regular releases, built by machines** | Linux (6-monthly), Linux, Linux (monthly ISOs) | `iso/build.sh`; GitHub Actions builds and boot-tests the ISO, a tag publishes it | A release every FreeBSD minor release (June, December) plus monthly ISO refreshes |
| **Own package repository** for what upstream lacks | Linux (optimised packages), Linux (its tools) | None: Caelestia is built from source on each machine | A `pkg` repository (poudriere in CI) for Caelestia, the shims and LunaBSD's own tools, so `pkg upgrade` updates them |
| **Install without internet** | Linux, Linux, Linux (offline ISO) | Online install: always the newest packages, small ISO | Optional offline install: copy the live system (`zfs send`) and adjust it |

## Principles (from what went wrong elsewhere)

- **Stock FreeBSD underneath.** No kernel or base-system patches: FreeBSD's
  security advisories and `freebsd-update` apply unchanged.
- **One installer backend.** The text installer and the graphical one run the
  same `install.sh`; the graphical one only asks and shows progress. The
  backend has years of fixes (dual boot, Limine checksums, BitLocker, GELI)
  that a second implementation would have to relearn.
- **Hardware is decided at run time**, never baked into an image: the same
  stick and the same installed disk must work when moved to another machine.
- **Say what does not work.** The README's comparison table and the
  installer's hardware page are part of the product, not fine print.
