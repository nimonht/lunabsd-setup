# lib/lunapkg.sh - LunaBSD's package repository (nimonht/lunabsd-pkg) on this
# system: its key and LunaBSD.conf, and the switch from the plain copy of the
# tree that installations get to the packages (lunabsd-setup, which brings
# lunabsd-branding and lunabsd-caelestia), so that pkg upgrade updates it.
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
# distro.conf's DISTRO_PKG_URL). The package branch follows FreeBSD.conf's
# (stages/base.sh). Runs at every sysup, so that a new key reaches systems:
# the key there is replaced when it is LunaBSD's current one or a retired one
# (files/pkg/retired/*.pub); someone else's key or LunaBSD.conf is kept
# (return 1).
lunapkg_configure() {
	_lt=$1
	_lurl=$(sed -n 's/^DISTRO_PKG_URL="\([^"]*\)".*/\1/p' "$_lt/distro.conf")
	[ -n "$_lurl" ] && [ -f "$_lt/files/pkg/lunabsd.pub" ] || return 1
	_lbr=quarterly
	grep -qs '/latest"' "$LUNAPKG_FREEBSD_CONF" && _lbr=latest
	if [ -e "$LUNAPKG_KEY" ] && ! cmp -s "$LUNAPKG_KEY" "$_lt/files/pkg/lunabsd.pub"; then
		_lours=no
		for _lk in "$_lt"/files/pkg/retired/*.pub; do
			[ -f "$_lk" ] && cmp -s "$LUNAPKG_KEY" "$_lk" && _lours=yes
		done
		if [ "$_lours" = no ]; then
			echo "kept the key that is already in $LUNAPKG_KEY"
			return 1
		fi
	fi
	if [ -e "$LUNAPKG_CONF" ] && ! grep -q 'Written by FreeBSD-setup' "$LUNAPKG_CONF"; then
		echo "kept your own $LUNAPKG_CONF"
		return 1
	fi
	mkdir -p "$(dirname "$LUNAPKG_KEY")" "$(dirname "$LUNAPKG_CONF")"
	install -m 644 "$_lt/files/pkg/lunabsd.pub" "$LUNAPKG_KEY"
	cat > "$LUNAPKG_CONF" <<EOF
# Written by FreeBSD-setup: LunaBSD's own packages (lunabsd-*), signed with
# the key in $LUNAPKG_KEY. The branch follows FreeBSD.conf's.
# To switch it off for good: set "enabled: no" and delete the first line.
LunaBSD: {
  url: "$_lurl/\${ABI}/$_lbr",
  signature_type: "pubkey",
  pubkey: "$LUNAPKG_KEY",
  enabled: yes
}
EOF
	return 0
}

# lunapkg_ready   the repository answers and its catalogue is signed with
# our key: it offers lunabsd-setup.
lunapkg_ready() {
	pkg update -r LunaBSD > /dev/null 2>&1 || true
	[ -n "$(pkg rquery -r LunaBSD '%n' lunabsd-setup 2> /dev/null)" ]
}

# lunapkg_switch TREE [LOG]   the plain copy at TREE becomes the packages'.
# The copy is moved aside first (else pkg keeps each file it replaces as
# FILE.pkgsave) and removed once the packages are in (the snapshot or boot
# environment taken before still has it); if the packages cannot be
# installed, it comes back as it was. Nothing to do when lunabsd-setup is
# installed already (return 0) or the repository is not ready (return 1).
# A copy newer than the package (TREE_VERSION, written by tools/compose.sh:
# an image built from a branch or before the package was published) is kept
# as it is (return 2); a later sysup switches once the package has caught up.
lunapkg_switch() {
	_lt=$1 _ll=${2:-/dev/null}
	pkg info -e lunabsd-setup 2> /dev/null && return 0
	[ -f "$LUNAPKG_CONF" ] && lunapkg_ready || return 1
	_ltv=$(awk 'NR == 1 { print $1 }' "$_lt/TREE_VERSION" 2> /dev/null)
	_lpv=$(pkg rquery -r LunaBSD '%v' lunabsd-setup 2> /dev/null)
	if [ -n "$_ltv" ] && [ -n "$_lpv" ] && [ "$(pkg version -t "$_lpv" "$_ltv")" = "<" ]; then
		echo "lunapkg: this copy ($_ltv) is newer than the lunabsd-setup package ($_lpv): kept" >> "$_ll"
		return 2
	fi
	_lold="$_lt.before-pkg.$$"
	rm -rf "$_lold"
	mv "$_lt" "$_lold" || return 1
	_lnew=lunabsd-setup
	for _lp in lunabsd-branding lunabsd-caelestia; do
		pkg info -e "$_lp" 2> /dev/null || _lnew="$_lnew $_lp"
	done
	_llink=no
	[ -L "$LUNAPKG_CMD" ] && { rm -f "$LUNAPKG_CMD"; _llink=yes; }
	if env ASSUME_ALWAYS_YES=yes pkg install -y -r LunaBSD lunabsd-setup >> "$_ll" 2>&1 &&
		pkg info -e lunabsd-setup && [ -f "$_lt/setup.sh" ]; then
		rm -rf "$_lold"
		return 0
	fi
	echo "lunapkg: the packages could not be installed; the copy stays" >> "$_ll"
	# only what this attempt installed
	# shellcheck disable=SC2086 # one word per package
	env ASSUME_ALWAYS_YES=yes pkg delete -y $_lnew >> "$_ll" 2>&1 || true
	rm -rf "$_lt"
	mv "$_lold" "$_lt"
	[ "$_llink" = no ] || ln -sf "${_lt#"${LUNAPKG_ROOT:-}"}/setup.sh" "$LUNAPKG_CMD"
	return 1
}
