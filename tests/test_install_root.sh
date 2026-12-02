#!/usr/bin/env bash
# test_install_root.sh - tests for install-root.sh.
# Exists to verify, against a temporary destination root instead of /, that
# generated share sets (single mode on the Arch layout, multiuser mode on the
# Debian/Ubuntu layout) are installed with the right paths and modes, that
# the mount point and the encrypted credential are created (never a
# plaintext one), that an existing credential is kept, that the auto.master
# patch is idempotent and disables an older entry for the same mount path,
# and that tampered or incomplete build directories are rejected.
# systemd-creds is a stub that records its arguments and the plaintext.
set -u
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUT="$REPO/install-root.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
GEN="$REPO/bin/cifs-mount-generate"

mkdir -p "$T/ubuntu/etc" "$T/arch/etc/autofs"
printf 'ID=ubuntu\n' > "$T/ubuntu/etc/os-release"; : > "$T/ubuntu/etc/auto.master"
printf 'ID=arch\n' > "$T/arch/etc/os-release"; : > "$T/arch/etc/autofs/auto.master"
CIFS_MOUNT_SYSROOT="$T/ubuntu" "$GEN" --mode multiuser --name lsdf --user os2554 --domain os.lsdf.kit.edu \
    --mount /lsdf --share //os.lsdf.kit.edu/iai-projects --local-user deskuser --out "$T/build" > /dev/null
CIFS_MOUNT_SYSROOT="$T/arch" "$GEN" --name nas --user nasuser --mount /dhuaddan \
    --share //192.168.0.176/media --out "$T/build-nas" > /dev/null

CALLS="$T/calls.log"; : > "$CALLS"
cat > "$T/systemd-creds" <<EOF
#!/usr/bin/env bash
echo "systemd-creds \$*" >> "$CALLS"
[ "\$1" = encrypt ] && [ "\$3" = - ] || exit 1
[ -n "\${CREDS_FAIL:-}" ] && { echo partial > "\$4"; exit 1; }
{ echo "ENC[\${2#--name=}]"; cat; } > "\$4"
EOF
chmod +x "$T/systemd-creds"

# shellcheck source=/dev/null
source "$SUT"
OWNER_ARGS=()
VISUDO_CHECK=(true)
SYSTEMD_CREDS=("$T/systemd-creds")
mode_is() { [ "$(stat -c %a "$1" 2>/dev/null)" = "$2" ]; }

# --- build directory validation -------------------------------------------------
[ "$(set_name_of "$T/build")" = lsdf ]; check "set_name_of finds the set name (multiuser)" $?
[ "$(set_name_of "$T/build-nas")" = nas ]; check "set_name_of finds the set name (single, Arch paths)" $?
cp -a "$T/build" "$T/b2"; rm "$T/b2/etc/sudoers.d/cifs-mount-lsdf"
! set_name_of "$T/b2" > /dev/null 2>&1; check "rejects build dir with a missing file" $?
cp -a "$T/build" "$T/b3"; cp "$T/b3/etc/cifs-mount/lsdf.conf" "$T/b3/etc/cifs-mount/other.conf"
! set_name_of "$T/b3" > /dev/null 2>&1; check "rejects build dir with two configs" $?
cp -a "$T/build" "$T/b4"; sed -i 's|^MOUNT_PATH=.*|MOUNT_PATH=/etc|' "$T/b4/etc/cifs-mount/lsdf.conf"
! set_name_of "$T/b4" > /dev/null 2>&1; check "rejects config with a system directory as mount path" $?
cp -a "$T/build" "$T/b5"; sed -i 's|^NAME=.*|NAME=other|' "$T/b5/etc/cifs-mount/lsdf.conf"
! set_name_of "$T/b5" > /dev/null 2>&1; check "rejects config whose NAME differs from its file name" $?
cp -a "$T/build" "$T/b6"; rm "$T/b6/etc/systemd/system/autofs.service.d/cifs-mount-lsdf.conf"
! set_name_of "$T/b6" > /dev/null 2>&1; check "rejects multiuser build dir without the autofs drop-in" $?
cp -a "$T/build" "$T/b7"; sed -i 's|^MODE=.*|MODE=shared|' "$T/b7/etc/cifs-mount/lsdf.conf"
! set_name_of "$T/b7" > /dev/null 2>&1; check "rejects config with an unknown MODE" $?
cp -a "$T/build" "$T/b8"; sed -i 's|^AUTOFS_DIR=.*|AUTOFS_DIR=/tmp|' "$T/b8/etc/cifs-mount/lsdf.conf"
! set_name_of "$T/b8" > /dev/null 2>&1; check "rejects config with an unknown AUTOFS_DIR" $?
! set_name_of "$T/nonexistent" > /dev/null 2>&1; check "rejects missing build dir" $?

