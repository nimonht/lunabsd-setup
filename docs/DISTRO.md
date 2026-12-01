# LunaBSD's roadmap: what a desktop needs, and where LunaBSD stands

A desktop distribution is judged on a short list of things: it starts from a
USB stick, it always starts, it installs without surprises, it sets up the
drivers, it updates safely, it has a look of its own. This page lists them,
how LunaBSD does each one on FreeBSD, and what is still missing. It is the
project's roadmap.

| Goal | LunaBSD now | Still to do |
|---|---|---|
| **Try before installing**: the USB stick starts a full desktop | Live KDE Plasma from RAM; *Welcome* window with *Try* / *Install* (`iso/`) | Not yet tried on real hardware |
| **It always starts**: a fallback when the graphics driver fails | No driver or a VM: the installer on the firmware framebuffer, with the reason; boot menu *Troubleshooting* (basic graphics, text installer) | |
| **A graphical installer that cannot surprise you** | Step list, hardware check first, *next to Windows* with a size slider, encryption, summary, explicit tick before erasing; the tested `install.sh` underneath (`installer/`) | Translations of the installer's own text |
| **"What works on my computer?"** before installing | Hardware report on the installer's third page, the same as `freebsd-setup --report` | Report a working/failing machine from the live system in one click |
| **Drivers without thinking** | Decided from PCI IDs at every live start and in `stages/drivers.sh`; NVIDIA branch per GPU; firmware via `fwget`; `gpu-xorg-config` at every boot | A window for switching the NVIDIA branch by hand |
| **Safe updates and undo** | ZFS boot environments before each `sysup`, automatic snapshots, `snap files` | An update window instead of the terminal command |
| **A welcome app after the first login** | Live session only | First-login *Welcome*: tour, drivers, updates, help links |
| **Software centre** | KDE Discover has no catalogue for FreeBSD packages; `pkg` in the terminal | A graphical package manager from FreeBSD's ports, or an AppStream catalogue for FreeBSD's packages |
| **Wi-Fi and Bluetooth in the panel** | Installer: own Wi-Fi page; desktop: NetworkMgr tray icon | A `nmcli`/NetworkManager D-Bus shim on top of `wpa_supplicant`, so Plasma's and Caelestia's own panels work (see CLAUDE.md: shims, not patches) |
| **A recognisable look** | Its own mark, wordmark and design language ([BRANDING.md](https://github.com/nimonht/lunabsd-branding/blob/main/docs/BRANDING.md)): boot menu art, installer, wallpapers, login screen, *About this System*, fastfetch logo, `os-release` | A boot splash (`boot_mute` + `splash` in loader.conf hides errors, so not yet); SDDM theme |
| **Starts with Secure Boot on** | A Microsoft-signed shim (shim 16.1-7) starts FreeBSD's loader signed with the computer's own key, confirmed once in MokManager; own keys (with Microsoft's) in Setup Mode ([SECUREBOOT.md](SECUREBOOT.md)) | Not yet started on real hardware. A LunaBSD shim signed by Microsoft (no blue screen at all) needs an organisation and the shim review; FreeBSD's loader does not check the kernel |
| **Its own name** | LunaBSD. The FreeBSD Foundation's trademark policy does not allow a derived system to call itself FreeBSD | |
| **Regular releases, built by machines** | `iso/build.sh`; GitHub Actions builds and boot-tests the ISO, a tag publishes it | A release every FreeBSD minor release (June, December) plus monthly ISO refreshes |
| **Own package repository** for what upstream lacks | None: Caelestia is built from source on each machine | A `pkg` repository (poudriere in CI) for Caelestia, the shims and LunaBSD's own tools, so `pkg upgrade` updates them |
| **Install without internet** | Online install: always the newest packages, small ISO | Optional offline install: copy the live system (`zfs send`) and adjust it |

## Principles

- **Stock FreeBSD underneath.** No kernel or base-system patches: FreeBSD's
  security advisories and `freebsd-update` apply unchanged.
- **One installer backend.** The text installer and the graphical one run the
  same `install.sh`; the graphical one only asks and shows progress. The
  backend has years of fixes (dual boot, Limine checksums, BitLocker, GELI)
  that a second implementation would have to relearn.
- **Hardware is decided at run time**, never baked into an image: the same
  stick and the same installed disk must work when moved to another machine.
- **Say what does not work.** The README's *Is LunaBSD right for you?* table
  and the installer's hardware page are part of the product, not fine print.
