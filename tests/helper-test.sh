#!/bin/sh
# tests/helper-test.sh - files/helper/lunabsd-helper against stand-ins for
# pkg, sysrc, service, logger and id: only its fixed verbs, only checked
# names, nothing protected removed, nothing removed that was not named,
# pkg's events relayed. A copy of the helper is run with its PATH pointing
# at the stand-ins (the helper has no test hook: it runs as root). The real
# pkexec, polkit and pkg: the FreeBSD job in CI (tests/helper-freebsd-test.sh).
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
check() {
	if [ "$2" = "$3" ]; then echo "ok:   $1"; pass=$((pass + 1))
	else echo "FAIL: $1"; echo "  expected: $2"; echo "  got:      $3"; fail=$((fail + 1)); fi
}
mkdir -p "$T/bin"
# the stand-ins: installed packages and their reverse dependencies in $T/db
# (db/NAME holds the names that depend on NAME); the repositories in $T/repo
cat > "$T/bin/pkg" <<'EOF'
#!/bin/sh
echo "pkg $* EVENT_PIPE=${EVENT_PIPE:+set} ASSUME_ALWAYS_YES=${ASSUME_ALWAYS_YES:-}" >> "$T/calls"
case "$1" in
info) [ -e "$T/db/$3" ] ;;
query)
	case "$2" in
	%n)	# NAME or NAME-VERSION (db/NAME.ver holds a version) answers NAME
		if [ -e "$T/db/$3" ]; then echo "$3"; exit 0; fi
		for _f in "$T"/db/*.ver; do
			[ -e "$_f" ] || continue
			_n=${_f##*/}; _n=${_n%.ver}
			[ "$3" = "$_n-$(cat "$_f")" ] && { echo "$_n"; exit 0; }
		done
		exit 1 ;;
	-a)	# "NAME RDEP", one line per pair
		for _f in "$T"/db/*; do
			case "$_f" in *.ver) continue ;; esac
			for _r in $(cat "$_f"); do echo "${_f##*/} $_r"; done
		done ;;
	*) [ -e "$T/db/$3" ] && tr ' ' '\n' < "$T/db/$3" | sed '/^$/d' ;;
	esac ;;
rquery) [ -e "$T/repo/$3" ] && echo "$3"; exit 0 ;;
install|delete|autoremove|clean)
	[ -n "${EVENT_PIPE:-}" ] && printf '{"type":"INFO_PROGRESS_TICK","data":{"current":1,"total":1}}\n' > "$EVENT_PIPE"
	# (slow: a second event once the reader of the helper's output has gone)
	[ -e "$T/slow" ] && { sleep 1; printf '{"type":"INFO_PROGRESS_TICK","data":{"current":2,"total":2}}\n' > "$EVENT_PIPE"; }
	# (an install script that starts a daemon: it keeps what it was given)
	[ -e "$T/daemon" ] && { sleep 8 & }
	echo "pkg's own message"
	[ -e "$T/slow" ] && echo finished > "$T/marker"
	exit "$(cat "$T/pkg-rc" 2>/dev/null || echo 0)" ;;
esac
EOF
printf '#!/bin/sh\necho "sysup $*" >> "$T/calls"\n[ -n "${EVENT_PIPE:-}" ] && echo "{\\"type\\":\\"INFO_FETCH_BEGIN\\"}" > "$EVENT_PIPE"\nexit 0\n' > "$T/bin/sysup"
printf '#!/bin/sh\necho "sysrc $*" >> "$T/calls"\n' > "$T/bin/sysrc"
# (its "start" leaves a daemon behind that keeps the output it was given open)
printf '#!/bin/sh\necho "service $*" >> "$T/calls"\n[ "$2" = status ] && exit 1\n[ "$2" = start ] && { sleep 8 & }\necho "service $2 said this"\nexit 0\n' > "$T/bin/service"
printf '#!/bin/sh\necho "logger $*" >> "$T/calls"\n' > "$T/bin/logger"
printf '#!/bin/sh\n[ "$1" = -u ] && { cat "$T/uid"; exit 0; }\nexec /usr/bin/id "$@"\n' > "$T/bin/id"
chmod +x "$T/bin/"*
for c in sh env mktemp mkfifo rm cat tr sed sort printf sleep awk tail; do
	_p=$(command -v "$c") && [ "${_p#/}" != "$_p" ] && ln -sf "$_p" "$T/bin/$c"
done
sed -e "s|^PATH=.*|PATH=$T/bin|" -e "s|/usr/local/sbin/sysup|$T/bin/sysup|" \
	"$HERE/files/helper/lunabsd-helper" > "$T/helper"
