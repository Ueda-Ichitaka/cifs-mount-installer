#!/usr/bin/env bash
# install-root.sh - installs the system part of one generated CIFS share set.
# Exists so the root-owned pieces are installed in one step from a tree that
# bin/cifs-mount-generate wrote and you reviewed. <autofs> is the AUTOFS_DIR
# of the set's config: /etc/autofs (Arch) or /etc (Debian/Ubuntu).
#   /usr/local/sbin/cifs-mount-umount          lock/unmount helper (root:root 0755)
#   /usr/local/sbin/cifs-mount-unlock          single-mode unlock helper (0755)
#   /etc/cifs-mount/<name>.conf                set config (0644, no secrets)
#   /etc/credstore.encrypted/cifs-mount-<name>.cred
#                                              mount credentials, encrypted with
#                                              systemd-creds (TPM2 and/or host
#                                              key, 0600 in a 0700 directory);
#                                              prompted for when missing, kept
#                                              when present
#   <autofs>/auto.<name>                       autofs map (0644)
#   <autofs>/auto.master.d/<name>.autofs       master drop-in (0644)
#   /etc/sudoers.d/cifs-mount-<name>           helper rule (0440, checked with
#                                              visudo before anything is written)
#   /etc/systemd/system/autofs.service.d/cifs-mount-<name>.conf
#                                              multiuser mode: loads the encrypted
#                                              credential into autofs.service
#                                              (0644); removed in single mode
#   <mount path>                               mount point directory
#   <autofs>/auto.master                       "+dir:<autofs>/auto.master.d" added
#                                              when missing and active lines for
#                                              the same mount path commented out;
#                                              backup written next to it when it
#                                              changes
# A plaintext /etc/cifs-mount/<name>.cred is not used; the installer names it
# so you can delete it. It does not reload or restart autofs; see the README
# for the follow-up commands.
# Usage: sudo ./install-root.sh <build-dir>
# Strict mode (set -euo pipefail) applies when executed; tests source the
# functions without it.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/validate.sh
source "$HERE/lib/validate.sh"

OWNER_ARGS=(-o root -g root)
VISUDO_CHECK=(visudo -cf)
SYSTEMD_CREDS=(systemd-creds)
AUTOFS_DROPIN_DIR=/etc/systemd/system/autofs.service.d

err() { echo "install-root.sh: $*" >&2; }

