# lib/lunapkg.sh - LunaBSD's package repository (nimonht/lunabsd-pkg) on this
# system: its key and LunaBSD.conf, and the switch from the plain copy of the
# tree that installations get to the packages (lunabsd-setup, which brings
# lunabsd-branding and lunabsd-caelestia), so that pkg upgrade updates it;
# and LunaBSD's desktop apps (lunapkg_apps).
# Sourced by stages/finish.sh and files/bin/sysup; needs only sh and pkg.
# LUNAPKG_ROOT (tests only) is put in front of every system path.
#
# What pkg does (measured on FreeBSD 15.1, pkg 2.9.0, lunabsd-pkg's tests):
# - a repository that cannot be reached makes `pkg update` exit 1, while
#   `pkg install` and `pkg upgrade` go on with the others;
# - a catalogue with a bad or no signature is dropped ("Invalid signature,
#   removing repository") but `pkg update` still exits 0: whether the
#   repository is usable shows only in what it offers afterwards;
# - a file pkg installs over that no package had is kept as FILE.pkgsave.

LUNAPKG_CONF=${LUNAPKG_ROOT:-}/usr/local/etc/pkg/repos/LunaBSD.conf
LUNAPKG_KEY=${LUNAPKG_ROOT:-}/usr/local/etc/pkg/keys/lunabsd.pub
LUNAPKG_FREEBSD_CONF=${LUNAPKG_ROOT:-}/usr/local/etc/pkg/repos/FreeBSD.conf
LUNAPKG_CMD=${LUNAPKG_ROOT:-}/usr/local/sbin/freebsd-setup

# lunapkg_configure TREE   the key and LunaBSD.conf, from TREE (files/pkg/,
# distro.conf's DISTRO_PKG_URL and DISTRO_PKG_ABIS). Runs at every sysup, so
# that a new key reaches systems. Only where the repository has a catalogue
# for this system (anywhere else pkg update would fail as a whole, every
# time); a LunaBSD.conf of ours that no longer fits (another release or
# architecture) is removed. The package branch follows FreeBSD.conf's
# (stages/base.sh). The key there is replaced when it is LunaBSD's current or
# a retired one (files/pkg/retired/*.pub), also when LunaBSD.conf is the
# user's own; someone else's key or LunaBSD.conf is kept (return 1).
lunapkg_configure() {
	_lt=$1
	_lurl=$(sed -n 's/^DISTRO_PKG_URL="\([^"]*\)".*/\1/p' "$_lt/distro.conf")
	_labis=$(sed -n 's/^DISTRO_PKG_ABIS="\([^"]*\)".*/\1/p' "$_lt/distro.conf")
	[ -n "$_lurl" ] && [ -f "$_lt/files/pkg/lunabsd.pub" ] || return 1
	_labi=$(pkg config abi 2> /dev/null)
	case " $_labis " in
	*" $_labi "*) ;;
	*)
		if [ -f "$LUNAPKG_CONF" ] && grep -q 'Written by FreeBSD-setup' "$LUNAPKG_CONF"; then
			rm -f "$LUNAPKG_CONF"
		fi
		echo "LunaBSD's package repository has no packages for ${_labi:-this system}"
		return 1
		;;
	esac
	_lbr=quarterly
	grep -qs '/latest"' "$LUNAPKG_FREEBSD_CONF" && _lbr=latest
	_lours=no
	if [ ! -e "$LUNAPKG_KEY" ] || cmp -s "$LUNAPKG_KEY" "$_lt/files/pkg/lunabsd.pub"; then _lours=yes; fi
	for _lk in "$_lt"/files/pkg/retired/*.pub; do
		[ -f "$_lk" ] && cmp -s "$LUNAPKG_KEY" "$_lk" && _lours=yes
	done
	if [ "$_lours" = no ]; then
		echo "kept the key that is already in $LUNAPKG_KEY"
		return 1
	fi
	mkdir -p "$(dirname "$LUNAPKG_KEY")" "$(dirname "$LUNAPKG_CONF")"
	install -m 644 "$_lt/files/pkg/lunabsd.pub" "$LUNAPKG_KEY"
	if [ -e "$LUNAPKG_CONF" ] && ! grep -q 'Written by FreeBSD-setup' "$LUNAPKG_CONF"; then
		echo "kept your own $LUNAPKG_CONF"
		return 1
	fi
	cat > "$LUNAPKG_CONF" <<EOF
# Written by FreeBSD-setup: LunaBSD's own packages (lunabsd-*), signed with
# the key in $LUNAPKG_KEY. The branch follows FreeBSD.conf's.
# To switch it off for good: change "yes" below to "no" and delete the first line.
LunaBSD: {
  url: "$_lurl/\${ABI}/$_lbr",
  signature_type: "pubkey",
  pubkey: "$LUNAPKG_KEY",
  enabled: yes
}
EOF
	return 0
}

# lunapkg_enabled   LunaBSD.conf is there and not switched off (comments
# do not count)
lunapkg_enabled() {
	[ -f "$LUNAPKG_CONF" ] &&
		! sed 's/#.*//' "$LUNAPKG_CONF" | grep -Eiq 'enabled:[[:space:]]*"?(no|false|off)'
}

