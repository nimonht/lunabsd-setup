#!/bin/sh
# tests/install-state-test.sh - install.sh's run state and the partitions an
# unfinished installation leaves, with stand-ins for FreeBSD's disk tools:
# part_list on a recorded "gpart list", stale_parts (what --probe reports and
# --cleanup removes: an unfinished installation's pool and swap, never a
# finished one, an encrypted one, one in use or someone else's), the status
# file (st_write/st_get/st_put) and --status.
# This proves the logic. The tools themselves (fstyp -u, the read-only pool
# import, lockf, --stop, a broken pipe, a killed installation) were run on
# the live system in QEMU; FreeBSD's sh is not this host's sh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
D="$HERE/data/install"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
TAB=$(printf '\t')
LOG=/dev/null MNT=/mnt
pass=0 fail=0
check() {	# check NAME EXPECTED ACTUAL
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok:   $1"
	else fail=$((fail + 1)); printf 'FAIL: %s\n  expected: %s\n  got:      %s\n' "$1" "$2" "$3"; fi
}

eval "$(sed -n '/^part_list() {/,/^}/p;/^parts_in_use() {/,/^}/p;/^zfs_part_kind() {/,/^}/p
	/^stale_parts() {/,/^}/p;/^st_write() {/,/^}/p;/^st_get() /p;/^st_put() {/,/^}/p' "$HERE/../install.sh")"

# --------------------------------------------------------- stand-ins ---
# The disk: EFI, Windows, fbsd-zfs (p3) and fbsd-swap (p4), as an
# installation next to Windows makes them (recorded on the live system).
GPART_LIST="$D/gpart-list-vtbd0.txt"
gpart() { [ "$1" = list ] && cat "$GPART_LIST"; }
glabel() { cat "$D/glabel-status.txt"; }
mount() { cat "$T/mounts" 2>/dev/null; }
swapctl() { echo "Device 1K-blocks Used"; cat "$T/swap" 2>/dev/null; }
geli() { cat "$T/geli" 2>/dev/null; }
fstyp() { [ -f "$T/fs.${2#/dev/}" ] || return 1; cat "$T/fs.${2#/dev/}"; }
zdb() { [ -f "$T/fs.${2#/dev/}" ] && [ "$(cat "$T/fs.${2#/dev/}")" = zfs ] && echo "    pool_guid: 1234"; }
zpool() {
	case "$1" in
	status) cat "$T/zstatus" 2>/dev/null ;;
	import) echo "import $*" >> "$T/zcalls"; [ -f "$T/importable" ] ;;
	export) echo "export $*" >> "$T/zcalls" ;;
	esac
}
# the imported pool: marked as being installed (zmark), marked finished by
# do_finish (installed), and/or with an @installed snapshot (finished)
zfs() {
	case "$1" in
	get)	# zfs get -H -o value PROPERTY POOL
		case "$5" in
		lunabsd:installing) if [ -f "$T/zmark" ]; then echo yes; else echo -; fi ;;
		lunabsd:installed) if [ -f "$T/installed" ]; then echo 2026-11-30T06:00Z; else echo -; fi ;;
		esac ;;
	list) [ -f "$T/finished" ] ;;
	esac
}
reset() { rm -f "$T"/mounts "$T"/swap "$T"/geli "$T"/fs.* "$T"/zstatus "$T"/zcalls "$T"/importable "$T"/finished "$T"/zmark "$T"/installed; GPART_LIST="$D/gpart-list-vtbd0.txt"; }
stale() { stale_parts vtbd0 | awk -F'\t' '{ printf "%s%s=%s", (NR > 1 ? " " : ""), $1, $4 }'; }

# ------------------------------------------------------------ part_list ---
check "part_list reads gpart list (empty label as -)" \
	"vtbd0p1 efi efiboot0 1|vtbd0p2 ms-basic-data - 2|vtbd0p3 freebsd-zfs fbsd-zfs 3|vtbd0p4 freebsd-swap fbsd-swap 4" \
	"$(part_list vtbd0 | awk -F'\t' '{ printf "%s%s %s %s %s", (NR > 1 ? "|" : ""), $1, $2, $3, $6 }')"

# ---------------------------------------------------------- stale_parts ---
reset; echo zfs > "$T/fs.vtbd0p3"; : > "$T/importable"; : > "$T/zmark"
check "unfinished pool (still marked lunabsd:installing): its partition and its swap are listed" "vtbd0p3=unfinished vtbd0p4=unfinished" "$(stale)"
check "the pool is imported read-only, under another name, and exported again" "yes yes" \
	"$(grep -q 'import import -N -f -d /dev/vtbd0p3 -o readonly=on -o cachefile=none -t 1234' "$T/zcalls" && echo yes) $(grep -q '^export export fbsstale' "$T/zcalls" && echo yes)"