# --- install_set, multiuser, Debian/Ubuntu layout ----------------------------------
R="$T/root"
mkdir -p "$R/etc"
printf '/projects /etc/auto.projects browse\n/lsdf /etc/auto.old-lsdf browse\n' > "$R/etc/auto.master"
printf '\nsecret:pw x\n' | install_set "$T/build" "$R" > /dev/null 2>&1; rc=$?
check "install_set (multiuser) returns 0" $rc

mode_is "$R/usr/local/sbin/cifs-mount-umount" 755; check "umount helper installed 0755" $?
cmp -s "$REPO/sbin/cifs-mount-umount" "$R/usr/local/sbin/cifs-mount-umount"; check "umount helper content" $?
mode_is "$R/usr/local/sbin/cifs-mount-unlock" 755; check "unlock helper installed 0755" $?
cmp -s "$REPO/sbin/cifs-mount-unlock" "$R/usr/local/sbin/cifs-mount-unlock"; check "unlock helper content" $?
mode_is "$R/etc/cifs-mount/lsdf.conf" 644; check "config installed 0644" $?
mode_is "$R/etc/auto.lsdf" 644; check "map installed 0644" $?
cmp -s "$T/build/etc/auto.lsdf" "$R/etc/auto.lsdf"; check "map content" $?
mode_is "$R/etc/auto.master.d/lsdf.autofs" 644; check "master drop-in installed 0644" $?
mode_is "$R/etc/sudoers.d/cifs-mount-lsdf" 440; check "sudoers rule installed 0440" $?
D="$R/etc/systemd/system/autofs.service.d/cifs-mount-lsdf.conf"
mode_is "$D" 644 && cmp -s "$T/build/etc/systemd/system/autofs.service.d/cifs-mount-lsdf.conf" "$D"
check "autofs.service drop-in installed 0644" $?
[ -d "$R/lsdf" ]; check "mount point directory created" $?
E="$R/etc/credstore.encrypted/cifs-mount-lsdf.cred"
mode_is "$E" 600; check "encrypted credential created 0600" $?
mode_is "$R/etc/credstore.encrypted" 700; check "credstore directory is 0700" $?
printf 'ENC[cifs-mount-lsdf.cred]\nusername=os2554\npassword=secret:pw x\n' | cmp -s - "$E"
check "credential: name-bound, empty username input takes the config's USERNAME, password verbatim" $?
[ ! -e "$R/etc/cifs-mount/lsdf.cred" ]; check "no plaintext credential file" $?
has_line "$R/etc/auto.master" "/projects /etc/auto.projects browse"; check "auto.master keeps other entries" $?
has_line "$R/etc/auto.master" "#/lsdf /etc/auto.old-lsdf browse"; check "auto.master: older entry for the same mount path commented out" $?
[ "$(grep -cxF '+dir:/etc/auto.master.d' "$R/etc/auto.master")" -eq 1 ]; check "auto.master: include added once" $?
ls "$R"/etc/auto.master.bak-* > /dev/null 2>&1; check "auto.master backup written when changed" $?

