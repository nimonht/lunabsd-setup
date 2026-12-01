#!/bin/sh
# tests/lunapkg-test.sh - lib/lunapkg.sh against a stand-in pkg: LunaBSD.conf
# and the key (ours only), the switch from the plain copy of the tree to the
# packages, and putting everything back when that fails. What the real pkg
# does is tested by lunabsd-pkg's tests/repo-test.sh (FreeBSD).
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
check() {
	if [ "$2" = "$3" ]; then echo "ok:   $1"; pass=$((pass + 1))
	else echo "FAIL: $1"; echo "  expected: $2"; echo "  got:      $3"; fail=$((fail + 1)); fi
}

R=$T/root
SHARE=/usr/local/share/freebsd-setup
mkdir -p "$T/bin" "$T/db"
# the stand-in pkg: installed packages are files in $T/db; $T/offers = the
# repository is signed and has lunabsd-setup; $T/install-fails = pkg install fails half-way
cat > "$T/bin/pkg" <<'EOF'
#!/bin/sh
echo "pkg $*" >> "$T/calls"
case "$1" in
config) cat "$T/abi" 2>/dev/null || echo FreeBSD:15:amd64 ;;
fetch) [ -e "$T/fetch-fails" ] && exit 1; [ -e "$R/usr/local/share/freebsd-setup" ] && echo yes > "$T/tree-there-at-fetch"; exit 0 ;;
lock) shift; for _p in "$@"; do case "$_p" in -*) ;; *) touch "$T/db/$_p.locked" ;; esac; done ;;
unlock) shift; for _p in "$@"; do case "$_p" in -*) ;; *) rm -f "$T/db/$_p.locked" ;; esac; done ;;
query) [ -e "$T/db/$3.locked" ] && echo 1 || echo 0 ;;
info) [ -e "$T/db/$3" ] ;;
update) exit "$(cat "$T/update-rc" 2>/dev/null || echo 0)" ;;
rquery) [ -e "$T/offers" ] || exit 0
	if [ "$4" = "%v" ]; then cat "$T/pkgver" 2>/dev/null || echo 0.1.95
	elif [ "$5" = lunabsd-hello ]; then [ -e "$T/offers-hello" ] && echo lunabsd-hello
	elif [ "$5" = lunabsd-packageinstaller ]; then [ -e "$T/offers-pi" ] && echo lunabsd-packageinstaller
	else echo lunabsd-setup; fi ;;
version) # version -t A B
	if [ "$3" = "$4" ]; then echo "="
	elif [ "$(printf '%s\n%s\n' "$3" "$4" | sort -V | head -1)" = "$3" ]; then echo "<"
	else echo ">"; fi ;;
install)
	case "$3" in lunabsd-hello|lunabsd-packageinstaller)
		[ -e "$T/hello-fails" ] && exit 1
		shift 2; for _p in "$@"; do touch "$T/db/$_p"; done
		touch "$T/db/lunabsd-helper"; exit 0 ;;
	esac
	[ -e "$R/usr/local/share/freebsd-setup" ] && echo yes > "$T/tree-there-at-install" || echo no > "$T/tree-there-at-install"
	mkdir -p "$R/usr/local/share/freebsd-setup/branding" "$R/usr/local/sbin"
	touch "$T/db/lunabsd-branding"
	echo branding > "$R/usr/local/share/freebsd-setup/branding/logo"
	[ -e "$T/install-fails" ] && exit 1
	echo packaged > "$R/usr/local/share/freebsd-setup/setup.sh"
	ln -sf /usr/local/share/freebsd-setup/setup.sh "$R/usr/local/sbin/freebsd-setup"
	touch "$T/db/lunabsd-setup" "$T/db/lunabsd-caelestia"
	# (the switch is interrupted once the packages are in: the signal
	# reaches its shell, which is this script's parent)
	if [ -e "$T/interrupt" ]; then kill -TERM "$PPID"; fi
	;;
delete) shift; for _p in "$@"; do case "$_p" in -*) ;; *) rm -f "$T/db/$_p" ;; esac; done ;;
esac
EOF
chmod +x "$T/bin/pkg"
export T R PATH="$T/bin:$PATH" LUNAPKG_ROOT="$R"

