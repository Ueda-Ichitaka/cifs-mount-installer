#!/usr/bin/env bash
# install-user.sh - installs the per-user part of the CIFS share sets:
# ~/.local/bin/cifs-mount-keyring and the user service template
# ~/.config/systemd/user/cifs-mount-keyring@.service.
# Exists so the desktop user gets the lock/unlock bridge once for all share
# sets; each set is then enabled as its own instance
# (systemctl --user enable --now cifs-mount-keyring@<name>.service, see the
# README). Run as your normal desktop user, not with sudo.
# Usage: ./install-user.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "$(id -u)" -eq 0 ]; then
    echo "install-user.sh: run as your desktop user, not as root" >&2
    exit 1
fi
command -v secret-tool > /dev/null \
    || echo "install-user.sh: secret-tool not found; multiuser share sets need it: install libsecret-tools (Debian/Ubuntu) or libsecret (Arch)" >&2
install -D -m 0755 "$here/bin/cifs-mount-keyring" "$HOME/.local/bin/cifs-mount-keyring"
install -D -m 0644 "$here/systemd/cifs-mount-keyring@.service" "$HOME/.config/systemd/user/cifs-mount-keyring@.service"
echo "installed ~/.local/bin/cifs-mount-keyring and ~/.config/systemd/user/cifs-mount-keyring@.service"
