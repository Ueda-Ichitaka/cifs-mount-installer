#!/usr/bin/env bash
# test_generate.sh - tests for bin/cifs-mount-generate.
# Exists to verify that the generator turns the share set arguments (name,
# username, optional domain, mount path, share paths) into the exact files
# install-root.sh installs, mirrored below the output directory, and that it
# rejects unsafe or ambiguous input without writing anything.
set -u
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

GEN="$REPO/bin/cifs-mount-generate"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

# --- share set with domain ----------------------------------------------------
O="$T/lsdf"
"$GEN" --name lsdf --user os2554 --domain os.lsdf.kit.edu --mount /lsdf \
    --share //os.lsdf.kit.edu/iai-projects --local-user deskuser --out "$O" > "$T/stdout" 2>&1
check "domain set: exits 0" $?

(cd "$O" && find . -type f | sort) > "$T/files"
printf '%s\n' ./etc/auto.lsdf ./etc/auto.master.d/lsdf.autofs ./etc/cifs-mount/lsdf.conf \
    ./etc/sudoers.d/cifs-mount-lsdf | cmp -s - "$T/files"
check "domain set: writes exactly the four files below etc/" $?

C="$O/etc/cifs-mount/lsdf.conf"
has_line "$C" "NAME=lsdf"; check "conf: NAME" $?
has_line "$C" "USERNAME=os2554"; check "conf: USERNAME" $?
has_line "$C" "DOMAIN=os.lsdf.kit.edu"; check "conf: DOMAIN" $?
has_line "$C" "MOUNT_PATH=/lsdf"; check "conf: MOUNT_PATH" $?
has_line "$C" "SERVERS=os.lsdf.kit.edu"; check "conf: SERVERS" $?

has_line "$O/etc/auto.lsdf" "iai-projects -fstype=cifs,multiuser,sec=ntlmssp,domain=os.lsdf.kit.edu,credentials=/etc/cifs-mount/lsdf.cred,iocharset=utf8,nobrl ://os.lsdf.kit.edu/iai-projects"
check "map: multiuser entry with domain= and root cred file" $?
! grep -v '^#' "$O/etc/auto.lsdf" | grep -q 'uid='; check "map: no uid= option (would bypass the keyring)" $?

has_line "$O/etc/auto.master.d/lsdf.autofs" "/lsdf /etc/auto.lsdf --timeout=60 browse"
check "master drop-in mounts the map at the mount path" $?

has_line "$O/etc/sudoers.d/cifs-mount-lsdf" "deskuser ALL=(root) NOPASSWD: /usr/local/sbin/cifs-mount-umount lsdf"
check "sudoers: local user may run the umount helper for this set only" $?

for f in "$O/etc/auto.lsdf" "$O/etc/auto.master.d/lsdf.autofs" "$C" "$O/etc/sudoers.d/cifs-mount-lsdf"; do
    head -1 "$f" | grep -q '^# '; check "header comment in ${f#"$O"/}" $?
done

grep -qF "secret-tool store --label='cifs-mount lsdf' service cifs-mount name lsdf user os2554" "$T/stdout"
check "prints the secret-tool store step for this set" $?
grep -qF "sudo ./install-root.sh $O" "$T/stdout"; check "prints the root install step" $?
grep -qF "systemctl --user enable --now cifs-mount-keyring@lsdf.service" "$T/stdout"
check "prints the user service step" $?

cp -a "$O" "$T/lsdf-first"
"$GEN" --name lsdf --user os2554 --domain os.lsdf.kit.edu --mount /lsdf \
    --share //os.lsdf.kit.edu/iai-projects --local-user deskuser --out "$O" > /dev/null 2>&1
diff -r "$T/lsdf-first" "$O" > /dev/null; check "regenerating gives identical files" $?

# --- share set without domain, several shares, key override --------------------
O="$T/nas"
"$GEN" --name nas --user ueda --mount /mnt/nas \
    --share //192.168.0.176/media --share pics=//192.168.0.176/photo \
    --share //backup.example.org/vol1/deep/archive --out "$O" > /dev/null 2>&1
check "no domain, three shares: exits 0" $?
M="$O/etc/auto.nas"
has_line "$M" "media -fstype=cifs,multiuser,sec=ntlmssp,credentials=/etc/cifs-mount/nas.cred,iocharset=utf8,nobrl ://192.168.0.176/media"
check "map: basename key without domain=" $?
has_line "$M" "pics -fstype=cifs,multiuser,sec=ntlmssp,credentials=/etc/cifs-mount/nas.cred,iocharset=utf8,nobrl ://192.168.0.176/photo"
check "map: NAME= override sets the key" $?
has_line "$M" "archive -fstype=cifs,multiuser,sec=ntlmssp,credentials=/etc/cifs-mount/nas.cred,iocharset=utf8,nobrl ://backup.example.org/vol1/deep/archive"
check "map: nested share path keeps prefix path, key is last component" $?
has_line "$O/etc/cifs-mount/nas.conf" "DOMAIN="; check "conf: empty DOMAIN" $?
has_line "$O/etc/cifs-mount/nas.conf" "SERVERS=192.168.0.176 backup.example.org"
check "conf: SERVERS lists each server once, in order" $?
has_line "$O/etc/sudoers.d/cifs-mount-nas" "$(id -un) ALL=(root) NOPASSWD: /usr/local/sbin/cifs-mount-umount nas"
check "sudoers: local user defaults to the invoking user" $?

# --- default output directory ---------------------------------------------------
mkdir "$T/cwd"
(cd "$T/cwd" && "$GEN" --name x1 --user u --mount /x1 --share //h/s > /dev/null 2>&1)
[ -f "$T/cwd/build/x1/etc/auto.x1" ]; check "default output directory is ./build/<name>" $?

# --- rejected input ---------------------------------------------------------------
reject() { # reject <description> <args...>; must exit 2 and write nothing
    local desc="$1"; shift
    rm -rf "$T/rej"
    "$GEN" "$@" --out "$T/rej" > /dev/null 2>&1; local rc=$?
    [ "$rc" -eq 2 ] && [ ! -e "$T/rej" ]; check "rejects $desc (exit 2, nothing written)" $?
}
OK=(--name ok --user u --mount /ok --share //h/s)
reject "missing --name" --user u --mount /ok --share //h/s
reject "missing --user" --name ok --mount /ok --share //h/s
reject "missing --mount" --name ok --user u --share //h/s
reject "missing --share" --name ok --user u --mount /ok
reject "name with a dot (sudoers.d ignores it)" --name a.b --user u --mount /ok --share //h/s
reject "name with a slash" --name a/b --user u --mount /ok --share //h/s
reject "username with a colon (keyring payload separator)" --name ok --user 'a:b' --mount /ok --share //h/s
reject "relative mount path" --name ok --user u --mount ok --share //h/s
reject "mount path /" --name ok --user u --mount / --share //h/s
reject "system directory as mount path" --name ok --user u --mount /etc --share //h/s
reject "mount path with .." --name ok --user u --mount /mnt/../etc --share //h/s
reject "share without //" --name ok --user u --mount /ok --share h/s
reject "share without path" --name ok --user u --mount /ok --share //h
reject "share with \$ (autofs variable)" --name ok --user u --mount /ok --share '//h/c$'
reject "share with space" --name ok --user u --mount /ok --share '//h/a b'
reject "duplicate keys" --name ok --user u --mount /ok --share //h/s --share //g/s
reject "domain with space" "${OK[@]}" --domain 'a b'
reject "unknown option" "${OK[@]}" --bogus x

finish
