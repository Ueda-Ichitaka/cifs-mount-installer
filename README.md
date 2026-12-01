# cifs-mount-installer

Tooling for on-demand CIFS/SMB share mounts with autofs whose access follows
the desktop session: a share set is usable while you are logged in with the
screen unlocked, and it is locked and unmounted when the screen locks or you
log out.

Everything that is specific to a share set (its name, the SMB username, an
optional domain, the mount path and the share paths) is passed as arguments to
`bin/cifs-mount-generate`. Nothing about a share set is hard-coded.

## Quickstart

Values in `[]` are samples: replace each one, brackets included, with your
own value. Use the same values in every command. Run all commands from the
repository root. `--domain` is optional; leave it out for servers without an
SMB domain. Repeat `--share` for every share of the set.

```bash
sudo apt install autofs cifs-utils keyutils libsecret-tools

./bin/cifs-mount-generate --name [nas] --user [myuser] --domain [example.org] \
    --mount [/mnt/nas] --share [//192.168.0.176/media] --share [pics=//192.168.0.176/photo]
find build/[nas] -type f -exec cat {} +

sudo ./install-root.sh build/[nas]
sudo systemctl reload autofs

secret-tool store --label='cifs-mount [nas]' service cifs-mount name [nas] user [myuser]

./install-user.sh
systemctl --user daemon-reload
systemctl --user enable --now cifs-mount-keyring@[nas].service

ls [/mnt/nas]/[media]
```