export T
H() { sh "$T/helper" "$@" 2> "$T/err"; }
reset() { rm -rf "$T/db" "$T/repo" "$T/calls" "$T/pkg-rc" "$T/slow" "$T/marker" "$T/daemon"; mkdir -p "$T/db" "$T/repo"; echo 0 > "$T/uid"; : > "$T/calls"; }
calls() { grep -E "^$1" "$T/calls" | tr '\n' ';'; }

reset; touch "$T/repo/figlet"
out=$(H install figlet); rc=$?
check "install: pkg install -y -- NAME, with an event pipe, asking nothing" "pkg install -y -- figlet EVENT_PIPE=set ASSUME_ALWAYS_YES=yes;" "$(calls 'pkg install')"
check "... pkg's event is relayed, then done 0" "0|event {\"type\":\"INFO_PROGRESS_TICK\",\"data\":{\"current\":1,\"total\":1}}|done 0" "$rc|$(echo "$out" | tr '\n' '|' | sed 's/|$//')"
check "... pkg's own messages stay out of stderr when it works" "" "$(cat "$T/err")"
check "... and it is logged" 1 "$(grep -c 'logger -t lunabsd-helper install figlet' "$T/calls")"

_tmp0=$(ls -d /tmp/lunabsd-helper.* 2>/dev/null | tr '\n' ' ')
reset; echo 3 > "$T/pkg-rc"; touch "$T/repo/figlet"
out=$(H install figlet); check "pkg fails: its code is passed on" "3 done 3" "$? $(echo "$out" | tail -1)"
check "... and its message goes to stderr, to show why" "pkg's own message" "$(cat "$T/err")"
check "... no temporary file is left" "$_tmp0" "$(ls -d /tmp/lunabsd-helper.* 2>/dev/null | tr '\n' ' ')"

# a process the command leaves running (an install script starting a
# daemon) must not hold the event pipe open: the helper ends when the work does
reset; touch "$T/repo/figlet" "$T/daemon"; _t0=$(date +%s); out=$(sh "$T/helper" install figlet 2>&1); _t1=$(date +%s)
check "install: a process left running does not keep the helper waiting" "yes done 0" "$([ $((_t1 - _t0)) -lt 5 ] && echo yes || echo "no: $((_t1 - _t0)) s") $(echo "$out" | tail -1)"

# the app goes away (window closed): the output is a pipe nobody reads
reset; touch "$T/repo/figlet" "$T/slow"
sh "$T/helper" install figlet 2>&1 | head -c 0
check "install: the work goes on when nobody reads the output (broken pipe)" "finished" "$(cat "$T/marker" 2>/dev/null)"

for bad in "-rf" "a;b" "a b" "" "x\$(id)" "../x" "a*"; do
	reset; touch "$T/repo/figlet"
	out=$(H install "$bad"); rc=$?
	check "install refuses the name '$bad'" "2 0" "$rc $(grep -c 'pkg install' "$T/calls")"
done
reset
out=$(H install nosuch); check "install: a name no repository has is refused" "2 0" "$? $(grep -c 'pkg install' "$T/calls")"
reset; touch "$T/repo/figlet"
out=$(H install -- figlet); check "install: an option before the names is refused" "2 0" "$? $(grep -c 'pkg install' "$T/calls")"

reset; touch "$T/db/lunabsd-hello"; mkdir "$T/cwd"; touch "$T/cwd/lunabsd-x"
out=$(cd "$T/cwd" && H remove lunabsd-hello); check "remove: lunabsd-* stays protected with a file called lunabsd-x in the folder" "2 " "$? $(calls 'pkg delete')"
reset; touch "$T/db/figlet"
out=$(H remove figlet); check "remove: one with nothing depending on it" "0 pkg delete -y -- figlet EVENT_PIPE=set ASSUME_ALWAYS_YES=yes;" "$? $(calls 'pkg delete')"
reset; echo "app2" > "$T/db/libfoo"; touch "$T/db/app2"
out=$(H remove libfoo); check "remove: refused when pkg would take another package along" "2 " "$? $(calls 'pkg delete')"
check "... saying which" 1 "$(grep -c 'also removes app2' "$T/err")"
out=$(H plan-remove libfoo); check "plan-remove lists all that would go" "0|app2|libfoo|done 0" "$?|$(echo "$out" | tr '\n' '|' | sed 's/|$//')"
out=$(H remove libfoo app2); check "remove: all of them named, it goes ahead" "0 pkg delete -y -- libfoo app2 EVENT_PIPE=set ASSUME_ALWAYS_YES=yes;" "$? $(calls 'pkg delete')"
reset; echo "plasma6-plasma" > "$T/db/plasma6-kscreen"; touch "$T/db/plasma6-plasma"
out=$(H remove plasma6-kscreen plasma6-plasma); check "remove: never what the desktop needs, even named" "2 " "$? $(calls 'pkg delete')"
reset; echo "lunabsd-hello" > "$T/db/qt6-base"; touch "$T/db/lunabsd-hello"
out=$(H plan-remove qt6-base); check "plan-remove marks the protected ones" "lunabsd-hello" "$(echo "$out" | sed -n 's/^protected //p')"
reset; touch "$T/db/pkg"
out=$(H remove pkg); check "remove: never pkg itself" "2 " "$? $(calls 'pkg delete')"
reset; touch "$T/db/pkg"; echo 1.0 > "$T/db/pkg.ver"
out=$(H remove pkg-1.0); check "remove: pkg-1.0 is pkg (NAME-VERSION), refused as protected" "2 0 1" "$? $(calls 'pkg delete' | grep -c .) $(grep -c 'pkg cannot be removed' "$T/err")"
out=$(H plan-remove pkg-1.0); check "plan-remove: pkg-1.0 is listed as pkg, protected" "protected pkg" "$(echo "$out" | sed -n 1p)"
reset; touch "$T/db/figlet"; echo 1.2 > "$T/db/figlet.ver"
out=$(H remove figlet-1.2); check "remove: NAME-VERSION is resolved to NAME for pkg delete" "0 pkg delete -y -- figlet EVENT_PIPE=set ASSUME_ALWAYS_YES=yes;" "$? $(calls 'pkg delete')"
reset
out=$(H remove nosuch); check "remove: not installed" 2 $?

