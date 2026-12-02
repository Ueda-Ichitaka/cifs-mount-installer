# shellcheck shell=bash
# platform.sh - distro and autofs layout detection for bin/cifs-mount-generate
# (sourced, not executed).
# Exists because Arch and Debian/Ubuntu keep the autofs configuration in
# different places (/etc/autofs/auto.master vs /etc/auto.master) and ship
# secret-tool in differently named packages. Every function takes a system
# root ("" for /) so the tests can use fake roots.

detect_distro() { # detect_distro <sysroot>; prints arch, debian or unknown
    local f="$1/etc/os-release" ids
    [ -r "$f" ] || { echo unknown; return 0; }
    ids=" $(sed -n 's/^\(ID\|ID_LIKE\)=//p' "$f" | tr -d '"'"'" | tr '\n' ' ') "
    case "$ids" in
        *" arch "*) echo arch ;;
        *" debian "* | *" ubuntu "*) echo debian ;;
        *) echo unknown ;;
    esac
}

detect_autofs_dir() { # detect_autofs_dir <sysroot>; prints /etc/autofs or /etc, fails when undecidable
    local root="$1" arch=0 deb=0
    [ -f "$root/etc/autofs/auto.master" ] && arch=1
    [ -f "$root/etc/auto.master" ] && deb=1
    if [ "$arch" -ne "$deb" ]; then
        [ "$arch" -eq 1 ] && echo /etc/autofs || echo /etc
        return 0
    fi
    case "$(detect_distro "$root")" in
        arch) echo /etc/autofs ;;
        debian) echo /etc ;;
        *) return 1 ;;
    esac
}

package_install_hint() { # package_install_hint <distro> <mode>; prints the package install command
    local distro="$1" multi=0
    [ "$2" = multiuser ] && multi=1
    case "$distro" in
        arch) echo "sudo pacman -S --needed autofs cifs-utils$( ((multi)) && echo " keyutils libsecret")" ;;
        debian) echo "sudo apt install autofs cifs-utils$( ((multi)) && echo " keyutils libsecret-tools")" ;;
        *) echo "install the packages that provide: automount, mount.cifs$( ((multi)) && echo ", keyctl, secret-tool")" ;;
    esac
}