# lunapkg_ready   the repository answers and its catalogue is signed with
# our key: it offers lunabsd-setup.
lunapkg_ready() {
	pkg update -r LunaBSD > /dev/null 2>&1 || true
	[ -n "$(pkg rquery -r LunaBSD '%n' lunabsd-setup 2> /dev/null)" ]
}

# lunapkg_hold / lunapkg_release   keep LunaBSD's installed packages as they
# are while stages/base.sh upgrades everything else: setup.sh runs from that
# tree (its libraries are loaded, its stages not yet), so it must not change
# under it; sysup upgrades them. What was held is noted in LUNAPKG_HELD, so
# that sysup releases it even when the run that held it was interrupted.
LUNAPKG_HELD=${LUNAPKG_ROOT:-}/var/db/lunabsd-pkg-held
lunapkg_hold() {
	_lh=""
	for _lp in lunabsd-setup lunabsd-branding lunabsd-caelestia; do
		pkg info -e "$_lp" 2> /dev/null || continue
		[ "$(pkg query '%k' "$_lp" 2> /dev/null)" = 1 ] && continue
		_lh="$_lh $_lp"
	done
	[ -n "$_lh" ] || return 0
	mkdir -p "$(dirname "$LUNAPKG_HELD")"
	echo "$_lh" >> "$LUNAPKG_HELD"
	# shellcheck disable=SC2086 # one word per package
	pkg lock -y -q $_lh > /dev/null 2>&1 || true
}
lunapkg_release() {
	[ -f "$LUNAPKG_HELD" ] || return 0
	# shellcheck disable=SC2046 # one word per package
	pkg unlock -y -q $(cat "$LUNAPKG_HELD") > /dev/null 2>&1 || true
	rm -f "$LUNAPKG_HELD"
}

# lunapkg_switch TREE [LOG]   the plain copy at TREE becomes the packages'.
# The packages are downloaded first; then the copy is moved aside (else pkg
# keeps each file it replaces as FILE.pkgsave) and removed once the packages
# are in (the snapshot or boot environment taken before still has it); if
# they cannot be installed, it comes back as it was. Nothing to do when
# lunabsd-setup is installed already (return 0) or the repository is not
# ready (return 1). Kept as it is (return 2): a copy newer than the package
# (TREE_VERSION, from tools/compose.sh: an image built from a branch, or
# before the package was published), and a copy of a chosen branch or tag
# (TREE_PINNED, from bootstrap.sh). A later sysup switches once the package
# has caught up.
lunapkg_switch() {
	_lt=$1 _ll=${2:-/dev/null}
	pkg info -e lunabsd-setup 2> /dev/null && return 0
	lunapkg_enabled && lunapkg_ready || return 1
	if [ -f "$_lt/TREE_PINNED" ]; then
		echo "lunapkg: this copy is $(cat "$_lt/TREE_PINNED"), chosen by hand: kept" >> "$_ll"
		return 2
	fi
	_ltv=$(awk 'NR == 1 { print $1 }' "$_lt/TREE_VERSION" 2> /dev/null)
	_lpv=$(pkg rquery -r LunaBSD '%v' lunabsd-setup 2> /dev/null)
	if [ -n "$_ltv" ] && [ -n "$_lpv" ] && [ "$(pkg version -t "$_lpv" "$_ltv")" = "<" ]; then
		echo "lunapkg: this copy ($_ltv) is newer than the lunabsd-setup package ($_lpv): kept" >> "$_ll"
		return 2
	fi
	# the download first: the copy is out of place only while pkg installs
	env ASSUME_ALWAYS_YES=yes pkg fetch -y -d -r LunaBSD lunabsd-setup >> "$_ll" 2>&1 || return 1
	_lold="$_lt.before-pkg.$$"
	_lnew=lunabsd-setup
	for _lp in lunabsd-branding lunabsd-caelestia; do
		pkg info -e "$_lp" 2> /dev/null || _lnew="$_lnew $_lp"
	done
	_llink=no
	rm -rf "$_lold"
	mv "$_lt" "$_lold" || return 1
	# from here to the end of the install the tree is out of place: an
	# interrupt (Ctrl-C, shutdown, the window closing) puts it back. The
	# caller's own traps (setup.sh restores the terminal) come back after:
	# saved by trap itself in this shell (not $(trap): dash shows nothing
	# there), into a file that is read back.
	_ltrapf=$(mktemp "${TMPDIR:-/tmp}/lunapkg-traps.XXXXXX") || _ltrapf=""
	[ -z "$_ltrapf" ] || trap > "$_ltrapf"
	trap lunapkg_interrupted INT TERM HUP
	[ -L "$LUNAPKG_CMD" ] && { _llink=yes; rm -f "$LUNAPKG_CMD"; }
	if env ASSUME_ALWAYS_YES=yes pkg install -y -r LunaBSD lunabsd-setup >> "$_ll" 2>&1 &&
		pkg info -e lunabsd-setup && [ -f "$_lt/setup.sh" ]; then
		lunapkg_traps_back
		rm -rf "$_lold"
		return 0
	fi
	echo "lunapkg: the packages could not be installed; the copy stays" >> "$_ll"
	lunapkg_restore
	lunapkg_traps_back
	return 1
}

