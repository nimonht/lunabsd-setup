# lib/redact.sh - redact: what reports users may post publicly must not
# show: hardware addresses, Wi-Fi network names, passwords, serial numbers
# (also the kernel's "Serial Number X" lines for disks) and UUIDs. Used by
# tests/desktop-probe.sh and the live stick's report (lunabsd-iso:
# live/luna-live-report). POSIX sh, sourced; tested by tests/redact-test.sh.

redact() {
	sed -E \
		-e 's/([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}/xx:xx:xx:xx:xx:xx/g' \
		-e 's/ssid .* channel/ssid <ssid> channel/' \
		-e "s/(ssid[=:]? *)'[^']*'/\\1'<ssid>'/Ig" \
		-e 's/(ssid[=:]? *)"[^"]*"/\1"<ssid>"/Ig' \
		-e "s/(ssid[=:\" ]+)[^ ,\"'<]+/\\1<ssid>/Ig" \
		-e 's/(psk|password|passwd|wep_key[0-9]?)([=:" ]+)[^ ,"]+/\1\2<secret>/Ig' \
		-e 's/(serial[^=:]*[=:] *)[^ ]+/\1<serial>/Ig' \
		-e 's/(serial number) +[^ ]+/\1 <serial>/Ig' \
		-e 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/<uuid>/g'
}
