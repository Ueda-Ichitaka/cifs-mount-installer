#!/usr/bin/env bash
# install-root.sh - installs the system part of one generated CIFS share set.
# Exists so the root-owned pieces are installed in one step from a tree that
# bin/cifs-mount-generate wrote and you reviewed:
#   /usr/local/sbin/cifs-mount-umount          unmount helper (root:root 0755)
#   /etc/cifs-mount/<name>.conf                set config (0644, no secrets)
#   /etc/cifs-mount/<name>.cred                root-only mount credentials
#                                              (0600); prompted for when missing,
#                                              kept when present
#   /etc/auto.<name>                           autofs map (0644)
#   /etc/auto.master.d/<name>.autofs           master drop-in (0644)
#   /etc/sudoers.d/cifs-mount-<name>           umount rule (0440, checked with
#                                              visudo before anything is written)
#   <mount path>                               mount point directory
#   /etc/auto.master                           "+dir:/etc/auto.master.d" added and
#                                              active lines for the same mount path
#                                              commented out; backup written next
#                                              to it when it changes
# It does not reload autofs; see the README for the follow-up commands.
# Usage: sudo ./install-root.sh <build-dir>
# Strict mode (set -euo pipefail) applies when executed; tests source the
# functions without it.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/validate.sh
source "$HERE/lib/validate.sh"

OWNER_ARGS=(-o root -g root)
VISUDO_CHECK=(visudo -cf)

err() { echo "install-root.sh: $*" >&2; }

set_name_of() { # set_name_of <build-dir>; prints the set name, fails on an invalid tree
    local dir="$1" name conf f
    local -a confs=()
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
    for f in "etc/auto.$name" "etc/auto.master.d/$name.autofs" "etc/sudoers.d/cifs-mount-$name"; do
        [ -f "$dir/$f" ] || { err "missing $dir/$f"; return 1; }
    done
    echo "$name"
}

ensure_cred_file() { # ensure_cred_file <path> <default-username>; username and password from stdin
    local path="$1" user="" pass=""
    if [ -e "$path" ]; then
        echo "$path exists, keeping it"
        return 0
    fi
    if [ -t 0 ]; then
        read -r -p "mount username [$2]: " user
        read -r -s -p "mount password: " pass; echo
    else
        IFS= read -r user || true
        IFS= read -r pass || true
    fi
    user="${user:-$2}"
    [[ "$user" =~ ^[A-Za-z0-9._@-]+$ ]] || { err "invalid username '$user'"; return 1; }
    [ -n "$pass" ] || { err "empty password, $path not written"; return 1; }
    mkdir -p "$(dirname "$path")"
    (umask 077; printf 'username=%s\npassword=%s\n' "$user" "$pass" > "$path")
    chmod 0600 "$path"
    [ "${#OWNER_ARGS[@]}" -eq 0 ] || chown root:root "$path"
}

patch_auto_master() { # patch_auto_master <file> <mount-path>
    local f="$1" tmp
    tmp="$(mktemp)"
    awk -v mp="$2" '$1 == mp { print "#" $0; next } { print }' "$f" > "$tmp"
    grep -qxF '+dir:/etc/auto.master.d' "$tmp" || echo '+dir:/etc/auto.master.d' >> "$tmp"
    cat "$tmp" > "$f"
    rm -f "$tmp"
}

update_auto_master() { # update_auto_master <file> <mount-path>; backup only when it changes
    local f="$1" tmp
    [ -e "$f" ] || : > "$f"
    tmp="$(mktemp)"
    cp "$f" "$tmp"
    patch_auto_master "$tmp" "$2"
    if ! cmp -s "$f" "$tmp"; then
        cp -a "$f" "$f.bak-$(date +%Y%m%d-%H%M%S)"
        cat "$tmp" > "$f"
        echo "patched $f"
    fi
    rm -f "$tmp"
}

install_set() { # install_set <build-dir> <destination-root, "" for />
    local build="$1" root="$2" name conf mount_path
    name="$(set_name_of "$build")" || return 1
    conf="$build/etc/cifs-mount/$name.conf"
    mount_path="$(conf_value "$conf" MOUNT_PATH)"

    "${VISUDO_CHECK[@]}" "$build/etc/sudoers.d/cifs-mount-$name" > /dev/null \
        || { err "sudoers rule failed the visudo check, nothing installed"; return 1; }
    ensure_cred_file "$root/etc/cifs-mount/$name.cred" "$(conf_value "$conf" USERNAME)" || return 1

    mkdir -p "$root/usr/local/sbin" "$root/etc/auto.master.d" "$root/etc/sudoers.d" "$root$mount_path"
    install "${OWNER_ARGS[@]}" -m 0755 "$HERE/sbin/cifs-mount-umount" "$root/usr/local/sbin/cifs-mount-umount"
    install "${OWNER_ARGS[@]}" -m 0644 "$conf" "$root/etc/cifs-mount/$name.conf"
    install "${OWNER_ARGS[@]}" -m 0644 "$build/etc/auto.$name" "$root/etc/auto.$name"
    install "${OWNER_ARGS[@]}" -m 0644 "$build/etc/auto.master.d/$name.autofs" "$root/etc/auto.master.d/$name.autofs"
    install "${OWNER_ARGS[@]}" -m 0440 "$build/etc/sudoers.d/cifs-mount-$name" "$root/etc/sudoers.d/cifs-mount-$name"
    update_auto_master "$root/etc/auto.master" "$mount_path"
    echo "installed share set $name (mount path $mount_path)"
}

main() {
    [ "$(id -u)" -eq 0 ] || { err "run with sudo"; exit 1; }
    [ $# -eq 1 ] || { echo "usage: sudo ./install-root.sh <build-dir>" >&2; exit 2; }
    install_set "$1" ""
    echo "next: sudo systemctl reload autofs"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    main "$@"
fi