# a tree as installations have it: a plain copy, with the live image's installer/
fresh() {
	rm -rf "$R" "$T/db" "$T/calls" "$T/offers" "$T/offers-hello" "$T/offers-pi" "$T/hello-fails" "$T/install-fails" "$T/tree-there-at-install" "$T/pkgver" "$T/interrupt" \
		"$T/abi" "$T/fetch-fails" "$T/tree-there-at-fetch"
	mkdir -p "$R$SHARE/files/pkg" "$R$SHARE/installer" "$R/usr/local/sbin" "$T/db"
	cp "$HERE/distro.conf" "$R$SHARE/"
	cp "$HERE/files/pkg/lunabsd.pub" "$R$SHARE/files/pkg/"
	echo copy > "$R$SHARE/setup.sh"
	echo gui > "$R$SHARE/installer/luna-installer"
	ln -sf "$SHARE/setup.sh" "$R/usr/local/sbin/freebsd-setup"
}
. "$HERE/lib/lunapkg.sh"
conf=$R/usr/local/etc/pkg/repos/LunaBSD.conf
key=$R/usr/local/etc/pkg/keys/lunabsd.pub
url=$(sed -n 's/^DISTRO_PKG_URL="\([^"]*\)".*/\1/p' "$HERE/distro.conf")

fresh
lunapkg_configure "$R$SHARE"; check "configure: done" 0 $?
check "the key is LunaBSD's" same "$(cmp -s "$key" "$HERE/files/pkg/lunabsd.pub" && echo same || echo different)"
check "LunaBSD.conf carries the marker" 1 "$(grep -c 'Written by FreeBSD-setup' "$conf")"
check "no FreeBSD.conf of ours (FreeBSD's default): quarterly" "  url: \"$url/\${ABI}/quarterly\"," "$(grep 'url:' "$conf")"
check "signed with that key" "  pubkey: \"$key\"," "$(grep 'pubkey:' "$conf")"
mkdir -p "$R/usr/local/etc/pkg/repos"
printf 'FreeBSD: { url: "pkg+https://pkg.FreeBSD.org/${ABI}/latest" }\n' > "$R/usr/local/etc/pkg/repos/FreeBSD.conf"
lunapkg_configure "$R$SHARE"
check "FreeBSD's packages from latest: ours too" "  url: \"$url/\${ABI}/latest\"," "$(grep 'url:' "$conf")"
printf 'LunaBSD: { enabled: no }\n' > "$conf"
lunapkg_configure "$R$SHARE" > /dev/null; check "someone's own LunaBSD.conf: kept" "1 LunaBSD: { enabled: no }" "$? $(cat "$conf")"
rm -f "$conf"; echo "another key" > "$key"
lunapkg_configure "$R$SHARE" > /dev/null; check "a key that is not ours: kept, nothing configured" "1 another key no" "$? $(cat "$key") $([ -e "$conf" ] && echo yes || echo no)"

fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers"
lunapkg_switch "$R$SHARE" "$T/log"; check "switch: done" 0 $?
check "the copy was out of the way when pkg installed (no FILE.pkgsave)" no "$(cat "$T/tree-there-at-install")"
check "the tree is the packages'" packaged "$(cat "$R$SHARE/setup.sh")"
check "the live image's installer/ went with the copy" no "$([ -e "$R$SHARE/installer" ] && echo yes || echo no)"
check "no copy left beside it" "" "$(ls -d "$R$SHARE".before-pkg.* 2>/dev/null)"
check "the command is the package's link" "$SHARE/setup.sh" "$(readlink "$R/usr/local/sbin/freebsd-setup")"
: > "$T/calls"
lunapkg_switch "$R$SHARE" "$T/log"; check "lunabsd-setup installed already: nothing to do" "0 0" "$? $(grep -c 'pkg install' "$T/calls")"

