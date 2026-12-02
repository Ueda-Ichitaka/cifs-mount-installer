# cifs-mount-installer

Tooling for on-demand CIFS/SMB share mounts with autofs whose access follows
the desktop session: a share set is usable while you are logged in with the
screen unlocked, and it is locked and unmounted when the screen locks or you
log out. It runs on Arch (and derivatives such as EndeavourOS) and on
Debian/Ubuntu.

Everything that is specific to a share set (its mode, name, the SMB
username, an optional domain, the mount path and the share paths) is passed
as arguments to `bin/cifs-mount-generate`. Nothing about a share set is
hard-coded. The mount password is never stored as plaintext on disk: it is
a systemd credential encrypted with the TPM2 chip and/or the host key.

## Quickstart

Values in `[]` are samples: replace each one, brackets included, with your
own value. Use the same values in every command. Run all commands from the
repository root. `--domain` and `--echo-interval` are optional. Repeat
`--share` for every share of the set.

```bash
# Arch
sudo pacman -S --needed autofs cifs-utils
# Debian/Ubuntu
sudo apt install autofs cifs-utils

./bin/cifs-mount-generate --name [nas] --user [myuser] --mount [/mnt/nas] \
    --share [//192.168.0.176/media] --share [pics=//192.168.0.176/photo] --echo-interval 15
find build/[nas] -type f -exec cat {} +

sudo ./install-root.sh build/[nas]
sudo systemctl daemon-reload && sudo systemctl enable --now autofs && sudo systemctl reload autofs

./install-user.sh
systemctl --user daemon-reload
systemctl --user enable --now cifs-mount-keyring@[nas].service

ls [/mnt/nas]/[media]
```

