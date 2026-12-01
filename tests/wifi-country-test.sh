#!/bin/sh
# tests/wifi-country-test.sh - the Wi-Fi country (lib/wifi.sh): reading it
# from access points' Country IE in "ifconfig -v wlanN list scan", the
# ifconfig arguments for it, the time zone's country, and the generated
# table (lib/wifi-countries.txt). Runs anywhere with a POSIX sh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
FBS_LIB="$HERE/../lib"
FX="$HERE/data/wifi"
WIFI_REGDOMAIN_XML="$FX/regdomain.xml"
WIFI_ZONETAB="$FX/zone.tab"
export FBS_LIB WIFI_REGDOMAIN_XML WIFI_ZONETAB
. "$FBS_LIB/wifi.sh"

# ifconfig stand-in: the recorded scan results for "-v <if> list scan"
SCAN="$FX/scan-de.txt"
ifconfig() { [ "$1" = -v ] && [ "$3" = list ] && cat "$SCAN"; }

pass=0 fail=0
is() { # is NAME GOT WANT
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1: got '$2', want '$3'"; fi
}

# the country most access points announce; the environment byte after the
# two letters (space, I, O, or a raw operating class) does not matter
is "country from the scan (3 of 4 announce DE)" "$(wifi_country_from_scan wlan0)" DE
is "the votes, most first" "$(wifi_country_votes wlan0 | tr '\n' ';')" "3 DE;1 US;"
# one vote per channel: ten names of two routers (channels 52, 116) saying
# US do not outvote three access points saying DE
SCAN="$FX/scan-mesh.txt"
is "a router with many names is one vote" "$(wifi_country_votes wlan0 | tr '\n' ';')" "3 DE;2 US;"
is "the country: DE, not US" "$(wifi_country_from_scan wlan0)" DE
# a tie (two channels each; a name with a space): not the factory US
SCAN="$FX/scan-tie.txt"
is "a tie: the country other than US" "$(wifi_country_from_scan wlan0)" DE
SCAN=/dev/null
is "no access point announces a country" "$(wifi_country_from_scan wlan0)" ""

# ifconfig arguments: country first, then the table's domain. VN is a country
# whose FreeBSD entry is out of date (APAC2: channels 1-11 only).
is "outdated FreeBSD entry: 1-13 (APAC), not APAC2" "$(wifi_country_args VN)" "country VN regdomain APAC"
is "United States: FCC3 (radar channels too)" "$(wifi_country_args US)" "country US regdomain FCC3"
is "Germany: FreeBSD's own domain (ETSI) is right" "$(wifi_country_args DE)" "country DE"
is "a country FreeBSD knows but the table not: FreeBSD's own" \
	"$(FBS_LIB=/nonexistent wifi_country_args ZW)" "country ZW"
is "UK is not a code (ifconfig would take Ukraine)" "$(wifi_country_args UK || echo rejected)" rejected
is "lower case is not a code" "$(wifi_country_args de || echo rejected)" rejected
is "empty" "$(wifi_country_args "" || echo rejected)" rejected

is "time zone Europe/Berlin" "$(wifi_country_from_tz Europe/Berlin)" DE
is "time zone Asia/Bangkok" "$(wifi_country_from_tz Asia/Bangkok)" TH
is "unknown time zone" "$(wifi_country_from_tz Mars/Olympus)" ""
is "no time zone" "$(wifi_country_from_tz "")" ""

# Network names as wpa_cli prints them (printf_encode: \xNN for bytes outside
# ASCII, \" \\ \e \t): connecting needs the name itself, byte for byte.
is "SSID: accented letters (UTF-8)" "$(wifi_ssid_unescape 'Caf\xc3\xa9 Zo\xc3\xab')" "Café Zoë"
is "SSID: Japanese" "$(wifi_ssid_unescape '\xe6\x97\xa5\xe6\x9c\xac\xe8\xaa\x9e')" "日本語"
is "SSID: quote and backslash" "$(wifi_ssid_unescape 'a\"b\\c')" 'a"b\c'
is "SSID: tab" "$(wifi_ssid_unescape 'tab\there')" "$(printf 'tab\there')"
is "SSID: escape character" "$(wifi_ssid_unescape 'esc\ex')" "$(printf 'esc\033x')"
is "SSID: percent sign" "$(wifi_ssid_unescape '100% free')" "100% free"
is "SSID: plain" "$(wifi_ssid_unescape 'Home Net')" "Home Net"

# The generated table: one line per country, a known domain, and the
# domains that ifconfig binds to one country only with that country.
bad=$(awk '!/^#/ && (NF != 4 || $1 !~ /^[A-Z][A-Z]$/ || $2 !~ /^(-|APAC|APAC2|APAC3|ETSI|ETSI2|ETSI3|FCC|FCC3|FCC4|JAPAN|KOREA|TAIWAN|ROW|NONE)$/) { print NR": "$0 }
	!/^#/ && (($2 == "FCC" && $1 != "US") || ($2 == "JAPAN" && $1 != "JP") || ($2 == "ETSI3" && $1 != "RO") || ($2 == "KOREA" && $1 != "KR")) { print NR": "$0 }' \
	"$FBS_LIB/wifi-countries.txt")
is "table lines are well formed" "$bad" ""
is "table: channel 13 where FreeBSD's entry is outdated" "$(awk '$1 == "VN" { print $3 }' "$FBS_LIB/wifi-countries.txt")" "1-13"

echo "wifi-country-test: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
