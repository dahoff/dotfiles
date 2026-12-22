"""Unit and integration tests for apps/scripts/files/proxy-hub. Run via test-proxy-hub.sh."""
import importlib.machinery
import importlib.util
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request
import xml.etree.ElementTree

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCRIPT = os.path.join(ROOT, "apps", "scripts", "files", "proxy-hub")

loader = importlib.machinery.SourceFileLoader("apps_mod", SCRIPT)
spec = importlib.util.spec_from_loader("apps_mod", loader)
apps = importlib.util.module_from_spec(spec)
loader.exec_module(apps)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def free_fixed_port():
    """A free port outside the kernel's random range, which status() hides."""
    lo, hi = apps.ephemeral_range()
    for port in range(20000, 30000):
        if lo <= port <= hi:
            continue
        with socket.socket() as s:
            try:
                s.bind(("127.0.0.1", port))
                return port
            except OSError:
                continue
    raise RuntimeError("no free port")


def wait_for(pred, timeout=5.0):
    end = time.time() + timeout
    while time.time() < end:
        if pred():
            return True
        time.sleep(0.1)
    return pred()


class TempHome(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="proxy-hub-test-")
        self.env_backup = {k: os.environ.get(k) for k in ("HOME", "XDG_CONFIG_HOME", "XDG_STATE_HOME")}
        os.environ["HOME"] = self.home
        os.environ.pop("XDG_CONFIG_HOME", None)
        os.environ.pop("XDG_STATE_HOME", None)

    def tearDown(self):
        for name in os.listdir(apps.state_dir()) if os.path.isdir(apps.state_dir()) else []:
            if name.endswith(".pid"):
                try:
                    apps.stop_app(name[:-4])
                except apps.AppsError:
                    pass
        for k, v in self.env_backup.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        shutil.rmtree(self.home, ignore_errors=True)

    def cli(self, *args):
        env = dict(os.environ)
        return subprocess.run([sys.executable, SCRIPT, *args], capture_output=True, text=True, env=env)


class RegistryTests(TempHome):
    def test_add_rejects_duplicate_name(self):
        a = apps.add_app([], "web", 3000)
        with self.assertRaises(apps.AppsError):
            apps.add_app(a, "web", 3001)

    def test_add_rejects_duplicate_port(self):
        a = apps.add_app([], "web", 3000)
        with self.assertRaises(apps.AppsError):
            apps.add_app(a, "other", 3000)

    def test_add_rejects_bad_port(self):
        for bad in (0, 70000, "x"):
            with self.assertRaises(apps.AppsError):
                apps.add_app([], "web", bad)

    def test_add_allows_spaces(self):
        a = apps.add_app([], "My Docs", 3000)
        self.assertEqual(a[0]["name"], "My Docs")
        self.assertEqual(os.path.basename(apps.pid_path("My Docs")), "My-Docs.pid")

    def test_add_rejects_names_that_share_files(self):
        a = apps.add_app([], "My Docs", 3000)
        with self.assertRaises(apps.AppsError):
            apps.add_app(a, "My-Docs", 3001)

    def test_add_rejects_bad_name(self):
        for bad in ("", "   ", "a/b", "../x", ".hidden", "x" * 61, "tab\there"):
            with self.assertRaises(apps.AppsError):
                apps.add_app([], bad, 3000)

    def test_save_load_roundtrip(self):
        a = apps.add_app([], "web", 3000, description="d", command="c", cwd="~/x")
        apps.save_registry(a)
        self.assertEqual(apps.load_registry(), a)
        self.assertTrue(os.path.exists(os.path.join(self.home, ".config", "proxy-hub", "apps.json")))

    def test_missing_registry_is_empty(self):
        self.assertEqual(apps.load_registry(), [])

    def test_corrupt_registry_raises_and_is_kept(self):
        path = apps.registry_path()
        os.makedirs(os.path.dirname(path))
        with open(path, "w") as f:
            f.write("{not json")
        with self.assertRaises(apps.AppsError) as cm:
            apps.load_registry()
        self.assertIn(path, str(cm.exception))
        with open(path) as f:
            self.assertEqual(f.read(), "{not json")

    def test_update_and_remove(self):
        a = apps.add_app([], "web", 3000)
        a = apps.add_app(a, "api", 3001)
        a = apps.update_app(a, "web", name="site", port=3002)
        self.assertEqual([x["name"] for x in a], ["site", "api"])
        with self.assertRaises(apps.AppsError):
            apps.update_app(a, "site", port=3001)
        a = apps.remove_app(a, "api")
        self.assertEqual([x["name"] for x in a], ["site"])
        with self.assertRaises(apps.AppsError):
            apps.remove_app(a, "nope")