# plan: the reverse dependencies, transitively (a <- b <- c: c needs b, b needs a)
reset; echo b > "$T/db/a"; echo c > "$T/db/b"; touch "$T/db/c" "$T/db/other"; echo c > "$T/db/other"
out=$(H plan-remove a); check "plan-remove: a chain a <- b <- c is followed" "a|b|c|done 0" "$(echo "$out" | tr '\n' '|' | sed 's/|$//')"
check "... with one pkg query -a for everything, none a package" "1 0" "$(grep -c '^pkg query -a' "$T/calls") $(grep -c '^pkg query %rn' "$T/calls")"

reset; echo 1000 > "$T/uid"; touch "$T/repo/figlet"
out=$(H install figlet); check "not root (not through pkexec): refused" "2 0" "$? $(grep -c 'pkg install' "$T/calls")"
reset; echo 1000 > "$T/uid"; touch "$T/db/figlet"
out=$(H plan-remove figlet); check "plan-remove works for any user" "0 figlet" "$? $(echo "$out" | head -1)"

reset
out=$(H upgrade); check "upgrade: sysup -p -y, with an event pipe" "0 sysup -p -y;" "$? $(calls sysup)"
check "... its events relayed" 1 "$(echo "$out" | grep -c '^event {"type":"INFO_FETCH_BEGIN"}')"
reset; out=$(H upgrade now); check "upgrade takes no arguments" 2 $?
reset; out=$(H autoremove); check "autoremove" "0 pkg autoremove -y EVENT_PIPE=set ASSUME_ALWAYS_YES=yes;" "$? $(calls 'pkg autoremove')"
reset; out=$(H clean); check "clean" "0 pkg clean -a -y EVENT_PIPE=set ASSUME_ALWAYS_YES=yes;" "$? $(calls 'pkg clean')"

reset; out=$(H service sshd on); check "service on: enabled and started" "0 sysrc sshd_enable=YES;service sshd status;service sshd start;" "$? $(calls '(sysrc|service)')"
# the caller reads the helper's output to the end: a daemon the service
# started must not keep it open
reset; _t0=$(date +%s); out=$(sh "$T/helper" service sshd on 2>&1); _t1=$(date +%s)
check "service on: the helper's output ends when the helper does (not when the daemon does)" yes "$([ $((_t1 - _t0)) -lt 5 ] && echo yes || echo "no: $((_t1 - _t0)) s")"
check "... and the service's own message still reaches the caller" 1 "$(echo "$out" | grep -c 'service start said this')"
reset; out=$(H service avahi_daemon on); check "service avahi_daemon: the variable is avahi_daemon_enable, the script avahi-daemon" "0 sysrc avahi_daemon_enable=YES;service avahi-daemon status;service avahi-daemon start;" "$? $(calls '(sysrc|service)')"
reset; out=$(H service sshd off); check "service off: disabled (not running: nothing to stop)" "0 sysrc sshd_enable=NO;service sshd status;" "$? $(calls '(sysrc|service)')"
reset; out=$(H service sendmail on); check "service: only the listed ones" "2 " "$? $(calls 'sysrc')"
reset; out=$(H service sshd maybe); check "service: on or off only" "2 " "$? $(calls 'sysrc')"
reset; out=$(H service "sshd_enable=YES foo" on); check "service: no sysrc injection" "2 " "$? $(calls 'sysrc')"

reset; out=$(H shell); check "an unknown verb is refused" "2 done 2" "$? $(echo "$out" | tail -1)"
reset; out=$(H); check "no verb" 2 $?

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
