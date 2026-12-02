#!/usr/bin/env bash
# test_generate.sh - tests for bin/cifs-mount-generate.
# Exists to verify that the generator turns the share set arguments (mode,
# name, username, optional domain, mount path, share paths) into the exact
# files install-root.sh installs, mirrored below the output directory, at the
# autofs paths of the detected distro (fake system roots via
# CIFS_MOUNT_SYSROOT), and that it rejects unsafe or ambiguous input without
# writing anything.
set -u
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

GEN="$REPO/bin/cifs-mount-generate"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
ME="$(id -un)" MY_UID="$(id -u)" MY_GID="$(id -g)"

mkdir -p "$T/ubuntu/etc" "$T/arch/etc/autofs" "$T/fedora/etc"
printf 'ID=ubuntu\nID_LIKE=debian\n' > "$T/ubuntu/etc/os-release"; : > "$T/ubuntu/etc/auto.master"
printf 'ID="endeavouros"\nID_LIKE="arch"\n' > "$T/arch/etc/os-release"; : > "$T/arch/etc/autofs/auto.master"
printf 'ID=fedora\n' > "$T/fedora/etc/os-release"

files_are() { # files_are <dir> <expected relative paths...>
    local d="$1"; shift
    (cd "$d" && find . -type f | sort) | cmp -s - <(printf '%s\n' "$@" | sort)
}

# --- multiuser set with domain, Ubuntu layout ---------------------------------------
export CIFS_MOUNT_SYSROOT="$T/ubuntu"
O="$T/lsdf"
"$GEN" --mode multiuser --name lsdf --user os2554 --domain os.lsdf.kit.edu --mount /lsdf \
    --share //os.lsdf.kit.edu/iai-projects --local-user deskuser --out "$O" > "$T/stdout" 2>&1
check "multiuser domain set: exits 0" $?

files_are "$O" ./etc/auto.lsdf ./etc/auto.master.d/lsdf.autofs ./etc/cifs-mount/lsdf.conf \
    ./etc/sudoers.d/cifs-mount-lsdf ./etc/systemd/system/autofs.service.d/cifs-mount-lsdf.conf
check "multiuser (Ubuntu): writes the five files at the /etc autofs paths" $?

C="$O/etc/cifs-mount/lsdf.conf"
has_line "$C" "NAME=lsdf"; check "conf: NAME" $?
has_line "$C" "MODE=multiuser"; check "conf: MODE" $?
has_line "$C" "USERNAME=os2554"; check "conf: USERNAME" $?
has_line "$C" "DOMAIN=os.lsdf.kit.edu"; check "conf: DOMAIN" $?
has_line "$C" "MOUNT_PATH=/lsdf"; check "conf: MOUNT_PATH" $?
has_line "$C" "SERVERS=os.lsdf.kit.edu"; check "conf: SERVERS" $?
has_line "$C" "AUTOFS_DIR=/etc"; check "conf: AUTOFS_DIR" $?

has_line "$O/etc/auto.lsdf" "iai-projects -fstype=cifs,multiuser,vers=3,sec=ntlmssp,domain=os.lsdf.kit.edu,credentials=/run/credentials/autofs.service/cifs-mount-lsdf.cred,iocharset=utf8,nobrl ://os.lsdf.kit.edu/iai-projects"
check "map (multiuser): vers=3, domain=, credential decrypted by autofs.service" $?
! grep -v '^#' "$O/etc/auto.lsdf" | grep -q 'uid='; check "map (multiuser): no uid= option (would bypass the keyring)" $?

D="$O/etc/systemd/system/autofs.service.d/cifs-mount-lsdf.conf"
has_line "$D" "[Service]" && has_line "$D" "LoadCredentialEncrypted=cifs-mount-lsdf.cred:/etc/credstore.encrypted/cifs-mount-lsdf.cred"
check "autofs drop-in loads the encrypted credential" $?

has_line "$O/etc/auto.master.d/lsdf.autofs" "/lsdf /etc/auto.lsdf --timeout=60 browse"
check "master drop-in mounts the map at the mount path" $?

