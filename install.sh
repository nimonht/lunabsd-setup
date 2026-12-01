#!/bin/sh
#
# install.sh - guided FreeBSD installer for desktops and laptops.
#
# Boot the official FreeBSD 15 USB stick, choose "Live System", log in as
# root, connect to the internet (env BSDINSTALL_CONFIGCURRENT=yes bsdinstall
# netconfig), then run this script
# (the one-line bootstrap does all of that for you; see README). It asks a
# few questions, then installs FreeBSD on ZFS and sets up the desktop in one
# go:
#   - erase a whole disk, or install next to Windows/Linux in free space
#   - user account, language, keyboard, time zone, Wi-Fi carried over
#   - KDE Plasma or Hyprland + Caelestia, drivers for the detected hardware
#   - boot menu: FreeBSD added next to your other systems
#
# Nothing is written to any disk before the final "Install" confirmation.
#
# Options:
#   --config FILE   answers for unattended installs (see tests/*.conf)
#   --yes           do not ask anything (needs --config)
#   --dry-run       ask everything, show the plan, write nothing
#   --base-only     install FreeBSD only; run the desktop setup later
#   --force         allow running from an installed system (testing)
#   --probe         print what the graphical installer needs to know (disks,
#                   hardware report, keyboard layouts...) as tab-separated
#                   lines, and exit without asking or changing anything
#   --status        one line about a running or last installation (idle,
#                   busy PID RUN, ended RUN STATE EXIT, crashed RUN)
#   --stop          stop the running installation; what it made is removed
#   --cleanup DISK  remove the partitions an installation that did not finish
#                   left on DISK (only ours, only unfinished; see stale_parts)
#   --run-id ID     run for the graphical installer: its progress, state and
#                   final message go to the state directory (below)
#   --consume-config  delete the --config file once it has been read (it holds
#                   the passwords)
#
# One installation at a time: installing and --cleanup take a lock
# (/var/run/freebsd-install.lock).
# FBS_RESULT_FILE=FILE   write the final message (where the system starts
#                        from, what needs attention) to FILE as well
# FBS_STATE_DIR=DIR      the state directory (default /var/run/luna-install):
#                        status (key=value), out (the output), result

set -eu

REPO_DIR=$(cd "$(dirname "$0")" && pwd)
FBS_LIB="$REPO_DIR/lib"
. "$REPO_DIR/distro.conf"
. "$FBS_LIB/common.sh"
. "$FBS_LIB/hw.sh"
. "$FBS_LIB/ui.sh"
. "$FBS_LIB/wizard.sh"
. "$FBS_LIB/secureboot.sh"
. "$FBS_LIB/defaults.conf"

# (the log is set up below, once it is known what this run does: a probe
# must never empty the log of an installation that is running)
LOG=""
UI_TITLE="$DISTRO_NAME installer"
MNT=/mnt
ESP_TMP=/tmp/fbs-esp
# where disk_efi_systems looks at other EFI partitions (one per run: probes run side by side)
EFI_PROBE_DIR=/tmp/fbs-efi-probe.$$
STATE_DIR=${FBS_STATE_DIR:-/var/run/luna-install}
LOCK_FILE=${FBS_LOCK_FILE:-/var/run/freebsd-install.lock}
TAB=$(printf '\t')
umask 022

# ------------------------------------------------------------ run state ---
# What the graphical installer reads (protocol: lunabsd-installer CLAUDE.md):
# $STATE_DIR/status, rewritten whole (tmp file + mv) so a reader never sees
# half of it.
ST_STATE="" ST_EXIT="" ST_CLEANUP="" ST_LEFT=""
st_write() {
	[ "${_action:-}" = install ] || return 0
	{
		printf 'run=%s\npid=%s\nstate=%s\n' "$RUN_ID" "$$" "$ST_STATE"
		[ -n "${INSTALL_MODE:-}" ] && printf 'mode=%s\n' "$INSTALL_MODE"
		[ -n "${INSTALL_DISK:-}" ] && printf 'disk=%s\n' "$INSTALL_DISK"
		[ -n "$ST_EXIT" ] && printf 'exit=%s\n' "$ST_EXIT"
		[ -n "$ST_CLEANUP" ] && printf 'cleanup=%s\n' "$ST_CLEANUP"
		[ -n "$ST_LEFT" ] && printf 'left=%s\n' "$ST_LEFT"
		true
	} > "$STATE_DIR/status.$$" 2>/dev/null && mv -f "$STATE_DIR/status.$$" "$STATE_DIR/status" 2>/dev/null || true
}
# st_get KEY   a value from the status file ("" when there is none)
st_get() { awk -v k="$1" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$STATE_DIR/status" 2>/dev/null || true; }
# st_put KEY VALUE   change one value of the status file (of another run: --stop)
st_put() {
	[ -f "$STATE_DIR/status" ] || return 0
	awk -v k="$1" -v v="$2" 'index($0, k "=") == 1 { print k "=" v; d = 1; next } { print }
		END { if (!d) print k "=" v }' "$STATE_DIR/status" > "$STATE_DIR/status.stop" 2>/dev/null &&
		mv -f "$STATE_DIR/status.stop" "$STATE_DIR/status" 2>/dev/null || true
}
# lock_held   is an installation (or a clean-up) running? (-k everywhere:
# without it lockf removes the file, and the next one locks a new file)
# Asking takes the lock for a moment, so two checks at once see each other:
# held only when it is held three times, 0.2 s apart (a real run holds it all along).
lock_held() {
	for _lt in 1 2 3; do
		_lh=0; lockf -k -s -t 0 "$LOCK_FILE" true 2>/dev/null || _lh=$?
		[ "$_lh" -eq 75 ] || return 1
		[ "$_lt" = 3 ] || sleep 0.2
	done
	return 0
}
# proc_alive PID   (kill -0 also answers for processes of other users: root here)
# A zombie has ended (kill -0 still answers for it until its parent collects
# it; a parent that is busy elsewhere, such as dash in $(...), can take long).
proc_alive() {
	[ -n "$1" ] && kill -0 "$1" 2>/dev/null || return 1
	case "$(ps -o stat= -p "$1" 2>/dev/null)" in Z*) return 1 ;; esac
	return 0
}
# install_pid   the installation that runs, as its status file names it: the
# state says running or stopping, and that process is alive and is this
# script (a number from an old status may belong to another program by now).
# (The lock is lockf's; lockf can die before the installation it started,
# which then still runs its cleanup: that run counts as running too.)
install_pid() {
	case "$(st_get state)" in running|stopping) ;; *) return 1 ;; esac
	_ip=$(st_get pid)
	proc_alive "$_ip" || return 1
	ps -o command= -p "$_ip" 2>/dev/null | grep -q 'install\.sh' || return 1
	echo "$_ip"
}
# install_busy   an installation or a clean-up runs
install_busy() { install_pid > /dev/null || lock_held; }

# What this run is, before anything else: only installing and --cleanup
# change disks, and they take the lock, by running this script again under
# lockf(1) (as luna-live-report does).
_action=install
for _a in "$@"; do
	case "$_a" in
	--probe) _action=probe ;;
	--status) _action=status ;;
	--stop) _action=stop ;;
	--dry-run) _action=dryrun ;;
	-h|--help) _action=help ;;
	--cleanup) _action=cleanup ;;
	esac
done
RUN_ID=""
_rid_next=no
for _a in "$@"; do
	[ "$_rid_next" = yes ] && { RUN_ID=$_a; break; }
	[ "$_a" = --run-id ] && _rid_next=yes
done
case "$RUN_ID" in *[!A-Za-z0-9._-]*) RUN_ID="" ;; esac
case "$_action" in
install|cleanup)
	if [ -z "${FBS_LOCKED:-}" ]; then
		if install_busy; then
			_lp=$(st_get pid)
			_lmsg="another installation is running${_lp:+ (process $_lp)}: wait for it to finish, or stop it first"
			if [ -n "$RUN_ID" ]; then
				mkdir -p "$STATE_DIR" 2>/dev/null && printf '%s\n' "$_lmsg" > "$STATE_DIR/refused.$RUN_ID" 2>/dev/null
			fi
			printf 'ERROR: %s\n' "$_lmsg" >&2
			exit 75
		fi
		exec env FBS_LOCKED=1 lockf -k -t 2 "$LOCK_FILE" /bin/sh "$0" "$@"
	fi ;;
esac

CONFIG_FILE="" ASSUME_YES=no DRY_RUN=no BASE_ONLY=no FORCE=no PROBE=no CONSUME_CONFIG=no CLEANUP_DISK=""
while [ $# -gt 0 ]; do
	case "$1" in
	--config) CONFIG_FILE=${2:?}; shift ;;
	--yes|-y) ASSUME_YES=yes ;;
	--dry-run) DRY_RUN=yes ;;
	--base-only) BASE_ONLY=yes ;;
	--force) FORCE=yes ;;
	--probe) PROBE=yes ;;
	--status|--stop) ;;
	--cleanup) CLEANUP_DISK=${2:?}; shift ;;
	--run-id) : "${2:?--run-id needs a value}"; shift ;;
	--consume-config) CONSUME_CONFIG=yes ;;
	-h|--help) awk 'NR > 2 && /^#/ { sub(/^# ?/, ""); print; next } NR > 2 { exit }' "$0"; exit 0 ;;
	*) die "unknown option $1" ;;
	esac
	shift
done

# The log: emptied only by an installation (which holds the lock); a dry run
# has its own; probes, --status and --stop write none.
case "$_action" in
install) LOG=/tmp/freebsd-install.log; : > "$LOG" ;;
cleanup) LOG=/tmp/freebsd-install.log; : >> "$LOG" ;;
dryrun) LOG=/tmp/freebsd-install-dry-run.log; : > "$LOG" ;;
*) LOG=/dev/null ;;
esac

# --status: the graphical installer asks it first (re-attaching to an
# installation that runs, or offering to clean up after one that was killed).
if [ "$_action" = status ]; then
	_sr=$(st_get run) _ss=$(st_get state)
	# busy: with the process and the run when an installation runs; with
	# neither when the lock is held by something else (a clean-up, or an
	# installation that has not written its status yet: the status then
	# still names the run before it, which is not the one that runs)
	if _bp=$(install_pid); then printf 'busy\t%s\t%s\n' "$_bp" "$_sr"
	elif lock_held; then printf 'busy\t\t\n'
	else
		case "$_ss" in
		running|stopping) printf 'crashed\t%s\n' "$_sr" ;;
		done|failed|stopped) printf 'ended\t%s\t%s\t%s\n' "$_sr" "$_ss" "$(st_get exit)" ;;
		*) echo idle ;;
		esac
	fi
	exit 0
fi
# --probe while an installation runs: only that (and at once: the graphical
# installer then shows the running installation instead of its pages)
if [ "$_action" = probe ]; then
	if _bp=$(install_pid); then printf 'busy\t%s\t%s\n' "$_bp" "$(st_get run)"; exit 0; fi
	lock_held && { printf 'busy\t\t\n'; exit 0; }
fi

# --stop: the installation runs as root, from a graphical installer that
# cannot signal it. A TERM alone would wait for the step that runs (a pkg
# run can take minutes): TERM the installer first (its trap then runs as
# soon as its current command returns), then the programs it started,
# deepest first; its cleanup() then removes what it made.
kill_tree() {
	for _kc in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$_kc"; done
	kill -TERM "$1" 2>/dev/null || true
}
if [ "$_action" = stop ]; then
	_sp=$(install_pid) || { echo "not running"; exit 0; }
	# Already removing what it made (it failed, or an earlier Stop): that
	# must not be interrupted, and it is not a stop: only wait for it.
	if [ -z "$(st_get cleaning)" ]; then
		: > "$STATE_DIR/stop" 2>/dev/null || true
		st_put state stopping
		kill -TERM "$_sp" 2>/dev/null || true
		for _kc in $(pgrep -P "$_sp" 2>/dev/null); do kill_tree "$_kc"; done
	fi
	_i=0
	while proc_alive "$_sp" && [ "$_i" -lt 120 ]; do sleep 1; _i=$((_i + 1)); done
	if proc_alive "$_sp"; then echo "still running"; exit 1; fi
	echo stopped
	exit 0
fi

# An installation: a fresh state directory (--status, --stop and the
# graphical installer read it); for the graphical installer (--run-id) its
# output goes there too.
if [ "$_action" = install ]; then
	mkdir -p "$STATE_DIR" && chmod 755 "$STATE_DIR"
	rm -f "$STATE_DIR/out" "$STATE_DIR/result" "$STATE_DIR/stop" "$STATE_DIR"/refused.* "$STATE_DIR"/status.*
	ST_STATE=running
	st_write
	[ -n "$RUN_ID" ] && exec >> "$STATE_DIR/out" 2>&1 < /dev/null
	# (until cleanup() takes over below: a check that stops the run still
	# ends it properly)
	trap 'ST_EXIT=$?; ST_STATE=failed; [ -e "$STATE_DIR/stop" ] && ST_STATE=stopped; ST_CLEANUP=none; st_write
		rm -f "$STATE_DIR/stop"' EXIT
	trap 'exit 130' INT TERM
	trap 'exit 129' HUP
	trap 'exit 141' PIPE
fi

# Installer answers (all can come from --config).
INSTALL_DISK="" INSTALL_MODE="" ZFS_SIZE_GB="" SWAP_SIZE="auto" POOL=zroot
HOSTNAME_NEW="" USERNAME="" USER_FULLNAME="" USER_PASSWORD="" ROOT_PASSWORD=""
# Unattended installs may give password hashes (crypt(3) format, e.g. from
# "openssl passwd -6") instead of clear-text passwords.
USER_PASSWORD_HASH="" ROOT_PASSWORD_HASH=""
TIMEZONE="" RTC_LOCAL="auto" BOOT_DEFAULT="keep" BOOT_INTEGRATION="yes"
ENCRYPT=no ENCRYPT_PASSPHRASE=""
# auto: keep Secure Boot working when it is on (docs/SECUREBOOT.md); off: never
SECURE_BOOT=auto
WIZ_LANG="" DESKTOP_LANGUAGE=""
MIN_GB=30
if [ -n "$CONFIG_FILE" ]; then
	. "$CONFIG_FILE"
	# (the graphical installer's answers file holds the passwords)
	[ "$CONSUME_CONFIG" = yes ] && rm -f "$CONFIG_FILE"
fi
TARGET_USER=$USERNAME
st_write

# ----------------------------------------------------------------- checks ---
[ "$(uname -s)" = FreeBSD ] || die "run this from the FreeBSD installer's Live System"
[ "$(id -u)" -eq 0 ] || die "must run as root"
hw_detect
case "$HW_OSREL" in 1[5-9].*) ;; *) die "this installer needs FreeBSD 15 or newer media (this is $HW_OSREL)" ;; esac
[ "$HW_ARCH" = amd64 ] || die "this installer supports amd64 machines"
_rootfs=$(mount -p | awk '$2 == "/" { print $3 " ," $4 ","; exit }')
case "$_rootfs" in
cd9660*|*,ro,*) LIVE_MEDIA=yes ;;
*) LIVE_MEDIA=no ;;
esac
# The LunaBSD live system runs from a ZFS pool in memory (iso/ramdisk).
[ "$(mount -p | awk '$2 == "/" { print $1; exit }')" = lunalive ] && LIVE_MEDIA=yes
[ "$LIVE_MEDIA" = yes ] || [ "$FORCE" = yes ] ||
	die "this is meant to run from the FreeBSD USB stick's Live System, not from an installed FreeBSD. To set up the desktop on this system instead, run: setup.sh"
