#!/usr/bin/env bash
# test_keyring.sh - tests for bin/cifs-mount-keyring.
# Exists to verify the desktop keyring -> kernel keyring bridge of multiuser
# share sets, the sudo helper calls of single-mode share sets and the
# screen-lock handling of both without touching the real secret service,
# keyring, DNS or mounts: every external command (secret-tool, keyctl, getent,
# sudo, busctl, dbus-monitor) is a stub that logs its arguments and stdin.
# The lsdf config has MODE=multiuser, the nas config has no MODE (multiuser).
# The secret-tool stub follows the real tool's contract (lookup prints the
# raw secret without newline; not found exits 1 with empty stdout).
set -u
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUT="$REPO/bin/cifs-mount-keyring"
UMOUNT_CALL_LSDF="sudo -n /usr/local/sbin/cifs-mount-umount lsdf"
UMOUNT_CALL_NAS="sudo -n /usr/local/sbin/cifs-mount-umount nas"
UMOUNT_CALL_HOME="sudo -n /usr/local/sbin/cifs-mount-umount home"
UNLOCK_CALL_HOME="sudo -n /usr/local/sbin/cifs-mount-unlock home"
LSDF_ADD="keyctl padd logon cifs:d:os.lsdf.kit.edu @u stdin=[os2554:svc:p w]"

setup() {
    T="$(mktemp -d)"
    mkdir -p "$T/bin" "$T/etc" "$T/run"
    export CALLS="$T/calls.log" CIFS_MOUNT_CONF_DIR="$T/etc" XDG_RUNTIME_DIR="$T/run"
    : > "$CALLS"
    printf '# t\nNAME=lsdf\nMODE=multiuser\nUSERNAME=os2554\nDOMAIN=os.lsdf.kit.edu\nMOUNT_PATH=/lsdf\nSERVERS=os.lsdf.kit.edu\n' > "$T/etc/lsdf.conf"
    printf '# t\nNAME=home\nMODE=single\nUSERNAME=nasuser\nDOMAIN=\nMOUNT_PATH=/dhuaddan\nSERVERS=192.168.0.176\n' > "$T/etc/home.conf"
    printf '# t\nNAME=nas\nUSERNAME=ueda\nDOMAIN=\nMOUNT_PATH=/mnt/nas\nSERVERS=nas.example.org 192.168.0.9\n' > "$T/etc/nas.conf"
    # secret-tool stub: lookup prints $ST_<name> (no newline), exit 1 if unset
    cat > "$T/bin/secret-tool" <<'EOF'
#!/usr/bin/env bash
echo "secret-tool $*" >> "$CALLS"
[ "$1" = lookup ] || exit 2
var="ST_$5"
[ -n "${!var+set}" ] || exit 1
printf '%s' "${!var}"
EOF
    # getent stub: "ahosts <host>" prints $GETENT_<sanitised host>, exit 2 if unset
    cat > "$T/bin/getent" <<'EOF'
#!/usr/bin/env bash
echo "getent $*" >> "$CALLS"
var="GETENT_$(printf '%s' "$2" | tr -c 'A-Za-z0-9' '_')"
[ -n "${!var+set}" ] || exit 2
printf '%s\n' "${!var}"
EOF
    # keyctl stub: padd logs stdin; search returns $KEY_<sanitised desc>, exit 1 if unset
    cat > "$T/bin/keyctl" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  padd) echo "keyctl $* stdin=[$(cat)]" >> "$CALLS"; echo 4242 ;;
  search) echo "keyctl $*" >> "$CALLS"
          var="KEY_$(printf '%s' "$4" | tr -c 'A-Za-z0-9' '_')"
          [ -n "${!var:-}" ] || exit 1; echo "${!var}" ;;
  *) echo "keyctl $*" >> "$CALLS" ;;
esac
EOF
    printf '#!/usr/bin/env bash\necho "sudo $*" >> "$CALLS"\nexit ${SUDO_RC:-0}\n' > "$T/bin/sudo"
    printf '#!/usr/bin/env bash\necho "busctl $*" >> "$CALLS"\necho "b ${SCREEN_ACTIVE:-false}"\n' > "$T/bin/busctl"
    printf '#!/usr/bin/env bash\necho "dbus-monitor $*" >> "$CALLS"\ncat "$MONITOR_OUTPUT"\n' > "$T/bin/dbus-monitor"
    chmod +x "$T/bin/"*
    export PATH="$T/bin:$PATH"
    export ST_lsdf='svc:p w' ST_nas='n:pw'
    export GETENT_nas_example_org=$'2001:db8::5    STREAM nas.example.org\n2001:db8::5    DGRAM\n192.0.2.7      STREAM\n192.0.2.7      DGRAM'
    export GETENT_192_168_0_9=$'192.168.0.9     STREAM 192.168.0.9\n192.168.0.9     DGRAM'
    unset SUDO_RC SCREEN_ACTIVE MONITOR_OUTPUT KEY_cifs_d_os_lsdf_kit_edu KEY_cifs_a_192_0_2_7 KEY_cifs_a_2001_db8__5 KEY_cifs_a_192_168_0_9
}
teardown() { rm -rf "$T"; unset CALLS; }
has_call() { has_line "$CALLS" "$1"; }