has_line "$O/etc/sudoers.d/cifs-mount-lsdf" "deskuser ALL=(root) NOPASSWD: /usr/local/sbin/cifs-mount-umount lsdf"
check "sudoers (multiuser): local user may run the umount helper for this set only" $?

for f in "$O/etc/auto.lsdf" "$O/etc/auto.master.d/lsdf.autofs" "$C" "$O/etc/sudoers.d/cifs-mount-lsdf" "$D"; do
    head -1 "$f" | grep -q '^# '; check "header comment in ${f#"$O"/}" $?
done

grep -qF "secret-tool store --label='cifs-mount lsdf' service cifs-mount name lsdf user os2554" "$T/stdout"
check "multiuser: prints the secret-tool store step for this set" $?
grep -qF "sudo apt install autofs cifs-utils keyutils libsecret-tools" "$T/stdout"
check "multiuser (Ubuntu): prints the apt packages" $?
grep -qF "sudo ./install-root.sh $O" "$T/stdout"; check "prints the root install step" $?
grep -qF "sudo systemctl daemon-reload && sudo systemctl enable autofs && sudo systemctl restart autofs" "$T/stdout"
check "multiuser: prints the autofs restart that loads the credential" $?
grep -qF "systemctl --user enable --now cifs-mount-keyring@lsdf.service" "$T/stdout"
check "prints the user service step" $?

cp -a "$O" "$T/lsdf-first"
"$GEN" --mode multiuser --name lsdf --user os2554 --domain os.lsdf.kit.edu --mount /lsdf \
    --share //os.lsdf.kit.edu/iai-projects --local-user deskuser --out "$O" > /dev/null 2>&1
diff -r "$T/lsdf-first" "$O" > /dev/null; check "regenerating gives identical files" $?

# --- multiuser set without domain, several shares, key override ------------------------
O="$T/nasm"
"$GEN" --mode multiuser --name nasm --user ueda --mount /mnt/nas \
    --share //192.168.0.176/media --share pics=//192.168.0.176/photo \
    --share //backup.example.org/vol1/deep/archive --out "$O" > /dev/null 2>&1
check "multiuser, no domain, three shares: exits 0" $?
M="$O/etc/auto.nasm"
MU="multiuser,vers=3,sec=ntlmssp,credentials=/run/credentials/autofs.service/cifs-mount-nasm.cred,iocharset=utf8,nobrl"
has_line "$M" "media -fstype=cifs,$MU ://192.168.0.176/media"; check "map: basename key without domain=" $?
has_line "$M" "pics -fstype=cifs,$MU ://192.168.0.176/photo"; check "map: KEY= override sets the key" $?
has_line "$M" "archive -fstype=cifs,$MU ://backup.example.org/vol1/deep/archive"
check "map: nested share path keeps prefix path, key is last component" $?
has_line "$O/etc/cifs-mount/nasm.conf" "DOMAIN="; check "conf: empty DOMAIN" $?
has_line "$O/etc/cifs-mount/nasm.conf" "SERVERS=192.168.0.176 backup.example.org"
check "conf: SERVERS lists each server once, in order" $?
has_line "$O/etc/sudoers.d/cifs-mount-nasm" "$ME ALL=(root) NOPASSWD: /usr/local/sbin/cifs-mount-umount nasm"
check "sudoers: local user defaults to the invoking user" $?

# --- single-user set (default mode), Arch layout ----------------------------------------
export CIFS_MOUNT_SYSROOT="$T/arch"
O="$T/nas"
"$GEN" --name nas --user nasuser --mount /dhuaddan --share //192.168.0.176/media \
    --share //192.168.0.176/music --echo-interval 15 --out "$O" > "$T/stdout" 2>&1
check "single set: exits 0" $?
files_are "$O" ./etc/autofs/auto.nas ./etc/autofs/auto.master.d/nas.autofs ./etc/cifs-mount/nas.conf \
    ./etc/sudoers.d/cifs-mount-nas
