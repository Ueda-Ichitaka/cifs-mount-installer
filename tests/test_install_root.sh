#!/usr/bin/env bash
# test_install_root.sh - tests for install-root.sh.
# Exists to verify, against a temporary destination root instead of /, that
# a generated share set is installed with the right paths and modes, that the
# mount point and the root-only credential file are created, that an existing
# credential file is kept, that the auto.master patch is idempotent and
# disables an older entry for the same mount path, and that tampered or
# incomplete build directories are rejected.
set -u
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUT="$REPO/install-root.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

"$REPO/bin/cifs-mount-generate" --name lsdf --user os2554 --domain os.lsdf.kit.edu --mount /lsdf \
    --share //os.lsdf.kit.edu/iai-projects --local-user deskuser --out "$T/build" > /dev/null

# shellcheck source=/dev/null
source "$SUT"
OWNER_ARGS=()
VISUDO_CHECK=(true)

# --- build directory validation -------------------------------------------------
[ "$(set_name_of "$T/build")" = lsdf ]; check "set_name_of finds the set name" $?
cp -a "$T/build" "$T/b2"; rm "$T/b2/etc/sudoers.d/cifs-mount-lsdf"
! set_name_of "$T/b2" > /dev/null 2>&1; check "rejects build dir with a missing file" $?
cp -a "$T/build" "$T/b3"; cp "$T/b3/etc/cifs-mount/lsdf.conf" "$T/b3/etc/cifs-mount/other.conf"
! set_name_of "$T/b3" > /dev/null 2>&1; check "rejects build dir with two configs" $?
cp -a "$T/build" "$T/b4"; sed -i 's|^MOUNT_PATH=.*|MOUNT_PATH=/etc|' "$T/b4/etc/cifs-mount/lsdf.conf"
! set_name_of "$T/b4" > /dev/null 2>&1; check "rejects config with a system directory as mount path" $?
cp -a "$T/build" "$T/b5"; sed -i 's|^NAME=.*|NAME=other|' "$T/b5/etc/cifs-mount/lsdf.conf"
! set_name_of "$T/b5" > /dev/null 2>&1; check "rejects config whose NAME differs from its file name" $?
! set_name_of "$T/nonexistent" > /dev/null 2>&1; check "rejects missing build dir" $?

# --- install_set ------------------------------------------------------------------
R="$T/root"
mkdir -p "$R/etc"
printf '/projects /etc/auto.projects browse\n/lsdf /etc/auto.old-lsdf browse\n' > "$R/etc/auto.master"
printf '\nsecret:pw x\n' | install_set "$T/build" "$R" > /dev/null 2>&1; rc=$?
check "install_set returns 0" $rc

mode_is() { [ "$(stat -c %a "$1" 2>/dev/null)" = "$2" ]; }
mode_is "$R/usr/local/sbin/cifs-mount-umount" 755; check "umount helper installed 0755" $?
cmp -s "$REPO/sbin/cifs-mount-umount" "$R/usr/local/sbin/cifs-mount-umount"; check "umount helper content" $?
mode_is "$R/etc/cifs-mount/lsdf.conf" 644; check "config installed 0644" $?
mode_is "$R/etc/auto.lsdf" 644; check "map installed 0644" $?
cmp -s "$T/build/etc/auto.lsdf" "$R/etc/auto.lsdf"; check "map content" $?
mode_is "$R/etc/auto.master.d/lsdf.autofs" 644; check "master drop-in installed 0644" $?
mode_is "$R/etc/sudoers.d/cifs-mount-lsdf" 440; check "sudoers rule installed 0440" $?
[ -d "$R/lsdf" ]; check "mount point directory created" $?
mode_is "$R/etc/cifs-mount/lsdf.cred" 600; check "credential file created 0600" $?
printf 'username=os2554\npassword=secret:pw x\n' | cmp -s - "$R/etc/cifs-mount/lsdf.cred"
check "credential file: empty username input takes the config's USERNAME, password verbatim" $?
has_line "$R/etc/auto.master" "/projects /etc/auto.projects browse"; check "auto.master keeps other entries" $?
has_line "$R/etc/auto.master" "#/lsdf /etc/auto.old-lsdf browse"; check "auto.master: older entry for the same mount path commented out" $?
[ "$(grep -cxF '+dir:/etc/auto.master.d' "$R/etc/auto.master")" -eq 1 ]; check "auto.master: include added once" $?
ls "$R"/etc/auto.master.bak-* > /dev/null 2>&1; check "auto.master backup written when changed" $?

rm -f "$R"/etc/auto.master.bak-*
cp "$R/etc/auto.master" "$T/master-first"
printf 'other\nnew\n' | install_set "$T/build" "$R" > /dev/null 2>&1; rc=$?
check "second install_set returns 0" $rc
printf 'username=os2554\npassword=secret:pw x\n' | cmp -s - "$R/etc/cifs-mount/lsdf.cred"
check "existing credential file is kept" $?
cmp -s "$T/master-first" "$R/etc/auto.master"; check "second install leaves auto.master unchanged" $?
! ls "$R"/etc/auto.master.bak-* > /dev/null 2>&1; check "no backup when auto.master is unchanged" $?

VISUDO_CHECK=(false)
R2="$T/root2"; mkdir -p "$R2/etc"; : > "$R2/etc/auto.master"
printf 'u\np\n' | install_set "$T/build" "$R2" > /dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$R2/etc/sudoers.d/cifs-mount-lsdf" ]; check "invalid sudoers rule: fails, rule not installed" $?
VISUDO_CHECK=(true)

R3="$T/root3"; mkdir -p "$R3/etc"; : > "$R3/etc/auto.master"
printf 'u\n\n' | install_set "$T/build" "$R3" > /dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$R3/etc/cifs-mount/lsdf.cred" ]; check "empty password: fails, no credential file" $?

# --- main ---------------------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
    "$SUT" "$T/build" > /dev/null 2>&1; [ $? -eq 1 ]; check "refuses to run without root" $?
fi

finish
