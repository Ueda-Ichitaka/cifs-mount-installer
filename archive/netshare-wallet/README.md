# netshare-wallet (archive)

`bin/netshare-wallet` is a Python helper that reads and writes share
credentials in KWallet through the `org.kde.KWallet` D-Bus API (kwalletd5),
with real exit codes. It belongs to the predecessor setup `netshare-autofs`,
where `netshare-keyring` used it as its password store.

It is kept here for reference only. The current tooling stores passwords with
`secret-tool` (Secret Service API) and does not use this helper.

Its tests run against a fake kwalletd5 on a private session bus:

```bash
NETSHARE_TEST_BUS=run-session dbus-run-session -- python3 -I archive/netshare-wallet/tests/test_netshare_wallet.py
```

Requirements: `python3` and `python3-gi` (`gi.repository.Gio`/`GLib`).
