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
# the archive of its repository at the ref in components.conf.
# COMPONENTS="branding caelestia" adds only those parts.
set -eu

CORE=$(cd "$(dirname "$0")/.." && pwd)
SRC=${LUNABSD_SRC:-$(dirname "$CORE")}

die() { printf 'compose.sh: %s\n' "$*" >&2; exit 1; }

# copy_tree FROM TO: a working tree without version control and work files
copy_tree() {
	mkdir -p "$2"
	(cd "$1" && tar -cf - --exclude ./.git --exclude ./tests/vm/work --exclude './tests/vm/live-work*' \
		--exclude './tests/vm/sb-work*' --exclude ./tests/stick-logs --exclude './work' --exclude './out' \
		--exclude './vm' --exclude '__pycache__' .) | tar -xf - -C "$2"
}

download() { # download URL FILE
	if command -v fetch > /dev/null 2>&1; then fetch -q -o "$2" "$1"
	else curl -fsSL -o "$2" "$1"; fi
}

# add_part DEST PLACE REPOSITORY REF
add_part() {
	_local="$SRC/${3#*/}"
	if [ -d "$_local" ]; then
		copy_tree "$_local" "$1/$2"
		return 0
	fi
	_tgz=$(mktemp)
	download "https://github.com/$3/archive/$4.tar.gz" "$_tgz" || { rm -f "$_tgz"; die "could not download $3 $4"; }
	mkdir -p "$1/$2"
	tar -xzf "$_tgz" -C "$1/$2" --strip-components 1
	rm -f "$_tgz"
}

case "${1:-}" in
--in-place) DEST=$CORE ;;
"" | -*) sed -n '3,19s/^# \{0,1\}//p' "$0"; exit 2 ;;
*) DEST=$1; copy_tree "$CORE" "$DEST" ;;
esac

grep -v '^#' "$CORE/components.conf" | while read -r place repository ref; do
	[ -n "$place" ] || continue
	case " ${COMPONENTS:-$place} " in *" $place "*) ;; *) continue ;; esac
	if [ "$DEST" = "$CORE" ] && [ -d "$DEST/$place" ]; then
		continue
	fi
	add_part "$DEST" "$place" "$repository" "$ref"
done
