#!/usr/bin/env bash
# test_install_user.sh - tests for install-user.sh and the user service
# template systemd/cifs-mount-keyring@.service.
# Exists to verify that the per-user pieces land in ~/.local/bin and
# ~/.config/systemd/user (using a temporary HOME), that reinstalling is
# harmless, and that the template runs "watch <set>" in the graphical session
# and "lock <set>" when it stops (logout).
set -u
# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SUT="$REPO/install-user.sh"
UNIT_SRC="$REPO/systemd/cifs-mount-keyring@.service"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

# --- unit template ------------------------------------------------------------------
has_line "$UNIT_SRC" "ExecStart=%h/.local/bin/cifs-mount-keyring watch %i"; check "unit: watch for the instance's set" $?
has_line "$UNIT_SRC" "ExecStopPost=%h/.local/bin/cifs-mount-keyring lock %i"; check "unit: lock the set when the service stops (logout)" $?
has_line "$UNIT_SRC" "PartOf=graphical-session.target"; check "unit: stops with the graphical session" $?
has_line "$UNIT_SRC" "WantedBy=graphical-session.target"; check "unit: starts with the graphical session" $?
head -1 "$UNIT_SRC" | grep -q '^# '; check "unit: header comment" $?

# --- install-user.sh ------------------------------------------------------------------
H="$T/home"; mkdir -p "$H"
HOME="$H" "$SUT" > /dev/null 2>&1; rc=$?
check "install-user.sh exits 0" $rc
B="$H/.local/bin/cifs-mount-keyring"; U="$H/.config/systemd/user/cifs-mount-keyring@.service"
[ "$(stat -c %a "$B" 2>/dev/null)" = 755 ] && cmp -s "$REPO/bin/cifs-mount-keyring" "$B"; check "keyring script installed 0755" $?
[ "$(stat -c %a "$U" 2>/dev/null)" = 644 ] && cmp -s "$UNIT_SRC" "$U"; check "unit template installed 0644" $?
HOME="$H" "$SUT" > /dev/null 2>&1; rc=$?
check "reinstall exits 0" $rc
[ "$(find "$H" -type f | wc -l)" -eq 2 ]; check "installs exactly two files" $?

# --- hint when secret-tool is missing -------------------------------------------------
P="$T/path"; mkdir -p "$P"
for c in bash dirname id install; do ln -s "$(command -v "$c")" "$P/$c"; done
HOME="$H" PATH="$P" "$SUT" > /dev/null 2> "$T/err"; rc=$?
check "without secret-tool: still installs (single-mode sets do not need it)" $rc
grep -q 'libsecret-tools (Debian/Ubuntu)' "$T/err" && grep -q 'libsecret (Arch)' "$T/err" && grep -q 'multiuser' "$T/err"
check "without secret-tool: names the package per distro and that multiuser sets need it" $?

finish