reset; echo zfs > "$T/fs.vtbd0p3"; : > "$T/importable"; : > "$T/installed"
check "a finished installation (do_finish took the mark away) is never listed, nor its swap" "" "$(stale)"
reset; echo zfs > "$T/fs.vtbd0p3"; : > "$T/importable"; : > "$T/finished"
check "an older installer's finished system (@installed, no mark) is never listed" "" "$(stale)"
reset; echo zfs > "$T/fs.vtbd0p3"; : > "$T/importable"; : > "$T/zmark"; : > "$T/installed"
check "the mark wins (do_finish failed between its two steps): unfinished" "vtbd0p3=unfinished vtbd0p4=unfinished" "$(stale)"
reset; echo zfs > "$T/fs.vtbd0p3"; : > "$T/importable"
check "no mark and no snapshot (deleted by its user, or an older installer's): unknown, never removed" "vtbd0p3=unknown vtbd0p4=unknown" "$(stale)"

reset; echo geli > "$T/fs.vtbd0p3"
check "encrypted: cannot be checked, so unknown (never removed)" "vtbd0p3=unknown vtbd0p4=unknown" "$(stale)"

reset; echo zfs > "$T/fs.vtbd0p3"
check "a pool that cannot be imported: unknown" "vtbd0p3=unknown vtbd0p4=unknown" "$(stale)"

reset
check "no file system at all (stopped before the pool): empty" "vtbd0p3=empty vtbd0p4=empty" "$(stale)"

reset; echo zfs > "$T/fs.vtbd0p3"; : > "$T/importable"; printf '\t  /dev/gpt/fbsd-zfs  ONLINE  0 0 0\n' > "$T/zstatus"
check "a pool in use (imported): neither it nor its swap" "" "$(stale)"

reset; printf '/dev/gpt/fbsd-swap\t1048576\t0\n' > "$T/swap"
check "swap in use: not listed (its unfinished zfs partition is)" "vtbd0p3=empty" "$(stale)"

reset; sed 's/label: fbsd-zfs/label: data/; s/label: fbsd-swap/label: fbsd-swapX/' "$D/gpart-list-vtbd0.txt" > "$T/foreign"
GPART_LIST="$T/foreign"
check "someone else's labels are never ours" "" "$(stale)"

reset; sed 's/type: freebsd-zfs/type: freebsd-ufs/' "$D/gpart-list-vtbd0.txt" > "$T/ufs"
GPART_LIST="$T/ufs"
check "our label on another type of partition: not ours (the swap then has no system: empty)" "vtbd0p4=empty" "$(stale)"

# ---------------------------------------------------------- status file ---
STATE_DIR="$T/st"; mkdir -p "$STATE_DIR"
_action=install RUN_ID=R1 ST_STATE=running ST_EXIT="" ST_CLEANUP="" ST_LEFT="" INSTALL_MODE=alongside INSTALL_DISK=nda0
st_write
check "status file" "run=R1 pid=$$ state=running mode=alongside disk=nda0" "$(tr '\n' ' ' < "$STATE_DIR/status" | sed 's/ $//')"
st_put state stopping
check "st_put changes one value" "stopping alongside" "$(st_get state) $(st_get mode)"
ST_STATE=stopped ST_EXIT=130 ST_CLEANUP=partial ST_LEFT="nda0p5"
st_write
check "final state" "stopped 130 partial nda0p5" "$(st_get state) $(st_get exit) $(st_get cleanup) $(st_get left)"
check "no temporary file left" "status" "$(ls "$STATE_DIR")"
_action=probe ST_STATE=running
st_write
check "only an installation writes the status" "stopped" "$(st_get state)"

