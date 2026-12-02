#!/usr/bin/env bash
# test_platform.sh - tests for lib/platform.sh.
# Exists to verify that the distro family is read from os-release (ID and
# ID_LIKE), that the autofs configuration directory is taken from the
# auto.master file that exists (/etc/autofs on Arch, /etc on Debian/Ubuntu)
# with the distro as tie-breaker, and that the package install hint matches
# the distro and the share set mode. Uses fake system roots in a temp dir.
set -u
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=lib/platform.sh
source "$REPO/lib/platform.sh"

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

sysroot() { # sysroot <dir> <os-release content> [auto.master paths...]; creates a fake root
    local d="$T/$1" f; shift
    mkdir -p "$d/etc"
    [ -z "$1" ] || printf '%s\n' "$1" > "$d/etc/os-release"
    shift
    for f in "$@"; do mkdir -p "$(dirname "$d$f")"; : > "$d$f"; done
    echo "$d"
}

# --- detect_distro ----------------------------------------------------------------
R="$(sysroot arch 'NAME="Arch Linux"
ID=arch')"
[ "$(detect_distro "$R")" = arch ]; check "distro: ID=arch" $?
R="$(sysroot eos 'NAME="EndeavourOS"
ID="endeavouros"
ID_LIKE="arch"')"
[ "$(detect_distro "$R")" = arch ]; check "distro: quoted ID_LIKE=arch (EndeavourOS)" $?
R="$(sysroot ubuntu 'ID=ubuntu
ID_LIKE=debian')"
[ "$(detect_distro "$R")" = debian ]; check "distro: Ubuntu is debian" $?
R="$(sysroot mint 'ID=linuxmint
ID_LIKE="ubuntu debian"')"
[ "$(detect_distro "$R")" = debian ]; check "distro: ID_LIKE list containing debian" $?
R="$(sysroot fedora 'ID=fedora')"
[ "$(detect_distro "$R")" = unknown ]; check "distro: other distro is unknown" $?
R="$(sysroot none '')"
[ "$(detect_distro "$R")" = unknown ]; check "distro: missing os-release is unknown" $?
R="$(sysroot archlike 'ID=archcraft-ish')"
[ "$(detect_distro "$R")" = unknown ]; check "distro: matches whole words only" $?

# --- detect_autofs_dir ----------------------------------------------------------------
R="$(sysroot a1 'ID=arch' /etc/autofs/auto.master)"
[ "$(detect_autofs_dir "$R")" = /etc/autofs ]; check "autofs dir: /etc/autofs/auto.master exists" $?
R="$(sysroot a2 'ID=ubuntu' /etc/auto.master)"
[ "$(detect_autofs_dir "$R")" = /etc ]; check "autofs dir: /etc/auto.master exists" $?
R="$(sysroot a3 'ID=fedora' /etc/autofs/auto.master)"
[ "$(detect_autofs_dir "$R")" = /etc/autofs ]; check "autofs dir: existing file wins over unknown distro" $?
R="$(sysroot a4 'ID=arch')"
[ "$(detect_autofs_dir "$R")" = /etc/autofs ]; check "autofs dir: no file yet, Arch default" $?
R="$(sysroot a5 'ID=ubuntu')"
[ "$(detect_autofs_dir "$R")" = /etc ]; check "autofs dir: no file yet, Debian default" $?
R="$(sysroot a6 'ID=arch' /etc/autofs/auto.master /etc/auto.master)"
[ "$(detect_autofs_dir "$R")" = /etc/autofs ]; check "autofs dir: both files, distro decides (Arch)" $?
R="$(sysroot a7 'ID=debian' /etc/autofs/auto.master /etc/auto.master)"
[ "$(detect_autofs_dir "$R")" = /etc ]; check "autofs dir: both files, distro decides (Debian)" $?
R="$(sysroot a8 'ID=fedora')"
! detect_autofs_dir "$R" > /dev/null 2>&1; check "autofs dir: no file and unknown distro fails" $?
R="$(sysroot a9 'ID=fedora' /etc/autofs/auto.master /etc/auto.master)"
! detect_autofs_dir "$R" > /dev/null 2>&1; check "autofs dir: both files and unknown distro fails" $?

# --- package_install_hint ---------------------------------------------------------------
[ "$(package_install_hint arch single)" = "sudo pacman -S --needed autofs cifs-utils" ]
check "packages: Arch, single" $?
[ "$(package_install_hint arch multiuser)" = "sudo pacman -S --needed autofs cifs-utils keyutils libsecret" ]
check "packages: Arch, multiuser (secret-tool is in libsecret)" $?
[ "$(package_install_hint debian single)" = "sudo apt install autofs cifs-utils" ]
check "packages: Debian, single" $?
[ "$(package_install_hint debian multiuser)" = "sudo apt install autofs cifs-utils keyutils libsecret-tools" ]
check "packages: Debian, multiuser" $?
[ "$(package_install_hint unknown multiuser)" = "install the packages that provide: automount, mount.cifs, keyctl, secret-tool" ]
check "packages: unknown distro names the needed commands" $?

finish