The [Installation steps](#installation-steps) section below explains each
command.

## How it works

- autofs mounts each share with `multiuser,sec=ntlmssp`. The mount itself is
  made by root with the root-only credential file
  `/etc/cifs-mount/<name>.cred`.
- In multiuser mode, every local user's first access opens a separate SMB
  session. The kernel takes that user's credentials from a `logon` key in the
  user's kernel keyring, with payload `username:password`. It looks up
  `cifs:a:<server address>` first. Only when the mount has `domain=` does it
  fall back to `cifs:d:<domain>`. Without a key, access is denied.
- `cifs-mount-keyring`, run by the user service
  `cifs-mount-keyring@<name>.service`, reads the password from the desktop
  keyring with `secret-tool` and adds the keys on login and screen unlock:
  - a set with `--domain` gets one key, `cifs:d:<domain>`;
  - a set without `--domain` gets one `cifs:a:<address>` key for each address
    the servers resolve to (IPv4 and IPv6).
- On screen lock (`org.freedesktop.ScreenSaver.ActiveChanged`) and on logout
  (the service's `ExecStopPost`), it invalidates the keys. It then runs
  `sudo -n /usr/local/sbin/cifs-mount-umount <name>`, which ends all open SMB
  sessions of the set. A removed key alone would leave an open session usable
  until it has been idle for 600 s.
- The sudoers rule `/etc/sudoers.d/cifs-mount-<name>` allows exactly the
  command `cifs-mount-umount <name>` for your desktop user, without a
  password. The helper trusts only a root-owned
  `/etc/cifs-mount/<name>.conf` that is not writable by group or others.

## Requirements

- Ubuntu 24.04 (noble) or similar, with systemd user services.
- Packages: `autofs`, `cifs-utils`, `keyutils` (for `keyctl`) and
  `libsecret-tools` (for `secret-tool`; 0.21.4-1build3 is the noble version).
- A Secret Service provider (`org.freedesktop.secrets`), such as
  gnome-keyring, that is unlocked at login. The `pam_gnome_keyring` entries
  in `/etc/pam.d/sddm` do this for SDDM logins.
- A desktop that emits `org.freedesktop.ScreenSaver.ActiveChanged`, such as
  KDE Plasma.

## Installation steps

Run every command from the repository root. Steps 2 to 5 and 7 apply to each
share set. Steps 1 and 6 are needed once per machine or user.

```bash
# 1. dependencies (once per machine)
sudo apt install autofs cifs-utils keyutils libsecret-tools

# 2. generate the share set files (no root), e.g.
./bin/cifs-mount-generate --name lsdf --user os2554 --domain os.lsdf.kit.edu \
    --mount /lsdf --share //os.lsdf.kit.edu/iai-projects
#    or, without a domain and with several shares:
./bin/cifs-mount-generate --name nas --user myuser --mount /mnt/nas \
    --share //192.168.0.176/media --share pics=//192.168.0.176/photo

# 3. review the generated files
find build/lsdf -type f -exec cat {} +

# 4. install the system part (asks for the root mount credentials once)
sudo ./install-root.sh build/lsdf
sudo systemctl reload autofs

# 5. store the share password in the desktop keyring (separate step, prompts)
secret-tool store --label='cifs-mount lsdf' service cifs-mount name lsdf user os2554

# 6. install the user part (once per user)
./install-user.sh
systemctl --user daemon-reload

# 7. start the lock/unlock bridge for the share set
systemctl --user enable --now cifs-mount-keyring@lsdf.service
```

`cifs-mount-generate` prints these steps with the values of the set you just
generated.

In step 5, `secret-tool store` reads the password from its `Password:` prompt
when run in a terminal. When stdin is a pipe, it stores the input as is,
including a trailing newline. To pipe a password, use `printf '%s'`, not
`echo`.

## cifs-mount-generate arguments

| Argument | Required | Meaning |
|---|---|---|
| `--name NAME` | yes | Share set name: a-z, 0-9, `_` and `-` (no dots), up to 32 characters. Names the files and the service instance. |
| `--user USERNAME` | yes | Remote SMB username. |
| `--domain DOMAIN` | no | SMB domain. Adds `domain=` to the mounts and makes the user key `cifs:d:DOMAIN`. Recommended when a server name resolves to several or changing addresses. |
| `--mount PATH` | yes | Absolute mount path. Must not be `/` or a top-level system directory such as `/etc` or `/home`; a subdirectory such as `/mnt/nas` is fine. |
| `--share [KEY=]//SERVER/PATH` | yes, repeatable | Share to mount at `PATH/<last path component>`, or at `PATH/KEY` with `KEY=`. Nested paths such as `//srv/share/sub/dir` are supported. Allowed characters: letters, digits, `.`, `_`, `+`, `-`. |
| `--local-user USER` | no | Local desktop user for the sudoers rule. Default: the user running the generator. |
| `--out DIR` | no | Output directory. Default: `./build/NAME`. |

Generated files, mirrored below the output directory at their install paths:

| File | Content |
|---|---|
| `etc/cifs-mount/NAME.conf` | `NAME`, `USERNAME`, `DOMAIN`, `MOUNT_PATH`, `SERVERS`; no secrets |
| `etc/auto.NAME` | autofs map, one line per share |
| `etc/auto.master.d/NAME.autofs` | master drop-in: `MOUNT_PATH /etc/auto.NAME --timeout=60 browse` |
| `etc/sudoers.d/cifs-mount-NAME` | `LOCAL_USER ALL=(root) NOPASSWD: /usr/local/sbin/cifs-mount-umount NAME` |

`install-root.sh` also creates the mount point directory and the credential
file `/etc/cifs-mount/NAME.cred` (0600) if it does not exist yet. It adds
`+dir:/etc/auto.master.d` to `/etc/auto.master` and comments out any active
`/etc/auto.master` line for the same mount path. It writes a backup of
`/etc/auto.master` whenever it changes the file.

## Daily use and checks

```bash
systemctl --user status cifs-mount-keyring@lsdf.service   # bridge running?
journalctl --user -u cifs-mount-keyring@lsdf.service -n 20
keyctl show @u                                            # cifs:a:/cifs:d: keys present while unlocked
ls /lsdf/iai-projects                                     # triggers the autofs mount
~/.local/bin/cifs-mount-keyring unlock lsdf               # add keys by hand
~/.local/bin/cifs-mount-keyring lock lsdf                 # remove keys and unmount by hand
```

## Changing a password

```bash
# desktop keyring (your session)
secret-tool clear service cifs-mount name lsdf user os2554
secret-tool store --label='cifs-mount lsdf' service cifs-mount name lsdf user os2554
~/.local/bin/cifs-mount-keyring unlock lsdf

# root mount credentials
sudo rm /etc/cifs-mount/lsdf.cred
sudo ./install-root.sh build/lsdf
```

## Removing a share set

```bash
systemctl --user disable --now cifs-mount-keyring@lsdf.service
secret-tool clear service cifs-mount name lsdf user os2554
sudo rm /etc/auto.master.d/lsdf.autofs /etc/auto.lsdf /etc/sudoers.d/cifs-mount-lsdf \
    /etc/cifs-mount/lsdf.conf /etc/cifs-mount/lsdf.cred
sudo systemctl reload autofs
sudo rmdir /lsdf
```

`/usr/local/sbin/cifs-mount-umount`, `~/.local/bin/cifs-mount-keyring` and
`~/.config/systemd/user/cifs-mount-keyring@.service` are shared by all sets.
Remove them only after the last set is gone.

## Replacing a netshare-autofs installation

The predecessor `netshare-autofs` served `/dhuaddan` and `/lsdf` with
hard-coded settings, passwords in KWallet and the `netshare-keyring.service`
user service. To move such a machine to this tooling:

```bash
# stop and remove the old user part
systemctl --user disable --now netshare-keyring.service
rm ~/.local/bin/netshare-keyring ~/.local/bin/netshare-wallet \
   ~/.config/systemd/user/netshare-keyring.service
systemctl --user daemon-reload

# remove the old root helper and rule (the maps and drop-ins below are
# overwritten by sets with the same names)
sudo rm /usr/local/sbin/netshare-umount /etc/sudoers.d/netshare-umount

# recreate both sets (replace the usernames)
./bin/cifs-mount-generate --name dhuaddan --user <nas-user> --mount /dhuaddan \
    --share //192.168.0.176/media --share //192.168.0.176/music \
    --share //192.168.0.176/photo --share //192.168.0.176/video
./bin/cifs-mount-generate --name lsdf --user <lsdf-user> --domain os.lsdf.kit.edu \
    --mount /lsdf --share //os.lsdf.kit.edu/iai-projects
```

Then follow the installation steps 3 to 7 for `dhuaddan` and `lsdf`. Once
the new sets work, remove the old credential files
`/etc/dhuaddan.cred` and `/etc/lsdf.cred`.

## Limitations

- Sets without `--domain` resolve their servers at unlock time. If no address
  can be resolved (e.g. the network is not up yet), no key is added and the
  next unlock tries again; `cifs-mount-keyring unlock <name>` does it by hand.
- Two sets without `--domain` on the same server share the same
  `cifs:a:<address>` keys. Locking one also removes the other's keys until
  its next unlock.
- Lock detection listens to `org.freedesktop.ScreenSaver` only.
- Share names with characters outside letters, digits, `.`, `_`, `+` and `-`
  (e.g. `$` or spaces) are rejected: autofs treats `$` as a variable and
  spaces would need map escaping.

## Repository layout

| Path | Purpose |
|---|---|
| `bin/cifs-mount-generate` | Generates the files of one share set from arguments |
| `bin/cifs-mount-keyring` | User-side unlock/lock/watch bridge (installed to `~/.local/bin`) |
| `sbin/cifs-mount-umount` | Root unmount helper (installed to `/usr/local/sbin`) |
| `systemd/cifs-mount-keyring@.service` | User service template, one instance per set |
| `install-root.sh` | Installs a generated set (root) |
| `install-user.sh` | Installs the user part (once per user) |
| `lib/validate.sh` | Input checks shared by the generator and the root installer |
| `tests/` | Bash tests with stubbed system commands; run `./tests/run-all.sh` |
| `archive/netshare-wallet/` | Python KWallet helper of the predecessor setup, kept for reference |

## Tests

```bash
./tests/run-all.sh
```

The tests replace every system command (`secret-tool`, `keyctl`, `getent`,
`sudo`, `busctl`, `dbus-monitor`, `umount`, `visudo`) with stubs and install
into temporary directories. They do not need root and do not touch the real
keyring, mounts or `/etc`.