fresh; lunapkg_configure "$R$SHARE"
lunapkg_switch "$R$SHARE" "$T/log"; check "the repository does not offer lunabsd-setup (unreachable, bad signature): no switch" 1 $?
check "... the copy is untouched" "copy gui" "$(cat "$R$SHARE/setup.sh" "$R$SHARE/installer/luna-installer" | tr '\n' ' ' | sed 's/ $//')"
check "... and pkg install was not tried" 0 "$(grep -c 'pkg install' "$T/calls")"

fresh; touch "$T/offers"
lunapkg_switch "$R$SHARE" "$T/log"; check "no LunaBSD.conf (switched off, or someone else's): no switch" "1 0" "$? $(cat "$T/calls" 2>/dev/null | grep -c 'pkg install')"

fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers" "$T/install-fails"
lunapkg_switch "$R$SHARE" "$T/log"; check "pkg install fails half-way: switch says so" 1 $?
check "... the copy is back as it was" "copy gui" "$(cat "$R$SHARE/setup.sh" "$R$SHARE/installer/luna-installer" | tr '\n' ' ' | sed 's/ $//')"
check "... with nothing of the half install in it" no "$([ -e "$R$SHARE/branding/logo" ] && echo yes || echo no)"
check "... the command points at it again" "$SHARE/setup.sh" "$(readlink "$R/usr/local/sbin/freebsd-setup")"
check "... and what it installed is removed" "" "$(ls "$T/db")"

fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers" "$T/install-fails" "$T/db/lunabsd-branding"
lunapkg_switch "$R$SHARE" "$T/log"
check "a package that was there before the attempt stays" lunabsd-branding "$(ls "$T/db")"

# the version gate: never swap a copy for an older package
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers"; echo 0.1.95 > "$T/pkgver"
echo "0.1.120 abc" > "$R$SHARE/TREE_VERSION"
lunapkg_switch "$R$SHARE" "$T/log"; check "a copy newer than the package (0.1.120 > 0.1.95): kept, says 2" 2 $?
check "... untouched, and pkg install not tried" "copy 0" "$(cat "$R$SHARE/setup.sh") $(grep -c 'pkg install' "$T/calls")"
for _tv in 0.1.95 0.1.9 ""; do
	fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers"; echo 0.1.95 > "$T/pkgver"
	[ -z "$_tv" ] || echo "$_tv abc" > "$R$SHARE/TREE_VERSION"
	lunapkg_switch "$R$SHARE" "$T/log"; check "a copy at ${_tv:-no TREE_VERSION} against package 0.1.95: switched" "0 packaged" "$? $(cat "$R$SHARE/setup.sh")"
done

# an interrupt while the tree is out of place puts everything back
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers" "$T/interrupt"
( lunapkg_switch "$R$SHARE" "$T/log" ); check "TERM during pkg install: the switch ends with 1" 1 $?
check "... the copy is back as it was" "copy gui" "$(cat "$R$SHARE/setup.sh" "$R$SHARE/installer/luna-installer" | tr '\n' ' ' | sed 's/ $//')"
check "... nothing of the packages left in it" no "$([ -e "$R$SHARE/branding/logo" ] && echo yes || echo no)"
check "... the command points at it again" "$SHARE/setup.sh" "$(readlink "$R/usr/local/sbin/freebsd-setup")"
check "... what the attempt installed is removed, and no copy beside the tree" "| " "$(ls "$T/db" | tr '\n' ' ')| $(ls -d "$R$SHARE".before-pkg.* 2>/dev/null)"
# the trap is there between the move and the end, and gone after; the
# caller's own (setup.sh: trap 'exit 130' INT TERM) is back
trap 'exit 130' INT TERM
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers"
lunapkg_switch "$R$SHARE" "$T/log"; trap > "$T/traps"
check "after a switch that worked: its trap is gone, the caller's is back (setup.sh's)" "0 yes" "$(grep -c lunapkg_interrupted "$T/traps") $(grep -q 'exit 130' "$T/traps" && echo yes || echo no)"
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers" "$T/install-fails"
lunapkg_switch "$R$SHARE" "$T/log"; trap > "$T/traps"
check "... and after one that failed" "0 yes" "$(grep -c lunapkg_interrupted "$T/traps") $(grep -q 'exit 130' "$T/traps" && echo yes || echo no)"
trap - INT TERM
check "... and its file of saved traps is gone" "" "$(ls "${TMPDIR:-/tmp}"/lunapkg-traps.* 2>/dev/null)"
# lunapkg_restore alone, after a half switch
fresh; _lt=$R$SHARE _ll=$T/log _lold=$R$SHARE.before-pkg.1 _lnew="lunabsd-setup lunabsd-branding" _llink=yes
mv "$_lt" "$_lold"; rm -f "$LUNAPKG_CMD"; mkdir -p "$_lt/branding"; echo logo > "$_lt/branding/logo"
touch "$T/db/lunabsd-setup" "$T/db/lunabsd-branding" "$T/db/other"
lunapkg_restore
check "restore after a half switch: copy, link and packages as before" "copy gui $SHARE/setup.sh other no" \
	"$(cat "$R$SHARE/setup.sh" "$R$SHARE/installer/luna-installer" | tr '\n' ' ')$(readlink "$LUNAPKG_CMD") $(ls "$T/db") $([ -e "$_lt/branding" ] && echo yes || echo no)"