SS_SAMPLE = """\
LISTEN 0 128 127.0.0.1:4779 0.0.0.0:* users:(("node",pid=1234,fd=20))
LISTEN 0 5 0.0.0.0:8080 0.0.0.0:* users:(("python3",pid=2345,fd=3))
LISTEN 0 511 [::1]:5173 [::]:* users:(("node",pid=3456,fd=25))
LISTEN 0 4096 *:3000 *:*
LISTEN 0 128 192.168.1.2:22 0.0.0.0:*
LISTEN 0 4096 127.0.0.53%lo:53 0.0.0.0:*
"""


class PureHelperTests(TempHome):
    def test_parse_ss(self):
        got = {r["port"]: r["pid"] for r in apps.parse_ss(SS_SAMPLE)}
        self.assertEqual(got, {4779: 1234, 8080: 2345, 5173: 3456, 3000: None, 53: None})

    def test_parse_ss_dedupes_ports(self):
        text = SS_SAMPLE + 'LISTEN 0 5 [::]:8080 [::]:* users:(("python3",pid=2345,fd=4))\n'
        self.assertEqual(sum(1 for r in apps.parse_ss(text) if r["port"] == 8080), 1)

    def test_pidfile_stale_and_reused(self):
        os.makedirs(apps.state_dir(), exist_ok=True)
        dead = subprocess.Popen(["true"])
        dead.wait()
        apps.write_pidfile("dead", dead.pid)
        self.assertIsNone(apps.read_pidfile("dead"))
        with open(apps.pid_path("reused"), "w") as f:
            f.write(f"{os.getpid()} 1\n")
        self.assertIsNone(apps.read_pidfile("reused"))
        apps.write_pidfile("me", os.getpid())
        self.assertEqual(apps.read_pidfile("me"), os.getpid())
        self.assertIsNone(apps.read_pidfile("missing"))