kldload -n zfs 2>/dev/null || true
ui_init
if [ "$UI_MODE" = auto ] && [ -z "$CONFIG_FILE" ] && [ "$PROBE" != yes ] && [ -z "$CLEANUP_DISK" ]; then
	die "unattended mode needs --config FILE with the answers"
fi

# ---------------------------------------------------------------- cleanup ---
# Whatever way the installer ends, leave the machine in a state it can be
# started again from: nothing mounted, no pool imported, no key file left.
# A failed side-by-side install also removes the partitions it created, so
# the free space is whole again. (An erased disk stays erased.)
# It must also work when the program that started us is gone: the graphical
# installer's window closed (its pipe broken: SIGPIPE), the terminal hung up
# (SIGHUP), or a stop (SIGTERM). So: every signal leads here, nothing here
# may stop on a failed write, and a second signal cannot interrupt it.
PHASE=ask POOL_CREATED=no GELI_ATTACHED=no GELI_KEYFILE="" NEW_PARTS=""
DEV_MOUNTED=no ESP_MOUNTED=no BOOT_TOUCHED=no SB_KEYS_TMP="" SB_FIRMWARE_PENDING=""
EFI_DIR_BACKUP="" EFI_ENTRY_OLD=""
# cmsg TEXT   a cleanup message: to the log, and to the output while it is there
cmsg() { _log "$*"; printf '%s\n' "$*" >&2 2>/dev/null || true; }
# stop_mnt_users   end the programs still using the new system (the desktop
# setup's pkg in the chroot, a shell in it), or its pool cannot be exported
stop_mnt_users() {
	_mp=$(mount -p 2>/dev/null | awk -v m="$MNT" '$2 == m || index($2, m "/") == 1 { print $2 }')
	[ -n "$_mp" ] || return 0
	_pids=$(for _m in $_mp; do fstat -f "$_m" 2>/dev/null | awk 'NR > 1 { print $3 }'; done |
		sort -un | grep -vx "$$" || true)
	[ -n "$_pids" ] || return 0
	_log "stopping programs still using $MNT: $(echo $_pids)"
	# shellcheck disable=SC2086
	kill -TERM $_pids 2>/dev/null; sleep 2
	# shellcheck disable=SC2086
	kill -KILL $_pids 2>/dev/null; sleep 1
	return 0
}
cleanup() {
	_exit=$?
	trap '' INT TERM HUP PIPE
	trap - EXIT
	set +e
	ui_restore_tty 2>/dev/null
	[ -n "$GELI_KEYFILE" ] && rm -f "$GELI_KEYFILE"
	[ -n "$SB_KEYS_TMP" ] && rm -rf "$SB_KEYS_TMP"
	umount "$ESP_TMP" 2>/dev/null
	# (disk_efi_systems mounts there in a subshell, which a signal ends without a trap)
	umount "$EFI_PROBE_DIR" 2>/dev/null || umount -f "$EFI_PROBE_DIR" 2>/dev/null
	rmdir "$EFI_PROBE_DIR" 2>/dev/null
	if [ "$PHASE" = install ]; then
		# (--stop then waits for this instead of interrupting it; the window
		# says why: cleaning=stop after a stop, failure after an error)
		if [ "$_action" = install ]; then
			if [ -e "$STATE_DIR/stop" ]; then st_put cleaning stop; else st_put cleaning failure; fi
			st_put state stopping
		fi
		cmsg ""
		cmsg "The installation did not finish. Cleaning up..."
		stop_mnt_users
		[ "$DEV_MOUNTED" = yes ] && { umount "$MNT/dev" 2>/dev/null || umount -f "$MNT/dev" 2>/dev/null; }
		[ "$ESP_MOUNTED" = yes ] && { umount "$MNT/boot/efi" 2>/dev/null || umount -f "$MNT/boot/efi" 2>/dev/null; }
		[ "$BOOT_TOUCHED" = yes ] && boot_undo
		if [ "$POOL_CREATED" = yes ]; then
			timeout 120 zpool export "$POOL" >> "$LOG" 2>&1 ||
				timeout 120 zpool export -f "$POOL" >> "$LOG" 2>&1 ||
				cmsg "  could not export the pool $POOL"
		fi
		if [ "$GELI_ATTACHED" = yes ]; then timeout 60 geli detach "/dev/gpt/$L_ZFS" >> "$LOG" 2>&1; fi
		if [ "$INSTALL_MODE" = alongside ]; then
			_left=""
			# newest first; "ada0p5" -> index 5
			for _p in $(echo "$NEW_PARTS" | tr ' ' '\n' | sed '1!G;h;$!d'); do
				if timeout 60 gpart delete -i "${_p##*p}" "$INSTALL_DISK" >> "$LOG" 2>&1; then
					cmsg "  removed the unfinished partition $_p"
				else
					_left="$_left $_p"
					cmsg "  could not remove the partition $_p"
				fi
			done
			ST_CLEANUP=complete
			[ -n "$_left" ] && { ST_CLEANUP=partial; ST_LEFT=${_left# }; }
		else
			ST_CLEANUP=erased
		fi
		cmsg "Details: $LOG"
		if [ "$ST_CLEANUP" = partial ]; then
			cmsg "Some partitions it made are still there ($ST_LEFT): start the installer again, it offers to remove them."
		else
			cmsg "It is safe to start the installer again."
		fi
	elif [ "$PHASE" = ask ]; then
		ST_CLEANUP=none
	fi
	if [ "$PHASE" = finished ]; then ST_STATE="done"
	elif [ "$_action" = install ] && [ -e "$STATE_DIR/stop" ]; then ST_STATE=stopped
	else ST_STATE=failed; fi
	ST_EXIT=$_exit
	st_write
	[ "$_action" = install ] && rm -f "$STATE_DIR/stop"
	exit "$_exit"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
trap 'exit 129' HUP
trap 'exit 141' PIPE

# Extra CA for networks with a TLS-intercepting proxy: SSL_CA_CERT_FILE
# replaces the whole trust store, so merge it with the system's own CAs.
EXTRA_CA=""
if [ -n "${SSL_CA_CERT_FILE:-}" ] && [ -f "$SSL_CA_CERT_FILE" ]; then
	EXTRA_CA=$SSL_CA_CERT_FILE
	cat /etc/ssl/cert.pem "$EXTRA_CA" > /tmp/fbs-ca-bundle.pem 2>/dev/null &&
		export SSL_CA_CERT_FILE=/tmp/fbs-ca-bundle.pem
fi

# Where the base system comes from: this FreeBSD version, release sets.
REL=$(uname -r | sed 's/-p[0-9]*$//')
DIST_URL="https://download.freebsd.org/releases/amd64/$REL"

# ------------------------------------------------------------ disk helpers ---

# Disks that can be installed on: everything except the install media.
disk_candidates() {
	_media=""
	_dev=$(mount -p | awk '$2 == "/" { print $1; exit }')
	case "$_dev" in
	/dev/iso9660/*|/dev/ufs/*|/dev/gpt/*|/dev/label/*)
		_lab=${_dev#/dev/}
		_media=$(glabel status -s 2>/dev/null | awk -v l="$_lab" '$1 == l { print $3; exit }')
		_media=$(echo "$_media" | sed -E 's/(p|s)[0-9]+[a-z]?$//') ;;
	/dev/*) _media=$(echo "${_dev#/dev/}" | sed -E 's/(p|s)[0-9]+[a-z]?$//') ;;
	esac
	# The LunaBSD stick or DVD itself: not mounted any more once the live
	# system runs from memory, but still the installer's own disk.
	_stick=$(glabel status -s 2>/dev/null | awk -v l="iso9660/$ISO_LABEL" '$1 == l { print $3; exit }' |
		sed -E 's/(p|s)[0-9]+[a-z]?$//')
	# Disks holding mounted file systems, swap, imported pools or attached
	# encryption are in use.
	_busy=$(parts_in_use | sed -E 's/(p|s)[0-9]+[a-z]?$//' | sort -u)
	for _d in $(sysctl -n kern.disks); do
		case "$_d" in cd*|md*) continue ;; esac
		[ "$_d" = "$_media" ] && continue
		[ "$_d" = "$_stick" ] && continue
		echo "$_busy" | grep -qx "$_d" && continue
		echo "$_d"
	done
}

disk_bytes() { diskinfo "$1" | awk '{ print $3 }'; }
disk_secsize() { diskinfo "$1" | awk '{ print $2 }'; }
disk_descr() {
	_ds=$(geom disk list "$1" 2>/dev/null | awk -F': ' '/descr:/ { print $2; exit }')
	echo "${_ds:-disk}"
}
disk_scheme() { gpart show "$1" 2>/dev/null | awk 'NR == 1 { print $5 }'; }
gb() { echo $(( $1 / 1073741824 )); }

# What is on the disk now, in words.
disk_contents() {
	gpart show -p "$1" 2>/dev/null | awk '
	NR > 1 && $3 != "-" {
		t = $4
		if (t == "efi") e++
		else if (t == "ms-basic-data") w++
		else if (t == "ms-reserved" || t == "ms-recovery") r++
		else if (t ~ /^linux/) l++
		else if (t ~ /^freebsd/) f++
		else if (t ~ /^apple/) a++
		else o++
	}
	END {
		s = ""
		if (w) s = s "Windows/data (" w ") "
		if (l) s = s "Linux (" l ") "
		if (f) s = s "FreeBSD (" f ") "
		if (a) s = s "macOS (" a ") "
		if (e) s = s "EFI "
		if (o) s = s "other (" o ") "
		print (s == "" ? "empty" : s)
	}'
}

# Largest free region on a GPT disk: "start-sector sectors"
disk_free() {
	gpart show "$1" 2>/dev/null | awk '$3 == "-" && $4 == "free" && $2 > max { max = $2; start = $1 } END { print start + 0, max + 0 }'
}

esp_of() { gpart show -p "$1" 2>/dev/null | awk '$4 == "efi" { print $3; exit }'; }

# part_list DISK   its partitions: "NAME<TAB>TYPE<TAB>LABEL<TAB>BYTES<TAB>RAWUUID<TAB>INDEX"
# ("-" for an empty field, e.g. no label)
part_list() {
	gpart list "$1" 2>/dev/null | awk -v OFS='\t' '
	/^Providers:/ { p = 1; next }
	/^Consumers:/ { p = 0 }
	!p { next }
	function out() { if (n != "") print n, d(t), d(l), d(b), d(u), d(i) }
	function d(v) { return v == "" ? "-" : v }    # (read collapses empty tab fields)
	$1 ~ /^[0-9]+\.$/ && $2 == "Name:" { out(); n = $3; t = l = b = u = i = ""; next }
	$1 == "type:" { t = $2 } $1 == "label:" { l = $2 } $1 == "length:" { b = $2 }
	$1 == "rawuuid:" { u = $2 } $1 == "index:" { i = $2 }
	END { out() }'
}

# parts_in_use   partitions (and whole disks) something uses: mounted, swap,
# a vdev of an imported pool, attached encryption; label names (gpt/...,
# also with .eli) mapped back to the partition
parts_in_use() {
	_gl=$(glabel status -s 2>/dev/null)
	{
		mount -p 2>/dev/null | awk '$1 ~ /^\/dev\// { print $1 }'
		swapctl -l 2>/dev/null | awk 'NR > 1 { print $1 }'
		zpool status -P 2>/dev/null | awk '$1 ~ /^\/dev\// { print $1 }'
		geli status -s 2>/dev/null | awk '{ print $1; print $3 }'
	} | sed -E 's#^/dev/##; s#\.eli$##' | while read -r _x; do
		case "$_x" in
		gpt/*|gptid/*|label/*|ufs/*|iso9660/*|diskid/*|msdosfs/*)
			printf '%s\n' "$_gl" | awk -v l="$_x" '$1 == l { print $3; exit }' ;;
		*) printf '%s\n' "$_x" ;;
		esac
	done | sort -u
}

# zfs_part_kind PART   what an fbsd-zfs partition of ours holds:
#   unfinished  a pool still marked lunabsd:installing=yes (do_pool marks it
#               when it makes it, do_finish takes the mark away)
#   finished    a pool without the mark that do_finish finished
#               (lunabsd:installed, or the @installed snapshot of older ones)
#   empty       no file system at all (stopped before the pool was made)
#   unknown     anything else (encrypted, damaged, a pool with neither: an
#               older installer's, or a finished one whose snapshot was
#               deleted): never removed
# The pool is imported read-only, under a temporary name, without mounting.
zfs_part_kind() {
	# (-u: also what cannot be mounted itself: zfs, geli)
	_fs=$(fstyp -u "/dev/$1" 2>/dev/null) || _fs=""
	case "$_fs" in
	"") echo empty; return 0 ;;
	zfs) ;;
	*) echo unknown; return 0 ;;
	esac
	_guid=$(zdb -l "/dev/$1" 2>/dev/null | awk '$1 == "pool_guid:" { print $2; exit }')
	[ -n "$_guid" ] || { echo unknown; return 0; }
	_tp="fbsstale$$"
	if zpool import -N -f -d "/dev/$1" -o readonly=on -o cachefile=none -t "$_guid" "$_tp" >> "$LOG" 2>&1; then
		if [ "$(zfs get -H -o value lunabsd:installing "$_tp" 2>/dev/null)" = yes ]; then _zk=unfinished
		elif [ "$(zfs get -H -o value lunabsd:installed "$_tp" 2>/dev/null)" != - ] ||
			zfs list -H -t snapshot -o name "$_tp@installed" > /dev/null 2>&1; then _zk=finished
		else _zk=unknown; fi
		zpool export "$_tp" >> "$LOG" 2>&1 || zpool export -f "$_tp" >> "$LOG" 2>&1 || true
		echo "$_zk"
	else
		echo unknown
	fi
}

# stale_parts DISK   partitions on DISK that an installation of ours left
# without finishing: "PART<TAB>BYTES<TAB>LABEL<TAB>KIND<TAB>INDEX<TAB>RAWUUID",
# KIND unfinished, empty or unknown (see zfs_part_kind). Only partitions of
# type freebsd-zfs/freebsd-swap whose label is fbsd-zfsN/fbsd-swapN, that
# nothing uses. A swap partition goes with the fbsd-zfs partition of the same
# number (an install's swap is never removed while its system is there).
stale_parts() {
	_inuse=$(parts_in_use)
	_kinds=""
	_pl=$(part_list "$1")
	while IFS="$TAB" read -r _sp _st _sl _sb _su _si; do
		[ -n "$_sp" ] || continue
		printf '%s\n' "$_sl" | grep -Eqx 'fbsd-(zfs|swap)[0-9]*' || continue
		case "$_st:$_sl" in freebsd-zfs:fbsd-zfs*|freebsd-swap:fbsd-swap*) ;; *) continue ;; esac
		printf '%s\n' "$_inuse" | grep -qx "$_sp" && continue
		if [ "$_st" = freebsd-zfs ]; then
			_k=$(zfs_part_kind "$_sp")
		else
			# its system: the fbsd-zfs partition with the same number, on any disk
			_zl="fbsd-zfs${_sl#fbsd-swap}"
			_zp=$(glabel status -s 2>/dev/null | awk -v l="gpt/$_zl" '$1 == l { print $3; exit }')
			if [ -z "$_zp" ]; then _k=empty
			elif printf '%s\n' "$_inuse" | grep -qx "$_zp"; then continue   # its system is in use
			else
				_k=$(printf '%s\n' "$_kinds" | awk -v p="$_zp" '$1 == p { print $2; exit }')
				[ -n "$_k" ] || _k=$(zfs_part_kind "$_zp")
			fi
		fi
		_kinds="$_kinds
$_sp $_k"
		[ "$_k" = finished ] && continue
		printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$_sp" "$_sb" "$_sl" "$_k" "$_si" "$_su"
	done <<EOF
$_pl
EOF
}

# release_disk DISK   (before a clean-up) what an installation that was
# killed outright (no cleanup) still holds on DISK: its pool imported at
# $MNT, mounts there, attached encryption, swap. Only our own pieces: pools
# named zroot/zrootN with altroot $MNT whose devices are fbsd-zfs partitions
# of DISK and that are still marked lunabsd:installing=yes (never a finished
# system someone imported at /mnt to repair it). Nothing else is touched.
# Called only when the status says a run on DISK was killed.
release_disk() {
	_gl=$(glabel status -s 2>/dev/null)
	_ours=$(part_list "$1" | awk -F'\t' '$3 ~ /^fbsd-(zfs|swap)[0-9]*$/ { print $1 }')
	[ -n "$_ours" ] || return 0
	for _rp in $(zpool list -H -o name 2>/dev/null); do
		printf '%s\n' "$_rp" | grep -Eqx 'zroot[0-9]*' || continue
		[ "$(zpool get -H -o value altroot "$_rp" 2>/dev/null)" = "$MNT" ] || continue
		_rv=$(zpool status -P "$_rp" 2>/dev/null | awk '$1 ~ /^\/dev\// { print $1 }' | sed -E 's#^/dev/##; s#\.eli$##')
		_mine=yes
		for _v in $_rv; do
			case "$_v" in gpt/*) _v=$(printf '%s\n' "$_gl" | awk -v l="$_v" '$1 == l { print $3; exit }') ;; esac
			printf '%s\n' "$_ours" | grep -qx "$_v" || _mine=no
		done
		[ -n "$_rv" ] && [ "$_mine" = yes ] || continue
		[ "$(zfs get -H -o value lunabsd:installing "$_rp" 2>/dev/null)" = yes ] || continue
		_log "cleanup $1: releasing the pool $_rp left by an installation that was killed"
		umount -f "$MNT/dev" 2>/dev/null || true
		umount -f "$MNT/boot/efi" 2>/dev/null || true
		stop_mnt_users
		zpool export -f "$_rp" >> "$LOG" 2>&1 || true
	done
	for _rpart in $_ours; do
		_rl=$(printf '%s\n' "$_gl" | awk -v p="$_rpart" '$3 == p { print $1; exit }')
		[ -n "$_rl" ] || continue
		geli status -s 2>/dev/null | awk '{ print $1 }' | grep -qx "$_rl.eli" &&
			{ geli detach "$_rl" >> "$LOG" 2>&1 || true; }
		swapctl -l 2>/dev/null | awk 'NR > 1 { print $1 }' | grep -Eqx "/dev/($_rl|$_rpart)" &&
			{ swapoff "/dev/$_rpart" >> "$LOG" 2>&1 || swapoff "/dev/$_rl" >> "$LOG" 2>&1 || true; }
	done
	return 0
}

# install_cleanup DISK   remove what stale_parts reports as unfinished or
# empty on DISK (decided again here, never taken from the caller), newest
# first. One line each: "removed<TAB>PART<TAB>BYTES" or "kept<TAB>PART<TAB>WHY".
# The partition table is saved to the log first.
install_cleanup() {
	_cl=$(stale_parts "$1" | sort -t "$TAB" -k5,5nr)
	[ -n "$_cl" ] || { _log "cleanup $1: nothing to remove"; return 0; }
	_log "cleanup $1: partition table before:"
	gpart backup "$1" >> "$LOG" 2>&1 || true
	_cfail=0
	while IFS="$TAB" read -r _cp _cb _clab _ck _ci _cu; do
		[ -n "$_cp" ] || continue
		case "$_ck" in
		unfinished|empty) ;;
		*) printf 'kept\t%s\t%s\n' "$_cp" "there is no way to tell whether its installation finished (it is encrypted, damaged, or from an older installer)"; continue ;;
		esac
		# still the partition that was checked?
		_now=$(part_list "$1" | awk -F'\t' -v p="$_cp" '$1 == p { print $5 "|" $3; exit }')
		if [ "$_now" != "$_cu|$_clab" ]; then
			printf 'kept\t%s\t%s\n' "$_cp" "it changed while it was checked"; _cfail=1; continue
		fi
		[ "$_ck" = unfinished ] && { zpool labelclear -f "/dev/$_cp" >> "$LOG" 2>&1 || true; }
		if gpart delete -i "$_ci" "$1" >> "$LOG" 2>&1; then
			_log "cleanup $1: removed $_cp ($_clab, $_ck)"
			printf 'removed\t%s\t%s\n' "$_cp" "$_cb"
		else
			printf 'kept\t%s\t%s\n' "$_cp" "it could not be removed (details: $LOG)"; _cfail=1
		fi
	done <<EOF
$_cl
EOF
	return "$_cfail"
}

# esp_uuid DISK   the partition UUID of the disk's EFI partition (firmware
# boot entries name their partition by it)
esp_uuid() {
	_eu=$(esp_of "$1"); [ -n "$_eu" ] || return 0
	gpart list "$1" 2>/dev/null | awk -v n="$_eu" '$2 == "Name:" { f = ($3 == n) } f && $1 == "rawuuid:" { print $2; exit }'
}

# USB disks: the devices on a USB storage (umass) bus
disk_usb_list() {
	camcontrol devlist -v 2>/dev/null | awk '/^scbus/ { u = /umass/; next }
		u && match($0, /\([^)]*\)$/) { n = split(substr($0, RSTART + 1, RLENGTH - 2), a, ",")
			for (i = 1; i <= n; i++) if (a[i] !~ /^pass/) print a[i] }'
}
disk_removable() {
	case "$1" in mmcsd*|sdda*) return 0 ;; esac
	disk_usb_list | grep -qx "$1"
}

# disk_efi_systems DISK   folders on the disk's EFI partition, i.e. the
# systems it starts (the folder of a Linux system, "Microsoft"); BOOT (the
# fallback path) left out
disk_efi_systems() {
	_ee=$(esp_of "$1"); [ -n "$_ee" ] || return 0
	# (a fixed place cleanup() knows: this runs in $(...), whose variables it never sees)
	_em=$EFI_PROBE_DIR
	mkdir -p "$_em" 2>/dev/null || return 0
	mount -t msdosfs -o ro "/dev/$_ee" "$_em" 2>/dev/null || { rmdir "$_em"; return 0; }
	for _ed in "$_em"/EFI/*/; do
		[ -d "$_ed" ] || continue
		_ed=${_ed%/}; _ed=${_ed##*/}
		case "$_ed" in [Bb][Oo][Oo][Tt]) ;; *) printf '%s\n' "$_ed" ;; esac
	done | paste -sd, - | sed 's/,/, /g'
	umount "$_em" 2>/dev/null || true
	rmdir "$_em" 2>/dev/null || true
}

# efi_systems DISK here|elsewhere   firmware boot entries (not FreeBSD's)
# that start a file from DISK's EFI partition (here) or from another
# partition (elsewhere): NUMBER|NAME|/EFI/path, in boot order. Entries left
# behind by a disk that is no longer in the computer are not systems.
efi_systems() {
	[ "$HW_BOOT" = UEFI ] || return 0
	_su=$(esp_uuid "$1")
	_attached=$(gpart list 2>/dev/null | awk '$1 == "rawuuid:" { print tolower($2) }')
	efibootmgr -v 2>/dev/null | efi_entries | while IFS='|' read -r _sn _sname _sp; do
		_sf=$(efi_file "$_sp"); [ -n "$_sf" ] || continue
		[ "$_sname" = FreeBSD ] && continue
		_pu=$(efi_part_uuid "$_sp")
		[ -n "$_pu" ] && ! printf '%s\n' "$_attached" | grep -qx "$_pu" && continue
		_sh=elsewhere
		[ -n "$_su" ] && printf '%s' "$_sp" | grep -qi "$_su" && _sh=here
		[ "$_sh" = "$2" ] && printf '%s|%s|%s\n' "$_sn" "$_sname" "$_sf"
	done
	return 0
}

# bitlocker_found [SKIP-DISK]   is a Windows partition on any disk (except
# SKIP-DISK) BitLocker-encrypted? (BitLocker volumes carry "-FVE-FS-" at
# byte 3, as util-linux's libblkid/src/superblocks/bitlocker.c checks.)
bitlocker_found() {
	for _bd in $(sysctl -n kern.disks); do
		[ "$_bd" = "${1:-}" ] && continue
		for _bp in $(gpart show -p "$_bd" 2>/dev/null | awk '$4 == "ms-basic-data" { print $3 }'); do
			dd if="/dev/$_bp" bs=512 count=1 2>/dev/null | dd bs=1 skip=3 count=8 2>/dev/null |
				LC_ALL=C grep -aq -- '-FVE-FS-' && return 0
		done
	done
	return 1
}

# chain_ok FILE [ESP_DIR]   can FreeBSD's menu start this loader (key L)?
# FreeBSD's "chain" command does not tell the started program where it was
# loaded from. Windows Boot Manager does not need that; Limine then only
# finds its menu in its default places; the shim of a Linux system cannot find
# GRUB at all. Everything else is reached from the firmware boot menu.
chain_ok() {
	case "$1" in
	*/[Mm]icrosoft/[Bb]oot/bootmgfw.efi) return 0 ;;
	*[Ll]imine*|*/BOOT/BOOTX64.EFI|*/boot/bootx64.efi)
		[ -n "${2:-}" ] || return 1
		LC_ALL=C grep -aq 'CONFIG_B2SUM_SIGNATURE' "$2$1" 2>/dev/null || return 1
		for _cl in limine.conf limine/limine.conf boot/limine.conf boot/limine/limine.conf EFI/BOOT/limine.conf; do
			[ -f "$2/$_cl" ] && return 0
		done
		return 1 ;;
	esac
	return 1
}