# lunapkg_traps_back   the caller's traps as they were before lunapkg_switch
lunapkg_traps_back() {
	trap - INT TERM HUP
	[ -n "$_ltrapf" ] || return 0
	# shellcheck disable=SC1090 # trap's own output
	. "$_ltrapf"
	rm -f "$_ltrapf"
}

# lunapkg_restore   undo a half switch (lunapkg_switch's variables): what
# the attempt installed is removed, the copy comes back as it was, and the
# command points at it again.
lunapkg_restore() {
	# only what this attempt installed
	# shellcheck disable=SC2086 # one word per package
	[ -z "$_lnew" ] || env ASSUME_ALWAYS_YES=yes pkg delete -y $_lnew >> "$_ll" 2>&1 || true
	rm -rf "$_lt"
	mv "$_lold" "$_lt"
	[ "$_llink" = no ] || ln -sf "${_lt#"${LUNAPKG_ROOT:-}"}/setup.sh" "$LUNAPKG_CMD"
	return 0
}

# the trap of lunapkg_switch: put everything back, then end the run
lunapkg_interrupted() {
	trap - INT TERM HUP
	[ -z "$_ltrapf" ] || rm -f "$_ltrapf"
	echo "lunapkg: interrupted; the copy is put back" >> "$_ll"
	lunapkg_restore
	exit 1
}

# lunapkg_apps [LOG]   LunaBSD's desktop apps from the repository, the ones
# it offers and that are missing: LunaBSD Hello (lunabsd-hello) and LunaBSD
# Software (lunabsd-packageinstaller); they bring lunabsd-helper, and Qt and
# polkit come from FreeBSD's repository. 0: Hello is installed (now or
# before); 2: the repository does not offer it (yet); 1: something could not
# be installed (switched off, not reachable, pkg failed).
LUNAPKG_APPS="lunabsd-hello lunabsd-packageinstaller"
lunapkg_apps() {
	_ll=${1:-/dev/null}
	_lwant=""
	for _la in $LUNAPKG_APPS; do
		pkg info -e "$_la" 2> /dev/null || _lwant="$_lwant $_la"
	done
	[ -n "$_lwant" ] || return 0
	lunapkg_enabled && lunapkg_ready || return 1
	_loffer=""
	for _la in $_lwant; do
		[ -z "$(pkg rquery -r LunaBSD '%n' "$_la" 2> /dev/null)" ] || _loffer="$_loffer $_la"
	done
	if [ -n "$_loffer" ]; then
		# shellcheck disable=SC2086 # one word per package
		env ASSUME_ALWAYS_YES=yes pkg install -y $_loffer >> "$_ll" 2>&1 || return 1
	fi
	pkg info -e lunabsd-hello 2> /dev/null && return 0
	return 2
}
