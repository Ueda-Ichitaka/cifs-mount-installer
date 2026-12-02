#!/usr/bin/env bash
# test_umount.sh - tests for sbin/cifs-mount-umount.
# Exists to verify that the root unmount helper ends only the CIFS mounts
# below the mount path of the named share set (never look-alike paths, other
# sets, the autofs mount itself or other filesystems), falls back to a lazy
# unmount when a mount is busy, trusts only a root-owned config that others
# cannot write, and rejects bad arguments. Uses a fake mounts file, a stub
# umount and temporary config files.
set -u
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUT="$REPO/sbin/cifs-mount-umount"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
CALLS="$T/calls.log"

cat > "$T/mounts" <<'EOF'
/dev/nvme0n1p2 /boot ext4 rw 0 0
/etc/auto.nas /mnt/nas autofs rw,fd=10 0 0
//192.168.0.176/media /mnt/nas/media cifs rw,multiuser 0 0
//192.168.0.176/music /mnt/nas/music cifs rw,multiuser 0 0
//192.168.0.176/x /mnt/nasx/x cifs rw,multiuser 0 0
//os.lsdf.kit.edu/iai-projects /lsdf/iai-projects cifs rw,multiuser 0 0
tmpfs /mnt/nas/tmp tmpfs rw 0 0
EOF
cat > "$T/umount" <<EOF
#!/usr/bin/env bash
echo "umount \$*" >> "$CALLS"
[ "\$*" = "/mnt/nas/music" ] && exit 32
exit 0
EOF
chmod +x "$T/umount"
printf '# test\nNAME=nas\nMOUNT_PATH=/mnt/nas\nSERVERS=192.168.0.176\n' > "$T/nas.conf"

# shellcheck source=/dev/null
source "$SUT"

# --- unmount selection --------------------------------------------------------
: > "$CALLS"
cifs_mount_umount_all "$T/nas.conf" "$T/mounts" "$T/umount"; rc=$?
check "returns 0" $rc
printf '%s\n' "umount /mnt/nas/media" "umount /mnt/nas/music" "umount -l /mnt/nas/music" | cmp -s - "$CALLS"
check "unmounts only cifs mounts below the set's mount path, lazy when busy" $?

: > "$CALLS"
printf 'NAME=bad\n' > "$T/bad.conf"
cifs_mount_umount_all "$T/bad.conf" "$T/mounts" "$T/umount"; rc=$?
[ "$rc" -ne 0 ] && [ ! -s "$CALLS" ]; check "config without MOUNT_PATH: fails, unmounts nothing" $?

: > "$CALLS"
printf 'MOUNT_PATH=relative\n' > "$T/rel.conf"
cifs_mount_umount_all "$T/rel.conf" "$T/mounts" "$T/umount"; rc=$?
[ "$rc" -ne 0 ] && [ ! -s "$CALLS" ]; check "config with relative MOUNT_PATH: fails, unmounts nothing" $?

# --- single-mode credential removal ---------------------------------------------
mkdir -p "$T/run"
echo secret > "$T/run/nas.cred"; echo other > "$T/run/nas2.cred"
cifs_mount_forget_cred "$T/run" nas; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$T/run/nas.cred" ] && [ -e "$T/run/nas2.cred" ]
check "forget_cred deletes only the set's runtime credential" $?
cifs_mount_forget_cred "$T/run" nas; check "forget_cred without a credential returns 0" $?
cifs_mount_forget_cred "$T/missing-run" nas; check "forget_cred without the runtime directory returns 0" $?

# --- config trust -------------------------------------------------------------
chmod 0644 "$T/nas.conf"
conf_is_trusted "$T/nas.conf" "$(id -u)"; check "trusts 0644 config of the expected owner" $?
[ "$(id -u)" -eq 0 ] || { ! conf_is_trusted "$T/nas.conf" 0; check "rejects config not owned by root" $?; }
chmod 0666 "$T/nas.conf"
! conf_is_trusted "$T/nas.conf" "$(id -u)"; check "rejects world-writable config" $?
chmod 0664 "$T/nas.conf"
! conf_is_trusted "$T/nas.conf" "$(id -u)"; check "rejects group-writable config" $?
! conf_is_trusted "$T/missing.conf" "$(id -u)"; check "rejects missing config" $?

# --- command line ---------------------------------------------------------------
"$SUT" > /dev/null 2>&1; [ $? -eq 2 ]; check "no argument: exit 2" $?
"$SUT" a b > /dev/null 2>&1; [ $? -eq 2 ]; check "two arguments: exit 2" $?
"$SUT" ../etc > /dev/null 2>&1; [ $? -eq 2 ]; check "invalid name: exit 2" $?
"$SUT" no-such-set-xyz > /dev/null 2>&1; [ $? -eq 1 ]; check "unknown set (no /etc/cifs-mount config): exit 1" $?

finish