# ---------------------------------------------------------------- questions ---

ask_network() {
	_nt=0
	while ! fetch -q -T 15 -o /dev/null "$DIST_URL/MANIFEST" 2>/dev/null; do
		if [ "$UI_MODE" = auto ]; then
			_nt=$((_nt + 1))
			[ "$_nt" -lt 5 ] || die "no internet connection (could not reach download.freebsd.org)"
			sleep 3
			continue
		fi
		_a=$(ui_menu "No internet" "The installer downloads FreeBSD and your desktop, so it needs the internet.

Wired: plug in the cable and choose Retry.
Wi-Fi: choose 'Connect' to pick a network." connect \
			connect "Connect to a network (Wi-Fi or wired)" \
			retry "Retry" \
			quit "Quit the installer") || exit 1
		case "$_a" in
		connect) net_connect ;;
		quit) exit 1 ;;
		esac
	done
}

# net_connect   pick a network. On LunaBSD's live media Wi-Fi goes through
# luna-wifi, the graphical installer's helper: it knows the live system's
# Wi-Fi interface (already made, with its wpa_supplicant, which FreeBSD's own
# dialog would fight with) and the country's channels. Elsewhere (FreeBSD's
# install media) FreeBSD's own dialog.
net_connect() {
	if command -v luna-wifi > /dev/null 2>&1 && [ -n "$(luna-wifi devices 2>/dev/null)" ]; then
		wifi_connect
		return 0
	fi
	BSDINSTALL_TMPETC=/tmp/bsdinstall_etc BSDINSTALL_CONFIGCURRENT=yes bsdinstall netconfig < /dev/tty > /dev/tty 2>&1 || true
}

# wifi_connect   choose a Wi-Fi network and connect to it (luna-wifi)
wifi_connect() {
	_wtab=$(printf '\t')
	while :; do
		ui_info "Wi-Fi" "Looking for Wi-Fi networks..."
		# (no card any more, e.g. a USB stick pulled: an empty list, not the end)
		_nets=$(luna-wifi scan 2>/dev/null) || _nets=""
		set --
		_i=0
		while IFS="$_wtab" read -r _sig _sec _ssid; do
			[ -n "$_ssid" ] || continue
			_i=$((_i + 1))
			eval "_ssid_$_i=\$_ssid _sec_$_i=\$_sec"
			_lock=""; [ "$_sec" = open ] || _lock="  (password)"
			set -- "$@" "$_i" "$_ssid$_lock"
		done <<EOF
$_nets
EOF
		_def=1; [ "$_i" -gt 0 ] || _def=rescan
		_cc=$(luna-wifi country 2>/dev/null) || _cc=""
		set -- "$@" rescan "Look again" \
			country "Wi-Fi country: ${_cc:-not known} (change it when your network is missing)" back "Back"
		_n=$(ui_menu "Wi-Fi" "Choose your network:" "$_def" "$@") || return 0
		case "$_n" in
		back) return 0 ;;
		rescan) continue ;;
		country) wifi_country; continue ;;
		esac
		eval "_ssid=\$_ssid_$_n _sec=\$_sec_$_n"
		_pass=""
		if [ "$_sec" != open ]; then
			_pass=$(ui_password "Wi-Fi" "Password for $_ssid:") || continue
		fi
		ui_info "Wi-Fi" "Connecting to $_ssid (this can take up to a minute)..."
		_err=$(printf '%s\n' "$_pass" | luna-wifi connect "$_ssid" 2>&1) && return 0
		# luna-wifi's reason names the network itself when it knows more
		# ("could not connect to X: ...", "Connected to X, but ..."): said once
		_err=${_err##*luna-wifi: }
		case "$_err" in
		"could not connect to $_ssid:"*|"Connected to $_ssid,"*|"the password was not accepted by $_ssid:"*)
			ui_msg "Wi-Fi" "$(printf '%s\n' "$_err" | awk 'NR == 1 { $0 = toupper(substr($0, 1, 1)) substr($0, 2) } 1')" ;;
		*) ui_msg "Wi-Fi" "Could not connect to $_ssid: ${_err:-no reason given}" ;;
		esac
	done
}

# wifi_country   set the Wi-Fi country by hand: the live system finds it from
# the access points around, which not all of them announce
wifi_country() {
	_c=$(ui_input "Wi-Fi country" "Which Wi-Fi channels may be used depends on the country. Type your country's two-letter code, for example DE for Germany, JP for Japan, US for the United States:" "$(luna-wifi country 2>/dev/null)") || return 0
	_c=$(printf '%s' "$_c" | tr '[:lower:]' '[:upper:]')
	ui_info "Wi-Fi" "Setting the Wi-Fi country to $_c..."
	_err=$(luna-wifi country "$_c" 2>&1) || ui_msg "Wi-Fi country" "${_err##*luna-wifi: }"
}

