# Stage: network - Wi-Fi regulatory domain and a graphical network manager.

. "$FBS_LIB/wifi.sh"
# Wi-Fi channels differ per country (lib/wifi.sh): the time zone's country
# for every wlan in rc.conf without one. A wlan set up on the live system
# keeps the country found there from the access points around.
_tz=$(cat /var/db/zoneinfo 2>/dev/null || true)
_wargs=$(wifi_country_args "$(wifi_country_from_tz "$_tz")" || true)
for _w in $(sysrc -a 2>/dev/null | sed -n 's/^ifconfig_\(wlan[0-9]*\):.*/\1/p' | sort -u); do
	_old=$(sysrc -n "create_args_$_w" 2>/dev/null || true)
	case "$_old" in *country*) continue ;; esac
	[ -n "$_wargs" ] || continue
	sysrc "create_args_$_w=${_old:+$_old }$_wargs" >/dev/null
	say "Wi-Fi $_w: $_wargs (from the time zone, $_tz)"
done

# Intel Wi-Fi set up on the live system with iwlwifi (it prefers iwlwifi to
# iwm: iso/live/luna_live, luna_live_wifi) keeps that driver, or the
# interface named in rc.conf (wlans_iwlwifi0) would not exist: FreeBSD's
# devmatch gives iwm the cards both drivers know. iwlwifi needs its firmware
# package (drivers stage, fwget); without it the card goes back to iwm,
# whose firmware is part of FreeBSD.
_iwl=$(sysrc -a 2>/dev/null | sed -n 's/^wlans_\(iwlwifi[0-9]*\):.*/\1/p')
if [ -n "$_iwl" ] && pkg info -q -g 'wifi-firmware-iwlwifi-kmod*' 2>/dev/null | grep -q .; then
	_bl=$(sysrc -n devmatch_blocklist 2>/dev/null || true)
	case " $_bl " in
	*" if_iwm "*) ;;
	*)	sysrc "devmatch_blocklist=${_bl:+$_bl }if_iwm" >/dev/null
		say "Wi-Fi: Intel card stays with the iwlwifi driver (as on the live system)" ;;
	esac
elif [ -n "$_iwl" ]; then
	for _d in $_iwl; do
		sysrc "wlans_iwm${_d#iwlwifi}=$(sysrc -n "wlans_$_d")" >/dev/null
		sysrc -x "wlans_$_d" >/dev/null
	done
	warn "Wi-Fi: the firmware for the iwlwifi driver could not be installed, so the Intel Wi-Fi card uses the older iwm driver. Networks on channels 12-13 or on 5 GHz radar channels may not show up."
fi

# NetworkMgr: a tray applet to pick Wi-Fi networks, written for FreeBSD.
if [ "$WANT_KDE" = yes ]; then
	pkg_try networkmgr
fi

true   # (a stage must not end on a failed test: setup.sh runs under set -e)