# a new key reaches systems: a retired LunaBSD key is replaced, nobody else's
fresh; mkdir -p "$R$SHARE/files/pkg/retired" "$(dirname "$key")"
echo "LunaBSD's old key" > "$R$SHARE/files/pkg/retired/lunabsd-2026.pub"
echo "LunaBSD's old key" > "$key"
lunapkg_configure "$R$SHARE"; check "the key was a retired LunaBSD one: replaced by the current one" "0 same" "$? $(cmp -s "$key" "$HERE/files/pkg/lunabsd.pub" && echo same || echo different)"

# only where the repository has packages for this system
fresh; echo FreeBSD:15:aarch64 > "$T/abi"
lunapkg_configure "$R$SHARE" > /dev/null; check "a system the repository has no packages for: nothing configured" "1 no" "$? $([ -e "$conf" ] && echo yes || echo no)"
fresh; lunapkg_configure "$R$SHARE"; echo FreeBSD:16:amd64 > "$T/abi"
lunapkg_configure "$R$SHARE" > /dev/null; check "... and a LunaBSD.conf of ours that no longer fits is removed" "1 no" "$? $([ -e "$conf" ] && echo yes || echo no)"
fresh; echo FreeBSD:16:amd64 > "$T/abi"; mkdir -p "$(dirname "$conf")"; echo "LunaBSD: { url: mine }" > "$conf"
lunapkg_configure "$R$SHARE" > /dev/null; check "... but never someone else's" "LunaBSD: { url: mine }" "$(cat "$conf")"

# switched off or not: the file, not its comments
fresh; lunapkg_configure "$R$SHARE"
lunapkg_enabled; check "the LunaBSD.conf written here counts as on (its comment says how to switch it off)" 0 $?
sed -i 's/enabled: yes/enabled: no/' "$conf"
lunapkg_enabled; check "enabled: no is off" 1 $?
printf 'LunaBSD: { url: "x", enabled: false }\n' > "$conf"
lunapkg_enabled; check "enabled: false is off" 1 $?
rm -f "$conf"; lunapkg_enabled; check "no LunaBSD.conf is off" 1 $?

# a new key also reaches someone whose LunaBSD.conf is their own
fresh; mkdir -p "$R$SHARE/files/pkg/retired" "$(dirname "$key")" "$(dirname "$conf")"
echo "LunaBSD's old key" > "$R$SHARE/files/pkg/retired/lunabsd-2026.pub"; echo "LunaBSD's old key" > "$key"
echo "LunaBSD: { mine }" > "$conf"
lunapkg_configure "$R$SHARE" > /dev/null
check "own LunaBSD.conf: kept, but LunaBSD's key is brought up to date" "LunaBSD: { mine } same" "$(cat "$conf") $(cmp -s "$key" "$HERE/files/pkg/lunabsd.pub" && echo same || echo different)"