set_name_of() { # set_name_of <build-dir>; prints the set name, fails on an invalid tree
    local dir="$1" name conf f mode autofs_dir
    local -a confs=() files=()
    [ -d "$dir/etc/cifs-mount" ] && confs=("$dir"/etc/cifs-mount/*.conf)
    if [ "${#confs[@]}" -ne 1 ] || [ ! -f "${confs[0]}" ]; then
        err "expected exactly one etc/cifs-mount/<name>.conf in $dir"
        return 1
    fi
    conf="${confs[0]}"
    name="$(basename "$conf" .conf)"
    valid_set_name "$name" || { err "invalid set name '$name'"; return 1; }
    [ "$(conf_value "$conf" NAME)" = "$name" ] || { err "NAME in $conf does not match its file name"; return 1; }
    valid_mount_path "$(conf_value "$conf" MOUNT_PATH)" || { err "invalid MOUNT_PATH in $conf"; return 1; }
    mode="$(conf_value "$conf" MODE)"
    valid_mode "$mode" || { err "invalid MODE '$mode' in $conf"; return 1; }
    autofs_dir="$(conf_value "$conf" AUTOFS_DIR)"
    valid_autofs_dir "$autofs_dir" || { err "invalid AUTOFS_DIR '$autofs_dir' in $conf"; return 1; }
    files=("$autofs_dir/auto.$name" "$autofs_dir/auto.master.d/$name.autofs" "/etc/sudoers.d/cifs-mount-$name")
    [ "$mode" = multiuser ] && files+=("$AUTOFS_DROPIN_DIR/cifs-mount-$name.conf")
    for f in "${files[@]}"; do
        [ -f "$dir$f" ] || { err "missing $dir$f"; return 1; }
    done
    echo "$name"
}

ensure_cred() { # ensure_cred <destination-root> <name> <default-username>; username and password from stdin
    local root="$1" name="$2" user="" pass="" path
    path="$root/etc/credstore.encrypted/cifs-mount-$name.cred"
    [ ! -e "$root/etc/cifs-mount/$name.cred" ] \
        || echo "note: $root/etc/cifs-mount/$name.cred is a plaintext credential file this set does not use; delete it"
    if [ -e "$path" ]; then
        echo "$path exists, keeping it"
        return 0
    fi
    if [ -t 0 ]; then
        read -r -p "mount username [$3]: " user
        read -r -s -p "mount password: " pass; echo
    else
        IFS= read -r user || true
        IFS= read -r pass || true
    fi
    user="${user:-$3}"
    [[ "$user" =~ ^[A-Za-z0-9._@-]+$ ]] || { err "invalid username '$user'"; return 1; }
    [ -n "$pass" ] || { err "empty password, $path not written"; return 1; }
    (umask 077; mkdir -p "$(dirname "$path")") && chmod 0700 "$(dirname "$path")" || return 1
    if ! (umask 077; printf 'username=%s\npassword=%s\n' "$user" "$pass" \
            | "${SYSTEMD_CREDS[@]}" encrypt --name="cifs-mount-$name.cred" - "$path"); then
        rm -f "$path"
        err "systemd-creds encrypt failed, nothing installed"
        return 1
    fi
    chmod 0600 "$path"
    [ "${#OWNER_ARGS[@]}" -eq 0 ] || chown root:root "$path"
}

patch_auto_master() { # patch_auto_master <file> <mount-path> <autofs-dir>
    local f="$1" tmp
    tmp="$(mktemp)"
    awk -v mp="$2" '$1 == mp { print "#" $0; next } { print }' "$f" > "$tmp"
    grep -qxF "+dir:$3/auto.master.d" "$tmp" || echo "+dir:$3/auto.master.d" >> "$tmp"
    cat "$tmp" > "$f"
    rm -f "$tmp"
}

update_auto_master() { # update_auto_master <file> <mount-path> <autofs-dir>; backup only when it changes
    local f="$1" tmp
    [ -e "$f" ] || : > "$f"
    tmp="$(mktemp)"
    cp "$f" "$tmp"
    patch_auto_master "$tmp" "$2" "$3"
    if ! cmp -s "$f" "$tmp"; then
        cp -a "$f" "$f.bak-$(date +%Y%m%d-%H%M%S)"
        cat "$tmp" > "$f"
        echo "patched $f"
    fi
    rm -f "$tmp"
}

install_set() { # install_set <build-dir> <destination-root, "" for />
    local build="$1" root="$2" name conf mount_path mode ad dropin
    name="$(set_name_of "$build")" || return 1
    conf="$build/etc/cifs-mount/$name.conf"
    mount_path="$(conf_value "$conf" MOUNT_PATH)"
    mode="$(conf_value "$conf" MODE)"
    ad="$(conf_value "$conf" AUTOFS_DIR)"
    dropin="$AUTOFS_DROPIN_DIR/cifs-mount-$name.conf"

    "${VISUDO_CHECK[@]}" "$build/etc/sudoers.d/cifs-mount-$name" > /dev/null \
        || { err "sudoers rule failed the visudo check, nothing installed"; return 1; }
    ensure_cred "$root" "$name" "$(conf_value "$conf" USERNAME)" || return 1

    mkdir -p "$root/usr/local/sbin" "$root/etc/cifs-mount" "$root$ad/auto.master.d" "$root/etc/sudoers.d" "$root$mount_path"
    install "${OWNER_ARGS[@]}" -m 0755 "$HERE/sbin/cifs-mount-umount" "$root/usr/local/sbin/cifs-mount-umount"
    install "${OWNER_ARGS[@]}" -m 0755 "$HERE/sbin/cifs-mount-unlock" "$root/usr/local/sbin/cifs-mount-unlock"
    install "${OWNER_ARGS[@]}" -m 0644 "$conf" "$root/etc/cifs-mount/$name.conf"
    install "${OWNER_ARGS[@]}" -m 0644 "$build$ad/auto.$name" "$root$ad/auto.$name"
    install "${OWNER_ARGS[@]}" -m 0644 "$build$ad/auto.master.d/$name.autofs" "$root$ad/auto.master.d/$name.autofs"
    install "${OWNER_ARGS[@]}" -m 0440 "$build/etc/sudoers.d/cifs-mount-$name" "$root/etc/sudoers.d/cifs-mount-$name"
    if [ "$mode" = multiuser ]; then
        mkdir -p "$root$AUTOFS_DROPIN_DIR"
        install "${OWNER_ARGS[@]}" -m 0644 "$build$dropin" "$root$dropin"
    elif [ -e "$root$dropin" ]; then
        rm -f "$root$dropin"
        echo "removed $root$dropin (multiuser drop-in, not used in single mode)"
    fi
    update_auto_master "$root$ad/auto.master" "$mount_path" "$ad"
    echo "installed $mode share set $name (mount path $mount_path, autofs config in $ad)"
}

main() {
    [ "$(id -u)" -eq 0 ] || { err "run with sudo"; exit 1; }
    [ $# -eq 1 ] || { echo "usage: sudo ./install-root.sh <build-dir>" >&2; exit 2; }
    install_set "$1" ""
    local name
    name="$(set_name_of "$1")"
    if [ "$(conf_value "$1/etc/cifs-mount/$name.conf" MODE)" = multiuser ]; then
        echo "next: sudo systemctl daemon-reload && sudo systemctl enable autofs && sudo systemctl restart autofs"
    else
        echo "next: sudo systemctl daemon-reload && sudo systemctl enable --now autofs && sudo systemctl reload autofs"
    fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    main "$@"
fi