class LaunchTests(TempHome):
    def register(self, name, port, command):
        a = apps.add_app(apps.load_registry(), name, port, command=command)
        apps.save_registry(a)
        return apps.find_app(a, name)

    def state(self, name):
        return next(x for x in apps.status()["apps"] if x["name"] == name)["state"]

    def test_start_stop_http_server(self):
        port = free_port()
        app = self.register("web", port, f"{sys.executable} -m http.server {port} --bind 127.0.0.1")
        apps.start_app(app)
        self.assertTrue(wait_for(lambda: self.state("web") == "up"))
        self.assertTrue(next(x for x in apps.status()["apps"] if x["name"] == "web")["managed"])
        with self.assertRaises(apps.AppsError):
            apps.start_app(app)
        self.assertTrue(apps.stop_app("web"))
        self.assertTrue(wait_for(lambda: not apps.port_open(port), 2))
        self.assertFalse(os.path.exists(apps.pid_path("web")))

    def test_stop_kills_children(self):
        port = free_port()
        app = self.register("kids", port, f"{sys.executable} -m http.server {port} --bind 127.0.0.1; true")
        apps.start_app(app)
        self.assertTrue(wait_for(lambda: apps.port_open(port)))
        apps.stop_app("kids")
        self.assertTrue(wait_for(lambda: not apps.port_open(port), 2))

    def test_failing_command_is_down(self):
        app = self.register("bad", free_port(), "nonexistent-cmd-xyz")
        apps.start_app(app)
        self.assertTrue(wait_for(lambda: self.state("bad") == "down", 3))
        self.assertIn("nonexistent-cmd-xyz", apps.read_log("bad"))

    def test_unregistered_lists_own_listener_but_not_ephemeral(self):
        lo, hi = apps.ephemeral_range()
        fixed = 47950 if not lo <= 47950 <= hi else 7950
        server = subprocess.Popen([sys.executable, "-m", "http.server", str(fixed), "--bind", "127.0.0.1"],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            self.assertTrue(wait_for(lambda: apps.port_open(fixed)))
            st = apps.status()
            if not st["ss_available"]:
                self.skipTest("ss not available")
            ports = [u["port"] for u in st["unregistered"]]
            self.assertIn(fixed, ports)
            self.assertTrue(all(not lo <= p <= hi for p in ports))
            row = next(u for u in st["unregistered"] if u["port"] == fixed)
            self.assertIn("http.server", row["cmd"])
        finally:
            server.terminate()
            server.wait()

    def test_terminate_unmanaged_listener(self):
        port = free_port()
        server = subprocess.Popen([sys.executable, "-m", "http.server", str(port), "--bind", "127.0.0.1"],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            self.assertTrue(wait_for(lambda: apps.port_open(port)))
            if apps.listeners() is None:
                self.skipTest("ss not available")
            with self.assertRaises(apps.AppsError):
                apps.terminate_port(port, server.pid + 999999)  # not the pid on that port
            self.assertTrue(apps.port_open(port))
            apps.terminate_port(port, server.pid)
            self.assertTrue(wait_for(lambda: server.poll() is not None, 6))
        finally:
            if server.poll() is None:
                server.kill()
            server.wait()

    def test_terminate_nothing_listening(self):
        with self.assertRaises(apps.AppsError):
            apps.terminate_port(free_port(), os.getpid())

    def test_start_stop_name_with_spaces(self):
        port = free_port()
        app = self.register("My Site", port, f"{sys.executable} -m http.server {port} --bind 127.0.0.1")
        apps.start_app(app)
        self.assertTrue(wait_for(lambda: self.state("My Site") == "up"))
        apps.stop_app("My Site")
        self.assertTrue(wait_for(lambda: not apps.port_open(port), 2))

    def test_stop_unmanaged_refused(self):
        self.register("web", free_port(), "")
        with self.assertRaises(apps.AppsError):
            apps.stop_app("web")

    def test_start_without_command_refused(self):
        app = self.register("web", free_port(), "")
        with self.assertRaises(apps.AppsError):
            apps.start_app(app)


class CliTests(TempHome):
    def test_cli_help_exit0(self):
        for flag in ("-h", "--help"):
            r = self.cli(flag)
            self.assertEqual(r.returncode, 0)
            self.assertIn("Examples:", r.stdout)
        r = self.cli("add", "--help")
        self.assertEqual(r.returncode, 0)
        self.assertIn("Examples:", r.stdout)

    def test_cli_unknown_command_points_at_help(self):
        r = self.cli("bogus")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("--help", r.stderr)
        self.assertNotIn("Traceback", r.stderr)

    def test_cli_add_ls_rm(self):
        r = self.cli("add", "web", "3999", "-d", "my site", "-c", "echo hi")
        self.assertEqual(r.returncode, 0, r.stderr)
        r = self.cli("ls")
        self.assertIn("web", r.stdout)
        self.assertIn("my site", r.stdout)
        r = self.cli("add", "web", "4000")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("--help", r.stderr)
        self.assertEqual(self.cli("rm", "web").returncode, 0)
        self.assertNotIn("web", self.cli("ls").stdout)


class UrlTests(TempHome):
    def test_url_falls_back_to_localhost(self):
        orig = apps.short_hostname
        apps.short_hostname = lambda: "no-such-host-xyz"
        try:
            self.assertEqual(apps.page_url(7000), "http://localhost:7000/")
        finally:
            apps.short_hostname = orig

    def test_url_cli(self):
        r = self.cli("url", "--port", "7123")
        self.assertEqual(r.returncode, 0)
        self.assertRegex(r.stdout.strip(), r"^http://[a-z0-9.-]+:7123/$")


class ServerCase(TempHome):
    def setUp(self):
        super().setUp()
        self.port = free_port()
        self.proc = subprocess.Popen([sys.executable, SCRIPT, "serve", "--port", str(self.port)],
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.assertTrue(wait_for(lambda: apps.port_open(self.port)))

    def tearDown(self):
        self.proc.terminate()
        self.proc.wait()
        super().tearDown()

    def request(self, path, body=None, headers=None, host=None):
        url = f"http://127.0.0.1:{self.port}{path}"
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method="POST" if data is not None else "GET")
        req.add_header("Content-Type", "application/json")
        for k, v in (headers or {}).items():
            req.add_header(k, v)
        if host:
            req.add_header("Host", host)
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode()


class ServerTests(ServerCase):
    def test_terminate_via_api_needs_header(self):
        status, _ = self.request("/api/terminate", {"port": 1, "pid": 1})
        self.assertEqual(status, 403)
        status, body = self.request("/api/terminate", {"port": free_port(), "pid": os.getpid()},
                                    headers={"X-Proxy-Hub": "1"})
        self.assertEqual(status, 400, body)

    def test_cancel_button_closes_dialog(self):
        _, body = self.request("/")
        self.assertNotIn('onclick="form.close()"', body)

    def test_own_server_not_listed_as_unregistered(self):
        self.proc.terminate()
        self.proc.wait()
        self.port = free_fixed_port()
        self.proc = subprocess.Popen([sys.executable, SCRIPT, "serve", "--port", str(self.port)],
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.assertTrue(wait_for(lambda: apps.port_open(self.port)))
        st = apps.status()  # this process isn't the server, like 'proxy-hub ls'
        if not st["ss_available"]:
            self.skipTest("ss not available")
        self.assertNotIn(self.port, [u["port"] for u in st["unregistered"]])

    def test_page_served(self):
        status, body = self.request("/")
        self.assertEqual(status, 200)
        self.assertIn("<html", body)

    def test_icon_linked_from_page_and_served(self):
        _, page = self.request("/")
        link = re.search(r'<link rel="icon"[^>]*href="([^"]+)"', page)
        self.assertIsNotNone(link, "the page links no icon")
        with urllib.request.urlopen(f"http://127.0.0.1:{self.port}{link.group(1)}", timeout=5) as r:
            self.assertEqual(r.headers.get_content_type(), "image/svg+xml")
            self.assertTrue(xml.etree.ElementTree.fromstring(r.read()).tag.endswith("svg"))

    def test_post_without_header_403(self):
        status, _ = self.request("/api/apps", {"name": "web", "port": 3000})
        self.assertEqual(status, 403)
        self.assertEqual(apps.load_registry(), [])

    def test_post_bad_host_403(self):
        status, _ = self.request("/api/apps", {"name": "web", "port": 3000},
                                 headers={"X-Proxy-Hub": "1"}, host=f"evil.example:{self.port}")
        self.assertEqual(status, 403)

    def test_get_bad_host_403(self):
        status, _ = self.request("/api/status", host=f"evil.example:{self.port}")
        self.assertEqual(status, 403)

    def test_add_via_api_then_status(self):
        status, body = self.request("/api/apps", {"name": "web", "port": 3998, "description": "d"},
                                    headers={"X-Proxy-Hub": "1"})
        self.assertEqual(status, 200, body)
        status, body = self.request("/api/status")
        names = [a["name"] for a in json.loads(body)["apps"]]
        self.assertEqual(names, ["web"])
        status, body = self.request("/api/apps", {"name": "web", "port": 3997}, headers={"X-Proxy-Hub": "1"})
        self.assertEqual(status, 400)
        self.assertIn("error", json.loads(body))

    def test_serve_background_idempotent(self):
        port = free_port()
        try:
            for _ in range(2):
                r = self.cli("serve", "--background", "--port", str(port))
                self.assertEqual(r.returncode, 0, r.stderr)
            self.assertTrue(apps.port_open(port))
            out = subprocess.run(["pgrep", "-f", f"serve --port {port}"], capture_output=True, text=True).stdout
            self.assertEqual(len(out.split()), 1, out)
        finally:
            subprocess.run(["pkill", "-f", f"serve --port {port}"])


class ForwardTests(TempHome):
    """Which ports a laptop running proxy-browser should forward."""

    def follow(self, client="laptop"):
        p = subprocess.Popen([sys.executable, SCRIPT, "ports", "--follow", "--client", client],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(lambda: (p.kill(), p.wait(), p.stdin.close(), p.stdout.close()))
        return p

    def test_ports_are_the_page_registered_and_asked_for(self):
        apps.save_registry(apps.add_app([], "web", 3000))
        apps.forward_port(5173)
        self.assertEqual(apps.wanted_ports(7000), [7000, 3000, 5173])
        apps.unforward_port(5173)
        self.assertEqual(apps.wanted_ports(7000), [7000, 3000])

    def test_listening_port_is_not_wanted_until_asked_for(self):
        port = free_fixed_port()
        with socket.create_server(("127.0.0.1", port)):
            self.assertNotIn(port, apps.wanted_ports(7000))

    def test_removing_an_app_stops_its_forward_even_if_asked_for_before(self):
        apps.forward_port(3000)
        apps.save_registry(apps.add_app([], "web", 3000))
        apps.save_registry(apps.remove_app(apps.load_registry(), "web"))
        self.assertEqual(apps.wanted_ports(7000), [7000])

    def test_bad_ports_rejected(self):
        for bad in ("x", 0, 70000, None):
            with self.assertRaises(apps.AppsError):
                apps.forward_port(bad)

    def test_cli_forward_and_unforward(self):
        self.assertEqual(self.cli("forward", "5173").returncode, 0)
        self.assertEqual(self.cli("ports").stdout, "7000 5173\n")
        self.assertEqual(self.cli("unforward", "5173").returncode, 0)
        self.assertEqual(self.cli("ports").stdout, "7000\n")

    def test_follow_prints_each_change(self):
        p = self.follow()
        self.assertEqual(p.stdout.readline(), "7000\n")
        apps.forward_port(5173)
        self.assertEqual(p.stdout.readline(), "7000 5173\n")
        apps.save_registry(apps.add_app([], "web", 3000))
        self.assertEqual(p.stdout.readline(), "7000 3000 5173\n")

    def test_laptop_reports_reach_status_until_it_disconnects(self):
        self.assertEqual(apps.status()["laptops"], [])
        p = self.follow()
        p.stdout.readline()
        p.stdin.write("forwarded 7000 3000 busy 5173\n")
        p.stdin.flush()
        self.assertTrue(wait_for(lambda: [(c["forwarded"], c["busy"]) for c in apps.status()["laptops"]]
                                 == [([7000, 3000], [5173])]))
        p.stdin.close()
        self.assertEqual(p.wait(timeout=5), 0)
        self.assertEqual(apps.status()["laptops"], [])

    def test_killed_follower_is_not_a_laptop(self):
        p = self.follow()
        p.stdout.readline()
        p.kill()
        p.wait()
        self.assertEqual(apps.status()["laptops"], [])

    def test_reconnecting_laptop_replaces_its_old_connection(self):
        old, other = self.follow(), self.follow("other")
        old.stdout.readline(), other.stdout.readline()
        self.follow().stdout.readline()
        old.wait(timeout=5)
        self.assertIsNone(other.poll())
        self.assertEqual(len(apps.status()["laptops"]), 2)

    def cli_status(self):
        """status() from another process: it leaves out ports this one listens on."""
        code = ("import importlib.machinery as m, importlib.util as u, json, sys; l = m.SourceFileLoader('h', sys.argv[1]);"
                "h = u.module_from_spec(u.spec_from_loader('h', l)); l.exec_module(h); print(json.dumps(h.status()))")
        return json.loads(subprocess.run([sys.executable, "-c", code, SCRIPT], capture_output=True, text=True).stdout)

    def test_status_shows_asked_for_ports(self):
        port = free_fixed_port()
        apps.forward_port(port)
        rows = {u["port"]: u for u in apps.status()["unregistered"]}
        self.assertEqual((rows[port]["forward"], rows[port]["pid"]), (True, None))  # nothing on it
        with socket.create_server(("127.0.0.1", port)):
            self.assertTrue({u["port"]: u for u in self.cli_status()["unregistered"]}[port]["pid"])


class ForwardApiTests(ServerCase):
    H = {"X-Proxy-Hub": "1"}

    def test_forward_and_unforward_via_api(self):
        self.assertEqual(self.request("/api/forward", {"port": 5173}, headers=self.H)[0], 200)
        self.assertEqual(apps.wanted_ports(7000), [7000, 5173])
        self.assertEqual(self.request("/api/unforward", {"port": 5173}, headers=self.H)[0], 200)
        self.assertEqual(apps.wanted_ports(7000), [7000])

    def test_forward_needs_the_page(self):
        self.assertEqual(self.request("/api/forward", {"port": 5173})[0], 403)
        self.assertEqual(self.request("/api/forward", {"port": "x"}, headers=self.H)[0], 400)
        self.assertEqual(apps.wanted_ports(7000), [7000])

    def test_answers_on_another_local_port(self):
        """A laptop with 7000 taken forwards the page to 7001; other names stay refused."""
        self.assertEqual(self.request("/api/status", host="localhost:7001")[0], 200)
        self.assertEqual(self.request("/api/status", host="localhost.evil.example:7001")[0], 403)

    def test_background_serve_replaces_an_older_version(self):
        old = os.path.join(self.home, "proxy-hub")
        with open(SCRIPT) as f, open(old, "w") as g:
            g.write(f.read() + "\n# older\n")
        port = free_port()
        p = subprocess.Popen([sys.executable, old, "serve", "--port", str(port)],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            self.assertTrue(wait_for(lambda: apps.port_open(port)))
            r = self.cli("serve", "--background", "--port", str(port))
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIsNotNone(p.wait(timeout=5))
            self.assertTrue(apps.port_open(port))
        finally:
            p.kill()
            subprocess.run(["pkill", "-f", f"serve --port {port}"])


if __name__ == "__main__":
    unittest.main()
