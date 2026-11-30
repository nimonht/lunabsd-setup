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
info) [ -e "$T/db/$3" ] ;;
update) exit "$(cat "$T/update-rc" 2>/dev/null || echo 0)" ;;
rquery) [ -e "$T/offers" ] || exit 0
	if [ "$4" = "%v" ]; then cat "$T/pkgver" 2>/dev/null || echo 0.1.95; else echo lunabsd-setup; fi ;;
version) # version -t A B
	if [ "$3" = "$4" ]; then echo "="
	elif [ "$(printf '%s\n%s\n' "$3" "$4" | sort -V | head -1)" = "$3" ]; then echo "<"
	else echo ">"; fi ;;
install)
	[ -e "$R/usr/local/share/freebsd-setup" ] && echo yes > "$T/tree-there-at-install" || echo no > "$T/tree-there-at-install"
	mkdir -p "$R/usr/local/share/freebsd-setup/branding" "$R/usr/local/sbin"
	touch "$T/db/lunabsd-branding"
	echo branding > "$R/usr/local/share/freebsd-setup/branding/logo"
	[ -e "$T/install-fails" ] && exit 1
	echo packaged > "$R/usr/local/share/freebsd-setup/setup.sh"
	ln -sf /usr/local/share/freebsd-setup/setup.sh "$R/usr/local/sbin/freebsd-setup"
	touch "$T/db/lunabsd-setup" "$T/db/lunabsd-caelestia"
	;;
delete) shift; for _p in "$@"; do case "$_p" in -*) ;; *) rm -f "$T/db/$_p" ;; esac; done ;;
esac
EOF
chmod +x "$T/bin/pkg"
export T R PATH="$T/bin:$PATH" LUNAPKG_ROOT="$R"

# a tree as installations have it: a plain copy, with the live image's installer/
fresh() {
	rm -rf "$R" "$T/db" "$T/calls" "$T/offers" "$T/install-fails" "$T/tree-there-at-install" "$T/pkgver"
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

# a new key reaches systems: a retired LunaBSD key is replaced, nobody else's
fresh; mkdir -p "$R$SHARE/files/pkg/retired" "$(dirname "$key")"
echo "LunaBSD's old key" > "$R$SHARE/files/pkg/retired/lunabsd-2026.pub"
echo "LunaBSD's old key" > "$key"
lunapkg_configure "$R$SHARE"; check "the key was a retired LunaBSD one: replaced by the current one" "0 same" "$? $(cmp -s "$key" "$HERE/files/pkg/lunabsd.pub" && echo same || echo different)"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