# --- unlock, domain set ---------------------------------------------------------
setup
"$SUT" unlock lsdf > /dev/null 2>&1; rc=$?
check "unlock (domain): exits 0" $rc
has_call "secret-tool lookup service cifs-mount name lsdf user os2554"; check "unlock reads the set's password with secret-tool lookup" $?
has_call "$LSDF_ADD"; check "unlock (domain): adds the domain key with user:password verbatim" $?
! grep -q '^getent' "$CALLS"; check "unlock (domain): no name resolution" $?
[ "$(grep -c '^keyctl padd' "$CALLS")" -eq 1 ]; check "unlock (domain): exactly one key" $?
has_line "$T/run/cifs-mount/lsdf.keys" "cifs:d:os.lsdf.kit.edu"; check "unlock records the added key in the runtime state file" $?
teardown

# --- unlock, no domain ----------------------------------------------------------
setup
"$SUT" unlock nas > /dev/null 2>&1; rc=$?
check "unlock (no domain): exits 0" $rc
grep '^keyctl padd' "$CALLS" > "$T/padd"
printf '%s\n' "keyctl padd logon cifs:a:2001:db8::5 @u stdin=[ueda:n:pw]" \
    "keyctl padd logon cifs:a:192.0.2.7 @u stdin=[ueda:n:pw]" \
    "keyctl padd logon cifs:a:192.168.0.9 @u stdin=[ueda:n:pw]" | cmp -s - "$T/padd"
check "unlock (no domain): one address key per unique resolved address, in order" $?
[ "$(wc -l < "$T/run/cifs-mount/nas.keys")" -eq 3 ]; check "unlock (no domain): records all three keys" $?
"$SUT" unlock nas > /dev/null 2>&1
[ "$(wc -l < "$T/run/cifs-mount/nas.keys")" -eq 3 ]; check "repeated unlock does not duplicate state entries" $?
teardown

setup
unset GETENT_nas_example_org
"$SUT" unlock nas > /dev/null 2>&1; rc=$?
check "unlock (no domain): one unresolvable server still exits 0 when others resolve" $rc
has_call "keyctl padd logon cifs:a:192.168.0.9 @u stdin=[ueda:n:pw]"; check "unlock adds keys of the resolvable server" $?
teardown

setup
unset GETENT_nas_example_org GETENT_192_168_0_9
"$SUT" unlock nas > /dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && ! grep -q '^keyctl padd' "$CALLS"; check "unlock (no domain): nothing resolvable -> exit 1, no key" $?
teardown

# --- unlock, missing password ---------------------------------------------------
setup
unset ST_lsdf
"$SUT" unlock lsdf > "$T/out" 2>&1; rc=$?
[ "$rc" -eq 1 ] && ! grep -q '^keyctl padd' "$CALLS"; check "unlock without stored password: exit 1, no key" $?
grep -qF "secret-tool store --label='cifs-mount lsdf' service cifs-mount name lsdf user os2554" "$T/out"
check "unlock without stored password: tells the secret-tool store command" $?
teardown

setup
export ST_lsdf=''
"$SUT" unlock lsdf > /dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && ! grep -q '^keyctl padd' "$CALLS"; check "unlock with empty password: exit 1, no key" $?
teardown

# --- lock -----------------------------------------------------------------------
setup
"$SUT" unlock nas > /dev/null 2>&1
export KEY_cifs_a_2001_db8__5=701 KEY_cifs_a_192_0_2_7=702 KEY_cifs_a_192_168_0_9=703
: > "$CALLS"
"$SUT" lock nas > /dev/null 2>&1; rc=$?
check "lock: exits 0" $rc
has_call "keyctl invalidate 701" && has_call "keyctl invalidate 702" && has_call "keyctl invalidate 703"
check "lock invalidates every key recorded at unlock" $?
has_call "$UMOUNT_CALL_NAS"; check "lock unmounts the set via the sudo helper" $?
! grep -q '^getent' "$CALLS"; check "lock does no name resolution" $?
[ ! -e "$T/run/cifs-mount/nas.keys" ]; check "lock removes the state file" $?
[ "$(grep -n -e '^keyctl invalidate' -e '^sudo' "$CALLS" | tail -1 | grep -c sudo)" -eq 1 ]
check "lock invalidates keys before unmounting" $?
teardown

setup
export KEY_cifs_d_os_lsdf_kit_edu=801
"$SUT" lock lsdf > /dev/null 2>&1; rc=$?
check "lock (domain, no state file): exits 0" $rc
has_call "keyctl invalidate 801"; check "lock (domain, no state file): invalidates the domain key" $?
has_call "$UMOUNT_CALL_LSDF"; check "lock (domain, no state file): still unmounts" $?
teardown