ask_disk() {
	if [ "$UI_MODE" = auto ] && [ -z "$INSTALL_DISK" ]; then
		die "the config file must set INSTALL_DISK (the disk to install on, e.g. nda0): an unattended install never picks a disk by itself"
	fi
	_args="" _def="" _defsize=0
	for _d in $(disk_candidates); do
		_sz=$(disk_bytes "$_d") _tag=""
		_efi=$(disk_efi_systems "$_d")
		if disk_removable "$_d"; then _tag=" (USB/removable)"
		elif [ "$_sz" -gt "$_defsize" ]; then _def=$_d _defsize=$_sz; fi
		_args="$_args$_d$NL$(gb "$_sz") GB  $(disk_descr "$_d")$_tag  [$(disk_contents "$_d")${_efi:+; starts: $_efi}]$NL"
	done
	[ -n "$_args" ] || die "no disk found to install on"
	# Pre-select the largest built-in disk, never a USB drive (often the
	# backup the README asked for, and the newest disk is listed first).
	_def=${INSTALL_DISK:-${_def:-$(disk_candidates | head -1)}}
	_old=$IFS; IFS=$NL
	# shellcheck disable=SC2086
	INSTALL_DISK=$(ui_menu "Disk" "Install FreeBSD on which disk?" "$_def" $_args) || exit 1
	IFS=$_old
	[ -c "/dev/$INSTALL_DISK" ] || die "/dev/$INSTALL_DISK does not exist"
	# shellcheck disable=SC2046
	in_list "$INSTALL_DISK" $(disk_candidates) ||
		die "$INSTALL_DISK cannot be installed on: it is the installer's own disk or is in use"
}

# alongside_check DISK   can the system go next to what is on DISK? Sets
# SECSIZE, FREE_START, FREE_SECTORS, FREE_GB, HAS_WINDOWS, _scheme,
# _contents, _alongside_ok (yes/no) and _why (the reason, in words).
alongside_check() {
	SECSIZE=$(disk_secsize "$1")
	_scheme=$(disk_scheme "$1")
	_contents=$(disk_contents "$1")
	# shellcheck disable=SC2046
	set -- "$1" $(disk_free "$1"); FREE_START=$2 FREE_SECTORS=$3
	FREE_GB=$(( FREE_SECTORS * SECSIZE / 1073741824 ))
	HAS_WINDOWS=no
	case "$_contents" in *Windows*) HAS_WINDOWS=yes ;; esac

	_alongside_ok=yes _why=""
	if [ "$_contents" = empty ]; then _alongside_ok=no _why="the disk is empty"
	elif [ "$HW_BOOT" != UEFI ]; then _alongside_ok=no _why="this computer started the installer in legacy BIOS mode; installing next to other systems needs UEFI mode"
	elif [ "$_scheme" != GPT ]; then _alongside_ok=no _why="the disk uses the old MBR partition table; only GPT disks are supported for side-by-side installs"
	elif [ -z "$(esp_of "$1")" ]; then _alongside_ok=no _why="there is no EFI system partition on this disk"
	elif [ "$FREE_GB" -lt "$MIN_GB" ]; then
		_alongside_ok=no
		_lst=$(stale_parts "$1")
		_lgb=$(printf '%s\n' "$_lst" | awk -F'\t' '$4 == "unfinished" || $4 == "empty" { b += $2 } END { print int(b / 1073741824) }')
		_ugb=$(printf '%s\n' "$_lst" | awk -F'\t' '$4 == "unknown" { b += $2 } END { print int(b / 1073741824) }')
		if [ "${_lgb:-0}" -gt 0 ]; then
			_why="only $FREE_GB GB is unallocated, because an installation that did not finish still takes $_lgb GB: remove it first (the installer offers this)"
		elif [ "${_ugb:-0}" -gt 0 ]; then
			_why="only $FREE_GB GB is unallocated; FreeBSD partitions the installer cannot check take $_ugb GB (an earlier installation?): if you do not need them, remove them by hand (docs/TROUBLESHOOTING.md, 'Partitions left by an installation that did not finish')"
		else
			_why="only $FREE_GB GB is unallocated; at least $MIN_GB GB is needed (shrink a partition in Windows Disk Management or with GParted first)"
		fi
	fi
}

# ask_leftovers   (text installer) partitions an unfinished installation
# left on the chosen disk: offer to remove them, so the space is free again
# (the graphical installer offers the same on its Disk page)
ask_leftovers() {
	[ "$UI_MODE" = auto ] && return 0
	_lo=$(stale_parts "$INSTALL_DISK" | awk -F'\t' '$4 == "unfinished" || $4 == "empty" { n++; b += $2 } END { if (n) print n, int(b / 1073741824) }')
	[ -n "$_lo" ] || return 0
	# (a dry run holds no lock and writes nothing: it only says so)
	if [ "$DRY_RUN" = yes ]; then
		ui_msg "Unfinished installation" "$INSTALL_DISK has ${_lo%% *} partition(s) (${_lo#* } GB) left by an installation of $DISTRO_NAME that did not finish. (Dry run: nothing is removed; a real installation offers to remove them.)"
		return 0
	fi
	ui_yesno "Unfinished installation" "$INSTALL_DISK has ${_lo%% *} partition(s) (${_lo#* } GB) left by an installation of $DISTRO_NAME that did not finish. Nothing else uses them.

Remove them, so the space is free again?" yes || return 0
	_lr=$(install_cleanup "$INSTALL_DISK") || true
	ui_msg "Unfinished installation" "$(printf '%s\n' "$_lr" | awk -F'\t' '$1 == "removed" { print "Removed " $2 } $1 == "kept" { print "Kept " $2 ": " $3 }')"
}

ask_mode() {
	ask_leftovers
	alongside_check "$INSTALL_DISK"

	case "$INSTALL_MODE" in ""|erase|alongside) ;;
	*) die "INSTALL_MODE must be erase or alongside (got '$INSTALL_MODE')" ;; esac
	_def=${INSTALL_MODE:-}
	[ -z "$_def" ] && { [ "$_alongside_ok" = yes ] && _def=alongside || _def=erase; }
	if [ "$_alongside_ok" = yes ]; then
		INSTALL_MODE=$(ui_menu "Installation type" "$INSTALL_DISK currently holds: $_contents" "$_def" \
			alongside "Install next to the existing systems ($FREE_GB GB free space)" \
			erase "Erase the whole disk and install FreeBSD") || exit 1
	else
		[ "$INSTALL_MODE" = alongside ] && die "cannot install next to the existing systems: $_why"
		[ "$UI_MODE" = auto ] && [ -z "$INSTALL_MODE" ] && [ "$_contents" != empty ] &&
			die "cannot install next to the existing systems on $INSTALL_DISK ($_why); set INSTALL_MODE=erase in the config file to erase it"
		INSTALL_MODE=erase
		[ "$_contents" = empty ] || ui_msg "Installation type" "FreeBSD cannot be installed next to the existing systems on $INSTALL_DISK: $_why.

The only option on this disk is to ERASE it completely."
	fi
	# Erasing: Windows matters for the clock only when it stays (on another disk).
	if [ "$INSTALL_MODE" = erase ]; then
		HAS_WINDOWS=no
		efi_systems "$INSTALL_DISK" elsewhere | grep -q '|Windows Boot Manager|' && HAS_WINDOWS=yes
	fi
	if [ "$INSTALL_MODE" = alongside ] && [ "$UI_MODE" != auto ]; then
		while :; do
			ZFS_SIZE_GB=$(ui_input "Size" "How many GB of the $FREE_GB GB free space should FreeBSD use? (swap is taken from it)" "${ZFS_SIZE_GB:-$FREE_GB}") || exit 1
			valid_number "$ZFS_SIZE_GB" && [ "$ZFS_SIZE_GB" -ge "$MIN_GB" ] && [ "$ZFS_SIZE_GB" -le "$FREE_GB" ] && break
			ui_msg "Size" "Type a whole number between $MIN_GB and $FREE_GB (GB), without a unit."
			ZFS_SIZE_GB=""
		done
	fi
}

# A whole number, at most 9 digits (so shell arithmetic cannot overflow).
valid_number() { case "$1" in ""|*[!0-9]*|??????????*) return 1 ;; esac; return 0; }

# A host name: letters, digits, dots and dashes (it is written to rc.conf).
valid_hostname() { echo "$1" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9.-]{0,62}[A-Za-z0-9])?$'; }

# A full name for the password database: no colon (field separator), no
# quote, backslash or control characters.
valid_fullname() {
	case "$1" in *:*|*'"'*|*\\*|*"$NL"*) return 1 ;; esac
	! printf '%s' "$1" | LC_ALL=C grep -q '[[:cntrl:]]'
}

# A login name: valid characters, and not one of the system's own accounts.
valid_user() {
	echo "$1" | grep -Eq '^[a-z_][a-z0-9_-]{0,15}$' || return 1
	! awk -F: -v u="$1" '$1 == u && ($3 < 1000 || $3 >= 65530) { f = 1 } END { exit !f }' /etc/passwd
}

