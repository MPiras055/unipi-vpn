"""Tests for unipi-vpn. Run: python3 -m unittest discover -s tests -v

Everything runs against a temporary HOME and a fake `startct`; no real VPN, keyring or systemd is touched.
"""
import importlib.machinery, importlib.util, os, socket, stat, subprocess, sys, tempfile, textwrap, threading, time, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = tempfile.TemporaryDirectory()
HOME = Path(TMP.name)
FAKE = HOME / "startct"
SPAWNS = HOME / "spawns"
FAKE.write_text(textwrap.dedent(f"""\
    #!/usr/bin/env python3
    # fake client: banner, username, password, then "connected" until killed
    import sys, time
    open({str(SPAWNS)!r}, "a").write("x")
    sys.stdout.write("Accept? choice [1]: "); sys.stdout.flush(); sys.stdin.readline()
    sys.stdout.write("Username: "); sys.stdout.flush(); u = sys.stdin.readline().strip()
    sys.stdout.write("Password: "); sys.stdout.flush(); p = sys.stdin.readline().strip()
    open({str(HOME / "creds")!r}, "w").write(u + ":" + p)
    print("Connected"); sys.stdout.flush()
    time.sleep(3600)
    """))
FAKE.chmod(0o755)
os.environ.update(HOME=str(HOME), XDG_RUNTIME_DIR=str(HOME / "run"), UNIPI_VPN_STARTCT=str(FAKE),
                  UNIPI_VPN_KEYRING_SERVICE="unipi-vpn-test", UNIPI_VPN_NOTIFY="0")
os.environ.pop("UNIPI_VPN_PROBE", None)
(HOME / ".config/unipi-vpn").mkdir(parents=True)
(HOME / ".config/unipi-vpn/password").write_text("s3cret\n")
(HOME / ".config/unipi-vpn/password").chmod(0o600)
(HOME / ".config/unipi-vpn/config").write_text("username=alice\n")

loader = importlib.machinery.SourceFileLoader("unipi_vpn", str(ROOT / "unipi-vpn"))
spec = importlib.util.spec_from_loader("unipi_vpn", loader)
vpn = importlib.util.module_from_spec(spec)
loader.exec_module(vpn)


def serve(s):
    def loop():
        try:
            while True:
                s.accept()[0].close()
        except OSError:
            pass                                     # socket closed: the "host" went away
    threading.Thread(target=loop, daemon=True).start()


def listener():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(8)
    serve(s)
    return s, f"127.0.0.1:{s.getsockname()[1]}"


class Basics(unittest.TestCase):
    def test_version_matches_file(self):
        self.assertEqual(vpn.VERSION, (ROOT / "VERSION").read_text().strip())

    def test_conf_roundtrip_and_replace(self):
        vpn.set_conf("probe", "a:1"); vpn.set_conf("probe", "b:2")
        self.assertEqual(vpn.conf("probe"), "b:2")
        self.assertEqual(vpn.conf("username"), "alice")
        self.assertEqual(vpn.conf("missing", "dflt"), "dflt")
        vpn.set_conf("probe", "")  # empty value counts as unset

    def test_tcp_probe(self):
        s, target = listener()
        self.assertTrue(vpn.tcp(target))
        s.close()
        self.assertFalse(vpn.tcp(target, 1))
        self.assertFalse(vpn.tcp("garbage"))

    def test_unit_is_rewritten_only_when_stale(self):
        vpn.sctl = lambda *a, **k: None
        vpn.install()
        u = vpn.unit_path()
        self.assertIn(f"ExecStart={vpn.SELF} daemon", u.read_text())
        u.write_text("old"); vpn.install(force=False)
        self.assertIn("ExecStart", u.read_text())
        m = u.stat().st_mtime_ns; vpn.install(force=False)
        self.assertEqual(m, u.stat().st_mtime_ns)

    def test_prune_logs(self):
        vpn.LOGDIR = HOME / "logs"; vpn.LOGDIR.mkdir()
        old, new = vpn.LOGDIR / "a.Connect.log", vpn.LOGDIR / "b.Connect.log"
        old.write_text("x"); new.write_text("x")
        t = time.time() - 30 * 86400; os.utime(old, (t, t))
        vpn.prune_logs()
        self.assertFalse(old.exists()); self.assertTrue(new.exists())


class ClientTest(unittest.TestCase):
    def test_answers_prompts(self):
        cl = vpn.Client("alice", "s3cret")
        try:
            end = time.time() + 10
            while time.time() < end and not (HOME / "creds").exists():
                self.assertIsNot(cl.pump(0.2), False)
            time.sleep(0.3)
            self.assertEqual((HOME / "creds").read_text(), "alice:s3cret")
        finally:
            cl.stop()


class Recovery(unittest.TestCase):
    """The daemon must reconnect by itself when the tunnel probe starts failing."""

    def spawns(self):
        return len(SPAWNS.read_text()) if SPAWNS.exists() else 0

    def wait(self, cond, timeout):
        end = time.time() + timeout
        while time.time() < end:
            if cond():
                return True
            time.sleep(0.2)
        return False

    def test_reconnects_after_tunnel_loss(self):
        SPAWNS.unlink(missing_ok=True)
        srv, target = listener()                     # stands in for a host behind the tunnel
        gw, gateway = listener()
        env = dict(os.environ, UNIPI_VPN_PROBE=target, UNIPI_VPN_GATEWAY=gateway,
                   UNIPI_VPN_HEARTBEAT="1", UNIPI_VPN_RECHECK="0.5")
        d = subprocess.Popen([sys.executable, str(ROOT / "unipi-vpn"), "daemon"], env=env,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        state = lambda: (vpn.json.loads(vpn.STATE.read_text()).get("state") if vpn.STATE.exists() else None)
        try:
            self.assertTrue(self.wait(lambda: state() == "up", 20), "never came up")
            self.assertEqual(self.spawns(), 1)
            srv.close()                              # tunnel dies
            self.assertTrue(self.wait(lambda: state() in ("degraded", "backoff", "connecting", "waiting-network"), 10))
            self.assertTrue(self.wait(lambda: self.spawns() >= 2, 20), "no reconnect attempt")
            srv2 = socket.socket(); srv2.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            srv2.bind(("127.0.0.1", int(target.split(":")[1]))); srv2.listen(8)   # tunnel back
            serve(srv2)
            self.assertTrue(self.wait(lambda: state() == "up", 30), "did not recover to up")
        finally:
            d.terminate()
            try:
                d.wait(20)
            except subprocess.TimeoutExpired:
                d.kill()
            gw.close()


if __name__ == "__main__":
    unittest.main()
