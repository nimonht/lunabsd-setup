#!/bin/sh
# tests/wifi-menu-test.sh - the text installer's Wi-Fi menu (install.sh:
# net_connect, wifi_connect, wifi_country) on LunaBSD's live media, with a
# stand-in luna-wifi and scripted answers. That menu only runs on real Wi-Fi
# hardware. Runs anywhere with a POSIX sh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

eval "$(sed -n '/^net_connect() {/,/^}/p;/^wifi_connect() {/,/^}/p;/^wifi_country() {/,/^}/p' "$HERE/../install.sh")"

# luna-wifi stand-in: records its calls; "connect" reads the password
mkdir -p "$T/bin"
cat > "$T/bin/luna-wifi" <<'STUB'
#!/bin/sh
case "$1" in
devices) echo iwlwifi0 ;;
scan) printf -- '-50\twpa\tHome Net\n-60\topen\tCafe\n-70\twpa\tOffice\n' ;;
country) [ -n "${2:-}" ] && { echo "country $2" >> "$T/calls"; echo "country $2 regdomain APAC"; exit 0; }; echo US ;;
connect) read -r p; echo "connect $2 password=$p" >> "$T/calls"
	# (luna-wifi's own words)
	case "$2:$p" in
	Office:*) echo "luna-wifi: could not connect to Office: check the password, or come closer to the access point" >&2; exit 1 ;;
	*:nodhcp) echo "luna-wifi: Connected to $2, but the router gave no address (DHCP). Try again, or check the router." >&2; exit 1 ;;
	*:silent) exit 1 ;;
	esac ;;
esac
STUB
chmod +x "$T/bin/luna-wifi"
PATH="$T/bin:$PATH"
export T PATH

# ui stand-ins: answers come one per call from $T/answers
# (no answers left: the dialog is cancelled, as Esc would; a test cannot loop)
answer() {
	[ -s "$T/answers" ] || return 1
	_a=$(sed -n 1p "$T/answers"); sed -i.bak 1d "$T/answers"; printf '%s' "$_a"
}
ui_menu() { echo "menu: $2 [$*]" >> "$T/screens"; answer; }
ui_password() { echo "password: $2" >> "$T/screens"; answer; }
ui_input() { echo "input: $1" >> "$T/screens"; answer; }
ui_info() { :; }
ui_msg() { echo "msg: $2" >> "$T/screens"; }

pass=0 fail=0
run() { # run NAME ANSWERS WANT-CALLS [WANT-IN-SCREENS]
	printf '%s\n' $2 | tr '_' ' ' > "$T/answers"
	: > "$T/calls"; : > "$T/screens"
	net_connect
	calls=$(tr '\n' ';' < "$T/calls")
	if [ "$calls" = "$3" ] && { [ -z "${4:-}" ] || grep -q -- "$4" "$T/screens"; }; then
		pass=$((pass + 1))
	else
		fail=$((fail + 1)); echo "FAIL $1: calls='$calls' want '$3'"; sed 's/^/   /' "$T/screens"
	fi
}

run "pick a secured network, type its password" "1 secret12" "connect Home Net password=secret12;" "password: Password for Home Net"
run "an open network asks no password" "2" "connect Cafe password=;"
run "a failed connection says why, then back" "3 password1 back" "connect Office password=password1;" "msg: Could not connect to Office: check the password"
run "no address from the router: luna-wifi's sentence alone" "1 nodhcp back" "connect Home Net password=nodhcp;" "^msg: Connected to Home Net, but the router gave no address"
run "a failure without a reason still names the network" "1 silent back" "connect Home Net password=silent;" "msg: Could not connect to Home Net: no reason given"
run "set the country, then pick" "country vn 1 password1" "country VN;connect Home Net password=password1;" "Wi-Fi country: US"
run "back without choosing" "back" ""
run "the password goes to luna-wifi as typed (wpa_supplicant judges it)" "1 short" "connect Home Net password=short;"

echo "wifi-menu-test: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