This is single mode, the default. For multiuser mode see
[Installation steps](#installation-steps), which explains each command.

## Modes

| | `--mode single` (default) | `--mode multiuser` |
|---|---|---|
| Who can access | One local user (`uid=`, `gid=`, `dir_mode=0700`, `file_mode=0600`) | Every local user with an own SMB login |
| Password source | Encrypted mount credential | Desktop keyring (Secret Service) per user |
| Unlock (login, screen unlock) | `cifs-mount-unlock` decrypts the credential to `/run/cifs-mount/<name>.cred` | Kernel logon keys are added to the user keyring |
| Lock (screen lock, logout) | `cifs-mount-umount` deletes that file and unmounts | Keys are invalidated, then `cifs-mount-umount` unmounts |
| Extra packages | none | `keyutils`, `libsecret` (Arch) / `libsecret-tools` (Debian/Ubuntu) |

Both modes mount with `vers=3` (SMB 3.0 or newer) and `sec=ntlmssp`.

## How it works

- `cifs-mount-generate` detects the autofs layout of the machine: the
  configuration is in `/etc/autofs` when `/etc/autofs/auto.master` exists
  (Arch) and in `/etc` when `/etc/auto.master` exists (Debian/Ubuntu). When
  neither or both exist, `ID` and `ID_LIKE` in `/etc/os-release` decide. The
  result is stored as `AUTOFS_DIR` in the set's config. The distro also picks
  the package names in the printed next steps.
- `install-root.sh` asks for the SMB username and password once and encrypts
  them with `systemd-creds encrypt --name=cifs-mount-<name>.cred` into
  `/etc/credstore.encrypted/cifs-mount-<name>.cred`. The embedded name makes
  the credential unusable under another name. `systemd-creds` uses the TPM2
  chip if there is one, and the host key `/var/lib/systemd/credential.secret`.
- The user service `cifs-mount-keyring@<name>.service` runs in the graphical
  session. It unlocks the set at start and on screen unlock, and locks it on
  screen lock (`org.freedesktop.ScreenSaver.ActiveChanged`) and at logout
  (the service's `ExecStopPost`).
- The sudoers rule `/etc/sudoers.d/cifs-mount-<name>` allows exactly the
  commands `cifs-mount-umount <name>` and, in single mode,
  `cifs-mount-unlock <name>` for your desktop user, without a password. Both
  helpers trust only a root-owned `/etc/cifs-mount/<name>.conf` that is not
  writable by group or others.

### Single mode

- The autofs map passes `credentials=/run/cifs-mount/<name>.cred` to
  `mount.cifs`. That file exists only while the set is unlocked: the root
  helper `cifs-mount-unlock` decrypts it there (tmpfs, 0600 in a 0700
  directory), and `cifs-mount-umount` deletes it before it unmounts. While it
  is missing, autofs cannot mount the shares.
- autofs runs all the time, so other sets are not affected by one set's
  lock.

### Multiuser mode

- autofs mounts each share with `multiuser`. An `autofs.service` drop-in
  (`LoadCredentialEncrypted=`) decrypts the mount credential into RAM at
  `/run/credentials/autofs.service/cifs-mount-<name>.cred` while autofs runs.
- In multiuser mode, every local user's first access opens a separate SMB
  session. The kernel takes that user's credentials from a `logon` key in the
  user's kernel keyring, with payload `username:password`. It looks up
  `cifs:a:<server address>` first. Only when the mount has `domain=` does it
  fall back to `cifs:d:<domain>`. Without a key, access is denied.
- `cifs-mount-keyring` reads the password from the desktop keyring with
  `secret-tool` and adds the keys:
  - a set with `--domain` gets one key, `cifs:d:<domain>`;
  - a set without `--domain` gets one `cifs:a:<address>` key for each address
    the servers resolve to (IPv4 and IPv6).
- On lock it invalidates the keys and runs `cifs-mount-umount`, which ends
  all open SMB sessions of the set. A removed key alone would leave an open
  session usable until it has been idle for 600 s.

## Requirements

- Arch or a derivative, or Debian/Ubuntu (24.04 tested), with systemd 250 or
  newer (`systemd-creds`, `LoadCredentialEncrypted=`) and systemd user
  services.
- Packages: `autofs`, `cifs-utils`; for multiuser sets also `keyutils` (for
  `keyctl`) and `libsecret` (Arch) or `libsecret-tools` (Debian/Ubuntu) for
  `secret-tool`.
- A desktop that emits `org.freedesktop.ScreenSaver.ActiveChanged`, such as
  KDE Plasma.
- Multiuser only: a Secret Service provider (`org.freedesktop.secrets`), such
  as gnome-keyring, that is unlocked at login. The `pam_gnome_keyring`
  entries in `/etc/pam.d/sddm` do this for SDDM logins.

## Installation steps

Run every command from the repository root. Steps 2 to 5 and 7 apply to each
share set. Steps 1 and 6 are needed once per machine or user.

```bash
# 1. dependencies (once per machine); cifs-mount-generate prints the command
#    for your distro and mode
sudo pacman -S --needed autofs cifs-utils keyutils libsecret        # Arch
sudo apt install autofs cifs-utils keyutils libsecret-tools         # Debian/Ubuntu

# 2. generate the share set files (no root), e.g. single mode:
./bin/cifs-mount-generate --name dhuaddan --user nasuser --mount /dhuaddan \
    --share //192.168.0.176/media --share //192.168.0.176/music --echo-interval 15
#    or multiuser mode with a domain:
./bin/cifs-mount-generate --mode multiuser --name lsdf --user os2554 \
    --domain os.lsdf.kit.edu --mount /lsdf --share //os.lsdf.kit.edu/iai-projects

# 3. review the generated files
find build/lsdf -type f -exec cat {} +

# 4. install the system part (asks for the mount username and password once)
#    and start autofs
sudo ./install-root.sh build/lsdf
#    single mode:
sudo systemctl daemon-reload && sudo systemctl enable --now autofs && sudo systemctl reload autofs
#    multiuser mode (a restart loads the new credential; it unmounts all
#    autofs mounts of the machine):
sudo systemctl daemon-reload && sudo systemctl enable autofs && sudo systemctl restart autofs

# 5. multiuser only: store the share password in the desktop keyring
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
| `--mode single\|multiuser` | no | See [Modes](#modes). Default: `single`. |
| `--name NAME` | yes | Share set name: a-z, 0-9, `_` and `-` (no dots), up to 32 characters. Names the files and the service instance. |
| `--user USERNAME` | yes | Remote SMB username. |
| `--domain DOMAIN` | no | SMB domain. Adds `domain=` to the mounts. In multiuser mode it makes the user key `cifs:d:DOMAIN`, recommended when a server name resolves to several or changing addresses. |
| `--mount PATH` | yes | Absolute mount path. Must not be `/` or a top-level system directory such as `/etc` or `/home`; a subdirectory such as `/mnt/nas` is fine. |
| `--share [KEY=]//SERVER/PATH` | yes, repeatable | Share to mount at `PATH/<last path component>`, or at `PATH/KEY` with `KEY=`. Nested paths such as `//srv/share/sub/dir` are supported. Allowed characters: letters, digits, `.`, `_`, `+`, `-`. |
| `--echo-interval SECONDS` | no | `echo_interval=` for the mounts (1-600, `mount.cifs` default 60). Lower values detect a vanished server (network change) sooner. |
| `--local-user USER` | no | Local desktop user for the sudoers rule and, in single mode, the owner of the files. Default: the user running the generator. |
| `--out DIR` | no | Output directory. Default: `./build/NAME`. |

The environment variable `CIFS_MOUNT_SYSROOT` makes the generator inspect
another system root instead of `/` (used by the tests).

Generated files, mirrored below the output directory at their install paths.
`AUTOFS` is `/etc/autofs` (Arch) or `/etc` (Debian/Ubuntu):

| File | Content |
|---|---|
| `etc/cifs-mount/NAME.conf` | `NAME`, `MODE`, `USERNAME`, `DOMAIN`, `MOUNT_PATH`, `SERVERS`, `AUTOFS_DIR`; no secrets |
| `AUTOFS/auto.NAME` | autofs map, one line per share |
| `AUTOFS/auto.master.d/NAME.autofs` | master drop-in: `MOUNT_PATH AUTOFS/auto.NAME --timeout=60 browse` |
| `etc/sudoers.d/cifs-mount-NAME` | `LOCAL_USER ALL=(root) NOPASSWD: /usr/local/sbin/cifs-mount-umount NAME` (single mode: plus `, /usr/local/sbin/cifs-mount-unlock NAME`) |
| `etc/systemd/system/autofs.service.d/cifs-mount-NAME.conf` | multiuser only: `LoadCredentialEncrypted=cifs-mount-NAME.cred:/etc/credstore.encrypted/cifs-mount-NAME.cred` |

`install-root.sh` also installs both root helpers, creates the mount point
directory and the encrypted credential
`/etc/credstore.encrypted/cifs-mount-NAME.cred` (0600) if it does not exist
yet. It adds `+dir:AUTOFS/auto.master.d` to `AUTOFS/auto.master` when it is
missing (the Arch default file already has it) and comments out any active
line there for the same mount path. It writes a backup of `auto.master`
whenever it changes the file. In single mode it removes a multiuser
`autofs.service` drop-in of the same set. It names, but does not delete, a
plaintext `/etc/cifs-mount/NAME.cred` left from older installations.

## Daily use and checks

```bash
systemctl --user status cifs-mount-keyring@lsdf.service   # bridge running?
journalctl --user -u cifs-mount-keyring@lsdf.service -n 20
ls /lsdf/iai-projects                                     # triggers the autofs mount
~/.local/bin/cifs-mount-keyring unlock lsdf               # unlock by hand
~/.local/bin/cifs-mount-keyring lock lsdf                 # lock and unmount by hand
keyctl show @u                                            # multiuser: cifs:a:/cifs:d: keys while unlocked
sudo ls -l /run/cifs-mount                                # single: <name>.cred while unlocked
```

## Changing a password

```bash
# mount credential (both modes)
sudo rm /etc/credstore.encrypted/cifs-mount-lsdf.cred
sudo ./install-root.sh build/lsdf
#    single mode: ~/.local/bin/cifs-mount-keyring unlock lsdf
#    multiuser mode: sudo systemctl restart autofs

# multiuser only: desktop keyring (your session)
secret-tool clear service cifs-mount name lsdf user os2554
secret-tool store --label='cifs-mount lsdf' service cifs-mount name lsdf user os2554
~/.local/bin/cifs-mount-keyring unlock lsdf
```

## Removing a share set

Replace `AUTOFS` with `/etc/autofs` (Arch) or `/etc` (Debian/Ubuntu).

```bash
systemctl --user disable --now cifs-mount-keyring@lsdf.service
secret-tool clear service cifs-mount name lsdf user os2554       # multiuser only
sudo rm -f AUTOFS/auto.master.d/lsdf.autofs AUTOFS/auto.lsdf /etc/sudoers.d/cifs-mount-lsdf \
    /etc/cifs-mount/lsdf.conf /etc/credstore.encrypted/cifs-mount-lsdf.cred \
    /etc/systemd/system/autofs.service.d/cifs-mount-lsdf.conf
sudo systemctl daemon-reload && sudo systemctl reload autofs
sudo rmdir /lsdf
```

`/usr/local/sbin/cifs-mount-umount`, `/usr/local/sbin/cifs-mount-unlock`,
`~/.local/bin/cifs-mount-keyring` and
`~/.config/systemd/user/cifs-mount-keyring@.service` are shared by all sets.
Remove them only after the last set is gone.

## Replacing the hand-made dhuaddan setup (Arch)

The hand-made Arch setup binds the whole `autofs.service` to
`user@1000.service`. It does that with the drop-ins
`/etc/systemd/system/autofs.service.d/dhuaddan.conf` (`BindsTo=`,
`LoadCredentialEncrypted=dhuaddan.cred`) and
`/etc/systemd/system/user@1000.service.d/dhuaddan-autofs.conf`
(`Wants=autofs.service`). Those drop-ins would keep stopping autofs for all
sets at logout, so remove them first:

```bash
sudo rm /etc/systemd/system/autofs.service.d/dhuaddan.conf \
    /etc/systemd/system/user@1000.service.d/dhuaddan-autofs.conf
sudo rmdir /etc/systemd/system/user@1000.service.d 2>/dev/null
sudo systemctl daemon-reload

./bin/cifs-mount-generate --name dhuaddan --user <nas-user> --mount /dhuaddan --echo-interval 15 \
    --share //192.168.0.176/media --share //192.168.0.176/music --share //192.168.0.176/photo \
    --share //192.168.0.176/video --share //192.168.0.176/backup --share //192.168.0.176/docker
```

Then follow the installation steps 3, 4, 6 and 7. The generated map and
master drop-in replace `/etc/autofs/auto.dhuaddan` and
`/etc/autofs/auto.master.d/dhuaddan.autofs`. The old credential is bound to
the name `dhuaddan.cred`, so `install-root.sh` asks for the NAS login again.
Once the set works, delete `/etc/credstore.encrypted/dhuaddan.cred`.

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

# recreate both sets as multiuser sets (replace the usernames)
./bin/cifs-mount-generate --mode multiuser --name dhuaddan --user <nas-user> --mount /dhuaddan \
    --share //192.168.0.176/media --share //192.168.0.176/music \
    --share //192.168.0.176/photo --share //192.168.0.176/video
./bin/cifs-mount-generate --mode multiuser --name lsdf --user <lsdf-user> --domain os.lsdf.kit.edu \
    --mount /lsdf --share //os.lsdf.kit.edu/iai-projects
```

Then follow the installation steps 3 to 7 for `dhuaddan` and `lsdf`. Once
the new sets work, remove the old plaintext credential files
`/etc/dhuaddan.cred`, `/etc/lsdf.cred` and any
`/etc/cifs-mount/<name>.cred` that `install-root.sh` names.

## Limitations

- Multiuser sets without `--domain` resolve their servers at unlock time. If
  no address can be resolved (e.g. the network is not up yet), no key is
  added and the next unlock tries again; `cifs-mount-keyring unlock <name>`
  does it by hand.
- Two multiuser sets without `--domain` on the same server share the same
  `cifs:a:<address>` keys. Locking one also removes the other's keys until
  its next unlock.
- A new or changed multiuser credential needs an `autofs.service` restart,
  which unmounts all autofs mounts of the machine.
- Lock detection listens to `org.freedesktop.ScreenSaver` only.
- Share names with characters outside letters, digits, `.`, `_`, `+` and `-`
  (e.g. `$` or spaces) are rejected: autofs treats `$` as a variable and
  spaces would need map escaping.

## Repository layout

| Path | Purpose |
|---|---|
| `bin/cifs-mount-generate` | Generates the files of one share set from arguments |
| `bin/cifs-mount-keyring` | User-side unlock/lock/watch bridge (installed to `~/.local/bin`) |
| `sbin/cifs-mount-umount` | Root lock helper: deletes the runtime credential and unmounts (installed to `/usr/local/sbin`) |
| `sbin/cifs-mount-unlock` | Root unlock helper of single-mode sets (installed to `/usr/local/sbin`) |
| `systemd/cifs-mount-keyring@.service` | User service template, one instance per set |
| `install-root.sh` | Installs a generated set (root) |
| `install-user.sh` | Installs the user part (once per user) |
| `lib/validate.sh` | Input checks shared by the generator and the root installer |
| `lib/platform.sh` | Distro and autofs layout detection, package hints |
| `tests/` | Bash tests with stubbed system commands; run `./tests/run-all.sh` |
| `archive/netshare-wallet/` | Python KWallet helper of the predecessor setup, kept for reference |

## Tests

```bash
./tests/run-all.sh
```

The tests replace every system command (`secret-tool`, `keyctl`, `getent`,
`sudo`, `busctl`, `dbus-monitor`, `umount`, `visudo`, `systemd-creds`) with
stubs, use fake system roots for the distro detection and install into
temporary directories. They do not need root and do not touch the real
keyring, credentials, mounts or `/etc`.