setup
"$SUT" lock nas > /dev/null 2>&1; rc=$?
check "lock with nothing to invalidate: exits 0" $rc
! grep -q '^keyctl invalidate' "$CALLS"; check "lock with nothing to invalidate: invalidates nothing" $?
has_call "$UMOUNT_CALL_NAS"; check "lock with nothing to invalidate: still unmounts" $?
teardown

# --- watch ----------------------------------------------------------------------
setup
export MONITOR_OUTPUT="$T/mon.txt"
cat > "$MONITOR_OUTPUT" <<'EOF'
signal time=1 sender=:1.5 -> destination=:1.9 serial=2 path=/org/freedesktop/DBus; interface=org.freedesktop.DBus; member=NameAcquired
   string ":1.9"
signal time=2 sender=:1.7 -> destination=(null destination) serial=3 path=/ScreenSaver; interface=org.freedesktop.ScreenSaver; member=ActiveChanged
   boolean true
signal time=3 sender=:1.7 -> destination=(null destination) serial=4 path=/ScreenSaver; interface=org.freedesktop.ScreenSaver; member=ActiveChanged
   boolean false
EOF
export KEY_cifs_d_os_lsdf_kit_edu=801
"$SUT" watch lsdf > /dev/null 2>&1
grep -v -e '^secret-tool' -e '^keyctl search' -e '^dbus-monitor' "$CALLS" > "$T/seq.log"
printf '%s\n' \
    "busctl --user call org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver GetActive" \
    "$LSDF_ADD" "keyctl invalidate 801" "$UMOUNT_CALL_LSDF" "$LSDF_ADD" | cmp -s - "$T/seq.log"
check "watch: unlock at start, lock on true, unlock on false, ignores other signals" $?
grep -q "^dbus-monitor --session type='signal',interface='org.freedesktop.ScreenSaver',member='ActiveChanged'" "$CALLS"
check "watch listens only to ScreenSaver ActiveChanged" $?
teardown

setup
export MONITOR_OUTPUT="$T/mon.txt" SCREEN_ACTIVE=true KEY_cifs_d_os_lsdf_kit_edu=801
: > "$MONITOR_OUTPUT"
"$SUT" watch lsdf > /dev/null 2>&1
! grep -q '^keyctl padd' "$CALLS"; check "watch does not unlock at start while the screen is locked" $?
has_call "keyctl invalidate 801"; check "watch locks at start while the screen is locked" $?
teardown

# --- single mode ------------------------------------------------------------------
setup
"$SUT" unlock home > /dev/null 2>&1; rc=$?
check "single unlock: exits 0" $rc
printf '%s\n' "$UNLOCK_CALL_HOME" | cmp -s - "$CALLS"
check "single unlock: only runs the unlock helper via sudo (no secret-tool, keyctl, getent)" $?
teardown

setup
export SUDO_RC=1
"$SUT" unlock home > /dev/null 2>&1; [ $? -eq 1 ]; check "single unlock: helper failure -> exit 1" $?
teardown

setup
"$SUT" lock home > /dev/null 2>&1; rc=$?
check "single lock: exits 0" $rc
printf '%s\n' "$UMOUNT_CALL_HOME" | cmp -s - "$CALLS"
check "single lock: only runs the umount helper via sudo (no keyctl)" $?
teardown

setup
export MONITOR_OUTPUT="$T/mon.txt"
cat > "$MONITOR_OUTPUT" <<'EOF2'
signal time=2 sender=:1.7 -> destination=(null destination) serial=3 path=/ScreenSaver; interface=org.freedesktop.ScreenSaver; member=ActiveChanged
   boolean true
signal time=3 sender=:1.7 -> destination=(null destination) serial=4 path=/ScreenSaver; interface=org.freedesktop.ScreenSaver; member=ActiveChanged
   boolean false
EOF2
"$SUT" watch home > /dev/null 2>&1
grep -v -e '^dbus-monitor' -e '^busctl' "$CALLS" > "$T/seq.log"
printf '%s\n' "$UNLOCK_CALL_HOME" "$UMOUNT_CALL_HOME" "$UNLOCK_CALL_HOME" | cmp -s - "$T/seq.log"
check "single watch: unlock at start, lock on true, unlock on false" $?
teardown

# --- command line -------------------------------------------------------------------
setup
"$SUT" unlock > /dev/null 2>&1; [ $? -eq 2 ]; check "missing set name: exit 2" $?
"$SUT" unlock ../x > /dev/null 2>&1; [ $? -eq 2 ]; check "invalid set name: exit 2" $?
"$SUT" bogus lsdf > /dev/null 2>&1; [ $? -eq 2 ]; check "unknown command: exit 2" $?
"$SUT" unlock nosuchset > /dev/null 2>&1; [ $? -eq 1 ]; check "set without config: exit 1" $?
! grep -q -e '^keyctl padd' -e '^sudo' "$CALLS"; check "bad invocations touch no key and no mount" $?
teardown

finish