# a copy chosen by hand (bootstrap.sh FBS_REF=...) stays
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers"; echo "nimonht/lunabsd-setup v0.1.0" > "$R$SHARE/TREE_PINNED"
lunapkg_switch "$R$SHARE" "$T/log"; check "a pinned copy: kept, says 2" "2 copy 0" "$? $(cat "$R$SHARE/setup.sh") $(grep -c 'pkg install' "$T/calls")"

# the download first: if it fails, the copy never moved
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers" "$T/fetch-fails"
lunapkg_switch "$R$SHARE" "$T/log"; check "the download fails: no switch, copy in place, no install tried" "1 copy 0" "$? $(cat "$R$SHARE/setup.sh") $(grep -c 'pkg install' "$T/calls")"
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers"
lunapkg_switch "$R$SHARE" "$T/log"; check "... and when it works, it happens with the copy still in place" "0 yes" "$? $(cat "$T/tree-there-at-fetch" 2>/dev/null)"

# hold and release around base's pkg upgrade
fresh; touch "$T/db/lunabsd-setup" "$T/db/lunabsd-branding" "$T/db/lunabsd-caelestia" "$T/db/lunabsd-caelestia.locked"
lunapkg_hold
check "hold: LunaBSD's packages are locked (one locked already is left as it is)" "lunabsd-branding lunabsd-setup | lunabsd-branding lunabsd-setup" \
	"$(cd "$T/db" && ls *.locked | sed 's/.locked//' | grep -v caelestia | tr '\n' ' ' | sed 's/ $//') | $(tr ' ' '\n' < "$R/var/db/lunabsd-pkg-held" | sed '/^$/d' | sort | tr '\n' ' ' | sed 's/ $//')"
lunapkg_release
check "release: unlocked again, the note gone, the user's own lock kept" "lunabsd-caelestia no" "$(cd "$T/db" && ls *.locked | sed 's/.locked//') $([ -e "$R/var/db/lunabsd-pkg-held" ] && echo yes || echo no)"
fresh; lunapkg_hold; check "hold: nothing installed, nothing to do" no "$([ -e "$R/var/db/lunabsd-pkg-held" ] && echo yes || echo no)"

# LunaBSD Hello, from the repository (stages/finish.sh, desktops only)
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers" "$T/offers-hello" "$T/offers-pi"
lunapkg_apps "$T/log"; check "apps: Hello and Software installed (the helper with them), from any repository (Qt is FreeBSD's)" \
	"0 yes pkg install -y lunabsd-hello lunabsd-packageinstaller" "$? $([ -e "$T/db/lunabsd-helper" ] && echo yes) $(grep 'pkg install' "$T/calls")"
: > "$T/calls"
lunapkg_apps "$T/log"; check "apps: installed already, nothing to do" "0 0" "$? $(grep -c 'pkg install' "$T/calls")"
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers"
lunapkg_apps "$T/log"; check "apps: the repository has no Hello yet: says 2, installs nothing" "2 0" "$? $(grep -c 'pkg install' "$T/calls")"
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers-hello"
lunapkg_apps "$T/log"; check "apps: the repository is not usable (no lunabsd-setup offered): 1" "1 0" "$? $(grep -c 'pkg install' "$T/calls")"
fresh; touch "$T/offers" "$T/offers-hello"
lunapkg_apps "$T/log"; check "apps: no LunaBSD.conf (switched off): 1, nothing installed" "1 0" "$? $(grep -c 'pkg install' "$T/calls" 2>/dev/null)"
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers" "$T/offers-hello" "$T/hello-fails"
lunapkg_apps "$T/log"; check "apps: pkg install fails: 1" 1 $?
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers" "$T/offers-hello"
lunapkg_apps "$T/log"; check "apps: the repository has Hello but not Software yet: Hello alone, 0" \
	"0 pkg install -y lunabsd-hello" "$? $(grep 'pkg install' "$T/calls")"
fresh; lunapkg_configure "$R$SHARE"; touch "$T/offers" "$T/offers-hello" "$T/offers-pi" "$T/db/lunabsd-hello"
lunapkg_apps "$T/log"; check "apps: Hello there already, Software missing: only Software is installed" \
	"0 pkg install -y lunabsd-packageinstaller" "$? $(grep 'pkg install' "$T/calls")"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