check "single (Arch): writes the four files at the /etc/autofs paths, no autofs drop-in" $?
has_line "$O/etc/cifs-mount/nas.conf" "MODE=single"; check "conf: MODE defaults to single" $?
has_line "$O/etc/cifs-mount/nas.conf" "AUTOFS_DIR=/etc/autofs"; check "conf: AUTOFS_DIR on Arch" $?
SO="vers=3,sec=ntlmssp,credentials=/run/cifs-mount/nas.cred,uid=$MY_UID,gid=$MY_GID,dir_mode=0700,file_mode=0600,iocharset=utf8,nobrl,echo_interval=15"
has_line "$O/etc/autofs/auto.nas" "media -fstype=cifs,$SO ://192.168.0.176/media" \
    && has_line "$O/etc/autofs/auto.nas" "music -fstype=cifs,$SO ://192.168.0.176/music"
check "map (single): owned by the local user, credential in /run/cifs-mount, echo_interval" $?
! grep -v '^#' "$O/etc/autofs/auto.nas" | grep -q 'multiuser'; check "map (single): not multiuser" $?
has_line "$O/etc/autofs/auto.master.d/nas.autofs" "/dhuaddan /etc/autofs/auto.nas --timeout=60 browse"
check "master drop-in (Arch) points to /etc/autofs/auto.nas" $?
has_line "$O/etc/sudoers.d/cifs-mount-nas" "$ME ALL=(root) NOPASSWD: /usr/local/sbin/cifs-mount-umount nas, /usr/local/sbin/cifs-mount-unlock nas"
check "sudoers (single): umount and unlock helper for this set only" $?
! grep -q secret-tool "$T/stdout"; check "single: no secret-tool step" $?
grep -qF "sudo pacman -S --needed autofs cifs-utils" "$T/stdout" && ! grep -q libsecret "$T/stdout"
check "single (Arch): prints the pacman packages without libsecret" $?
grep -qF "sudo systemctl enable --now autofs && sudo systemctl reload autofs" "$T/stdout"
check "single: prints the autofs enable and reload" $?
grep -qF "systemctl --user enable --now cifs-mount-keyring@nas.service" "$T/stdout"
check "single: prints the user service step" $?

O="$T/nasd"
"$GEN" --name nasd --user u --domain ex.org --mount /nasd --share //h/s --out "$O" > /dev/null 2>&1
has_line "$O/etc/autofs/auto.nasd" "s -fstype=cifs,vers=3,sec=ntlmssp,domain=ex.org,credentials=/run/cifs-mount/nasd.cred,uid=$MY_UID,gid=$MY_GID,dir_mode=0700,file_mode=0600,iocharset=utf8,nobrl ://h/s"
check "map (single): domain= without echo_interval" $?

# --- default output directory ---------------------------------------------------
mkdir "$T/cwd"
(cd "$T/cwd" && "$GEN" --name x1 --user u --mount /x1 --share //h/s > /dev/null 2>&1)
[ -f "$T/cwd/build/x1/etc/autofs/auto.x1" ]; check "default output directory is ./build/<name>" $?

# --- undetectable autofs layout -----------------------------------------------------
CIFS_MOUNT_SYSROOT="$T/fedora" "$GEN" --name ok --user u --mount /ok --share //h/s --out "$T/fed" > "$T/stdout" 2>&1; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$T/fed" ]; check "unknown distro without auto.master: exit 1, nothing written" $?
grep -q 'auto.master' "$T/stdout"; check "unknown layout: error names auto.master" $?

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
reject "unknown mode" "${OK[@]}" --mode shared
reject "echo interval 0" "${OK[@]}" --echo-interval 0
reject "echo interval above 600" "${OK[@]}" --echo-interval 601
reject "non-numeric echo interval" "${OK[@]}" --echo-interval 1x
reject "single mode with an unknown local user" "${OK[@]}" --local-user no-such-user-xyz

finish
