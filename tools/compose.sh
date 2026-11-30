#!/bin/sh
#
# tools/compose.sh - assemble the LunaBSD tree: this repository (the core:
# setup.sh, install.sh, stages, lib, files) and the parts that live in their
# own repositories (components.conf: branding/, caelestia/, installer/), each
# at its place. The live ISO, the one-line bootstrap and installed systems all
# use this one tree.
#
#   sh tools/compose.sh DEST         the core (as checked out, without .git and
#                                    work files) and its parts, into DEST
#   sh tools/compose.sh --in-place   add the parts missing from this tree
#
# A part comes from a checkout next to this repository (../lunabsd-branding;
# LUNABSD_SRC=DIR looks there instead) when there is one, else from GitHub:
# the archive of its repository at the ref in components.conf, checked
# against the SHA-256 given there (for releases: pin a commit and its sum).
# COMPONENTS="branding caelestia" adds only those parts.
set -eu

CORE=$(cd "$(dirname "$0")/.." && pwd)
SRC=${LUNABSD_SRC:-$(dirname "$CORE")}

die() { printf 'compose.sh: %s\n' "$*" >&2; exit 1; }

# copy_tree FROM TO: a working tree without version control and work files.
# (find's -path is anchored at the top; tar's --exclude is not, and bsdtar
# would also drop a tests/vm or files/out deeper down)
copy_tree() {
	mkdir -p "$2"
	(cd "$1" && find . \( -path ./.git -o -path ./tests/vm/work -o -path './tests/vm/live-work*' \
		-o -path './tests/vm/sb-work*' -o -path ./tests/stick-logs -o -path ./work -o -path ./out \
		-o -path ./vm -o -name __pycache__ \) -prune -o \( -type f -o -type l \) -print |
		tar -cf - -T -) | tar -xf - -C "$2"
}

download() { # download URL FILE
	if command -v fetch > /dev/null 2>&1; then fetch -q -o "$2" "$1"
	else curl -fsSL -o "$2" "$1"; fi
}

sha256_of() {
	if command -v sha256 > /dev/null 2>&1; then sha256 -q "$1"
	else sha256sum "$1" | cut -d' ' -f1; fi
}

# add_part DEST PLACE REPOSITORY REF [SHA256]
add_part() {
	_local="$SRC/${3#*/}"
	if [ -d "$_local" ]; then
		copy_tree "$_local" "$1/$2"
		return 0
	fi
	_tgz=$(mktemp)
	download "https://github.com/$3/archive/$4.tar.gz" "$_tgz" || { rm -f "$_tgz"; die "could not download $3 $4"; }
	if [ -n "${5:-}" ] && [ "$(sha256_of "$_tgz")" != "$5" ]; then
		rm -f "$_tgz"
		die "$3 $4 does not match its SHA-256 in components.conf"
	fi
	# into place only when complete: an interrupted run leaves no half part
	rm -rf "$1/$2.part"
	mkdir -p "$1/$2.part"
	tar -xzf "$_tgz" -C "$1/$2.part" --strip-components 1 || { rm -rf "$_tgz" "$1/$2.part"; die "$3 $4: a broken archive"; }
	rm -f "$_tgz"
	rm -rf "${1:?}/$2"
	mv "$1/$2.part" "$1/$2"
}

case "${1:-}" in
--in-place) DEST=$CORE ;;
"" | -*) sed -n '3,19s/^# \{0,1\}//p' "$0"; exit 2 ;;
*) DEST=$1; copy_tree "$CORE" "$DEST" ;;
esac

# TREE_VERSION: which lunabsd-setup this tree is, numbered as lunabsd-pkg
# numbers the lunabsd-setup package (DISTRO_VERSION.COMMITS COMMIT), so that
# lib/lunapkg.sh never swaps a tree for an older package. Only from a git
# checkout (a GitHub archive has no history), never into the checkout itself.
# (a shallow clone counts only what it has: no TREE_VERSION from one)
if [ "$DEST" != "$CORE" ] && command -v git > /dev/null 2>&1 &&
	[ "$(git -C "$CORE" rev-parse --is-shallow-repository 2> /dev/null)" = false ] &&
	_commits=$(git -C "$CORE" rev-list --count HEAD 2> /dev/null); then
	_dv=$(sed -n 's/^DISTRO_VERSION="\([^"]*\)".*/\1/p' "$CORE/distro.conf")
	printf '%s.%s %s\n' "$_dv" "$_commits" "$(git -C "$CORE" rev-parse HEAD)" > "$DEST/TREE_VERSION"
fi

grep -v '^#' "$CORE/components.conf" | while read -r place repository ref sum; do
	[ -n "$place" ] || continue
	case " ${COMPONENTS:-$place} " in *" $place "*) ;; *) continue ;; esac
	if [ "$DEST" = "$CORE" ] && [ -d "$DEST/$place" ]; then
		continue
	fi
	add_part "$DEST" "$place" "$repository" "$ref" "$sum"
done