rm -f "$R"/etc/auto.master.bak-*
cp "$R/etc/auto.master" "$T/master-first"
: > "$CALLS"
printf 'other\nnew\n' | install_set "$T/build" "$R" > /dev/null 2>&1; rc=$?
check "second install_set returns 0" $rc
printf 'ENC[cifs-mount-lsdf.cred]\nusername=os2554\npassword=secret:pw x\n' | cmp -s - "$E"
check "existing encrypted credential is kept" $?
[ ! -s "$CALLS" ]; check "existing credential: systemd-creds not called" $?
cmp -s "$T/master-first" "$R/etc/auto.master"; check "second install leaves auto.master unchanged" $?
! ls "$R"/etc/auto.master.bak-* > /dev/null 2>&1; check "no backup when auto.master is unchanged" $?

# --- install_set, single mode, Arch layout --------------------------------------------
RA="$T/root-arch"
mkdir -p "$RA/etc/autofs" "$RA/etc/systemd/system/autofs.service.d" "$RA/etc/cifs-mount"
printf '# sample\n+dir:/etc/autofs/auto.master.d\n' > "$RA/etc/autofs/auto.master"
cp "$RA/etc/autofs/auto.master" "$T/arch-master"
echo stale > "$RA/etc/systemd/system/autofs.service.d/cifs-mount-nas.conf"
echo old > "$RA/etc/cifs-mount/nas.cred"
printf 'nasuser\npw\n' | install_set "$T/build-nas" "$RA" > "$T/out-nas" 2>&1; rc=$?
check "install_set (single, Arch) returns 0" $rc
cmp -s "$T/build-nas/etc/autofs/auto.nas" "$RA/etc/autofs/auto.nas" && mode_is "$RA/etc/autofs/auto.nas" 644
check "Arch: map installed to /etc/autofs" $?
mode_is "$RA/etc/autofs/auto.master.d/nas.autofs" 644; check "Arch: master drop-in installed to /etc/autofs/auto.master.d" $?
[ ! -e "$RA/etc/auto.nas" ] && [ ! -e "$RA/etc/auto.master" ]; check "Arch: nothing written to the Debian paths" $?
cmp -s "$T/arch-master" "$RA/etc/autofs/auto.master" && ! ls "$RA"/etc/autofs/auto.master.bak-* > /dev/null 2>&1
check "Arch: auto.master that already includes the drop-in dir stays untouched" $?
printf 'ENC[cifs-mount-nas.cred]\nusername=nasuser\npassword=pw\n' | cmp -s - "$RA/etc/credstore.encrypted/cifs-mount-nas.cred"
check "single: encrypted credential created" $?
[ ! -e "$RA/etc/systemd/system/autofs.service.d/cifs-mount-nas.conf" ]
check "single: removes an autofs drop-in left from multiuser mode" $?
grep -q "$RA/etc/cifs-mount/nas.cred" "$T/out-nas"; check "warns about an unused plaintext credential file" $?
[ -e "$RA/etc/cifs-mount/nas.cred" ]; check "does not delete the plaintext credential file itself" $?
[ -d "$RA/dhuaddan" ]; check "single: mount point directory created" $?

# --- failures -------------------------------------------------------------------------
VISUDO_CHECK=(false)
R2="$T/root2"; mkdir -p "$R2/etc"; : > "$R2/etc/auto.master"
printf 'u\np\n' | install_set "$T/build" "$R2" > /dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$R2/etc/sudoers.d/cifs-mount-lsdf" ]; check "invalid sudoers rule: fails, rule not installed" $?
VISUDO_CHECK=(true)

R3="$T/root3"; mkdir -p "$R3/etc"; : > "$R3/etc/auto.master"
printf 'u\n\n' | install_set "$T/build" "$R3" > /dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$R3/etc/credstore.encrypted/cifs-mount-lsdf.cred" ]; check "empty password: fails, no credential" $?

R4="$T/root4"; mkdir -p "$R4/etc"; : > "$R4/etc/auto.master"
printf 'u\np\n' | CREDS_FAIL=1 install_set "$T/build" "$R4" > /dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$R4/etc/credstore.encrypted/cifs-mount-lsdf.cred" ] && [ ! -e "$R4/etc/auto.lsdf" ]
check "encryption failure: fails, no partial credential, nothing installed" $?

# --- main ---------------------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
    "$SUT" "$T/build" > /dev/null 2>&1; [ $? -eq 1 ]; check "refuses to run without root" $?
fi

finish