# ------------------------------------------------------------- --status ---
# (lockf stand-in: "locked" while $T/locked exists, as lockf -t 0 answers 75)
mkdir -p "$T/bin"
cat > "$T/bin/lockf" <<'STUB'
#!/bin/sh
[ -e "$T/locked" ] && exit 75
while [ $# -gt 0 ]; do case "$1" in -k|-s|-n|-w) shift ;; -t) shift 2 ;; *) break ;; esac; done
shift
exec "$@"
STUB
chmod +x "$T/bin/lockf"
st() { env T="$T" PATH="$T/bin:$PATH" FBS_STATE_DIR="$T/s2" FBS_LOCK_FILE="$T/lock" sh "$HERE/../install.sh" --status 2>&1; }
check "--status: nothing ran" "idle" "$(st)"
mkdir -p "$T/s2"; printf 'run=G7\npid=4242\nstate=done\nexit=0\n' > "$T/s2/status"
check "--status: the last run ended" "ended${TAB}G7${TAB}done${TAB}0" "$(st)"
printf 'run=G8\npid=4243\nstate=running\n' > "$T/s2/status"
check "--status: says running but holds no lock: crashed" "crashed${TAB}G8" "$(st)"
: > "$T/locked"
check "--status: the lock is held, but not by that run (it is dead): busy, naming nothing" "busy${TAB}${TAB}" "$(st)"
check "--probe while the lock is held: only busy, at once" "busy${TAB}${TAB}" \
	"$(env T="$T" PATH="$T/bin:$PATH" FBS_STATE_DIR="$T/s2" FBS_LOCK_FILE="$T/lock" sh "$HERE/../install.sh" --probe 2>&1)"
# a second installation is refused and tells the graphical installer why
out=$(env T="$T" PATH="$T/bin:$PATH" FBS_STATE_DIR="$T/s2" FBS_LOCK_FILE="$T/lock" sh "$HERE/../install.sh" --config /dev/null --yes --run-id G9 2>&1); rc=$?
check "a second installation is refused (exit 75)" "75" "$rc"
check "... with a reason for the graphical installer" "another installation is running (process 4243): wait for it to finish, or stop it first" "$(cat "$T/s2/refused.G9" 2>/dev/null)"
check "... and the running one's status is left alone" "G8 running" "$(sed -n 's/^run=//p' "$T/s2/status") $(sed -n 's/^state=//p' "$T/s2/status")"
rm -f "$T/locked"

# ---------------------------------------------------------------- --stop ---
inst() { env T="$T" PATH="$T/bin:$PATH" FBS_STATE_DIR="$T/s2" FBS_LOCK_FILE="$T/lock" sh "$HERE/../install.sh" "$@" 2>&1; }
# a stand-in installation: a script called install.sh (as --stop checks), which
# notes how it ended
mkdir -p "$T/run"
cat > "$T/run/install.sh" <<'STUB'
trap 'echo TERM > "$T/run/ended"; exit 143' TERM
i=0; while [ $i -lt ${STUB_TICKS:-100} ]; do sleep 0.1; i=$((i + 1)); done
echo normal > "$T/run/ended"
STUB
start_stub() { rm -f "$T/run/ended" "$T/s2/stop"; env T="$T" STUB_TICKS="${1:-100}" sh "$T/run/install.sh" 2>/dev/null & STUB=$!; sleep 0.2; }
start_stub
printf 'run=G10\npid=%s\nstate=running\n' "$STUB" > "$T/s2/status"
check "--status: a live installation whose lockf is gone still counts (busy)" "busy${TAB}$STUB${TAB}G10" "$(inst --status)"
check "--stop: stops it" "stopped" "$(inst --stop)"
check "... with TERM" "TERM stopping" "$(cat "$T/run/ended" 2>/dev/null) $(sed -n 's/^state=//p' "$T/s2/status")"
wait "$STUB" 2>/dev/null
# a pid from an old status that another program has now
sleep 30 & OTHER=$!
printf 'run=G11\npid=%s\nstate=running\n' "$OTHER" > "$T/s2/status"
: > "$T/locked"
check "--stop: the pid is not an installation's: nothing is signalled" "not running" "$(inst --stop)"
check "... it still runs, and the status is not touched" "yes running" "$(kill -0 "$OTHER" 2>/dev/null && echo yes) $(sed -n 's/^state=//p' "$T/s2/status")"
kill "$OTHER" 2>/dev/null; wait "$OTHER" 2>/dev/null
rm -f "$T/locked"
printf 'run=G12\npid=%s\nstate=done\n' "$$" > "$T/s2/status"
check "--stop: a run that ended is not stopped" "not running" "$(inst --stop)"
# already cleaning up after a failure: waited for, never interrupted, not a stop
start_stub 10
printf 'run=G13\npid=%s\nstate=stopping\ncleaning=failure\n' "$STUB" > "$T/s2/status"
check "--stop during the cleanup: waits for it" "stopped" "$(inst --stop)"
check "... without a signal, and without saying it was stopped" "normal no" "$(cat "$T/run/ended" 2>/dev/null) $([ -e "$T/s2/stop" ] && echo yes || echo no)"
wait "$STUB" 2>/dev/null
check "--run-id needs a value" "yes" "$(inst --config /dev/null --yes --run-id | grep -q 'run-id needs a value' && echo yes)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