ask_account() {
	if [ "$UI_MODE" = auto ]; then
		[ -n "$USERNAME" ] || die "the config file must set USERNAME"
		[ -n "$USER_PASSWORD$USER_PASSWORD_HASH" ] || die "the config file must set USER_PASSWORD or USER_PASSWORD_HASH"
	fi
	while :; do
		USER_FULLNAME=$(ui_input "Your account" "Your full name:" "$USER_FULLNAME") || exit 1
		valid_fullname "$USER_FULLNAME" && break
		[ "$UI_MODE" = auto ] && die "USER_FULLNAME must not contain : \" \\ or control characters"
		ui_msg "Your account" "The name must not contain a colon (:), a double quote or a backslash."
	done
	_sug=$(echo "${USER_FULLNAME%% *}" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9_-')
	while :; do
		USERNAME=$(ui_input "Your account" "Login name (lower case, no spaces):" "${USERNAME:-$_sug}") || exit 1
		valid_user "$USERNAME" && break
		[ "$UI_MODE" = auto ] && die "USERNAME '$USERNAME' cannot be used (invalid or a system account)"
		ui_msg "Your account" "'$USERNAME' cannot be used: use lower-case letters, digits, - or _, starting with a letter, and not a system name such as root or operator."
	done
	[ "$UI_MODE" = auto ] || while :; do
		_p1=$(ui_password "Your account" "Password for $USERNAME:") || exit 1
		_p2=$(ui_password "Your account" "Type the password again:") || exit 1
		[ "$_p1" = "$_p2" ] && [ -n "$_p1" ] && { USER_PASSWORD=$_p1; break; }
		ui_msg "Your account" "The passwords are empty or do not match. Try again."
	done
	if [ "$UI_MODE" != auto ] && ! ui_yesno "Administrator" "Use the same password for the administrator account (root)?

You type it when installing software or changing system settings." yes; then
		while :; do
			_p1=$(ui_password "Administrator" "Password for root:") || exit 1
			_p2=$(ui_password "Administrator" "Type it again:") || exit 1
			[ "$_p1" = "$_p2" ] && [ -n "$_p1" ] && { ROOT_PASSWORD=$_p1; break; }
			ui_msg "Administrator" "The passwords are empty or do not match. Try again."
		done
	fi
	if [ -z "$ROOT_PASSWORD$ROOT_PASSWORD_HASH" ]; then
		ROOT_PASSWORD=$USER_PASSWORD ROOT_PASSWORD_HASH=$USER_PASSWORD_HASH
	fi
	TARGET_USER=$USERNAME
	HOSTNAME_NEW=${HOSTNAME_NEW:-$DISTRO_ID}
	while :; do
		HOSTNAME_NEW=$(ui_input "Computer name" "A name for this computer on the network:" "$HOSTNAME_NEW") || exit 1
		valid_hostname "$HOSTNAME_NEW" && break
		[ "$UI_MODE" = auto ] && die "HOSTNAME_NEW '$HOSTNAME_NEW' is not a valid host name (letters, digits, . and -)"
		ui_msg "Computer name" "Use only letters, digits, dots and dashes, starting and ending with a letter or digit."
	done
}

ask_encrypt() {
	if [ "$UI_MODE" = auto ]; then
		if is_yes ENCRYPT && [ -z "$ENCRYPT_PASSPHRASE" ]; then
			[ -n "$USER_PASSWORD" ] || die "ENCRYPT=yes needs ENCRYPT_PASSPHRASE when only a password hash is given"
			ENCRYPT_PASSPHRASE=$USER_PASSWORD
		fi
		return 0
	fi
	_d=no; is_yes ENCRYPT && _d=yes
	if ui_yesno "Encryption" "Encrypt FreeBSD's part of the disk?

Recommended for laptops: if the computer is lost or stolen, nobody can read your files without the passphrase. You type it every time the computer starts; at that moment the keyboard always uses the US layout." $_d; then
		ENCRYPT=yes
		# The boot loader reads the passphrase with the US layout. With another
		# layout the same keys give other characters, so the account password
		# cannot simply be reused, and the passphrase is typed in US layout.
		if [ "${KEYBOARD_LAYOUT:-us}" = us ] &&
			ui_yesno "Encryption" "Use your account password as the disk passphrase?" yes; then
			ENCRYPT_PASSPHRASE=$USER_PASSWORD
		else
			[ "${KEYBOARD_LAYOUT:-us}" = us ] || ui_msg "Encryption" "Choose a disk passphrase now. The keyboard switches to the US layout while you type it, because that is the layout at startup: type it here exactly as you will then (some keys may give other characters than printed on them)."
			kbd_load us.kbd
			while :; do
				_p1=$(ui_password "Encryption" "Disk passphrase (US keyboard layout):") || { kbd_load "$(wiz_layout_keymap "${KEYBOARD_LAYOUT:-us}")"; exit 1; }
				_p2=$(ui_password "Encryption" "Type it again:") || { kbd_load "$(wiz_layout_keymap "${KEYBOARD_LAYOUT:-us}")"; exit 1; }
				[ "$_p1" = "$_p2" ] && [ -n "$_p1" ] && { ENCRYPT_PASSPHRASE=$_p1; break; }
				ui_msg "Encryption" "The passphrases are empty or do not match. Try again."
			done
			kbd_load "$(wiz_layout_keymap "${KEYBOARD_LAYOUT:-us}")"
		fi
	else
		ENCRYPT=no
	fi
}

ask_timezone() {
	_tab=/usr/share/zoneinfo/zone1970.tab
	_cur=${TIMEZONE:-}
	_region_def=${_cur%%/*}; [ -n "$_region_def" ] || _region_def=Europe
	_regions=$(awk '$1 !~ /^#/ { split($3, p, "/"); print p[1] }' "$_tab" | sort -u)
	_args=""
	for _r in $_regions; do _args="$_args$_r$NL$_r$NL"; done
	_args="${_args}UTC${NL}Coordinated Universal Time$NL"
	_old=$IFS; IFS=$NL
	# shellcheck disable=SC2086
	_r=$(ui_menu "Time zone" "Region:" "$_region_def" $_args) || { IFS=$_old; exit 1; }
	IFS=$_old
	if [ "$_r" = UTC ]; then TIMEZONE=UTC; return; fi
	_args=$(awk -F'\t' -v r="$_r/" '$1 !~ /^#/ && index($3, r) == 1 { print $3 "\t" $4 }' "$_tab" | sort | awk -F'\t' -v r="$_r/" '{
		city = substr($1, length(r) + 1); gsub(/_/, " ", city)
		printf "%s\n%s%s\n", $1, city, ($2 != "" ? " - " $2 : "") }')
	_old=$IFS; IFS=$NL
	# shellcheck disable=SC2086
	TIMEZONE=$(ui_menu "Time zone" "City or area:" "${_cur:-}" $_args) || { IFS=$_old; exit 1; }
	IFS=$_old
}

# kbd_load MAP   use this keymap on the text console now (only on a real
# console: over SSH or a serial line the other end decides the layout).
kbd_load() {
	[ "$UI_MODE" != auto ] || return 0
	case "$(tty < /dev/tty 2>/dev/null)" in /dev/ttyv*) ;; *) return 0 ;; esac
	kbdcontrol -l "$1" < /dev/tty >> "$LOG" 2>&1 || true
}

# Language and keyboard first, before anything is typed: passwords must be
# typed with the layout the installed system will use at the login screen.
ask_keyboard() {
	wiz_language || exit 1
	wiz_keyboard || exit 1
	kbd_load "$(wiz_layout_keymap "${KEYBOARD_LAYOUT:-us}")"
}

ask_region() {
	if [ "$UI_MODE" != auto ] || [ -z "$TIMEZONE" ]; then ask_timezone; fi
	[ -f "/usr/share/zoneinfo/$TIMEZONE" ] || die "unknown time zone '$TIMEZONE'"
	if [ "$RTC_LOCAL" = auto ]; then
		RTC_LOCAL=no
		[ "${HAS_WINDOWS:-no}" = yes ] && RTC_LOCAL=yes
	fi
	if [ "$UI_MODE" != auto ]; then
		_d=no; [ "$RTC_LOCAL" = yes ] && _d=yes
		if ui_yesno "Clock" "Is the computer's hardware clock set to local time?

Answer Yes when Windows is installed on this computer (Windows keeps the clock in local time), No otherwise." $_d
		then RTC_LOCAL=yes; else RTC_LOCAL=no; fi
	fi
}

# ------------------------------------------------------------- boot managers ---

esp_mount_ro() { mkdir -p "$ESP_TMP"; mount -t msdosfs -o ro "/dev/$1" "$ESP_TMP" 2>/dev/null; }
esp_umount()   { umount "$ESP_TMP" 2>/dev/null || true; }

# Detect boot managers on the ESP: sets LIMINE_CONF, LIMINE_LOCKED, HAS_SDBOOT,
# HAS_REFIND, HAS_GRUB, HAS_WINBOOT and CHAIN_PATH/CHAIN_NAME (the current
# default loader)
detect_boot() {
	LIMINE_CONF="" LIMINE_LOCKED=no HAS_SDBOOT=no HAS_REFIND=no HAS_GRUB=no HAS_WINBOOT=no CHAIN_PATH="" CHAIN_NAME="" DEFAULT_NAME=""
	ESP_DEV=$(esp_of "$INSTALL_DISK")
	[ -n "$ESP_DEV" ] && esp_mount_ro "$ESP_DEV" || return 0
	for _c in limine.conf limine/limine.conf boot/limine.conf boot/limine/limine.conf EFI/BOOT/limine.conf EFI/limine/limine.conf EFI/Limine/limine.conf; do
		[ -f "$ESP_TMP/$_c" ] && { LIMINE_CONF=$_c; break; }
	done
	# Limine with an enrolled checksum of its menu file (some Linux systems set
	# this up) stops starting at all when that file changes: then it is left
	# alone.
	if [ -n "$LIMINE_CONF" ] && limine_locked "$ESP_TMP"; then LIMINE_LOCKED=yes; fi
	[ -f "$ESP_TMP/loader/loader.conf" ] && [ -d "$ESP_TMP/EFI/systemd" ] && HAS_SDBOOT=yes
	[ -d "$ESP_TMP/EFI/refind" ] && HAS_REFIND=yes
	ls "$ESP_TMP"/EFI/*/grubx64.efi >/dev/null 2>&1 && HAS_GRUB=yes
	[ -f "$ESP_TMP/EFI/Microsoft/Boot/bootmgfw.efi" ] && HAS_WINBOOT=yes
	esp_umount

	# The loader the firmware starts today: offer it in FreeBSD's menu too.
	if [ "$HW_BOOT" = UEFI ]; then
		_ebm=$(efibootmgr -v 2>/dev/null) || _ebm=""
		_first=$(printf '%s\n' "$_ebm" | efi_first)
		_line=$(printf '%s\n' "$_ebm" | efi_entries | awk -F'|' -v n="$_first" '$1 == n { print; exit }')
		CHAIN_NAME=$(printf '%s\n' "$_line" | cut -d'|' -f2)
		CHAIN_PATH=$(efi_file "$(printf '%s\n' "$_line" | cut -d'|' -f3-)")
		case "$CHAIN_PATH" in /EFI/*|/efi/*) ;; *) CHAIN_PATH="" ;; esac
		case "$CHAIN_PATH" in */freebsd/*) CHAIN_PATH="" CHAIN_NAME="" ;; esac
		DEFAULT_NAME=$CHAIN_NAME
		# Offer it as key L only when FreeBSD's menu can really start it.
		if [ -n "$CHAIN_PATH" ]; then
			_cdir=""
			_cu=$(esp_uuid "$INSTALL_DISK")
			if [ -n "$_cu" ] && printf '%s' "$_line" | grep -qi "$_cu" && esp_mount_ro "$ESP_DEV"; then _cdir=$ESP_TMP; fi
			chain_ok "$CHAIN_PATH" "$_cdir" || CHAIN_PATH="" CHAIN_NAME=""
			[ -n "$_cdir" ] && esp_umount
		fi
	fi
	if [ -z "$CHAIN_PATH" ] && [ "$HAS_WINBOOT" = yes ]; then
		CHAIN_PATH=/EFI/Microsoft/Boot/bootmgfw.efi CHAIN_NAME="Windows Boot Manager"
	fi
}

ask_boot() {
	OTHER_SYSTEM=""
	if [ "$INSTALL_MODE" = erase ]; then
		# Another disk may hold a system the computer starts today: keep it
		# reachable, and ask which one starts first.
		_o=$(efi_systems "$INSTALL_DISK" elsewhere | head -1)
		[ -n "$_o" ] || return 0
		OTHER_SYSTEM=$(printf '%s' "$_o" | cut -d'|' -f2)
		DEFAULT_NAME=$OTHER_SYSTEM CHAIN_PATH="" CHAIN_NAME=""
		_cf=$(printf '%s' "$_o" | cut -d'|' -f3)
		chain_ok "$_cf" && CHAIN_PATH=$_cf CHAIN_NAME=$OTHER_SYSTEM
		BOOT_SUMMARY="
  - '$OTHER_SYSTEM' (on another disk) is not touched and stays in the firmware boot menu"
		[ -n "$CHAIN_PATH" ] && BOOT_SUMMARY="$BOOT_SUMMARY
  - FreeBSD's own boot menu gets 'Start $CHAIN_NAME' (key L)"
		[ "$UI_MODE" = auto ] && return 0
		if [ -n "$CHAIN_PATH" ]; then _fb="FreeBSD's menu first ('Start $CHAIN_NAME' with key L)"
		else _fb="FreeBSD first ($OTHER_SYSTEM from the firmware boot menu)"; fi
		[ "$HAS_BITLOCKER" = yes ] && _fb="$_fb - Windows may then ask for its BitLocker key"
		BOOT_DEFAULT=$(ui_menu "Starting the computer" "$OTHER_SYSTEM starts from another disk and is not touched.$BOOT_SUMMARY

Which system should start when you turn the computer on?" keep \
			keep "Keep $OTHER_SYSTEM first (FreeBSD from the firmware boot menu)" \
			freebsd "$_fb") || exit 1
		return 0
	fi
	[ "$INSTALL_MODE" = alongside ] || return 0
	detect_boot
	_where=""
	if [ -n "$LIMINE_CONF" ] && [ "$LIMINE_LOCKED" = yes ]; then _where="$_where
  - your Limine menu, after one command in Linux (shown at the end)"
	elif [ -n "$LIMINE_CONF" ]; then _where="$_where
  - an entry in your Limine menu ($LIMINE_CONF)"
	fi
	[ "$HAS_SDBOOT" = yes ] && _where="$_where
  - an entry in your systemd-boot menu"
	[ "$HAS_REFIND" = yes ] && _where="$_where
  - rEFInd finds FreeBSD by itself"
	[ "$HAS_GRUB" = yes ] && _where="$_where
  - your GRUB menu, after a few commands in Linux (shown at the end)"
	_where="$_where
  - 'FreeBSD' in the firmware boot menu (F12, F11, F8 or Esc right after power-on)"
	[ -n "$CHAIN_PATH" ] && _where="$_where
  - FreeBSD's own boot menu gets 'Start ${CHAIN_NAME:-the other system}' (key L)"
	BOOT_SUMMARY=$_where
	[ "$UI_MODE" = auto ] && return 0
	if [ -n "$CHAIN_PATH" ]; then _fb="FreeBSD's menu first ('Start $CHAIN_NAME' with key L)"
	else _fb="FreeBSD first (${DEFAULT_NAME:-the other system} from the firmware boot menu)"; fi
	[ "$HAS_BITLOCKER" = yes ] && _fb="$_fb - Windows may then ask for its BitLocker key"
	BOOT_DEFAULT=$(ui_menu "Starting the computer" "FreeBSD will be reachable through:$_where

Which system should start when you turn the computer on?" keep \
		keep "Keep the current default (${DEFAULT_NAME:-unchanged})" \
		freebsd "$_fb") || exit 1
}

ask_desktop() {
	wiz_desktop || exit 1
	if [ "$DESKTOP" != none ]; then wiz_input_methods || exit 1; wiz_terminal || exit 1; fi
	wiz_extras || exit 1
}

# ---------------------------------------------------------------- the plan ---

plan_sizes() {
	SECSIZE=$(disk_secsize "$INSTALL_DISK")
	ALIGN=$(( 1048576 / SECSIZE ))
	_swap_auto=no
	if [ "$SWAP_SIZE" = auto ]; then
		_swap_auto=yes
		_g=$(( (HW_RAM_MB + 1023) / 1024 )); [ "$_g" -lt 2 ] && _g=2; [ "$_g" -gt 8 ] && _g=8
		SWAP_SIZE="${_g}g"
	fi
	case "$SWAP_SIZE" in
	0) SWAP_SECTORS=0 ;;
	*[gG])	valid_number "${SWAP_SIZE%?}" || die "SWAP_SIZE must be like 8g or 0 (got '$SWAP_SIZE')"
		SWAP_SECTORS=$(( ${SWAP_SIZE%?} * 1073741824 / SECSIZE )) ;;
	*) die "SWAP_SIZE must be like 8g or 0 (got '$SWAP_SIZE')" ;;
	esac
	if [ "$INSTALL_MODE" = alongside ]; then
		START=$(( (FREE_START + ALIGN - 1) / ALIGN * ALIGN ))
		USABLE=$(( (FREE_START + FREE_SECTORS - START) / ALIGN * ALIGN ))
		if [ -n "$ZFS_SIZE_GB" ]; then
			valid_number "$ZFS_SIZE_GB" || die "ZFS_SIZE_GB must be a whole number of GB (got '$ZFS_SIZE_GB')"
		fi
		if [ -n "$ZFS_SIZE_GB" ] && [ "$ZFS_SIZE_GB" -lt "$FREE_GB" ]; then
			USABLE=$(( ZFS_SIZE_GB * 1073741824 / SECSIZE / ALIGN * ALIGN ))
		fi
		ZFS_SECTORS=$(( USABLE - SWAP_SECTORS ))
	else
		USABLE=$(( $(disk_bytes "$INSTALL_DISK") / SECSIZE - 2 * ALIGN - 300 * 1048576 / SECSIZE ))
		ZFS_SECTORS=$(( USABLE - SWAP_SECTORS ))
	fi
	# Automatic swap gives way when space is tight: the size the installers
	# offer starts at MIN_GB, and FreeBSD itself must keep that much (a
	# chosen SWAP_SIZE is kept, and refused below when it does not fit).
	_min=$(( MIN_GB * 1073741824 / SECSIZE ))
	if [ "$_swap_auto" = yes ] && [ "$ZFS_SECTORS" -lt "$_min" ]; then
		SWAP_SECTORS=$(( (USABLE - _min) / ALIGN * ALIGN ))
		[ "$SWAP_SECTORS" -gt 0 ] || SWAP_SECTORS=0
		ZFS_SECTORS=$(( USABLE - SWAP_SECTORS ))
	fi
	ZFS_GB=$(( ZFS_SECTORS * SECSIZE / 1073741824 ))
	[ "$ZFS_GB" -ge "$MIN_GB" ] || die "FreeBSD would get only $ZFS_GB GB; at least $MIN_GB GB is needed"
	# Pool name must not clash with a pool already on this machine.
	_n=0 _p=$POOL
	while zpool list -H -o name 2>/dev/null | grep -qx "$_p" || zpool import 2>/dev/null | grep -qE "^ +pool: $_p\$"; do
		_n=$((_n + 1)); _p="${POOL}${_n}"
	done
	POOL=$_p
}

plan_text() {
	cat <<EOF
Disk:        $INSTALL_DISK ($(disk_descr "$INSTALL_DISK"), $(gb "$(disk_bytes "$INSTALL_DISK")") GB)
EOF
	if [ "$INSTALL_MODE" = erase ]; then
		echo "Action:      ERASE THE WHOLE DISK - everything on it is deleted"
	else
		echo "Action:      add FreeBSD in the free space; existing partitions are not touched"
	fi
	cat <<EOF
FreeBSD:     $ZFS_GB GB ZFS (pool "$POOL") + $(( SWAP_SECTORS * SECSIZE / 1073741824 )) GB swap$(is_yes ENCRYPT && echo ", encrypted (passphrase at every start)")
User:        $USERNAME${USER_FULLNAME:+ ($USER_FULLNAME)}, computer name $HOSTNAME_NEW
Language:    ${WIZ_LANG:-en}, keyboard ${KEYBOARD_LAYOUT:-us}, time zone $TIMEZONE$( [ "$RTC_LOCAL" = yes ] && echo ", clock in local time")
EOF
	[ "$BASE_ONLY" = yes ] && { echo "Desktop:     not now (--base-only)"; return; }
	wiz_summary_text
	{ [ "$INSTALL_MODE" = alongside ] || [ -n "${OTHER_SYSTEM:-}" ]; } &&
		printf 'Boot:        %s%s\n' "$( [ "$BOOT_DEFAULT" = freebsd ] && echo "FreeBSD starts first" || echo "current default kept")" "${BOOT_SUMMARY:-}"
	case "$SB_PLAN" in
	shim) echo "Secure Boot: stays on; at the first start you confirm this computer's key once, with a code shown at the end" ;;
	own) echo "Secure Boot: the firmware is in Setup Mode: this computer's own keys are enrolled (with Microsoft's, for Windows and graphics cards); Secure Boot is then on" ;;
	*) [ "$SB_STATE" = on ] && echo "Secure Boot: on, and cannot be kept ($SB_WHY): switch it off in the firmware settings, or the new system will not start" ;;
	esac
	return 0
}

# Secure Boot (docs/SECUREBOOT.md). SB_STATE: on, off, setup (Setup Mode)
# or unsupported. SB_PLAN: shim (the new system starts through a
# Microsoft-signed shim and a loader signed with this computer's key, which
# the user confirms once at the first start), own (Setup Mode: this
# computer's keys and Microsoft's are enrolled) or none. SB_WHY: why
# Secure Boot is on but cannot be kept.
sb_decide() {
	SB_STATE=$(sb_state) SB_PLAN=none SB_WHY="" SB_CODE=""
	case "$SECURE_BOOT" in
	auto) ;;
	off) [ "$SB_STATE" = on ] && SB_WHY="SECURE_BOOT=off in the answers"; return 0 ;;
	*) die "SECURE_BOOT must be auto or off (got '$SECURE_BOOT')" ;;
	esac
	SB_PLAN=$(sb_plan "$SB_STATE")
	[ "$SB_PLAN" = none ] && return 0
	if ! command -v uefisign >/dev/null 2>&1 || ! sb_py guid >/dev/null 2>&1; then
		SB_PLAN=none SB_WHY="this installer cannot sign the boot loader (python3 is missing)"
	fi
	return 0
}

# Encrypted Windows (BitLocker): with Secure Boot off, which FreeBSD then
# needs, Windows asks for its recovery key once; started from FreeBSD's menu
# (key L) it may ask every time. Say so before anything is written.
bitlocker_note() {
	HAS_BITLOCKER=no
	# A Windows on the disk being erased does not matter: it is about to go.
	_skip=""; [ "$INSTALL_MODE" = erase ] && _skip=$INSTALL_DISK
	bitlocker_found "$_skip" || return 0
	HAS_BITLOCKER=yes
	# Secure Boot stays on: Windows starts as before.
	if [ "$SB_PLAN" = shim ]; then
		say "note: Windows is BitLocker-encrypted. Secure Boot stays on, so it starts as before; started from FreeBSD's menu (key L) it may ask for its recovery key"
		return 0
	fi
	[ "$UI_MODE" = auto ] && { say "note: Windows is BitLocker-encrypted; have its recovery key ready"; return 0; }
	ui_yesno "Windows is encrypted (BitLocker)" "Windows on this computer is encrypted with BitLocker.

Because FreeBSD needs Secure Boot switched off, Windows will ask once for its 48-digit recovery key the next time it starts. If you start Windows from FreeBSD's menu (key L), it may ask every time; starting it from the firmware boot menu or as the default avoids that.

Find the key at https://aka.ms/myrecoverykey (your Microsoft account) or where you saved it. Do you have the recovery key?" no ||
		{ ui_msg "Windows is encrypted (BitLocker)" "Get the recovery key first (https://aka.ms/myrecoverykey), then start the installer again. Nothing was changed."; exit 1; }
}

confirm() {
	_txt="$(plan_text)

Downloads several GB; takes 30-90 minutes depending on the internet connection."
	if [ "$DRY_RUN" = yes ]; then ui_msg "Plan (dry run - nothing written)" "$_txt"; printf '%s\n' "$_txt"; exit 0; fi
	[ "$UI_MODE" = auto ] && { printf '%s\n' "$_txt"; return 0; }
	ui_yesno "Ready to install" "$_txt

Install now?" no || exit 1
	if [ "$INSTALL_MODE" = erase ]; then
		# Systems on other disks that start from this disk's EFI partition
		# stop starting when it is erased: say so by name.
		_lost=$(efi_systems "$INSTALL_DISK" here | cut -d'|' -f2 | sort -u | paste -sd, - | sed 's/,/, /g')
		_efi=$(disk_efi_systems "$INSTALL_DISK")
		_warn=""
		[ -n "$_lost$_efi" ] && _warn="
This disk's EFI partition starts: ${_lost:-$_efi}. If any of these systems lives on ANOTHER disk, it will no longer start after this (it would need its boot loader reinstalled).
"
		_t=$(ui_input "Last check" "ALL DATA ON $INSTALL_DISK WILL BE DELETED.
$_warn
Type the disk name ($INSTALL_DISK) to confirm:" "") || exit 1
		[ "$_t" = "$INSTALL_DISK" ] || { ui_msg "Cancelled" "Nothing was changed."; exit 1; }
	fi
}

# --------------------------------------------------------------- installing ---

# run CMD...   a step whose output goes to the log only; when it fails, say
# which command it was and show its last lines (set -e then ends the run)
run() {
	_log "+ $*"
	"$@" >> "$LOG" 2>&1 && return 0
	_rr=$?
	printf 'ERROR: "%s" failed (exit status %s). Its last lines:\n' "$*" "$_rr" >&2
	tail -n 8 "$LOG" | sed 's/^/    /' >&2
	return "$_rr"
}

# GPT labels are one name space for the whole machine: /dev/gpt/fbsd-zfs
# could be a partition of ANOTHER disk (an earlier FreeBSD-setup install).
# So the labels get a number when the plain names are taken anywhere, and
# every labelled device is checked to sit on the chosen disk before use.
label_in_use() {
	[ -e "/dev/gpt/$1" ] && return 0
	gpart show -l 2>/dev/null | awk -v l="$1" '$1 != "=>" && $4 == l { f = 1 } END { exit !f }'
}
pick_labels() {
	_n=""
	while label_in_use "fbsd-zfs$_n" || label_in_use "fbsd-swap$_n" ||
		label_in_use "fbsd-esp$_n" || label_in_use "fbsd-boot$_n"; do
		_n=$(( ${_n:-0} + 1 ))
		[ "$_n" -lt 100 ] || die "could not find free partition labels"
	done
	L_ZFS="fbsd-zfs$_n" L_SWAP="fbsd-swap$_n" L_ESP="fbsd-esp$_n" L_BOOT="fbsd-boot$_n"
	_log "partition labels: $L_ZFS $L_SWAP $L_ESP $L_BOOT"
}
# label_on_disk label   -> true when /dev/gpt/<label> is a partition of the
# disk being installed on
label_on_disk() {
	_ld=$(glabel status -s 2>/dev/null | awk -v l="gpt/$1" '$1 == l { print $3; exit }' | sed -E 's/p[0-9]+$//')
	[ "$_ld" = "$INSTALL_DISK" ]
}
# add_part gpart-add-arguments...   create a partition and remember it
add_part() {
	_log "+ gpart add $*"
	_o=$(gpart add "$@" 2>&1) || { _log "$_o"; return 1; }
	_log "$_o"
	NEW_PARTS="$NEW_PARTS ${_o%% *}"
}

do_partition() {
	step "Partitioning $INSTALL_DISK"
	PHASE=install
	if [ "$INSTALL_MODE" = erase ]; then
		gpart destroy -F "$INSTALL_DISK" >> "$LOG" 2>&1 || true
		run gpart create -s gpt "$INSTALL_DISK"
		pick_labels
		add_part -a 1m -t efi -s 260m -l "$L_ESP" "$INSTALL_DISK"
		add_part -a 4k -t freebsd-boot -s 512k -l "$L_BOOT" "$INSTALL_DISK"
		if [ "$SWAP_SECTORS" -gt 0 ]; then add_part -a 1m -t freebsd-swap -s "$SWAP_SECTORS" -l "$L_SWAP" "$INSTALL_DISK"; fi
		add_part -a 1m -t freebsd-zfs -l "$L_ZFS" "$INSTALL_DISK"
		ESP_DEV=$(esp_of "$INSTALL_DISK")
		run newfs_msdos -F 32 -c 1 -L EFISYS "/dev/$ESP_DEV"
	else
		pick_labels
		add_part -t freebsd-zfs -l "$L_ZFS" -b "$START" -s "$ZFS_SECTORS" "$INSTALL_DISK"
		if [ "$SWAP_SECTORS" -gt 0 ]; then
			add_part -t freebsd-swap -l "$L_SWAP" -b $(( START + ZFS_SECTORS )) -s "$SWAP_SECTORS" "$INSTALL_DISK"
		fi
		ESP_DEV=$(esp_of "$INSTALL_DISK")
	fi
	for _i in 1 2 3 4 5 6 7 8 9 10; do [ -c "/dev/gpt/$L_ZFS" ] && break; sleep 1; done
	[ -c "/dev/gpt/$L_ZFS" ] || die "/dev/gpt/$L_ZFS did not appear"
	label_on_disk "$L_ZFS" ||
		die "/dev/gpt/$L_ZFS is not on $INSTALL_DISK - refusing to touch it (another disk carries the same partition label)"
	if [ "$SWAP_SECTORS" -gt 0 ]; then
		label_on_disk "$L_SWAP" || die "/dev/gpt/$L_SWAP is not on $INSTALL_DISK - refusing to continue"
	fi
	gpart show -l "$INSTALL_DISK" | tee -a "$LOG"
}

do_pool() {
	ZDEV=/dev/gpt/$L_ZFS
	if is_yes ENCRYPT; then
		step "Encrypting the FreeBSD partition (GELI, AES-XTS 256)"
		GELI_KEYFILE=$(mktemp /tmp/fbs-geli.XXXXXX)      # removed by cleanup() too
		chmod 600 "$GELI_KEYFILE"
		printf '%s' "$ENCRYPT_PASSPHRASE" > "$GELI_KEYFILE"
		# -b: unlock at boot; -g: the boot loader asks for the passphrase
		run geli init -b -g -e AES-XTS -l 256 -s 4096 -B /tmp/fbsd-zfs.eli.backup -J "$GELI_KEYFILE" "/dev/gpt/$L_ZFS"
		run geli attach -j "$GELI_KEYFILE" "/dev/gpt/$L_ZFS"
		GELI_ATTACHED=yes
		rm -f "$GELI_KEYFILE"; GELI_KEYFILE=""
		ZDEV=/dev/gpt/$L_ZFS.eli
	fi
	step "Creating the ZFS pool $POOL"
	mkdir -p "$MNT"
	# lunabsd:installing=yes until do_finish: what tells an unfinished
	# installation's pool from a finished system (zfs_part_kind)
	run zpool create -f -o altroot="$MNT" -o ashift=12 -o autotrim=on \
		-O compression=lz4 -O atime=off -O xattr=sa -O mountpoint=none \
		-O lunabsd:installing=yes "$POOL" "$ZDEV"
	POOL_CREATED=yes
	run zfs create -o mountpoint=none "$POOL/ROOT"
	run zfs create -o mountpoint=/ -o canmount=noauto "$POOL/ROOT/default"
	run zfs mount "$POOL/ROOT/default"
	run zfs create -o mountpoint=/home "$POOL/home"
	run zfs create -o mountpoint=/tmp -o exec=on -o setuid=off "$POOL/tmp"
	run zfs create -o mountpoint=/usr -o canmount=off "$POOL/usr"
	run zfs create -o setuid=off "$POOL/usr/ports"
	run zfs create "$POOL/usr/src"
	run zfs create "$POOL/usr/obj"
	run zfs create -o mountpoint=/var -o canmount=off "$POOL/var"
	for _d in audit crash log; do run zfs create -o exec=off -o setuid=off "$POOL/var/$_d"; done
	run zfs create -o atime=on "$POOL/var/mail"
	run zfs create -o setuid=off "$POOL/var/tmp"
	run zpool set bootfs="$POOL/ROOT/default" "$POOL"
	chmod 1777 "$MNT/tmp" "$MNT/var/tmp"
}

do_base() {
	step "Downloading and installing FreeBSD $REL"
	_dist="$MNT/var/tmp/freebsd-dist"
	mkdir -p "$_dist"
	# Checksums from the install media when it has them, else from the mirror.
	if [ -f /usr/freebsd-dist/MANIFEST ]; then cp /usr/freebsd-dist/MANIFEST "$_dist/"
	else fetch -q -o "$_dist/MANIFEST" "$DIST_URL/MANIFEST" || die "could not download the MANIFEST"; fi
	for _s in base kernel lib32; do
		if [ -f "/usr/freebsd-dist/$_s.txz" ]; then
			cp "/usr/freebsd-dist/$_s.txz" "$_dist/"
		else
			say "downloading $_s.txz"
			fetch_retry "$_dist/$_s.txz" "$DIST_URL/$_s.txz" ||
				die "download of $_s.txz failed (network or mirror trouble); check the connection and start the installer again"
		fi
		_want=$(awk -v f="$_s.txz" '$1 == f { print $2 }' "$_dist/MANIFEST")
		if [ "$(sha256 -q "$_dist/$_s.txz")" != "$_want" ] && [ ! -f "/usr/freebsd-dist/$_s.txz" ]; then
			say "$_s.txz arrived damaged - downloading it again"
			rm -f "$_dist/$_s.txz"
			fetch_retry "$_dist/$_s.txz" "$DIST_URL/$_s.txz" || die "download of $_s.txz failed"
		fi
		[ "$(sha256 -q "$_dist/$_s.txz")" = "$_want" ] || die "checksum mismatch for $_s.txz - the download is damaged, try again"
		say "unpacking $_s.txz"
		tar -xpf "$_dist/$_s.txz" -C "$MNT" || die "unpacking $_s.txz failed"
	done
	rm -rf "$_dist"
	if [ "${SKIP_FREEBSD_UPDATE:-no}" != yes ]; then
		say "applying security patches (freebsd-update; can take 10 minutes)"
		mkdir -p "$MNT/var/db/freebsd-update"
		_fu="freebsd-update -b $MNT -d $MNT/var/db/freebsd-update -f $MNT/etc/freebsd-update.conf --not-running-from-cron --currently-running $REL"
		if run_shown '^(Looking|Fetching|Inspecting|Preparing|Applying|Installing|No updates|The following|WARNING|[0-9]+ updates)' \
			env PAGER=cat $_fu fetch; then
			run_shown '^(Installing|Applying|No updates|[A-Za-z].*done)' env PAGER=cat $_fu install || true
		else
			warn "could not fetch security patches now; run 'sysup' after the first boot"
		fi
	fi
}

do_config() {
	step "Configuring the new system"
	cat > "$MNT/boot/loader.conf" <<EOF
zfs_load="YES"
kern.geom.label.disk_ident.enable="0"
kern.geom.label.gptid.enable="0"
autoboot_delay="3"
EOF
	_swapdev=/dev/gpt/$L_SWAP
	if is_yes ENCRYPT; then
		echo 'geom_eli_load="YES"' >> "$MNT/boot/loader.conf"
		mkdir -p "$MNT/var/backups"
		cp /tmp/fbsd-zfs.eli.backup "$MNT/var/backups/" 2>/dev/null || true
		_swapdev=/dev/gpt/$L_SWAP.eli     # encrypted with a new random key at every start
	fi
	{
		echo "# Device		Mountpoint	FStype	Options		Dump	Pass#"
		_lab=$(gpart show -l -p "$INSTALL_DISK" | awk -v d="$ESP_DEV" '$3 == d { print $4; exit }')
		if [ -n "$_lab" ] && [ "$_lab" != "(null)" ] && [ -c "/dev/gpt/$_lab" ]; then
			echo "/dev/gpt/$_lab	/boot/efi	msdosfs	rw,failok	0	0"
		elif [ -n "$ESP_DEV" ]; then
			echo "/dev/$ESP_DEV	/boot/efi	msdosfs	rw,failok	0	0"
		fi
		[ "$SWAP_SECTORS" -gt 0 ] && echo "$_swapdev	none	swap	sw	0	0"
	} > "$MNT/etc/fstab"
	cat > "$MNT/etc/rc.conf" <<EOF
hostname="$HOSTNAME_NEW"
zfs_enable="YES"
ifconfig_DEFAULT="DHCP inet6 accept_rtadv"
sshd_enable="NO"
ntpd_enable="YES"
ntpd_sync_on_start="YES"
dumpdev="AUTO"
EOF
	# Network set up in the live system (bsdinstall netconfig) carries over.
	if [ -f /tmp/bsdinstall_etc/rc.conf.net ]; then
		cat /tmp/bsdinstall_etc/rc.conf.net >> "$MNT/etc/rc.conf"
	fi
	[ -f /tmp/bsdinstall_etc/wpa_supplicant.conf ] &&
		install -m 600 /tmp/bsdinstall_etc/wpa_supplicant.conf "$MNT/etc/wpa_supplicant.conf"
	cp /etc/resolv.conf "$MNT/etc/resolv.conf" 2>/dev/null || true
	echo 'vfs.zfs.vdev.min_auto_ashift=12' > "$MNT/etc/sysctl.conf"
	cp "/usr/share/zoneinfo/$TIMEZONE" "$MNT/etc/localtime"
	echo "$TIMEZONE" > "$MNT/var/db/zoneinfo"
	[ "$RTC_LOCAL" = yes ] && touch "$MNT/etc/wall_cmos_clock"
	# A TLS-intercepting proxy (company networks) needs its CA in the new system.
	if [ -n "$EXTRA_CA" ]; then
		mkdir -p "$MNT/usr/local/share/certs"
		awk -v d="$MNT/usr/local/share/certs" '/BEGIN CERT/ { n++ } { print > (d "/fbs-extra-ca-" n ".pem") }' "$EXTRA_CA"
		chroot "$MNT" certctl rehash >> "$LOG" 2>&1 || true
	fi
}

do_users() {
	step "Creating the user account"
	# -h 0: clear-text password on stdin; -H 0: an already hashed one
	if [ -n "$ROOT_PASSWORD_HASH" ]; then
		printf '%s\n' "$ROOT_PASSWORD_HASH" | chroot "$MNT" pw usermod root -H 0
	else
		printf '%s\n' "$ROOT_PASSWORD" | chroot "$MNT" pw usermod root -h 0
	fi
	if [ -n "$USER_PASSWORD_HASH" ]; then _pwflag=-H _pw=$USER_PASSWORD_HASH; else _pwflag=-h _pw=$USER_PASSWORD; fi
	printf '%s\n' "$_pw" | chroot "$MNT" pw useradd "$USERNAME" -m -c "${USER_FULLNAME:-$USERNAME}" \
		-G wheel,operator,video -s /bin/sh "$_pwflag" 0
	_pw=""
	chroot "$MNT" pw usershow "$USERNAME" >/dev/null || die "creating the user failed"
}

do_boot() {
	step "Making it bootable"
	BOOT_TOUCHED=yes
	if [ -n "$ESP_DEV" ]; then
		mkdir -p "$MNT/boot/efi"
		# (yes first: a signal between the mount and the next line still unmounts it)
		ESP_MOUNTED=yes
		run mount -t msdosfs "/dev/$ESP_DEV" "$MNT/boot/efi"
		if [ -d "$MNT/boot/efi/EFI/freebsd" ]; then
			# another FreeBSD on this EFI partition: what it had, for boot_undo
			EFI_DIR_BACKUP=/tmp/fbs-efi-freebsd.$$
			rm -rf "$EFI_DIR_BACKUP"
			cp -Rp "$MNT/boot/efi/EFI/freebsd" "$EFI_DIR_BACKUP" 2>> "$LOG" || EFI_DIR_BACKUP=""
		else
			EFI_DIR_NEW=yes
		fi
		mkdir -p "$MNT/boot/efi/EFI/freebsd"
		cp "$MNT/boot/loader.efi" "$MNT/boot/efi/EFI/freebsd/loader.efi"
		# Tell the loader which dataset to boot, so it never guesses on a
		# disk shared with other systems.
		printf 'rootdev=zfs:%s/ROOT/default:\n' "$POOL" > "$MNT/boot/efi/EFI/freebsd/loader.env"
		# Encryption metadata backup (holds no usable key without the
		# passphrase): outside the encrypted partition, so it can repair it.
		is_yes ENCRYPT && cp /tmp/fbsd-zfs.eli.backup "$MNT/boot/efi/EFI/freebsd/" 2>/dev/null || true
		if [ "$INSTALL_MODE" = erase ]; then
			# The fallback path firmware uses when its boot entries are lost.
			mkdir -p "$MNT/boot/efi/EFI/BOOT"
			cp "$MNT/boot/loader.efi" "$MNT/boot/efi/EFI/BOOT/BOOTX64.EFI"
			chain_integrate
		else
			boot_integrate
		fi
		EFI_START=EFI/freebsd/loader.efi
		if [ "$SB_PLAN" != none ] && ! sb_boot; then
			SB_PLAN=none
			warn "Secure Boot could not be set up (details: /var/log/freebsd-install.log). Switch Secure Boot off in the firmware settings to start $DISTRO_NAME; later, run: doas secureboot enable"
		fi
		if [ "$HW_BOOT" = UEFI ]; then efi_entry; fi
		umount "$MNT/boot/efi"
		ESP_MOUNTED=no
	fi
	if [ "$INSTALL_MODE" = erase ]; then
		_bi=$(gpart show -l "$INSTALL_DISK" | awk -v l="$L_BOOT" '$4 == l { print $3 }')
		if [ -n "$_bi" ]; then
			run gpart bootcode -b "$MNT/boot/pmbr" -p "$MNT/boot/gptzfsboot" -i "$_bi" "$INSTALL_DISK"
		fi
	fi
}

# Secure Boot: this computer's keys (kept in the new system, root only), the
# loader signed with them, and either shim with a request to add the key to
# its list (confirmed with SB_CODE at the first start) or, in Setup Mode,
# the keys enrolled in the firmware.
sb_boot() {
	_k="$MNT$SB_KEYS"
	_log "secure boot: $SB_PLAN (firmware: $SB_STATE)"
	sb_keys "$_k" "$HOSTNAME_NEW" >> "$LOG" 2>&1 || return 1
	if [ "$SB_PLAN" = shim ]; then
		mkdir -p "$MNT$SB_SHARE"
		if sb_shim_ok "$SB_SHARE"; then
			cp "$SB_SHARE/shimx64.efi" "$SB_SHARE/mmx64.efi" "$MNT$SB_SHARE/"
		else
			sb_fetch_shim "$MNT$SB_SHARE" >> "$LOG" 2>&1 || return 1
		fi
	fi
	sb_sign_loader "$_k" "$MNT/boot/loader.efi" "$_k/loader.efi" >> "$LOG" 2>&1 || return 1
	_fb=no; [ "$INSTALL_MODE" = erase ] && _fb=yes
	sb_install_chain "$MNT/boot/efi" "$_k/loader.efi" "$_k" "$SB_PLAN" "$_fb" "$MNT$SB_SHARE" || return 1
	sb_sha256 "$MNT/boot/loader.efi" > "$_k/loader.sha256"
	printf '# Written by FreeBSD-setup\nMODE=%s\nFALLBACK=%s\n' "$SB_PLAN" "$_fb" > "$_k/mode"
	# The firmware changes (shim's key request, the keys in Setup Mode) cannot
	# be taken back: sb_firmware makes them once the installation finished.
	if [ "$SB_PLAN" = shim ]; then
		EFI_START=EFI/freebsd/shimx64.efi
		sb_mok_has "$_k/db.cer" && return 0
		SB_FIRMWARE_PENDING=mok
	else
		[ "$(sb_state)" = setup ] || { _log "secure boot: the firmware is not in Setup Mode"; return 1; }
		SB_FIRMWARE_PENDING=own
	fi
	return 0
}

# sb_firmware   (last, after the installation finished: a stop no longer
# removes the system that holds the keys) shim's request to add this
# computer's key, or the keys in the firmware in Setup Mode; with the copy
# of the keys do_finish made before the pool was exported
sb_firmware() {
	[ -n "$SB_FIRMWARE_PENDING" ] && [ -n "$SB_KEYS_TMP" ] || return 0
	case "$SB_FIRMWARE_PENDING" in
	mok)
		SB_CODE=$(sb_code)
		sb_mok_request "$SB_KEYS_TMP/db.cer" "$SB_CODE" >> "$LOG" 2>&1 || {
			SB_CODE=""
			warn "could not ask shim to add this computer's key; at the first start choose 'Enroll key from disk' and the file EFI/freebsd/$SB_KEYFILE (docs/SECUREBOOT.md)"
		} ;;
	own)
		sb_enroll_own "$SB_KEYS_TMP" >> "$LOG" 2>&1 || {
			SB_PLAN=none
			warn "Secure Boot could not be set up (details: /tmp/freebsd-install.log). Switch Secure Boot off in the firmware settings to start $DISTRO_NAME; later, run: doas secureboot enable"
		} ;;
	esac
	SB_FIRMWARE_PENDING=""
	rm -rf "$SB_KEYS_TMP"; SB_KEYS_TMP=""
}

# Numbers of the firmware entries named "FreeBSD" that start the loader on
# THIS install's EFI partition (matched by the partition's GPT UUID). A
# FreeBSD on another disk has its own EFI partition and is never listed.
efi_ours() {
	[ -n "$ESP_UUID" ] || return 0
	efibootmgr -v 2>/dev/null | efi_entries | awk -F'|' -v u="$ESP_UUID" '
		$2 == "FreeBSD" && index(tolower($3), tolower(u)) { print $1 }'
}

efi_entry() {
	ESP_UUID=$(esp_uuid "$INSTALL_DISK")
	# (another FreeBSD on this EFI partition: its entry, for boot_undo)
	[ -n "$EFI_DIR_BACKUP" ] && EFI_ENTRY_OLD=$(efibootmgr -v 2>/dev/null | efi_entries |
		awk -F'|' -v u="$ESP_UUID" '$2 == "FreeBSD" && index(tolower($3), tolower(u)) { print $3; exit }')
	# Remove our own entries left by an earlier attempt, then add a new one.
	for _b in $(efi_ours); do
		efibootmgr -B -b "$_b" >/dev/null 2>&1 || true
	done
	_old=$(efibootmgr | awk -F': *' '/^BootOrder/ { gsub(/ /, "", $2); print $2 }')
	_before=$(efibootmgr | awk '/^[ +]*Boot[0-9A-Fa-f]{4}/ { sub(/^[ +]*Boot/, ""); print substr($0, 1, 4) }')
	if efibootmgr -c -a -l "$MNT/boot/efi/$EFI_START" -L FreeBSD >> "$LOG" 2>&1; then
		# The new entry is the one that was not there before.
		_new=""
		for _b in $(efibootmgr | awk '/^[ +]*Boot[0-9A-Fa-f]{4}/ { sub(/^[ +]*Boot/, ""); print substr($0, 1, 4) }'); do
			echo "$_before" | grep -qx "$_b" || _new=$_b
		done
		[ -n "$_new" ] || { warn "could not find the new firmware boot entry; choose FreeBSD in the firmware boot menu"; return 0; }
		EFI_ENTRY_ADDED=$_new
		_old=$(echo "$_old" | tr ',' '\n' | grep -vx "$_new" | paste -sd, -)
		if [ "$BOOT_DEFAULT" = freebsd ] || { [ "$INSTALL_MODE" = erase ] && [ -z "${OTHER_SYSTEM:-}" ]; }; then
			_order="$_new${_old:+,$_old}"
		else
			_order="${_old:+$_old,}$_new"
		fi
		efibootmgr -o "$_order" >> "$LOG" 2>&1 || warn "could not set the boot order; choose FreeBSD in the firmware boot menu"
	else
		warn "could not add a firmware boot entry; FreeBSD still starts from the menus listed in the summary"
	fi
}

# boot_undo   (cleanup) take back what do_boot added to the boot menus of the
# other systems, for an installation that did not finish: on a shared EFI
# partition our folder (when this run made it), the Limine entry (its backup
# put back), the systemd-boot entry; and the firmware entry it added.
boot_undo() {
	if [ "$INSTALL_MODE" = alongside ] && [ -n "${ESP_DEV:-}" ]; then
		_bu=$(mktemp -d /tmp/fbs-undo.XXXXXX) || return 0
		if mount -t msdosfs "/dev/$ESP_DEV" "$_bu" 2>/dev/null; then
			if [ "${EFI_DIR_NEW:-no}" = yes ]; then
				rm -rf "$_bu/EFI/freebsd"
			elif [ -n "$EFI_DIR_BACKUP" ] && [ -d "$EFI_DIR_BACKUP" ]; then
				# another FreeBSD's loader and loader.env, as they were
				rm -rf "$_bu/EFI/freebsd" && cp -Rp "$EFI_DIR_BACKUP" "$_bu/EFI/freebsd"
				_eo=$(efi_file "$EFI_ENTRY_OLD")
				[ -n "$_eo" ] && [ -f "$_bu$_eo" ] && efibootmgr -c -l "$_bu$_eo" -L FreeBSD >> "$LOG" 2>&1
			fi
			if [ "${LIMINE_ADDED:-no}" = yes ] && [ -f "$_bu/$LIMINE_CONF.before-freebsd" ]; then
				mv -f "$_bu/$LIMINE_CONF.before-freebsd" "$_bu/$LIMINE_CONF"
			fi
			[ "${SDBOOT_ADDED:-no}" = yes ] && rm -f "$_bu/loader/entries/A-freebsd.conf"
			umount "$_bu" 2>/dev/null
		fi
		rmdir "$_bu" 2>/dev/null
	fi
	[ -n "$EFI_DIR_BACKUP" ] && rm -rf "$EFI_DIR_BACKUP"
	if [ -n "${EFI_ENTRY_ADDED:-}" ]; then
		efibootmgr -B -b "$EFI_ENTRY_ADDED" >> "$LOG" 2>&1
	fi
	cmsg "  took back the boot menu entries it had added"
	return 0
}

boot_integrate() {
	_esp="$MNT/boot/efi"
	if is_yes BOOT_INTEGRATION && [ -n "$LIMINE_CONF" ] && [ -f "$_esp/$LIMINE_CONF" ]; then
		if limine_locked "$_esp"; then
			# Changing limine.conf would make Limine refuse to start.
			LIMINE_LOCKED=yes
			say "Limine menu not changed: it is protected by a checksum, or could not be checked (add FreeBSD from Linux, see the end)"
		elif ! grep -q 'EFI/freebsd/loader.efi' "$_esp/$LIMINE_CONF"; then
			cp "$_esp/$LIMINE_CONF" "$_esp/$LIMINE_CONF.before-freebsd"
			LIMINE_ADDED=yes
			printf '\n/FreeBSD\n    comment: FreeBSD on ZFS (added by FreeBSD-setup)\n    protocol: efi\n    path: boot():/EFI/freebsd/loader.efi\n' >> "$_esp/$LIMINE_CONF"
			say "added FreeBSD to the Limine menu ($LIMINE_CONF; backup: $LIMINE_CONF.before-freebsd)"
		fi
	fi
	if is_yes BOOT_INTEGRATION && [ "$HAS_SDBOOT" = yes ]; then
		mkdir -p "$_esp/loader/entries"
		# systemd-boot starts the first entry in its sort order unless told
		# otherwise; entries without sort-key sort by file name, reversed.
		# "A-freebsd.conf" sorts after every usual name (checked with bootctl
		# list against entries named after a distribution and its kernel, a
		# machine-id, or Windows), so the user's current default stays the
		# default.
		_old_sd="$_esp/loader/entries/freebsd.conf"
		[ "$(cat "$_old_sd" 2>/dev/null)" = "$(printf 'title   FreeBSD\nefi     /EFI/freebsd/loader.efi')" ] && rm -f "$_old_sd"
		[ -e "$_esp/loader/entries/A-freebsd.conf" ] || SDBOOT_ADDED=yes
		printf '# Written by FreeBSD-setup\ntitle   FreeBSD\nefi     /EFI/freebsd/loader.efi\n' > "$_esp/loader/entries/A-freebsd.conf"
		say "added FreeBSD to the systemd-boot menu (at the end; your default is kept)"
	fi
	chain_integrate
}

# FreeBSD's own menu: an entry to start the other system (key L).
chain_integrate() {
	if [ -n "${CHAIN_PATH:-}" ]; then
		# (the name comes from a firmware entry: no quote or backslash may
		# end the loader.conf string early)
		_cn=$(printf '%s' "${CHAIN_NAME:-other system}" | tr -d '"\\' | tr '\t\n' '  ')
		cat >> "$MNT/boot/loader.conf" <<EOF
fbs_chain_path="$CHAIN_PATH"
fbs_chain_name="$_cn"
EOF
		install -m 444 "$REPO_DIR/files/local.lua" "$MNT/boot/lua/local.lua"
	fi
}

do_setup() {
	step "Copying FreeBSD-setup into the new system"
	_share="$MNT$FBS_SHARE"
	mkdir -p "$_share"
	(cd "$REPO_DIR" && tar -cf - --exclude .git .) | tar -xf - -C "$_share"
	mkdir -p "$MNT/usr/local/sbin"
	ln -sf "$FBS_SHARE/setup.sh" "$MNT/usr/local/sbin/freebsd-setup"
	TARGET_USER=$USERNAME
	save_config "$MNT$FBS_CONF"
	# Wi-Fi firmware: the install media has it in /boot/firmware (that is why
	# Wi-Fi works in the Live System), the base system does not (it comes as
	# packages in the desktop setup). Copy what the new system lacks, so it
	# has a network on the first start even if the desktop setup fails.
	if [ -d /boot/firmware ]; then
		mkdir -p "$MNT/boot/firmware"
		cp -Rn /boot/firmware/. "$MNT/boot/firmware/" 2>> "$LOG" || true
	fi
	[ "$BASE_ONLY" = yes ] && return 0

	step "Installing the desktop (the long part)"
	# The Linux-compatibility packages (Steam, Caelestia's /proc reader) only
	# install when the running kernel - this live system's - has Linux support.
	kldload -n linux64 2>/dev/null || true
	kldload -n linux 2>/dev/null || true
	# (yes first: a signal between the mount and the next line still unmounts it)
	DEV_MOUNTED=yes
	mount -t devfs devfs "$MNT/dev"
	_rc=0
	chroot "$MNT" /usr/bin/env -u SSL_CA_CERT_FILE FBS_TARGET=chroot \
		/bin/sh "$FBS_SHARE/setup.sh" --chroot --yes --user "$USERNAME" || _rc=$?
	umount "$MNT/dev" 2>/dev/null || umount -f "$MNT/dev" 2>/dev/null || true
	DEV_MOUNTED=no
	# The desktop setup's own warnings (e.g. "KDE could not be installed"):
	# show them on the last screen too, not only in the scrolled-away output.
	if [ -s "$MNT/var/log/freebsd-setup.warnings" ]; then
		while IFS= read -r _w; do
			WARNINGS="$WARNINGS
  - $_w"
		done < "$MNT/var/log/freebsd-setup.warnings"
	fi
	if [ "$_rc" -ne 0 ]; then
		# doas is installed early in the desktop setup; if it stopped before
		# that, the way in is su with the administrator password.
		if [ -x "$MNT/usr/local/bin/doas" ]; then _how="log in and run: doas freebsd-setup"
		else _how="log in, type  su -  and the administrator password (your own, unless you chose another one for root), then type  freebsd-setup"; fi
		warn "the desktop setup stopped with an error. FreeBSD itself is installed and will boot; to finish the desktop, check the internet connection, then $_how   (details: /var/log/freebsd-setup.log)"
	fi
}

do_finish() {
	step "Finishing"
	# finished: no longer marked as being installed (zfs_part_kind)
	run zfs inherit lunabsd:installing "$POOL"
	run zfs set lunabsd:installed="$(date -u +%Y-%m-%dT%H:%MZ)" "$POOL"
	# (the keys live in the pool, which is exported below: sb_firmware's copy)
	if [ -n "$SB_FIRMWARE_PENDING" ]; then
		SB_KEYS_TMP=$(mktemp -d /tmp/fbs-sbkeys.XXXXXX) && cp -Rp "$MNT$SB_KEYS/." "$SB_KEYS_TMP/" || {
			[ -n "$SB_KEYS_TMP" ] && rm -rf "$SB_KEYS_TMP"; SB_KEYS_TMP="" SB_FIRMWARE_PENDING="" SB_PLAN=none
			warn "Secure Boot could not be set up (its keys could not be read). Switch Secure Boot off in the firmware settings to start $DISTRO_NAME; later, run: doas secureboot enable"
		}
	fi
	cp "$LOG" "$MNT/var/log/freebsd-install.log" 2>/dev/null || true
	zfs snapshot -r "$POOL@installed" 2>/dev/null || true
	# Only the new pool: the LunaBSD live system itself runs from ZFS.
	zfs list -H -o name -r "$POOL" 2>/dev/null | sort -r | while read -r _ds; do
		zfs unmount "$_ds" 2>/dev/null || true
	done
	zpool export "$POOL" >> "$LOG" 2>&1 || warn "could not export the pool cleanly; it is still fine to reboot"
	if [ -n "$EFI_DIR_BACKUP" ]; then rm -rf "$EFI_DIR_BACKUP"; EFI_DIR_BACKUP=""; fi
	PHASE=finished
	sb_firmware
}

# ------------------------------------------------------------------ probe ---

# probe   everything the graphical installer (installer/) shows and asks
# about, as tab-separated lines; changes nothing. Line types:
#   distro  NAME VERSION                     hw     KEY VALUE
#   report  OK|WARN|NO|INFO TEXT             net    yes|no
#   lang    CODE LOCALE LABEL                layout XKB KEYMAP LABEL
#   disk    NAME BYTES DESCRIPTION REMOVABLE(yes/no) CONTENTS EFI-SYSTEMS
#           FREE-BYTES ALONGSIDE(yes/no) WHY-NOT HAS-WINDOWS(yes/no)
#   boot    DISK LIMINE(none/yes/locked) SYSTEMD-BOOT REFIND GRUB WINDOWS CHAIN-NAME DEFAULT-NAME
#   other   DISK NAME CHAINABLE(yes/no)     (erasing DISK: a system on another disk)
#   bitlocker yes|no                         min_gb N
#   secureboot STATE(on/off/setup/unsupported) PLAN(shim/own/none) WHY-NOT
#   stale   DISK PART BYTES LABEL KIND(unfinished/empty/unknown)
#           (left by an installation that did not finish: --cleanup DISK)
#   busy    PID RUN-ID                       (alone: an installation is running)
_pt() { printf '%s' "$1" | tr '\t\n' '  '; }
probe() {
	printf 'distro\t%s\t%s\n' "$DISTRO_NAME" "$DISTRO_VERSION"
	for _k in HW_BOOT HW_VM HW_RAM_MB HW_DESKTOP HW_DESKTOP_WHY HW_GPU_PRIMARY HW_LAPTOP \
		HW_VENDOR HW_MODEL HW_CPU HW_NVIDIA_BRANCH HW_OSREL; do
		eval "printf 'hw\t%s\t%s\n' $_k \"\$(_pt \"\${$_k:-}\")\""
	done
	hw_report | sed -nE 's/^  \[ ?(OK|WARN|NO|INFO) ?\]  (.*)$/report\t\1\t\2/p'
	printf 'min_gb\t%s\n' "$MIN_GB"
	printf '%s\n' "$WIZ_LANGS" | awk -F'|' '{ printf "lang\t%s\t%s\t%s\n", $1, $2, $3 }'
	printf '%s\n' "$WIZ_LAYOUTS" | awk -F'|' '{ printf "layout\t%s\t%s\t%s\n", $1, $2, $3 }'
	_bl=no; bitlocker_found && _bl=yes
	printf 'bitlocker\t%s\n' "$_bl"
	sb_decide
	printf 'secureboot\t%s\t%s\t%s\n' "$SB_STATE" "$SB_PLAN" "$(_pt "$SB_WHY")"
	for _d in $(disk_candidates); do
		_rem=no; disk_removable "$_d" && _rem=yes
		alongside_check "$_d"
		printf 'disk\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$_d" "$(disk_bytes "$_d")" \
			"$(_pt "$(disk_descr "$_d")")" "$_rem" "$(_pt "$_contents")" "$(_pt "$(disk_efi_systems "$_d")")" \
			"$(( FREE_SECTORS * SECSIZE ))" "$_alongside_ok" "$(_pt "$_why")" "$HAS_WINDOWS"
		if [ "$_alongside_ok" = yes ]; then
			INSTALL_DISK=$_d
			detect_boot
			_lim=none
			[ -n "$LIMINE_CONF" ] && { _lim=yes; [ "$LIMINE_LOCKED" = yes ] && _lim=locked; }
			printf 'boot\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$_d" "$_lim" "$HAS_SDBOOT" "$HAS_REFIND" \
				"$HAS_GRUB" "$HAS_WINBOOT" "$(_pt "$CHAIN_NAME")" "$(_pt "$DEFAULT_NAME")"
		fi
		stale_parts "$_d" | while IFS="$TAB" read -r _xp _xb _xl _xk _xi _xu; do
			printf 'stale\t%s\t%s\t%s\t%s\t%s\n' "$_d" "$_xp" "$_xb" "$_xl" "$_xk"
		done
		_o=$(efi_systems "$_d" elsewhere | head -1)
		if [ -n "$_o" ]; then
			_ch=no; chain_ok "$(printf '%s' "$_o" | cut -d'|' -f3)" && _ch=yes
			printf 'other\t%s\t%s\t%s\n' "$_d" "$(_pt "$(printf '%s' "$_o" | cut -d'|' -f2)")" "$_ch"
		fi
	done
	_net=no
	fetch -q -T 10 -o /dev/null "$DIST_URL/MANIFEST" 2>/dev/null && _net=yes
	printf 'net\t%s\n' "$_net"
}

# --------------------------------------------------------------------- main ---

if [ "$PROBE" = yes ]; then probe; exit 0; fi
if [ -n "$CLEANUP_DISK" ]; then
	case "$CLEANUP_DISK" in *[!a-z0-9]*|"") die "--cleanup needs a disk name, e.g. nda0" ;; esac
	# shellcheck disable=SC2046
	in_list "$CLEANUP_DISK" $(sysctl -n kern.disks) || die "there is no disk $CLEANUP_DISK"
	# what a killed installation (its status says it runs; nothing runs: we
	# hold the lock) still holds on this disk; nothing of anyone else's
	_ss=$(st_get state)
	if [ "$(st_get disk)" = "$CLEANUP_DISK" ] && { [ "$_ss" = running ] || [ "$_ss" = stopping ]; } &&
		! proc_alive "$(st_get pid)"; then
		release_disk "$CLEANUP_DISK"
	fi
	# shellcheck disable=SC2046
	in_list "$CLEANUP_DISK" $(disk_candidates) ||
		die "$CLEANUP_DISK cannot be cleaned up: it is the installer's own disk, or in use"
	_crc=0
	install_cleanup "$CLEANUP_DISK" || _crc=$?
	# an installation that was killed (its status still says it runs): ended now
	_ss=$(st_get state)
	if [ "$(st_get disk)" = "$CLEANUP_DISK" ] && { [ "$_ss" = running ] || [ "$_ss" = stopping ]; }; then
		st_put state failed
		if [ "$_crc" -eq 0 ]; then st_put cleanup complete; else st_put cleanup partial; fi
	fi
	exit "$_crc"
fi

if [ "$UI_MODE" != auto ]; then
	_rep=$(mktemp)
	{
		echo "Welcome! This installs $DISTRO_NAME: FreeBSD with a ready-to-use desktop."
		echo "First, what was found in this computer:"
		echo
		hw_report
	} > "$_rep"
	ui_text "Welcome" "$_rep"
	rm -f "$_rep"
	if [ "$HW_DESKTOP" != yes ] && ! ui_yesno "Desktop not possible" "$HW_DESKTOP_WHY.

You can still install FreeBSD (text console only, or to try things). Continue?" no; then exit 1; fi
fi
ask_keyboard
ask_network
ask_disk
ask_mode
ask_account
ask_encrypt
ask_region
[ "$BASE_ONLY" = yes ] || ask_desktop
sb_decide
bitlocker_note
ask_boot
resolve_config
plan_sizes
confirm

do_partition
do_pool
do_base
do_config
do_users
do_setup
do_boot
do_finish

# (Built with ifs: under set -e a failing $(...) in an assignment would end
# the script right here.)
_done="$DISTRO_NAME is installed.

Remove the USB stick and restart the computer."
if [ "$SB_PLAN" = shim ] && [ -n "$SB_CODE" ]; then
	_done="$_done

Secure Boot stays on. Once, at the first start, a blue screen says
\"Press any key to perform MOK management\": press a key, choose
Enroll MOK, then Continue, then Yes, type this code and press Enter:

    $SB_CODE

then choose Reboot. (Missed it? It comes back at the next start.)"
elif [ "$SB_PLAN" = shim ]; then
	_done="$_done

Secure Boot stays on. This computer's key is already known to shim."
elif [ "$SB_PLAN" = own ]; then
	_done="$_done

Secure Boot: this computer's own keys are now in the firmware, next to
Microsoft's (so Windows and graphics cards keep working). Secure Boot is on
from the next start, if it is enabled in the firmware settings."
fi
if [ "$BOOT_DEFAULT" != freebsd ] && { [ "$INSTALL_MODE" = alongside ] || [ -n "${OTHER_SYSTEM:-}" ]; }; then
	_done="$_done
Start FreeBSD from:${BOOT_SUMMARY:-
  - the firmware boot menu}"
fi
if [ "$INSTALL_MODE" = alongside ] && [ "${HAS_GRUB:-no}" = yes ]; then
	_done="$_done

To add FreeBSD to your GRUB menu, start Linux, open a terminal and paste:

sudo tee -a /etc/grub.d/40_custom >/dev/null <<'EOF'
set timeout_style=menu
if [ \"\${timeout}\" = 0 ]; then set timeout=10; fi
menuentry \"FreeBSD\" {
  insmod part_gpt
  insmod fat
  search --no-floppy --file --set=root /EFI/freebsd/loader.efi
  chainloader /EFI/freebsd/loader.efi
}
EOF

then:  sudo update-grub
or, on some systems:  sudo grub2-mkconfig -o /boot/grub2/grub.cfg
More: https://github.com/nimonht/lunabsd-setup/blob/main/docs/DUAL-BOOT.md"
fi
if [ "$INSTALL_MODE" = alongside ] && [ "${LIMINE_LOCKED:-no}" = yes ]; then
	_done="$_done

Your Limine menu was not changed: it is protected by a checksum, or it could
not be checked safely (a changed menu file can stop Limine from starting).
To add FreeBSD to it, start Linux and run:
  sudo limine-entry-tool --add-efi FreeBSD /boot/EFI/freebsd/loader.efi --comment FreeBSD --overwrite
It prints \"Updated: ...limine.conf\" when it worked. If it prints nothing, the
EFI partition is not at /boot: findmnt -t vfat shows where it is; use that
folder instead of /boot. (Without limine-entry-tool:
https://github.com/nimonht/lunabsd-setup/blob/main/docs/DUAL-BOOT.md)"
fi
if [ -n "$WARNINGS" ]; then
	_done="$_done

Things that need attention:$WARNINGS"
fi
[ -n "${FBS_RESULT_FILE:-}" ] && printf '%s\n' "$_done" > "$FBS_RESULT_FILE"
printf '%s\n' "$_done" > "$STATE_DIR/result" 2>/dev/null || true
ui_msg "Done" "$_done"
printf '%s\n' "$_done"
if [ "$UI_MODE" != auto ] && ui_yesno "Restart" "Restart now?" yes; then shutdown -r now; fi
