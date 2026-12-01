#!/usr/bin/env python3
# test_netshare_wallet.py - tests for bin/netshare-wallet (KWallet D-Bus helper).
# Exists to verify the helper against a real D-Bus round trip instead of a
# shell stub: a fake org.kde.kwalletd5 service with the same method
# signatures as the real one (introspected on Plasma 5.27) runs on a private
# session bus. The fake is strict: writing into a missing folder fails, so the
# tests prove the helper creates folders itself, and reads of missing folders
# or entries must give exit code 3 with nothing on stdout.
# Run via: dbus-run-session -- python3 -I tests/test_netshare_wallet.py
import os
import subprocess
import sys
import threading
import unittest

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = os.path.join(HERE, "..", "bin", "netshare-wallet")

IFACE_XML = """
<node>
  <interface name="org.kde.KWallet">
    <method name="open"><arg type="s" direction="in"/><arg type="x" direction="in"/><arg type="s" direction="in"/><arg type="i" direction="out"/></method>
    <method name="close"><arg type="i" direction="in"/><arg type="b" direction="in"/><arg type="s" direction="in"/><arg type="i" direction="out"/></method>
    <method name="hasFolder"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="b" direction="out"/></method>
    <method name="createFolder"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="b" direction="out"/></method>
    <method name="hasEntry"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="b" direction="out"/></method>
    <method name="readPassword"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="out"/></method>
    <method name="writePassword"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="i" direction="out"/></method>
  </interface>
</node>
"""


class FakeWallet:
    """In-memory stand-in for kwalletd5 on the private bus."""

    def __init__(self):
        self.folders = {}
        self.open_handle = 7
        self.calls = []

    def handle(self, conn, sender, path, iface, method, params, invocation):
        args = params.unpack()
        self.calls.append((method, args))
        ok_handle = self.open_handle >= 0 and args and args[0] == self.open_handle
        if method == "open":
            result = GLib.Variant("(i)", (self.open_handle,))
        elif method == "close":
            result = GLib.Variant("(i)", (0,))
        elif method == "hasFolder":
            result = GLib.Variant("(b)", (ok_handle and args[1] in self.folders,))
        elif method == "createFolder":
            if ok_handle:
                self.folders.setdefault(args[1], {})
            result = GLib.Variant("(b)", (ok_handle,))
        elif method == "hasEntry":
            found = ok_handle and args[2] in self.folders.get(args[1], {})
            result = GLib.Variant("(b)", (found,))
        elif method == "readPassword":
            value = self.folders.get(args[1], {}).get(args[2], "") if ok_handle else ""
            result = GLib.Variant("(s)", (value,))
        elif method == "writePassword":
            if ok_handle and args[1] in self.folders:
                self.folders[args[1]][args[2]] = args[3]
                result = GLib.Variant("(i)", (0,))
            else:
                result = GLib.Variant("(i)", (-1,))
        else:
            invocation.return_dbus_error("org.example.Unknown", method)
            return
        invocation.return_value(result)


FAKE = FakeWallet()


def serve(ready):
    ctx = GLib.MainContext.new()
    ctx.push_thread_default()
    conn = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    node = Gio.DBusNodeInfo.new_for_xml(IFACE_XML)
    conn.register_object("/modules/kwalletd5", node.interfaces[0], FAKE.handle, None, None)
    conn.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                   "RequestName", GLib.Variant("(su)", ("org.kde.kwalletd5", 4)),
                   None, Gio.DBusCallFlags.NONE, -1, None)
    ready.set()
    loop = GLib.MainLoop.new(ctx, False)
    loop.run()


def run(*args, stdin=""):
    return subprocess.run([sys.executable, "-I", HELPER, *args], input=stdin,
                          capture_output=True, text=True, timeout=30)


class WalletHelperTest(unittest.TestCase):
    def setUp(self):
        FAKE.folders = {}
        FAKE.open_handle = 7
        FAKE.calls = []

    def test_write_creates_missing_folder_and_stores_stdin_verbatim(self):
        r = run("write", "lsdf", "password", stdin="svc:p w#1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(FAKE.folders, {"lsdf": {"password": "svc:p w#1"}})

    def test_read_existing_entry_prints_value(self):
        FAKE.folders = {"lsdf": {"username": "os2554"}}
        r = run("read", "lsdf", "username")
        self.assertEqual((r.returncode, r.stdout), (0, "os2554"))

    def test_read_missing_folder_exits_3_with_empty_stdout(self):
        r = run("read", "lsdf", "username")
        self.assertEqual((r.returncode, r.stdout), (3, ""))

    def test_read_missing_entry_exits_3_with_empty_stdout(self):
        FAKE.folders = {"lsdf": {"username": "os2554"}}
        r = run("read", "lsdf", "password")
        self.assertEqual((r.returncode, r.stdout), (3, ""))

    def test_wallet_open_failure_exits_1(self):
        FAKE.open_handle = -1
        self.assertEqual(run("read", "lsdf", "username").returncode, 1)
        self.assertEqual(run("write", "lsdf", "username", stdin="x").returncode, 1)

    def test_handle_is_closed(self):
        FAKE.folders = {"lsdf": {"username": "os2554"}}
        run("read", "lsdf", "username")
        self.assertIn("close", [c[0] for c in FAKE.calls])

    def test_bad_usage_exits_2(self):
        self.assertEqual(run("read", "lsdf").returncode, 2)
        self.assertEqual(run("delete", "lsdf", "x").returncode, 2)


if __name__ == "__main__":
    if "DBUS_SESSION_BUS_ADDRESS" not in os.environ or "run-session" not in os.environ.get("NETSHARE_TEST_BUS", ""):
        sys.exit("run via: NETSHARE_TEST_BUS=run-session dbus-run-session -- python3 -I " + __file__)
    started = threading.Event()
    threading.Thread(target=serve, args=(started,), daemon=True).start()
    started.wait(10)
    unittest.main(verbosity=2)
