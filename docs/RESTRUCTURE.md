# Splitting LunaBSD into several repositories, and shipping it as packages

Status (2026-11-26): steps 1 and 2 are done, locally: five repositories
(lunabsd-setup, -installer, -branding, -caelestia, -iso) with their history,
composed into one tree by `tools/compose.sh`, pushed to GitHub on 2026-11-29.
nimonht/LunaBSD is the project's front page (the website,
https://nimonht.github.io/LunaBSD/, which shows this repository's README and
docs) and issue tracker.

Step 3 (2026-11-30): [lunabsd-pkg](https://github.com/nimonht/lunabsd-pkg)
publishes `lunabsd-setup`, `lunabsd-branding` and `lunabsd-caelestia` as
signed catalogues at https://nimonht.github.io/lunabsd-pkg/ (built, installed,
upgraded and removed on FreeBSD 15.1 in its CI); installations switch their
copy of the tree to them (`lib/lunapkg.sh`: the finish stage, and `sysup` on
systems set up before). `lunabsd-settings` is still to do.

Step 4 (2026-12-01): the apps, in Rust with Qt 6 and QML through cxx-qt:
[lunabsd-hello](https://github.com/nimonht/lunabsd-hello) (LunaBSD Hello,
the welcome app) and
[lunabsd-packageinstaller](https://github.com/nimonht/lunabsd-packageinstaller)
(LunaBSD Software). Their root work goes only through `lunabsd-helper`
(`files/helper/`), started by pkexec, one polkit action per verb. lunabsd-pkg
builds them for each package branch, and its tests install them on a fresh
FreeBSD 15.1 and run real actions through pkexec (CI only: not yet on a real
desktop, where the password window shows). The finish stage installs Hello
on desktops. Step 5 is still to do.

It is based on a map
of how the parts of this repository depend on each other, and on FreeBSD's pkg
documentation and source.

## Why

- One repository holds everything: the setup stages, the installer, the
  live ISO, the artwork, the Caelestia build. Working on one part means
  carrying all the others, and CI runs everything for every change.
- Installed systems get a copy of this repository at install time
  (`/usr/local/share/freebsd-setup`) and nothing updates it afterwards. Fixes
  reach new installations only. A package repository of LunaBSD's own solves
  this, and FreeBSD's `pkg` supports exactly that.

## How updates will reach installed systems

An installed LunaBSD gets an extra repository in `pkg`'s configuration,
`/usr/local/etc/pkg/repos/LunaBSD.conf`:

```
LunaBSD: {
  url: "https://nimonht.github.io/lunabsd-pkg/${ABI}/latest",
  signature_type: "pubkey",
  pubkey: "/usr/local/etc/pkg/keys/lunabsd.pub",
  enabled: yes
}
```

(`latest` or `quarterly`: the branch of the system's FreeBSD packages.)
From then on `pkg upgrade` (and `sysup`) checks FreeBSD's repository and
LunaBSD's together; there is nothing else to run. A system installed before
this gets it once with the new tree's finish stage (or a newer `sysup`):
`fetch -qo- https://raw.githubusercontent.com/nimonht/lunabsd-setup/main/bootstrap.sh | sh -s -- zfs finish`.
The rules to keep:

- Our packages are named `lunabsd-*` and never replace a FreeBSD package.
- Packages of scripts and data are architecture-independent
  (`abi: FreeBSD:15:*`) and are built with `pkg create` from a manifest: no
  ports tree, no poudriere. Compiled ones (LunaBSD Hello) are built in a
  FreeBSD virtual machine for the oldest 15.x release in use.
- One catalogue per ABI: a package of another ABI in it makes `pkg update`
  fail for the whole repository.
- The catalogue is signed (`pkg repo DIR rsa:key`); the private key lives
  only in a CI secret; only pushes to `main` or tags are signed, never pull
  requests.
- Hosting: static files. GitHub Pages (deployed from CI with
  `upload-pages-artifact` + `deploy-pages`, so old packages stay out of git
  history; 1 GB per site) is the simplest. The repository can move to an
  organisation later without changing clients if a stable address is used
  from the start (a custom domain, or one Pages site that stays).

## The repositories

The core (`lib/`, `stages/`, `files/`, `install.sh`, `setup.sh`,
`distro.conf`) is one piece: `lib/` is used by six parts and about fourteen
tests through shared shell functions and variables, and everything assumes
one installed directory. Cutting through it would need versioned interfaces
first, so it stays together; the clean cuts are around it.

| Repository | From | Becomes the package | Depends on |
|---|---|---|---|
| `lunabsd-setup` | `setup.sh`, `install.sh`, `bootstrap.sh`, `stages/`, `lib/`, `files/`, `distro.conf`, `tests/` (fixture tests), `docs/` | `lunabsd-setup` (`/usr/local/share/freebsd-setup`, the `freebsd-setup` command) | none |
| `lunabsd-installer` | `installer/` | `lunabsd-installer` (live image only) | `lunabsd-setup` (`install.sh --probe`, `--config`) |
| `lunabsd-branding` | `branding/` | `lunabsd-branding` (wallpapers, logos, boot menu art, KDE About) | none |
| `lunabsd-caelestia` | `caelestia/` | (built on the machine, as now) | `lunabsd-setup` calls it |
| `lunabsd-iso` | `iso/`, `tests/vm/` live tests | the ISO | the others, at pinned versions |
| `lunabsd-settings` | new: the system defaults in `files/` that should keep updating (rc.d services, polkit rules, KDE defaults, power profiles, Date & Time service) | `lunabsd-settings` | none |
| `lunabsd-hello` | new | `lunabsd-hello` | `lunabsd-settings` |
| `lunabsd-pkg` | new | the package repository (CI: build, sign, publish) | all package repositories |

Each split keeps its history (`git filter-repo --path ...`).

### LunaBSD Hello

Rust, as asked, with Qt 6 and QML through cxx-qt: Qt, QML and polkit are
already on the live image (no extra packages), and the installer's QML
design can be shared. cxx-qt has not been tested on FreeBSD by its authors,
so a small test build comes first; if it does not work, gtk4-rs with
libadwaita (used by FreeBSD ports such as audio/songrec; adds about 147 MB to
the live image).

- Root actions go through `pkexec` to a small helper with fixed verbs
  (`upgrade` runs `sysup`, `service-set NAME on|off` from a list,
  `install`/`remove` with checked package names), one polkit action per verb.
  Never a root shell: polkit can only allow or refuse `pkexec bash -c` as a
  whole.
- Progress: `pkg -o EVENT_PIPE=<fifo>` gives JSON events (download, progress
  ticks) for a real progress bar.
- Apps: FreeBSD has no AppStream data, so a curated list (`apps.toml`) with
  names and descriptions from `pkg rquery`.
- Update checker: no systemd timers; cron, switched on and off by the helper.

## Order of work

1. Commit the current work (Wi-Fi country, KDE fixes, live reports) on a
   branch; the split starts from a commit.
2. Split into local repositories side by side in one folder, each with its own
   tests and CI; the ISO build fetches the others at pinned versions
   (a `components.conf` with repository and commit). Nothing is pushed until
   you say so.
3. `lunabsd-pkg`: manifests and CI for `lunabsd-setup`,
   `lunabsd-branding` and `lunabsd-settings`; the signing key; the repository
   file installed by the base stage. Existing installations switch over
   with one `sysup` run.
4. `lunabsd-hello`: the cxx-qt test build, then the app.
5. An organisation on GitHub, when you want one: repositories move with
   their history, and clients keep working if the package repository's
   address stays.
