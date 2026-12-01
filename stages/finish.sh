# Stage: finish - snapshot and summary.

POOL=$(root_pool)
if [ -n "$POOL" ]; then
	_snap="setup-$(date +%Y%m%d-%H%M)"
	zfs snapshot -r "$POOL@$_snap" && say "snapshot $POOL@$_snap taken"
fi

# Accounts added later (adduser) get the groups the desktop needs: video
# (graphics, brightness), webcamd (cameras), games (game controllers). Only
# when /etc/adduser.conf is missing or ours, and only groups that exist.
if [ "$DESKTOP" != none ] && { [ ! -f /etc/adduser.conf ] || grep -q 'Written by FreeBSD-setup' /etc/adduser.conf; }; then
	_dg=""
	for _g in video webcamd games; do pw groupshow "$_g" >/dev/null 2>&1 && _dg="$_dg $_g"; done
	printf '# Written by FreeBSD-setup: groups for new accounts (see adduser.conf(5)).\ndefaultgroups="%s"\n' "${_dg# }" > /etc/adduser.conf
fi

# The downloaded packages (several GB after a desktop install) are not needed
# any more; removed now, before long-lived snapshots keep them for months.
env ASSUME_ALWAYS_YES=yes pkg clean -a -y >> "$LOG" 2>&1 || true

# Make "freebsd-setup" available as a command for later changes: the tree in
# $FBS_SHARE. Once LunaBSD's packages own it (lib/lunapkg.sh), pkg upgrade
# keeps it up to date, and a run from elsewhere (bootstrap.sh, a branch)
# leaves it alone. Until then it is a plain copy, which becomes the packages'
# here, or later in sysup, when LunaBSD's package repository can be reached.
. "$REPO_DIR/lib/lunapkg.sh"
if pkg info -e lunabsd-setup 2> /dev/null; then
	[ "$REPO_DIR" = "$FBS_SHARE" ] ||
		say "$FBS_SHARE comes from the lunabsd-setup package (pkg upgrade updates it): not replaced by this run's copy"
else
	if [ "$REPO_DIR" != "$FBS_SHARE" ]; then
		mkdir -p "$FBS_SHARE"
		# (what describes the copy comes with it; an older one must not stay)
		rm -f "$FBS_SHARE/TREE_VERSION" "$FBS_SHARE/TREE_PINNED"
		(cd "$REPO_DIR" && tar -cf - --exclude .git .) | tar -xf - -C "$FBS_SHARE"
	fi
	ln -sf "$FBS_SHARE/setup.sh" /usr/local/sbin/freebsd-setup
fi
# The switch moves the tree this run comes from: only when finish is its last stage
_last=""
for _s in $RUN; do _last=$_s; done
if lunapkg_configure "$REPO_DIR" && ! pkg info -e lunabsd-setup 2> /dev/null &&
	[ "$_last" = finish ]; then
	_lrc=0
	lunapkg_switch "$FBS_SHARE" "$LOG" || _lrc=$?
	case $_lrc in
	0) say "LunaBSD's own packages are installed: pkg upgrade (sysup) keeps $FBS_SHARE up to date" ;;
	2) say "this copy of $FBS_SHARE is newer than LunaBSD's packages: kept (sysup switches once they catch up)" ;;
	*) say "LunaBSD's package repository could not be used now (details: $LOG); sysup tries again" ;;
	esac
fi

# LunaBSD's apps (desktops only), from LunaBSD's repository: Hello, the
# welcome app, and Software, the package installer it opens. Hello opens at
# every login until "Show at start" is switched off in it: the XDG autostart
# entry here (KDE), and hypr-user.lua's line (Hyprland runs no XDG autostart;
# caelestia stage).
if [ "$DESKTOP" != none ] && lunapkg_enabled; then
	_arc=0
	lunapkg_apps "$LOG" || _arc=$?
	case $_arc in
	0) sys_file "$REPO_DIR/files/desktop/lunabsd-hello.desktop" /usr/local/etc/xdg/autostart/lunabsd-hello.desktop &&
		say "LunaBSD Hello is installed: it opens at login (until \"Show at start\" is switched off in it)"
		pkg info -e lunabsd-packageinstaller 2> /dev/null &&
			say "LunaBSD Software is installed: find, install and remove programs (Hello's Get started opens it)" ;;
	2) say "LunaBSD's repository has no LunaBSD Hello yet; later: doas pkg install lunabsd-hello" ;;
	*) say "LunaBSD's apps could not be installed now (details: $LOG); later: doas pkg install lunabsd-hello lunabsd-packageinstaller" ;;
	esac
fi

printf '\n\033[1;32mSetup finished.\033[0m Log: %s\n' "$LOG"
if [ -n "${WARNINGS:-}" ]; then
	printf '\n\033[1;33mThings that need your attention:\033[0m%s\n' "$WARNINGS"
fi
case "$DESKTOP" in
kde)      _login="choose \"Plasma (Wayland)\" at the login screen" ;;
hyprland) _login="log in at the login screen (Hyprland starts)" ;;
both)     _hn="Hyprland (FreeBSD)"; is_yes INSTALL_CAELESTIA && _hn="Hyprland (Caelestia)"
          _login="pick \"Plasma (Wayland)\" or \"$_hn\" at the login screen" ;;
*)        _login="log in on the console" ;;
esac
is_live && cat <<EOF

Next steps
  1. Restart:   shutdown -r now
  2. Then $_login as $TARGET_USER.
  3. Change your choices any time:  doas freebsd-setup
  4. Updates:   sysup     (makes a boot environment first, so you can go back)
  5. Snapshots: snap      (list); snap files FILE shows where its old versions are
EOF
[ "$INSTALL_GAMING" = yes ] && is_live && echo "  6. Steam:     steam-setup (once), then: steam"
is_live && echo "  Problems? docs/TROUBLESHOOTING.md in $FBS_SHARE"
true
