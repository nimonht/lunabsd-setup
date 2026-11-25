#!/bin/sh
# tests/redact-test.sh - what the reports users may post publicly hide:
# hardware addresses, Wi-Fi network names, passwords, serial numbers and
# UUIDs. The same redact() is in the live stick's report
# (iso/live/luna-live-report) and in tests/desktop-probe.sh; both must stay
# alike and hide everything below. Lines in the formats FreeBSD and
# wpa_supplicant print. Runs anywhere with a POSIX sh and sed -E.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPORT="$HERE/../iso/live/luna-live-report"
PROBE="$HERE/desktop-probe.sh"

body() { sed -n '/^redact() {$/,/^}$/p' "$1"; }
pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $*"; }

[ "$(body "$REPORT")" = "$(body "$PROBE")" ] && ok || bad "redact() differs between luna-live-report and desktop-probe.sh"
[ -n "$(body "$REPORT")" ] && ok || bad "no redact() found in $REPORT"
eval "$(body "$REPORT")"

# input line | text that must be gone from the output
CASES='ada0: Serial Number WD-WX12A3456789|WD-WX12A3456789
nda0: Serial Number S4EWNX0R123456K|S4EWNX0R123456K
da0: Serial Number 4C530001230807103284|4C530001230807103284
hw.serial: ABC123XYZ|ABC123XYZ
iwlwifi0: base HW address: 8c:16:45:12:34:56, OTP minor version: 0x0|8c:16:45:12:34:56
wlan0: Trying to associate with 00:11:22:33:44:55 (SSID='\''My Home Net'\'' freq=2472 MHz)|My Home Net
wlan0: CTRL-EVENT-SSID-TEMP-DISABLED id=0 ssid="Cafe Wifi" auth_failures=1|Cafe Wifi
	ssid OfficeNet channel 13 (2472 MHz 11g)|OfficeNet
network={ ssid=PlainNet psk=supersecret1 }|supersecret1
	ssid="Quoted Net"|Quoted Net
zfs pool guid 3a7c1f4e-1b2c-4d5e-8f90-123456789abc|3a7c1f4e-1b2c-4d5e-8f90-123456789abc'
while IFS='|' read -r line secret; do
	[ -n "$line" ] || continue
	out=$(printf '%s\n' "$line" | redact)
	case "$out" in
	*"$secret"*) bad "still visible: '$secret' in: $out" ;;
	*) ok ;;
	esac
done <<EOF
$CASES
EOF

# what must stay readable
keep=$(printf '%s\n' 'i915kms: Found KABYLAKE (device ID 591b)' 'regdomain FCC country US' | redact)
[ "$keep" = "$(printf '%s\n' 'i915kms: Found KABYLAKE (device ID 591b)' 'regdomain FCC country US')" ] && ok ||
	bad "changed text that has nothing to hide: $keep"

echo "redact-test: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
