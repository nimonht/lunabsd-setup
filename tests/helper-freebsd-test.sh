#!/bin/sh
#
# tests/helper-freebsd-test.sh - lunabsd-helper for real: pkexec, polkit
# and pkg on FreeBSD (as root, on a throwaway machine: CI's VM). It installs
# the helper and its policy, lets one test user through without a password
# (a polkit rule for that user only), and installs and removes a package.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
HL=/usr/local/libexec/lunabsd-helper
pass=0 fail=0
ok() {
	if [ "$2" = "$3" ]; then echo "ok:   $1"; pass=$((pass + 1))
	else echo "FAIL: $1"; echo "  expected: $2"; echo "  got:      $3"; fail=$((fail + 1)); fi
}
info() { echo "info: $*"; }

install -d /usr/local/libexec /usr/local/share/polkit-1/actions /usr/local/etc/polkit-1/rules.d
install -m 755 "$HERE/files/helper/lunabsd-helper" "$HL"
install -m 644 "$HERE/files/helper/org.lunabsd.helper.policy" /usr/local/share/polkit-1/actions/
cat > /usr/local/etc/polkit-1/rules.d/00-lunabsd-helper-test.rules <<'R'
polkit.addRule(function(action, subject) {
	if (action.id.indexOf("org.lunabsd.helper.") == 0 && subject.user == "probe")
		return polkit.Result.YES;
});
R
sysrc -q dbus_enable=YES > /dev/null
service dbus status > /dev/null 2>&1 || service dbus start > /dev/null 2>&1
pw useradd probe -m -s /bin/sh 2> /dev/null || true
info "polkit $(pkg query %v polkit), pkg $(pkg -v)"
U() { su -m probe -c "$*" < /dev/null 2> /tmp/helper-err; }
P() { U "pkexec $HL $*"; }

ok "polkit knows every verb's action" "autoremove clean install remove service upgrade" \
	"$(pkaction 2> /dev/null | sed -n 's/^org\.lunabsd\.helper\.//p' | sort | tr '\n' ' ' | sed 's/ $//')"
pkg info -e figlet && pkg delete -y figlet > /dev/null 2>&1

# what pkg writes to an event pipe, byte for byte (the helper relays it)
rm -f /tmp/ev.fifo /tmp/ev.raw; mkfifo /tmp/ev.fifo
(cat /tmp/ev.fifo > /tmp/ev.raw) &
_cat=$!
env EVENT_PIPE=/tmp/ev.fifo ASSUME_ALWAYS_YES=yes pkg install -y figlet > /dev/null 2>&1
wait "$_cat"
info "pkg's event pipe: $(wc -c < /tmp/ev.raw | tr -d ' ') bytes, $(wc -l < /tmp/ev.raw | tr -d ' ') newlines; the start:"
od -c /tmp/ev.raw | head -8 | sed 's/^/info:   /'
pkg delete -y figlet > /dev/null 2>&1

out=$(P install figlet); rc=$?
ok "install through pkexec" "0 done 0" "$rc $(echo "$out" | tail -1)"
ok "... figlet is installed" 0 "$(pkg info -e figlet; echo $?)"
_ev=$(echo "$out" | grep -Ec '^event \{ ?"type": ?"')
ok "... pkg's progress came as JSON events" yes "$([ "$_ev" -gt 0 ] && echo yes || echo "no ($(echo "$out" | head -3 | tr '\n' ' '))")"
info "  events: $_ev, kinds: $(echo "$out" | sed -n 's/^event { *"type": *"\([A-Z_]*\)".*/\1/p' | sort -u | tr '\n' ' ')"
ok "... and no empty ones" 0 "$(echo "$out" | grep -c '^event *$')"
grep -q 'lunabsd-helper.*install figlet (asked by uid' /var/log/messages; ok "... logged, with who asked" 0 $?

out=$(U "$HL plan-remove figlet"); rc=$?
ok "plan-remove as the user, without pkexec" "0 figlet done 0" "$rc $(echo "$out" | tr '\n' ' ' | sed 's/ $//')"
out=$(P remove figlet); rc=$?
ok "remove through pkexec" "0 done 0 gone" "$rc $(echo "$out" | tail -1) $(pkg info -e figlet && echo there || echo gone)"
out=$(P remove pkg); rc=$?
ok "remove pkg itself: refused" 2 "$rc"
out=$(P remove "pkg-$(pkg query %v pkg)"); rc=$?
ok "remove pkg-VERSION (pkg takes it for pkg): refused as well" 2 "$rc"
ok "... and pkg is still there" 0 "$(pkg -N > /dev/null 2>&1; echo $?)"

# stdout and stderr both read to the end, as an app does: the daemon the
# service starts must not keep them open (this would wait for ever)
out=$(su -m probe -c "pkexec $HL service ntpd on" < /dev/null 2>&1); rc=$?
ok "service ntpd on" "0 YES running" "$rc $(sysrc -n ntpd_enable) $(service ntpd status > /dev/null 2>&1 && echo running || echo stopped)"
out=$(P service ntpd off); rc=$?
ok "service ntpd off" "0 NO stopped" "$rc $(sysrc -n ntpd_enable) $(service ntpd status > /dev/null 2>&1 && echo running || echo stopped)"
# avahi: the rc.conf variable is avahi_daemon_enable, the script avahi-daemon
pkg install -y avahi-app > /dev/null 2>&1
out=$(su -m probe -c "pkexec $HL service avahi_daemon on" < /dev/null 2>&1); rc=$?
ok "service avahi_daemon on" "0 YES running" "$rc $(sysrc -n avahi_daemon_enable) $(service avahi-daemon status > /dev/null 2>&1 && echo running || echo stopped)"
out=$(su -m probe -c "pkexec $HL service avahi_daemon off" < /dev/null 2>&1); rc=$?
ok "service avahi_daemon off" "0 NO stopped" "$rc $(sysrc -n avahi_daemon_enable) $(service avahi-daemon status > /dev/null 2>&1 && echo running || echo stopped)"
out=$(P service sendmail on); ok "service: not one of the list" 2 $?

out=$(U "pkexec $HL shell"); rc=$?
ok "a verb without an action of its own: pkexec does not run the helper" refused "$([ "$rc" -ne 0 ] && ! echo "$out" | grep -q '^done' && echo refused || echo "ran ($rc: $out)")"
out=$(U "$HL install figlet"); rc=$?
ok "install without pkexec, as the user: refused" "2 not installed" "$rc $(pkg info -e figlet && echo installed || echo 'not installed')"

rm -f /usr/local/etc/polkit-1/rules.d/00-lunabsd-helper-test.rules
printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
