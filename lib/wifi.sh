# lib/wifi.sh - the Wi-Fi country. Which channels a Wi-Fi card may use
# depends on the country it is in, and FreeBSD's ifconfig gives every new
# Wi-Fi interface the United States' rules unless told otherwise (FCC:
# 2.4 GHz channels 1-11, no 5 GHz radar channels). Networks on channels
# 12-13 or 52-144, common in Europe and Asia, then never show up. POSIX sh,
# sourced; needs FBS_LIB.
#
#   wifi_country_args CC        "country CC regdomain RD": ifconfig arguments
#                               (rc.conf create_args_wlanN); nothing when
#                               FreeBSD does not know the country
#   wifi_country_from_scan IF   the country most access points in IF's scan
#                               results announce (their 802.11d Country IE)
#   wifi_country_probe DEV      the same for a Wi-Fi device without an
#                               interface yet (iwlwifi0): a short scan on a
#                               temporary one, which is removed again
#   wifi_country_from_tz TZ     the country of a time zone (Europe/Berlin: DE)
#
# The regulatory domain for a country comes from wifi-countries.txt (made by
# wifi-countries.py from Linux's up-to-date database), because FreeBSD's own
# table is old in places: a country gets 2.4 GHz channels 1-11 there, while
# the country allows 1-13.

WIFI_REGDOMAIN_XML=${WIFI_REGDOMAIN_XML:-/etc/regdomain.xml}
WIFI_ZONETAB=${WIFI_ZONETAB:-/usr/share/zoneinfo/zone.tab}
WIFI_PROBE_IF=wlan99
WIFI_SCAN_SECONDS=12

wifi_country_args() {
	case "$1" in [A-Z][A-Z]) ;; *) return 1 ;; esac
	# The exact code: ifconfig would also take the start of a country's
	# name ("UK" is Ukraine there).
	grep -q "<country id=\"$1\">" "$WIFI_REGDOMAIN_XML" 2>/dev/null || return 1
	# "-": FreeBSD's own domain for the country is right
	_wifi_rd=$(awk -v cc="$1" '$1 == cc && $2 != "-" { print $2; exit }' "$FBS_LIB/wifi-countries.txt" 2>/dev/null)
	# country first: "regdomain RD country CC" would give the country's own
	# FreeBSD domain instead, without a word
	echo "country $1${_wifi_rd:+ regdomain $_wifi_rd}"
}

wifi_country_from_scan() {
	LC_ALL=C ifconfig -v "$1" list scan 2>/dev/null |
		LC_ALL=C sed -n 's/.* COUNTRY<\([A-Z][A-Z]\).*/\1/p' |
		sort | uniq -c | sort -k1,1nr -k2,2 | awk 'NR == 1 { print $2 }'
}

wifi_country_probe() {
	# (one left over from an interrupted probe would keep the card busy)
	ifconfig "$WIFI_PROBE_IF" destroy > /dev/null 2>&1
	ifconfig "$WIFI_PROBE_IF" create wlandev "$1" > /dev/null 2>&1 || return 0
	# roaming manual: scan only, never join an open network on the way
	ifconfig "$WIFI_PROBE_IF" roaming manual up > /dev/null 2>&1 &&
		timeout "$WIFI_SCAN_SECONDS" ifconfig "$WIFI_PROBE_IF" scan > /dev/null 2>&1
	wifi_country_from_scan "$WIFI_PROBE_IF"
	ifconfig "$WIFI_PROBE_IF" destroy > /dev/null 2>&1
	return 0
}

wifi_country_from_tz() {
	[ -n "$1" ] || return 0
	awk -v tz="$1" '$1 !~ /^#/ && $3 == tz { print $1; exit }' "$WIFI_ZONETAB" 2>/dev/null
}
