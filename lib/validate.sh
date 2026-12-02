# shellcheck shell=bash
# validate.sh - input checks shared by bin/cifs-mount-generate and
# install-root.sh (sourced, not executed).
# Exists so the generator and the root installer accept exactly the same set
# names, mount paths, modes and autofs directories: the installer re-checks
# the generated tree because it may have been edited between generation and
# "sudo ./install-root.sh".

CIFS_MOUNT_SYSTEM_DIRS=" /bin /boot /dev /etc /home /lib /lib32 /lib64 /libx32 /media /mnt /opt /proc /root /run /sbin /snap /srv /sys /tmp /usr /var "

valid_set_name() { # valid_set_name <name>; a-z, 0-9, _ and -, no dots (sudo ignores dotted sudoers.d files)
    [[ "$1" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]
}

valid_mount_path() { # valid_mount_path <path>; absolute, no . or .. components, not / or a system directory
    local p="$1"
    [[ "$p" =~ ^(/[A-Za-z0-9._-]+)+$ ]] || return 1
    [[ "$p/" != *"/./"* && "$p/" != *"/../"* ]] || return 1
    [[ "$CIFS_MOUNT_SYSTEM_DIRS" != *" $p "* ]]
}

conf_value() { # conf_value <conf-file> <key>; value of the last KEY= line
    sed -n "s/^$2=//p" "$1" | tail -n 1
}

valid_mode() { # valid_mode <mode>; single (one local user owns the mounts) or multiuser (per-user kernel keys)
    [ "$1" = single ] || [ "$1" = multiuser ]
}

valid_autofs_dir() { # valid_autofs_dir <dir>; /etc/autofs (Arch) or /etc (Debian/Ubuntu)
    [ "$1" = /etc/autofs ] || [ "$1" = /etc ]
}
