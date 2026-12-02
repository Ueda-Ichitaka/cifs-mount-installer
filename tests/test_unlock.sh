#!/usr/bin/env bash
# test_unlock.sh - tests for sbin/cifs-mount-unlock.
# Exists to verify that the root unlock helper of single-mode share sets
# decrypts exactly the set's own encrypted credential (name-bound) into a
# root-only file below the runtime directory, never for multiuser sets or
# sets without a credential, and rejects bad arguments. systemd-creds is a
# stub that logs its arguments and prints a fixed plaintext.
set -u
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUT="$REPO/sbin/cifs-mount-unlock"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
CALLS="$T/calls.log"
STORE="$T/credstore.encrypted" RUN="$T/run/cifs-mount"
mkdir -p "$STORE"
echo encrypted > "$STORE/cifs-mount-nas.cred"
cat > "$T/systemd-creds" <<EOF
#!/usr/bin/env bash
echo "systemd-creds \$*" >> "$CALLS"
[ -n "\${CREDS_FAIL:-}" ] && exit 1
printf 'username=nasuser\npassword=p w\n'
EOF
chmod +x "$T/systemd-creds"
printf '# t\nNAME=nas\nMODE=single\nMOUNT_PATH=/mnt/nas\n' > "$T/nas.conf"
printf '# t\nNAME=lsdf\nMODE=multiuser\nMOUNT_PATH=/lsdf\n' > "$T/lsdf.conf"
printf '# t\nNAME=old\nMOUNT_PATH=/old\n' > "$T/old.conf"

# shellcheck source=/dev/null
source "$SUT"

# --- decrypt ----------------------------------------------------------------------
: > "$CALLS"
cifs_mount_unlock "$T/nas.conf" "$STORE" "$RUN" "$T/systemd-creds"; rc=$?
check "single set: returns 0" $rc
has_line "$CALLS" "systemd-creds decrypt --name=cifs-mount-nas.cred $STORE/cifs-mount-nas.cred -"
check "decrypts the set's credential, bound to its name" $?
printf 'username=nasuser\npassword=p w\n' | cmp -s - "$RUN/nas.cred"; check "writes the plaintext to <run>/<name>.cred" $?
[ "$(stat -c %a "$RUN/nas.cred")" = 600 ]; check "credential file is 0600" $?
[ "$(stat -c %a "$RUN")" = 700 ]; check "runtime directory is 0700" $?
[ "$(find "$RUN" -type f | wc -l)" -eq 1 ]; check "leaves no temporary file" $?

cifs_mount_unlock "$T/nas.conf" "$STORE" "$RUN" "$T/systemd-creds"; rc=$?
check "repeated unlock returns 0" $rc

rm -f "$RUN/nas.cred"
CREDS_FAIL=1 cifs_mount_unlock "$T/nas.conf" "$STORE" "$RUN" "$T/systemd-creds" 2>/dev/null; rc=$?
[ "$rc" -ne 0 ] && [ -z "$(find "$RUN" -type f)" ]; check "decryption failure: fails, no file left" $?

# --- refused sets ---------------------------------------------------------------------
: > "$CALLS"
! cifs_mount_unlock "$T/lsdf.conf" "$STORE" "$RUN" "$T/systemd-creds" 2>/dev/null; check "multiuser set: refused" $?
! cifs_mount_unlock "$T/old.conf" "$STORE" "$RUN" "$T/systemd-creds" 2>/dev/null; check "set without MODE (multiuser): refused" $?
printf '# t\nNAME=nocred\nMODE=single\nMOUNT_PATH=/nc\n' > "$T/nocred.conf"
! cifs_mount_unlock "$T/nocred.conf" "$STORE" "$RUN" "$T/systemd-creds" 2>/dev/null; check "set without encrypted credential: refused" $?
[ ! -s "$CALLS" ]; check "refused sets never call systemd-creds" $?

# --- config trust -------------------------------------------------------------------
chmod 0644 "$T/nas.conf"
conf_is_trusted "$T/nas.conf" "$(id -u)"; check "trusts 0644 config of the expected owner" $?
[ "$(id -u)" -eq 0 ] || { ! conf_is_trusted "$T/nas.conf" 0; check "rejects config not owned by root" $?; }
chmod 0666 "$T/nas.conf"
! conf_is_trusted "$T/nas.conf" "$(id -u)"; check "rejects world-writable config" $?

# --- command line ---------------------------------------------------------------------
"$SUT" > /dev/null 2>&1; [ $? -eq 2 ]; check "no argument: exit 2" $?
"$SUT" a b > /dev/null 2>&1; [ $? -eq 2 ]; check "two arguments: exit 2" $?
"$SUT" ../etc > /dev/null 2>&1; [ $? -eq 2 ]; check "invalid name: exit 2" $?
"$SUT" no-such-set-xyz > /dev/null 2>&1; [ $? -eq 1 ]; check "unknown set (no /etc/cifs-mount config): exit 1" $?

finish
