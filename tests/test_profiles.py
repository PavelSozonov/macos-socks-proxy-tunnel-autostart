"""Named services with an isolated home and simulated macOS service commands."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PLATFORM = r"""
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import sys
import time

home = Path(os.environ["HOME"])
state = home / "jobs.json"
jobs = json.loads(state.read_text()) if state.exists() else {}
name = Path(sys.argv[0]).name
args = sys.argv[1:]
if name == "pmset":
    print("Now drawing from 'Battery Power'" if os.getenv("ON_BATTERY") == "1" else "Now drawing from 'AC Power'")
    sys.exit(0)
if name == "date":
    clock_path = os.getenv("FAKE_CLOCK_FILE")
    now = int(Path(clock_path).read_text().strip()) if clock_path else int(time.time())
    fmt = args[0] if args else ""
    if fmt == "+%s":
        print(now)
    elif fmt.startswith("+"):
        print(time.strftime(fmt[1:], time.localtime(now)))
    else:
        print(time.ctime(now))
    sys.exit(0)
if name == "sleep":
    clock_path = os.getenv("FAKE_CLOCK_FILE")
    if clock_path and args:
        p = Path(clock_path)
        p.write_text(str(int(p.read_text().strip()) + int(float(args[0]))))
    sys.exit(0)
if name == "gost":
    if os.getenv("FAIL_GOST") == "1":
        sys.exit(139)
    if args[0] == "-C":
        (home / "last-bridge.yml").write_text(Path(args[1]).read_text())
    sys.exit(0)
if name == "lsof":
    port = next((arg.split(":")[-1] for arg in args if arg.startswith("-iTCP:")), "")
    owners = [job for job in jobs.values() if job["port"] == port and job["listening"]]
    if os.getenv("BLOCK_PORT") == port:
        owners.append({"pid": 7})
    for job in owners:
        print(f'p{job["pid"]}\nn127.0.0.1:{port}')
    sys.exit(not owners)
if name == "ssh-keyscan":
    host = args[-1]
    print(f"{host} ssh-ed25519 key-{host}")
    sys.exit(0)
if name == "ssh-keygen":
    line = sys.stdin.read().strip()
    host = line.split()[0] if line else ""
    fp = "SHA256:fixture" if host == "relay.example.test" else f"SHA256:fp{host.split('.')[0]}"
    print(f"256 {fp} {host} (ED25519)")
    sys.exit(0)
if name == "ssh":
    directive = next(arg for arg in args if arg.startswith("UserKnownHostsFile="))
    paths = shlex.split(directive.split("=", 1)[1])
    (home / "known-hosts-paths.json").write_text(json.dumps(paths))
    (home / "ssh-options.json").write_text(json.dumps(args))
    sys.exit(0)
if name == "curl":
    url = args[-1]
    with (home / "probes").open("a") as out:
        print(url, file=out)
    seq_path = os.getenv("PROBE_SEQUENCE_FILE")
    if seq_path:
        seq_file = Path(seq_path)
        lines = [line.strip() for line in seq_file.read_text().splitlines() if line.strip()]
        decision = lines[0] if lines else "ok"
        if len(lines) > 1:
            seq_file.write_text("\n".join(lines[1:]) + "\n")
        failed = decision != "ok"
    else:
        failed = (
            os.getenv("FAIL_PROBES") == "all"
            or os.getenv("FAIL_PROBES") == "primary" and "google.com" in url
        )
    if "-w" in args:
        idx = args.index("-w")
        fmt = args[idx + 1] if idx + 1 < len(args) else ""
        if fmt == "%{time_total}":
            raw_time = (
                os.getenv("CURL_FALLBACK_TIME_TOTAL")
                if "cloudflare.com" in url and os.getenv("CURL_FALLBACK_TIME_TOTAL") is not None
                else os.getenv("CURL_TIME_TOTAL")
            )
            if raw_time is None:
                raw_time = "0.142310" if "--socks5-hostname" in args else "0.151200"
            if raw_time != "":
                lc = os.getenv("LC_ALL") or os.getenv("LC_NUMERIC") or os.getenv("LANG") or "C"
                if not lc.startswith(("C", "POSIX", "en_")):
                    raw_time = raw_time.replace(".", ",")
                sys.stdout.write(raw_time)
    sys.exit(28 if failed else 0)

operation, argument = args[0], args[-1]
label = argument.rsplit("/", 1)[-1]
if operation == "print":
    if label not in jobs:
        sys.exit(113)
    print(f'\tpid = {jobs[label]["pid"]}')
    sys.exit(0)
if operation == "bootstrap":
    config = plistlib.loads(Path(argument).read_bytes())
    label = config["Label"]
    command = config["ProgramArguments"]
    interval = config.get("StartInterval")
elif operation == "kickstart":
    command = jobs[label]["command"]
    interval = jobs[label].get("interval")
elif operation == "bootout":
    jobs.pop(label, None)
else:
    sys.exit(64)

if operation != "bootout":
    lines = Path(command[0]).read_text() if Path(command[0]).exists() else ""
    match = re.search(r"^LISTEN_PORT=(\d+)$", lines, re.MULTILINE)
    port = match[1] if match and len(command) == 1 else ""
    pid = max((job["pid"] for job in jobs.values()), default=100) + 1
    jobs[label] = dict(port=port, pid=pid, command=command, interval=interval,
                       listening=bool(port) and os.getenv("FAIL_READY_PORT") != port)
state.write_text(json.dumps(jobs))
with (home / "actions").open("a") as out:
    print(operation, label, file=out)
if operation == "kickstart" and os.getenv("FAKE_CLOCK_FILE"):
    ts = int(Path(os.environ["FAKE_CLOCK_FILE"]).read_text().strip())
    with (home / "kickstart-times").open("a") as out:
        print(f"{ts} {label}", file=out)
"""


class Profiles(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="tunnel profiles & ")
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        bin_dir = self.home / "bin"
        bin_dir.mkdir()
        tool = bin_dir / "platform"
        tool.write_text(f"#!{sys.executable}\n" + PLATFORM)
        tool.chmod(0o755)
        for name in ("launchctl", "lsof", "gost", "sleep", "date", "pmset", "curl", "ssh", "ssh-keyscan", "ssh-keygen"):
            (bin_dir / name).symlink_to(tool)
        self.env = dict(os.environ, HOME=str(self.home), PATH=f"{bin_dir}:{os.environ['PATH']}")
        self.tunnel("first", 19080)
        self.tunnel("second", 19081)
        self.bridge("web", 19180, 19081)
        self.bridge("apps", 19181, 19081)

    def tunnel(self, name, port):
        (self.home / f"{name}.conf").write_text(
            f"SSH_USER=tunnel\nSSH_SERVER=ssh.example.test\nSOCKS_PORT={port}\n"
        )

    def bridge(self, name, port, upstream):
        (self.home / f"{name}.conf").write_text(f"SOCKS_PORT={upstream}\nGOST_HTTP_PORT={port}\n")

    def make(self, operation, kind, name, *, with_config=False, success=True, **env):
        variable = "TUNNEL" if kind == "tunnel" else "BRIDGE"
        args = ["make", operation, f"{variable}={name}"]
        if with_config:
            args.append(f"CONFIG={self.home / (name + '.conf')}")
        result = subprocess.run(
            args, cwd=ROOT, env=self.env | env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result

    def install(self, kind, name, **kwargs):
        operation = "install-tunnel" if kind == "tunnel" else "install-http-proxy"
        result = self.make(operation, kind, name, with_config=True, **kwargs)
        self.assertIn(f"macos-tunnel.{kind}.{name}", self.jobs())
        return result

    def jobs(self):
        path = self.home / "jobs.json"
        return json.loads(path.read_text()) if path.exists() else {}

    def actions(self):
        path = self.home / "actions"
        return path.read_text().splitlines() if path.exists() else []

    def test_independent_tunnels_and_two_bridges_on_one_socks_port(self):
        self.install("tunnel", "first")
        self.install("tunnel", "second")
        self.install("bridge", "web")
        self.install("bridge", "apps")
        self.assertEqual({job["port"] for job in self.jobs().values()},
                         {"19080", "19081", "19180", "19181"})
        self.assertIn("web", self.make("status", "bridge", "web").stdout)
        self.make("uninstall-http-proxy", "bridge", "web")
        self.assertEqual({job["port"] for job in self.jobs().values()},
                         {"19080", "19081", "19181"})

    def test_http_bridge_uses_the_configured_socks_port(self):
        self.install("bridge", "web")
        job = self.jobs()["macos-tunnel.bridge.web"]
        subprocess.run(job["command"], cwd=ROOT, env=self.env, check=True, timeout=5)
        rendered = (self.home / "last-bridge.yml").read_text()
        self.assertIn("addr: 127.0.0.1:19180", rendered)
        self.assertIn("addr: 127.0.0.1:19081", rendered)
        self.assertIn("type: socks5", rendered)

    def test_busy_port_rejects_edit_before_restarting_tunnel(self):
        self.install("tunnel", "first")
        previous = self.jobs()
        self.tunnel("first", 19083)
        self.make("restart", "tunnel", "first", success=False, BLOCK_PORT="19083")
        self.assertEqual(self.jobs(), previous)
        self.assertEqual(len(self.actions()), 1)

    def test_failed_listener_restores_working_config_and_keeps_edits(self):
        self.install("tunnel", "first")
        self.tunnel("first", 19083)
        self.make("restart", "tunnel", "first", success=False, FAIL_READY_PORT="19083")
        self.assertEqual({job["port"] for job in self.jobs().values()}, {"19080"})
        self.assertIn("19083", (self.home / "first.conf").read_text())

    def test_restart_applies_edit_and_reconnect_uses_applied_config(self):
        self.install("tunnel", "first")
        self.tunnel("first", 19083)
        self.make("restart", "tunnel", "first")
        self.tunnel("first", 19084)
        self.make("reconnect", "tunnel", "first")
        self.assertEqual({job["port"] for job in self.jobs().values()}, {"19083"})

    def test_watchdog_lock_file_can_remain_between_operations(self):
        lock = self.home / "Library/Application Support/macos-tunnel/.lock"
        lock.parent.mkdir(parents=True)
        lock.touch()
        self.install("tunnel", "first")
        self.install("tunnel", "second")

    def test_a_down_profile_keeps_its_port_reserved(self):
        self.install("tunnel", "first")
        jobs = self.jobs()
        jobs["macos-tunnel.tunnel.first"]["listening"] = False
        (self.home / "jobs.json").write_text(json.dumps(jobs))
        self.tunnel("second", 19080)
        self.make("install-tunnel", "tunnel", "second", with_config=True, success=False)
        self.assertEqual(self.jobs(), jobs)

    def test_check_does_not_probe_without_the_selected_listener(self):
        self.install("tunnel", "first")
        jobs = self.jobs()
        jobs["macos-tunnel.tunnel.first"]["listening"] = False
        (self.home / "jobs.json").write_text(json.dumps(jobs))
        self.make("check", "tunnel", "first", success=False)
        self.assertFalse((self.home / "probes").exists())

    def test_jump_known_hosts_is_one_path_despite_spaces(self):
        config = self.home / "first.conf"
        with config.open("a") as out:
            print("SSH_JUMP=relay@relay.example.test", file=out)
            print("SSH_JUMP_HOST_KEY_SHA256=SHA256:fixture", file=out)
        self.install("tunnel", "first")
        job = self.jobs()["macos-tunnel.tunnel.first"]
        subprocess.run([*job["command"], "jump", "ssh.example.test", "22"],
                       cwd=ROOT, env=self.env, check=True, timeout=5)
        paths = json.loads((self.home / "known-hosts-paths.json").read_text())
        self.assertEqual(paths, [str(Path(job["command"][0]).parent / "jump-known-hosts")])
        options = json.loads((self.home / "ssh-options.json").read_text())
        self.assertIn("-F", options)
        self.assertEqual(options[options.index("-F") + 1], "/dev/null")
        self.assertIn("GlobalKnownHostsFile=/dev/null", options)
        self.assertIn("StrictHostKeyChecking=yes", options)
        self.assertIn("UpdateHostKeys=no", options)

    def test_restart_applies_a_changed_log_cap_schedule(self):
        self.install("tunnel", "first")
        self.make("install-log-cap", "tunnel", "first")
        label = "macos-tunnel.tunnel.first.log-cap"
        self.assertEqual(self.jobs()[label]["interval"], 300)
        with (self.home / "first.conf").open("a") as out:
            print("LOG_CAP_INTERVAL=850", file=out)
        self.make("restart", "tunnel", "first")
        self.assertEqual(self.jobs()[label]["interval"], 850)

    def test_invalid_name_changes_no_service(self):
        self.make("status", "tunnel", "../tunnel-proxy", success=False)
        self.assertEqual(self.actions(), [])


    def watchdog(self, name, cycles, **env):
        job = self.jobs()[f"macos-tunnel.tunnel.{name}"]
        result = subprocess.run(
            [*job["command"], "watchdog", str(cycles)], cwd=ROOT,
            env=self.env | env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def test_watchdog_leaves_a_closed_port_to_launchd(self):
        self.install("tunnel", "first")
        jobs = self.jobs()
        jobs["macos-tunnel.tunnel.first"]["listening"] = False
        (self.home / "jobs.json").write_text(json.dumps(jobs))
        self.watchdog("first", 6, FAIL_PROBES="all")
        self.assertEqual(self.actions(), ["bootstrap macos-tunnel.tunnel.first"])
        self.assertFalse((self.home / "probes").exists())

    def test_watchdog_does_not_restart_when_a_second_target_works(self):
        self.install("tunnel", "first")
        self.watchdog("first", 6, FAIL_PROBES="primary")
        self.assertEqual(self.actions(), ["bootstrap macos-tunnel.tunnel.first"])
        self.assertIn("cloudflare.com", (self.home / "probes").read_text())

    def test_watchdog_restarts_only_bad_tunnel_and_applies_backoff(self):
        self.install("tunnel", "first")
        self.install("tunnel", "second")
        self.watchdog("first", 9, FAIL_PROBES="all")
        self.assertEqual(self.actions().count("kickstart macos-tunnel.tunnel.first"), 1)
        self.assertNotIn("kickstart macos-tunnel.tunnel.second", self.actions())

    def test_installs_watchdog_as_an_independent_job(self):
        self.install("tunnel", "first")
        self.install("tunnel", "second")
        self.make("install-watchdog", "tunnel", "second")
        self.assertIn("macos-tunnel.tunnel.second.watchdog", self.jobs())
        self.make("uninstall-watchdog", "tunnel", "second")
        self.assertNotIn("macos-tunnel.tunnel.second.watchdog", self.jobs())
        self.assertEqual({job["port"] for job in self.jobs().values()}, {"19080", "19081"})

    def test_custom_label_prefix_install_status_log_cap_and_uninstall(self):
        with (self.home / "web.conf").open("a") as out:
            print("LABEL_PREFIX=com.example.net", file=out)
        self.make("install-http-proxy", "bridge", "web", with_config=True)
        self.assertIn("com.example.net.bridge.web", self.jobs())
        self.assertNotIn("macos-tunnel.bridge.web", self.jobs())
        self.make("install-log-cap", "bridge", "web")
        self.assertIn("com.example.net.bridge.web.log-cap", self.jobs())
        status = self.make("status", "bridge", "web").stdout
        self.assertIn("com.example.net.bridge.web loaded", status)
        self.assertIn("com.example.net.bridge.web.log-cap loaded", status)
        self.make("reconnect", "bridge", "web")
        self.make("uninstall-http-proxy", "bridge", "web")
        self.assertEqual(self.jobs(), {})

    def test_restart_migrates_existing_profile_to_new_label_prefix(self):
        self.install("bridge", "web")
        self.make("install-log-cap", "bridge", "web")
        agents = self.home / "Library/LaunchAgents"
        self.assertTrue((agents / "macos-tunnel.bridge.web.plist").exists())
        self.assertTrue((agents / "macos-tunnel.bridge.web.log-cap.plist").exists())
        with (self.home / "web.conf").open("a") as out:
            print("LABEL_PREFIX=com.example.net", file=out)
        self.make("restart", "bridge", "web")
        self.assertIn("com.example.net.bridge.web", self.jobs())
        self.assertIn("com.example.net.bridge.web.log-cap", self.jobs())
        self.assertNotIn("macos-tunnel.bridge.web", self.jobs())
        self.assertNotIn("macos-tunnel.bridge.web.log-cap", self.jobs())
        self.assertFalse((agents / "macos-tunnel.bridge.web.plist").exists())
        self.assertFalse((agents / "macos-tunnel.bridge.web.log-cap.plist").exists())
        self.assertEqual(self.jobs()["com.example.net.bridge.web"]["port"], "19180")

    def test_restart_label_prefix_migration_rolls_back_on_failed_listener(self):
        self.install("bridge", "web")
        with (self.home / "web.conf").open("a") as out:
            print("LABEL_PREFIX=com.example.net", file=out)
        self.make("restart", "bridge", "web", success=False, FAIL_READY_PORT="19180")
        self.assertIn("macos-tunnel.bridge.web", self.jobs())
        self.assertNotIn("com.example.net.bridge.web", self.jobs())

    def test_invalid_label_prefix_is_rejected(self):
        for bad in ("Com.Bad", "bad..prefix", "bad prefix", "-bad", "bad."):
            with self.subTest(bad=bad):
                (self.home / "web.conf").write_text(
                    f"SOCKS_PORT=19081\nGOST_HTTP_PORT=19180\nLABEL_PREFIX={bad}\n"
                )
                self.make("install-http-proxy", "bridge", "web", with_config=True, success=False)
                self.assertEqual(self.jobs(), {})

    def test_multihop_jump_verifies_all_fingerprints_and_passes_proxy_jump(self):
        config = self.home / "first.conf"
        with config.open("a") as out:
            print("SSH_JUMP=u1@hop1.example.test,u2@hop2.example.test,u3@hop3.example.test", file=out)
            print("SSH_JUMP_HOST_KEY_SHA256=SHA256:fphop1,SHA256:fphop2,SHA256:fphop3", file=out)
        self.install("tunnel", "first")
        job = self.jobs()["macos-tunnel.tunnel.first"]
        known_hosts_file = Path(job["command"][0]).parent / "jump-known-hosts"
        # Trigger run_tunnel's jump-known-hosts writer by inspecting applied.sh directly,
        # and verify run_jump passes -J for the first two hops and targets the third hop.
        subprocess.run(
            [*job["command"], "jump", "ssh.example.test", "22"],
            cwd=ROOT,
            env=self.env,
            check=True,
            timeout=5,
        )
        options = json.loads((self.home / "ssh-options.json").read_text())
        self.assertIn("-J", options)
        self.assertEqual(options[options.index("-J") + 1], "u1@hop1.example.test,u2@hop2.example.test")
        self.assertEqual(options[-1], "u3@hop3.example.test")
        applied = Path(job["command"][0]).read_text()
        self.assertIn("hop1.example.test ssh-ed25519 key-hop1.example.test", applied)
        self.assertIn("hop2.example.test ssh-ed25519 key-hop2.example.test", applied)
        self.assertIn("hop3.example.test ssh-ed25519 key-hop3.example.test", applied)
        self.assertEqual(
            json.loads((self.home / "known-hosts-paths.json").read_text()),
            [str(known_hosts_file)],
        )

    def test_multihop_jump_rejects_mismatched_count_or_fingerprint(self):
        for jumps, fps in (
            ("u1@hop1.example.test,u2@hop2.example.test", "SHA256:fphop1"),
            ("u1@hop1.example.test,u2@hop2.example.test", "SHA256:fphop1,SHA256:wrongfp"),
            ("u1@hop1.example.test,", "SHA256:fphop1,SHA256:fphop2"),
        ):
            with self.subTest(jumps=jumps, fps=fps):
                self.tunnel("second", 19081)
                with (self.home / "second.conf").open("a") as out:
                    print(f"SSH_JUMP={jumps}", file=out)
                    print(f"SSH_JUMP_HOST_KEY_SHA256={fps}", file=out)
                self.make("install-tunnel", "tunnel", "second", with_config=True, success=False)
                self.assertNotIn("macos-tunnel.tunnel.second", self.jobs())

    def test_bulk_status_reconnect_and_check_all_profiles(self):
        empty_status = subprocess.run(
            ["make", "status-all"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(empty_status.returncode, 0, empty_status.stdout + empty_status.stderr)
        self.assertIn("No named profiles installed", empty_status.stdout)

        self.install("tunnel", "first")
        self.install("tunnel", "second")
        self.install("bridge", "web")
        status = subprocess.run(
            ["make", "status-all"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(status.returncode, 0, status.stdout + status.stderr)
        self.assertIn("macos-tunnel.tunnel.first loaded", status.stdout)
        self.assertIn("macos-tunnel.tunnel.second loaded", status.stdout)
        self.assertIn("macos-tunnel.bridge.web loaded", status.stdout)

        reconnect = subprocess.run(
            ["make", "reconnect-all"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(reconnect.returncode, 0, reconnect.stdout + reconnect.stderr)
        self.assertIn("kickstart macos-tunnel.tunnel.first", self.actions())
        self.assertIn("kickstart macos-tunnel.tunnel.second", self.actions())
        self.assertNotIn("kickstart macos-tunnel.bridge.web", self.actions())

        check = subprocess.run(
            ["make", "check-all"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(check.returncode, 0, check.stdout + check.stderr)

    def test_setup_profile_interactive_creates_config_scans_jump_and_installs(self):
        answers = "\n".join(
            [
                "node-a",
                "tunnel",
                "ssh.example.test",
                "~/.ssh/id_ed25519",
                "u1@hop1.example.test,u2@hop2.example.test",
                "y",
                "19085",
                "19185",
                "y",
            ]
        ) + "\n"
        result = subprocess.run(
            ["make", "setup"],
            cwd=ROOT,
            env=self.env,
            input=answers,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("LABEL_PREFIX", result.stdout)
        self.assertNotIn("launchd", result.stdout)
        self.assertNotIn("Entering directory", result.stdout)
        self.assertIn("✓ node-a       SOCKS5 (127.0.0.1:19085) OK  (142 ms)", result.stdout)
        self.assertIn("✓ http-node-a  HTTP   (127.0.0.1:19185) OK  (151 ms)", result.stdout)
        check_lines = [line for line in result.stdout.splitlines() if line.startswith("✓ ")]
        self.assertEqual(len(check_lines), 2)
        self.assertEqual(check_lines[0].index("SOCKS5"), check_lines[1].index("HTTP"))
        self.assertEqual(check_lines[0].index("OK"), check_lines[1].index("OK"))
        cfg = self.home / ".config/macos-tunnel/node-a.conf"
        self.assertTrue(cfg.exists())
        self.assertEqual(cfg.stat().st_mode & 0o777, 0o600)
        text = cfg.read_text()
        self.assertNotIn("LABEL_PREFIX=", text)
        self.assertIn("SSH_JUMP_HOST_KEY_SHA256=SHA256:fphop1,SHA256:fphop2", text)
        jobs = self.jobs()
        for label in (
            "macos-tunnel.tunnel.node-a",
            "macos-tunnel.tunnel.node-a.watchdog",
            "macos-tunnel.tunnel.node-a.log-cap",
            "macos-tunnel.bridge.http-node-a",
            "macos-tunnel.bridge.http-node-a.log-cap",
        ):
            self.assertIn(label, jobs)

    def test_setup_profile_noninteractive_flags_and_security_guards(self):
        script = str(ROOT / "scripts/setup-profile.sh")
        # Rejects --jump without --jump-fp in --non-interactive mode.
        missing_fp = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--name",
                "node-b",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--jump",
                "u1@hop1.example.test",
                "--socks-port",
                "19086",
            ],
            cwd=ROOT,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertNotEqual(missing_fp.returncode, 0)
        self.assertIn("--jump-fp", missing_fp.stderr)

        # Succeeds with explicit flags and installs tunnel + bridge.
        ok = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--name",
                "node-b",
                "--label-prefix",
                "com.example.net",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--socks-port",
                "19086",
                "--http-port",
                "19186",
                "--install",
            ],
            cwd=ROOT,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        self.assertIn("com.example.net.tunnel.node-b", self.jobs())
        self.assertIn("com.example.net.bridge.http-node-b", self.jobs())

        # Rejects overwrite without --force.
        dup = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--name",
                "node-b",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--socks-port",
                "19086",
                "--no-install",
            ],
            cwd=ROOT,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertNotEqual(dup.returncode, 0)
        self.assertIn("--force", dup.stderr)

    def test_setup_profile_aborts_before_installing_tunnel_when_gost_fails(self):
        script = str(ROOT / "scripts/setup-profile.sh")
        failed = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--name",
                "node-c",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--socks-port",
                "19087",
                "--http-port",
                "19187",
                "--install",
            ],
            cwd=ROOT,
            env=self.env | {"FAIL_GOST": "1"},
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("gost", failed.stderr)
        self.assertEqual(self.jobs(), {})
        agents = self.home / "Library/LaunchAgents"
        self.assertEqual(list(agents.glob("*.plist")) if agents.exists() else [], [])

    def test_makefile_unnamed_targets_delegate_or_show_profile_hint(self):
        empty_status = subprocess.run(
            ["make", "status"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(empty_status.returncode, 0, empty_status.stdout + empty_status.stderr)
        self.assertIn("No named profiles installed", empty_status.stdout)

        self.install("tunnel", "first")
        self.install("bridge", "web")

        status = subprocess.run(
            ["make", "status"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(status.returncode, 0, status.stdout + status.stderr)
        self.assertIn("macos-tunnel.tunnel.first loaded", status.stdout)
        self.assertIn("macos-tunnel.bridge.web loaded", status.stdout)

        reconnect = subprocess.run(
            ["make", "reconnect"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(reconnect.returncode, 0, reconnect.stdout + reconnect.stderr)
        self.assertIn("kickstart macos-tunnel.tunnel.first", self.actions())
        self.assertNotIn("kickstart macos-tunnel.bridge.web", self.actions())

        check = subprocess.run(
            ["make", "check"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(check.returncode, 0, check.stdout + check.stderr)
        self.assertIn("✓ first       SOCKS5 (127.0.0.1:19080) OK  (142 ms)", check.stdout)
        self.assertIn("✓ web         HTTP   (127.0.0.1:19180) OK  (151 ms)", check.stdout)

        for target in ("install", "uninstall", "install-tunnel", "uninstall-tunnel", "logs", "restart"):
            with self.subTest(target=target):
                res = subprocess.run(
                    ["make", target], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
                )
                self.assertNotEqual(res.returncode, 0)
                self.assertIn("make setup", res.stderr)
                self.assertIn("TUNNEL=<name>", res.stderr)

    def test_profile_defaults_for_ports_and_ac_watchdog(self):
        (self.home / "defaults.conf").write_text(
            "SSH_USER=tunnel\nSSH_SERVER=ssh.example.test\n"
        )
        self.install("tunnel", "defaults")
        tunnel_job = self.jobs()["macos-tunnel.tunnel.defaults"]
        self.assertEqual(tunnel_job["port"], "8090")
        applied = Path(tunnel_job["command"][0]).read_text().splitlines()
        for expected in (
            "LISTEN_PORT=8090",
            "SOCKS_PORT=8090",
            "WATCHDOG_INTERVAL=3",
            "WATCHDOG_INTERVAL_BATTERY=60",
            "WATCHDOG_FAILURES=3",
            "WATCHDOG_TIMEOUT=6",
            "WATCHDOG_BACKOFF_INITIAL=30",
            "WATCHDOG_BACKOFF_MAX=300",
            "WATCHDOG_BACKOFF_RESET=300",
            "WATCHDOG_RESTART_LIMIT=4",
            "WATCHDOG_RESTART_WINDOW=900",
            "WATCHDOG_URL=http://www.google.com/generate_204",
            "WATCHDOG_FALLBACK_URL=https://www.cloudflare.com/cdn-cgi/trace",
        ):
            self.assertIn(expected, applied)

        (self.home / "defaults-http.conf").write_text("# use default ports\n")
        self.install("bridge", "defaults-http")
        bridge_job = self.jobs()["macos-tunnel.bridge.defaults-http"]
        self.assertEqual(bridge_job["port"], "8118")
        subprocess.run(bridge_job["command"], cwd=ROOT, env=self.env, check=True, timeout=5)
        rendered = (self.home / "last-bridge.yml").read_text()
        self.assertIn("addr: 127.0.0.1:8118", rendered)
        self.assertIn("addr: 127.0.0.1:8090", rendered)

    def test_watchdog_default_failure_threshold_is_three(self):
        self.install("tunnel", "first")
        self.watchdog("first", 2, FAIL_PROBES="all")
        self.assertEqual(self.actions().count("kickstart macos-tunnel.tunnel.first"), 0)
        self.watchdog("first", 3, FAIL_PROBES="all")
        self.assertEqual(self.actions().count("kickstart macos-tunnel.tunnel.first"), 1)

    def test_setup_profile_defaults_to_8090_and_keeps_http_bridge_optional(self):
        script = str(ROOT / "scripts/setup-profile.sh")
        answers = "\n".join(
            [
                "default-int",
                "tunnel",
                "ssh.example.test",
                "",
                "",
                "",
                "",
                "y",
            ]
        ) + "\n"
        interactive = subprocess.run(
            ["bash", script, "--no-install"],
            cwd=ROOT,
            env=self.env,
            input=answers,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(interactive.returncode, 0, interactive.stdout + interactive.stderr)
        self.assertIn("Local SOCKS5 port [8090]:", interactive.stdout)
        self.assertIn("Other installed profiles will not be touched.", interactive.stdout)
        int_cfg = (self.home / ".config/macos-tunnel/default-int.conf").read_text()
        self.assertIn("SOCKS_PORT=8090\n", int_cfg)
        self.assertNotIn("GOST_HTTP_PORT=", int_cfg)
        self.assertEqual(self.jobs(), {})

        non_interactive = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--name",
                "default-ni",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--no-install",
            ],
            cwd=ROOT,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(non_interactive.returncode, 0, non_interactive.stdout + non_interactive.stderr)
        ni_cfg = (self.home / ".config/macos-tunnel/default-ni.conf").read_text()
        self.assertIn("SOCKS_PORT=8090\n", ni_cfg)
        self.assertNotIn("GOST_HTTP_PORT=", ni_cfg)

    def test_setup_profile_idempotent_rerun_with_same_values(self):
        script = str(ROOT / "scripts/setup-profile.sh")
        base_args = [
            "bash",
            script,
            "--non-interactive",
            "--name",
            "idem",
            "--label-prefix",
            "com.example.net",
            "--user",
            "tunnel",
            "--server",
            "ssh.example.test",
            "--socks-port",
            "8090",
            "--http-port",
            "8118",
            "--install",
        ]
        first = subprocess.run(
            base_args, cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        expected_labels = {
            "com.example.net.tunnel.idem",
            "com.example.net.tunnel.idem.watchdog",
            "com.example.net.tunnel.idem.log-cap",
            "com.example.net.bridge.http-idem",
            "com.example.net.bridge.http-idem.log-cap",
        }
        self.assertEqual(set(self.jobs()), expected_labels)

        # Second run with identical values succeeds without --force and keeps all 5 jobs.
        second = subprocess.run(
            base_args, cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
        self.assertIn("Config unchanged:", second.stdout)
        self.assertEqual(set(self.jobs()), expected_labels)

        # Add custom watchdog/log-cap overrides, then rerun WITHOUT --label-prefix and WITHOUT --force:
        # existing LABEL_PREFIX and custom WATCHDOG_*/LOG_CAP_* must be preserved and labels unchanged.
        cfg = self.home / ".config/macos-tunnel/idem.conf"
        with cfg.open("a") as out:
            print("WATCHDOG_TIMEOUT=8", file=out)
            print("LOG_CAP_INTERVAL=600", file=out)
        expected_cfg = cfg.read_text()

        rerun_without_prefix = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--name",
                "idem",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--socks-port",
                "8090",
                "--http-port",
                "8118",
                "--install",
            ],
            cwd=ROOT,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(
            rerun_without_prefix.returncode,
            0,
            rerun_without_prefix.stdout + rerun_without_prefix.stderr,
        )
        self.assertIn("Config unchanged:", rerun_without_prefix.stdout)
        self.assertEqual(cfg.read_text(), expected_cfg)
        self.assertEqual(set(self.jobs()), expected_labels)
        applied = Path(self.jobs()["com.example.net.tunnel.idem"]["command"][0]).read_text().splitlines()
        self.assertIn("WATCHDOG_TIMEOUT=8", applied)
        self.assertIn("LOG_CAP_INTERVAL=600", applied)
        self.assertEqual(self.jobs()["com.example.net.tunnel.idem.log-cap"]["interval"], 600)

        # Ensure no leftover temp files remain in config dir.
        self.assertEqual([p.name for p in cfg.parent.iterdir()], ["idem.conf"])

    def test_setup_profile_dry_run_makes_zero_changes(self):
        script = str(ROOT / "scripts/setup-profile.sh")
        res = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--dry-run",
                "--name",
                "preview-node",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--socks-port",
                "8090",
                "--http-port",
                "8118",
                "--install",
            ],
            cwd=ROOT,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn("Plan:", res.stdout)
        self.assertIn("create", res.stdout)
        self.assertIn("Other installed profiles will not be touched.", res.stdout)
        self.assertIn("Dry run: no files or services were changed.", res.stdout)
        self.assertFalse((self.home / ".config/macos-tunnel").exists())
        self.assertEqual(self.jobs(), {})

    def test_setup_profile_interactive_abort_makes_zero_changes(self):
        script = str(ROOT / "scripts/setup-profile.sh")
        # Create and install an existing profile first.
        ok = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--name",
                "keep-me",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--socks-port",
                "8090",
                "--http-port",
                "8118",
                "--install",
            ],
            cwd=ROOT,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        cfg = self.home / ".config/macos-tunnel/keep-me.conf"
        before_cfg = cfg.read_text()
        before_jobs = self.jobs()
        before_actions = self.actions()

        # Abort interactive update on final confirmation -> 0 disk or service changes.
        abort_update = subprocess.run(
            ["make", "setup"],
            cwd=ROOT,
            env=self.env,
            input="\n".join(
                ["keep-me", "tunnel", "other.example.test", "", "", "8095", "8120", "n"]
            )
            + "\n",
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertNotEqual(abort_update.returncode, 0)
        self.assertIn("Plan:", abort_update.stdout)
        self.assertIn("update", abort_update.stdout)
        self.assertIn("Aborted. No files or services were changed.", abort_update.stderr)
        self.assertEqual(cfg.read_text(), before_cfg)
        self.assertEqual(self.jobs(), before_jobs)
        self.assertEqual(self.actions(), before_actions)

        # Abort interactive creation of a brand-new profile -> config file is never created.
        abort_new = subprocess.run(
            ["make", "setup"],
            cwd=ROOT,
            env=self.env,
            input="\n".join(["never-created", "tunnel", "ssh.example.test", "", "", "", "", "n"])
            + "\n",
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertNotEqual(abort_new.returncode, 0)
        self.assertIn("Aborted. No files or services were changed.", abort_new.stderr)
        self.assertFalse((self.home / ".config/macos-tunnel/never-created.conf").exists())
        self.assertEqual(self.jobs(), before_jobs)

        # EOF (Ctrl+D) at the final [Y/n] confirmation must fail closed with 0 changes.
        eof_abort = subprocess.run(
            ["make", "setup"],
            cwd=ROOT,
            env=self.env,
            input="\n".join(["eof-node", "tunnel", "ssh.example.test", "", "", "", ""]) + "\n",
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertNotEqual(eof_abort.returncode, 0)
        self.assertIn("Aborted. No files or services were changed.", eof_abort.stderr)
        self.assertFalse((self.home / ".config/macos-tunnel/eof-node.conf").exists())
        self.assertEqual(self.jobs(), before_jobs)
        self.assertEqual(self.actions(), before_actions)

    def test_setup_profile_interactive_smart_defaults_for_new_and_existing_profiles(self):
        script = str(ROOT / "scripts/setup-profile.sh")
        # Seed an existing profile on 8090/8118 with SSH_JUMP and pinned fingerprint.
        seeded = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--name",
                "eu-1",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--jump",
                "relay@relay.example.test",
                "--jump-fp",
                "SHA256:fixture",
                "--socks-port",
                "8090",
                "--http-port",
                "8118",
                "--install",
            ],
            cwd=ROOT,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(seeded.returncode, 0, seeded.stdout + seeded.stderr)
        eu_cfg = self.home / ".config/macos-tunnel/eu-1.conf"
        eu_before = eu_cfg.read_text()

        # 1) New profile automatically sees existing profile banner and suggests next free ports 8091/8119.
        new_node = subprocess.run(
            ["bash", script, "--no-install"],
            cwd=ROOT,
            env=self.env,
            input="\n".join(["us-1", "tunnel", "us.example.test", "", "", "", "", "y"]) + "\n",
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(new_node.returncode, 0, new_node.stdout + new_node.stderr)
        self.assertIn("Existing profiles: eu-1 (8090/8118) — untouched unless selected.", new_node.stdout)
        self.assertNotIn("ssh.example.test", new_node.stdout)
        self.assertIn("Local SOCKS5 port [8091]:", new_node.stdout)
        self.assertIn("e.g. 8119", new_node.stdout)
        us_cfg = (self.home / ".config/macos-tunnel/us-1.conf").read_text()
        self.assertIn("SOCKS_PORT=8091\n", us_cfg)
        self.assertNotIn("GOST_HTTP_PORT=", us_cfg)

        # 2) Interactive rerun on existing eu-1 pressing only Enter picks up all existing values,
        # reuses SSH_JUMP_HOST_KEY_SHA256 without invoking ssh-keyscan during setup prompts,
        # reports unchanged, and keeps jobs intact.
        bad_keyscan_dir = self.home / "no-keyscan-bin"
        bad_keyscan_dir.mkdir()
        fail_keyscan = bad_keyscan_dir / "ssh-keyscan"
        fail_keyscan.write_text("#!/bin/sh\necho 'unexpected ssh-keyscan call' >&2\nexit 99\n")
        fail_keyscan.chmod(0o755)
        no_keyscan_env = dict(self.env, PATH=f"{bad_keyscan_dir}:{self.env['PATH']}")

        dry_rerun_eu = subprocess.run(
            ["bash", script, "--dry-run"],
            cwd=ROOT,
            env=no_keyscan_env,
            input="\n".join(["eu-1", "", "", "", "", "", ""]) + "\n",
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(dry_rerun_eu.returncode, 0, dry_rerun_eu.stdout + dry_rerun_eu.stderr)
        self.assertIn("unchanged", dry_rerun_eu.stdout)
        self.assertNotIn("unexpected ssh-keyscan call", dry_rerun_eu.stderr)

        rerun_eu = subprocess.run(
            ["make", "setup"],
            cwd=ROOT,
            env=self.env,
            input="\n".join(["eu-1", "", "", "", "", "", "", ""]) + "\n",
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(rerun_eu.returncode, 0, rerun_eu.stdout + rerun_eu.stderr)
        self.assertIn("unchanged", rerun_eu.stdout)
        self.assertIn("Config unchanged:", rerun_eu.stdout)
        self.assertEqual(eu_cfg.read_text(), eu_before)
        self.assertIn("macos-tunnel.tunnel.eu-1", self.jobs())
        self.assertIn("macos-tunnel.bridge.http-eu-1", self.jobs())

        # 3) Changing SSH_JUMP on existing eu-1 must NOT reuse the old fingerprint:
        # it must rescan, abort cleanly on 'n', and write the new fingerprint on 'y'.
        reject_new_jump = subprocess.run(
            ["make", "setup"],
            cwd=ROOT,
            env=self.env,
            input="\n".join(["eu-1", "", "", "", "u2@hop2.example.test", "n"]) + "\n",
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertNotEqual(reject_new_jump.returncode, 0)
        self.assertIn("Scanning ED25519 host keys for SSH_JUMP hops...", reject_new_jump.stdout)
        self.assertIn("SHA256:fphop2", reject_new_jump.stdout)
        self.assertIn("jump host fingerprints not confirmed", reject_new_jump.stderr)
        self.assertEqual(eu_cfg.read_text(), eu_before)

        accept_new_jump = subprocess.run(
            ["make", "setup"],
            cwd=ROOT,
            env=self.env,
            input="\n".join(["eu-1", "", "", "", "u2@hop2.example.test", "y", "", "", "y"]) + "\n",
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(
            accept_new_jump.returncode, 0, accept_new_jump.stdout + accept_new_jump.stderr
        )
        self.assertIn("Scanning ED25519 host keys for SSH_JUMP hops...", accept_new_jump.stdout)
        eu_after = eu_cfg.read_text()
        self.assertIn("SSH_JUMP=u2@hop2.example.test\n", eu_after)
        self.assertIn("SSH_JUMP_HOST_KEY_SHA256=SHA256:fphop2\n", eu_after)
        self.assertNotIn("SHA256:fixture", eu_after)

    def test_check_formatted_output_alignment_and_failure_diagnostics(self):
        self.tunnel("eu-1", 8090)
        self.bridge("http-eu-1", 8118, 8090)
        self.install("tunnel", "eu-1")
        self.install("bridge", "http-eu-1")

        # Single-profile checks and bulk check produce identical aligned output for <= 10-char names.
        single_tunnel = self.make("check", "tunnel", "eu-1")
        single_bridge = self.make("check", "bridge", "http-eu-1")
        self.assertEqual(single_tunnel.stdout, "✓ eu-1        SOCKS5 (127.0.0.1:8090)  OK  (142 ms)\n")
        self.assertEqual(single_bridge.stdout, "✓ http-eu-1   HTTP   (127.0.0.1:8118)  OK  (151 ms)\n")

        bulk = subprocess.run(
            ["make", "check"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(bulk.returncode, 0, bulk.stdout + bulk.stderr)
        self.assertEqual(
            bulk.stdout.splitlines(),
            [
                "✓ eu-1        SOCKS5 (127.0.0.1:8090)  OK  (142 ms)",
                "✓ http-eu-1   HTTP   (127.0.0.1:8118)  OK  (151 ms)",
            ],
        )

        # Direct applied.sh check invocation produces the exact same formatted output.
        for label, expected in (
            ("macos-tunnel.tunnel.eu-1", "✓ eu-1        SOCKS5 (127.0.0.1:8090)  OK  (142 ms)\n"),
            ("macos-tunnel.bridge.http-eu-1", "✓ http-eu-1   HTTP   (127.0.0.1:8118)  OK  (151 ms)\n"),
        ):
            applied_cmd = self.jobs()[label]["command"]
            direct = subprocess.run(
                [*applied_cmd, "check"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=10
            )
            self.assertEqual(direct.returncode, 0, direct.stdout + direct.stderr)
            self.assertEqual(direct.stdout, expected)

        # Even if an older applied.sh snapshot lacks LISTEN_PORT or the new check_profile body,
        # make check still formats both tunnel (falling back to SOCKS_PORT) and bridge cleanly.
        tunnel_applied = Path(self.jobs()["macos-tunnel.tunnel.eu-1"]["command"][0])
        tunnel_applied.write_text(
            "\n".join(
                line for line in tunnel_applied.read_text().splitlines() if not line.startswith("LISTEN_PORT=")
            ).replace("✓ %-*s  %-6s %-17s OK%s", "OLD_SNAPSHOT_FORMAT %s %s %s %s %s")
            + "\n"
        )
        legacy_tunnel = self.make("check", "tunnel", "eu-1")
        self.assertEqual(legacy_tunnel.stdout, "✓ eu-1        SOCKS5 (127.0.0.1:8090)  OK  (142 ms)\n")

        bridge_applied = Path(self.jobs()["macos-tunnel.bridge.http-eu-1"]["command"][0])
        bridge_applied.write_text(
            bridge_applied.read_text().replace(
                "✓ %-*s  %-6s %-17s OK%s", "OLD_SNAPSHOT_FORMAT %s %s %s %s %s"
            )
        )
        legacy_check = self.make("check", "bridge", "http-eu-1")
        self.assertEqual(legacy_check.stdout, "✓ http-eu-1   HTTP   (127.0.0.1:8118)  OK  (151 ms)\n")

        # Long profile names widen all columns consistently in bulk make check.
        self.tunnel("work-eu-west", 19090)
        self.bridge("http-work-eu-west", 19190, 19090)
        self.install("tunnel", "work-eu-west")
        self.install("bridge", "http-work-eu-west")
        wide = subprocess.run(
            ["make", "check"], cwd=ROOT, env=self.env, text=True, capture_output=True, timeout=30
        )
        self.assertEqual(wide.returncode, 0, wide.stdout + wide.stderr)
        lines = wide.stdout.splitlines()
        self.assertEqual(
            lines,
            [
                "✓ eu-1               SOCKS5 (127.0.0.1:8090)  OK  (142 ms)",
                "✓ work-eu-west       SOCKS5 (127.0.0.1:19090) OK  (142 ms)",
                "✓ http-eu-1          HTTP   (127.0.0.1:8118)  OK  (151 ms)",
                "✓ http-work-eu-west  HTTP   (127.0.0.1:19190) OK  (151 ms)",
            ],
        )
        self.assertEqual({line.index("OK") for line in lines}, {lines[0].index("OK")})

        # Failure path 1: both end-to-end checks fail (tunnel + bridge), never leaking SSH details.
        for kind, name, expected_err in (
            ("tunnel", "eu-1", "✗ eu-1        SOCKS5 (127.0.0.1:8090)  FAIL (both end-to-end checks failed)"),
            ("bridge", "http-eu-1", "✗ http-eu-1   HTTP   (127.0.0.1:8118)  FAIL (both end-to-end checks failed)"),
        ):
            failed = self.make("check", kind, name, success=False, FAIL_PROBES="all")
            self.assertEqual(failed.stdout, "")
            self.assertIn(expected_err, failed.stderr)
            self.assertNotIn("ssh.example.test", failed.stderr)
            self.assertNotIn("id_ed25519", failed.stderr)

        # Failure path 2: listener unavailable (bridge + tunnel).
        jobs = self.jobs()
        jobs["macos-tunnel.tunnel.eu-1"]["listening"] = False
        jobs["macos-tunnel.bridge.http-eu-1"]["listening"] = False
        (self.home / "jobs.json").write_text(json.dumps(jobs))
        for kind, name, expected_err in (
            ("tunnel", "eu-1", "✗ eu-1        SOCKS5 (127.0.0.1:8090)  FAIL (listener unavailable)"),
            ("bridge", "http-eu-1", "✗ http-eu-1   HTTP   (127.0.0.1:8118)  FAIL (listener unavailable)"),
        ):
            down = self.make("check", kind, name, success=False)
            self.assertEqual(down.stdout, "")
            self.assertIn(expected_err, down.stderr)
            self.assertNotIn("ssh.example.test", down.stderr)

    def test_check_latency_parsing_locale_safety_fallback_and_width_clamping(self):
        self.tunnel("eu-1", 8090)
        self.install("tunnel", "eu-1")

        # Rounding and unit conversion from curl's %{time_total} seconds to integer ms.
        for raw, expected_suffix in (
            ("0.142310", "  (142 ms)"),
            ("0.142500", "  (143 ms)"),
            ("0.142600", "  (143 ms)"),
            ("1.005200", "  (1005 ms)"),
            ("0.000400", "  (0 ms)"),
            ("2", "  (2000 ms)"),
        ):
            with self.subTest(raw=raw):
                res = self.make("check", "tunnel", "eu-1", CURL_TIME_TOTAL=raw)
                self.assertEqual(
                    res.stdout, f"✓ eu-1        SOCKS5 (127.0.0.1:8090)  OK{expected_suffix}\n"
                )

        # Missing or non-numeric curl timing omits the latency suffix cleanly with no trailing spaces.
        for bad_raw in ("", "not-a-number", "0,142", "-0.5"):
            with self.subTest(bad_raw=bad_raw):
                res = self.make("check", "tunnel", "eu-1", CURL_TIME_TOTAL=bad_raw)
                self.assertEqual(res.stdout, "✓ eu-1        SOCKS5 (127.0.0.1:8090)  OK\n")

        # Primary probe failure with fallback success reports the fallback probe's latency.
        fallback = self.make(
            "check",
            "tunnel",
            "eu-1",
            FAIL_PROBES="primary",
            CURL_TIME_TOTAL="3.999000",
            CURL_FALLBACK_TIME_TOTAL="0.215400",
        )
        self.assertEqual(fallback.stdout, "✓ eu-1        SOCKS5 (127.0.0.1:8090)  OK  (215 ms)\n")

        # Non-English decimal-comma locales do not break curl %{time_total} or awk formatting.
        locale_res = self.make(
            "check",
            "tunnel",
            "eu-1",
            LC_ALL="de_DE.UTF-8",
            LC_NUMERIC="de_DE.UTF-8",
            CURL_TIME_TOTAL="0.142310",
        )
        self.assertEqual(locale_res.stdout, "✓ eu-1        SOCKS5 (127.0.0.1:8090)  OK  (142 ms)\n")

        # CHECK_NAME_WIDTH is clamped to <= 64 and invalid values fall back to 10.
        clamped = self.make("check", "tunnel", "eu-1", CHECK_NAME_WIDTH="200")
        self.assertEqual(clamped.stdout.index("SOCKS5"), 2 + 64 + 2)
        overflow = self.make("check", "tunnel", "eu-1", CHECK_NAME_WIDTH="9999999999999999999999999")
        self.assertEqual(overflow.stdout.index("SOCKS5"), 2 + 64 + 2)
        for bad_width in ("0", "-5", "abc", "010"):
            with self.subTest(bad_width=bad_width):
                reset = self.make("check", "tunnel", "eu-1", CHECK_NAME_WIDTH=bad_width)
                self.assertEqual(reset.stdout, "✓ eu-1        SOCKS5 (127.0.0.1:8090)  OK  (142 ms)\n")

        # Watchdog probes must not pass -w or leak timing output to stdout.
        wd = self.watchdog("eu-1", 2)
        self.assertEqual(wd.stdout, "")

    def _kickstart_times(self, name):
        path = self.home / "kickstart-times"
        if not path.exists():
            return []
        label = f"macos-tunnel.tunnel.{name}"
        return [
            int(line.split()[0])
            for line in path.read_text().splitlines()
            if line.endswith(f" {label}")
        ]

    def test_watchdog_backoff_and_restart_limit_validation_and_setup_preservation(self):
        cfg = self.home / "first.conf"
        with cfg.open("a") as out:
            print("WATCHDOG_BACKOFF_INITIAL=60", file=out)
            print("WATCHDOG_BACKOFF_MAX=600", file=out)
            print("WATCHDOG_BACKOFF_RESET=180", file=out)
            print("WATCHDOG_RESTART_LIMIT=3", file=out)
            print("WATCHDOG_RESTART_WINDOW=1200", file=out)
        self.install("tunnel", "first")
        applied = Path(self.jobs()["macos-tunnel.tunnel.first"]["command"][0]).read_text().splitlines()
        for expected in (
            "WATCHDOG_BACKOFF_INITIAL=60",
            "WATCHDOG_BACKOFF_MAX=600",
            "WATCHDOG_BACKOFF_RESET=180",
            "WATCHDOG_RESTART_LIMIT=3",
            "WATCHDOG_RESTART_WINDOW=1200",
        ):
            self.assertIn(expected, applied)

        # Zero is valid for WATCHDOG_BACKOFF_RESET (immediate reset) and WATCHDOG_RESTART_LIMIT (disabled).
        self.tunnel("second", 19081)
        with (self.home / "second.conf").open("a") as out:
            print("WATCHDOG_BACKOFF_RESET=0", file=out)
            print("WATCHDOG_RESTART_LIMIT=0", file=out)
        self.install("tunnel", "second")
        applied2 = Path(self.jobs()["macos-tunnel.tunnel.second"]["command"][0]).read_text().splitlines()
        self.assertIn("WATCHDOG_BACKOFF_RESET=0", applied2)
        self.assertIn("WATCHDOG_RESTART_LIMIT=0", applied2)

        # Invalid settings must be rejected before touching any jobs.
        bad_cases = (
            ("WATCHDOG_BACKOFF_INITIAL=0",),
            ("WATCHDOG_BACKOFF_INITIAL=030",),
            ("WATCHDOG_BACKOFF_MAX=0",),
            ("WATCHDOG_BACKOFF_INITIAL=120", "WATCHDOG_BACKOFF_MAX=60"),
            ("WATCHDOG_BACKOFF_RESET=-1",),
            ("WATCHDOG_BACKOFF_RESET=010",),
            ("WATCHDOG_RESTART_LIMIT=-1",),
            ("WATCHDOG_RESTART_LIMIT=04",),
            ("WATCHDOG_RESTART_WINDOW=0",),
            ("WATCHDOG_RESTART_WINDOW=0900",),
        )
        for lines in bad_cases:
            with self.subTest(lines=lines):
                (self.home / "bad.conf").write_text(
                    "SSH_USER=tunnel\nSSH_SERVER=ssh.example.test\nSOCKS_PORT=19095\n"
                    + "\n".join(lines)
                    + "\n"
                )
                self.make("install-tunnel", "tunnel", "bad", with_config=True, success=False)
                self.assertNotIn("macos-tunnel.tunnel.bad", self.jobs())

        # setup-profile.sh must preserve custom backoff and rate-limit settings on rerun.
        script = str(ROOT / "scripts/setup-profile.sh")
        cfg_dir = self.home / ".config/macos-tunnel"
        cfg_dir.mkdir(parents=True, exist_ok=True)
        keep_cfg = cfg_dir / "keep-wd.conf"
        keep_cfg.write_text(
            "SSH_USER=tunnel\nSSH_SERVER=ssh.example.test\nSSH_KEY_FILE=~/.ssh/id_ed25519\n"
            "SOCKS_PORT=19096\n"
            "WATCHDOG_BACKOFF_INITIAL=60\n"
            "WATCHDOG_BACKOFF_MAX=600\n"
            "WATCHDOG_BACKOFF_RESET=300\n"
            "WATCHDOG_RESTART_LIMIT=3\n"
            "WATCHDOG_RESTART_WINDOW=900\n"
        )
        expected_keep = keep_cfg.read_text()
        rerun = subprocess.run(
            [
                "bash",
                script,
                "--non-interactive",
                "--name",
                "keep-wd",
                "--user",
                "tunnel",
                "--server",
                "ssh.example.test",
                "--socks-port",
                "19096",
                "--no-install",
            ],
            cwd=ROOT,
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )
        self.assertEqual(rerun.returncode, 0, rerun.stdout + rerun.stderr)
        self.assertEqual(keep_cfg.read_text(), expected_keep)

    def test_watchdog_flapping_keeps_exponential_backoff_and_respects_cooldown(self):
        with (self.home / "first.conf").open("a") as out:
            print("WATCHDOG_INTERVAL=10", file=out)
            print("WATCHDOG_FAILURES=2", file=out)
            print("WATCHDOG_BACKOFF_INITIAL=30", file=out)
            print("WATCHDOG_BACKOFF_MAX=120", file=out)
            print("WATCHDOG_BACKOFF_RESET=300", file=out)
            print("WATCHDOG_RESTART_LIMIT=0", file=out)
        self.install("tunnel", "first")

        clock = self.home / "clock"
        clock.write_text("1000")
        seq = self.home / "probes.seq"
        # Cycle 1 (t=1000): fail #1
        # Cycle 2 (t=1010): fail #2 + fallback fail -> restart #1 (cooldown 30s -> 1040, next backoff 60s)
        # Cycle 3 (t=1020): single healthy probe (flapping recovery) -> must NOT reset backoff to 30s!
        # Cycle 4 (t=1030): fail #1
        # Cycle 5 (t=1040): fail #2 + fallback fail -> restart #2 (cooldown 60s -> 1100, next backoff 120s)
        # Cycle 6 (t=1050): single healthy probe inside the 60s cooldown -> must NOT clear cooldown_until
        #                   (clearing cooldown_until in healthy() would trigger an early restart at 1070).
        # Cycles 7..36: continuous failures -> restart #3 at 1100 (cooldown 120s), #4 at 1220,
        # #5 at 1340 (confirming WATCHDOG_BACKOFF_MAX=120 cap).
        seq.write_text(
            "\n".join(["fail", "fail", "fail", "ok", "fail", "fail", "fail", "ok", "fail"]) + "\n"
        )

        self.watchdog(
            "first",
            36,
            FAKE_CLOCK_FILE=str(clock),
            PROBE_SEQUENCE_FILE=str(seq),
        )
        times = self._kickstart_times("first")
        self.assertEqual(times, [1010, 1040, 1100, 1220, 1340])

    def test_watchdog_sustained_health_resets_backoff_and_cooldown(self):
        with (self.home / "first.conf").open("a") as out:
            print("WATCHDOG_INTERVAL=10", file=out)
            print("WATCHDOG_FAILURES=2", file=out)
            print("WATCHDOG_BACKOFF_INITIAL=30", file=out)
            print("WATCHDOG_BACKOFF_MAX=120", file=out)
            print("WATCHDOG_BACKOFF_RESET=60", file=out)
            print("WATCHDOG_RESTART_LIMIT=0", file=out)
        self.install("tunnel", "first")

        clock = self.home / "clock"
        clock.write_text("2000")
        seq = self.home / "probes.seq"
        # t=2000 fail, t=2010 fail+fb fail -> restart #1 (cooldown 30 -> 2040, backoff -> 60)
        # t=2020 fail, t=2030 fail, t=2040 fail+fb fail -> restart #2 (cooldown 60 -> 2100, backoff -> 120)
        # t=2050..2110: 7 healthy probes (60s continuous health >= WATCHDOG_BACKOFF_RESET=60) -> resets backoff to 30!
        # t=2120 fail, t=2130 fail+fb fail -> restart #3 (cooldown 30 -> 2160, NOT 120!)
        # t=2140..2170 continuous fail -> restart #4 at t=2160 (30s after #3, proving backoff reset!)
        probes = (
            ["fail", "fail", "fail"]  # t=2000, 2010 (primary+fallback) -> restart #1
            + ["fail", "fail", "fail", "fail"]  # t=2020, 2030, 2040 (primary+fallback) -> restart #2
            + ["ok"] * 7  # t=2050..2110 (60s sustained health)
            + ["fail"]  # t=2120 onward: continuous failures
        )
        seq.write_text("\n".join(probes) + "\n")

        self.watchdog(
            "first",
            19,
            FAKE_CLOCK_FILE=str(clock),
            PROBE_SEQUENCE_FILE=str(seq),
        )
        times = self._kickstart_times("first")
        self.assertEqual(len(times), 4, f"unexpected restart timestamps: {times}")
        self.assertEqual(times[0], 2010)
        self.assertEqual(times[1], 2040)
        self.assertEqual(times[2], 2130)
        # Restart #4 occurs 30s after #3 (reset to WATCHDOG_BACKOFF_INITIAL=30, not 120s).
        self.assertEqual(times[3] - times[2], 30)

    def test_watchdog_restart_rate_limit_blocks_storm_and_recovers_after_window(self):
        with (self.home / "first.conf").open("a") as out:
            print("WATCHDOG_INTERVAL=10", file=out)
            print("WATCHDOG_FAILURES=2", file=out)
            print("WATCHDOG_BACKOFF_INITIAL=10", file=out)
            print("WATCHDOG_BACKOFF_MAX=20", file=out)
            print("WATCHDOG_BACKOFF_RESET=300", file=out)
            print("WATCHDOG_RESTART_LIMIT=3", file=out)
            print("WATCHDOG_RESTART_WINDOW=200", file=out)
        self.install("tunnel", "first")

        clock = self.home / "clock"
        clock.write_text("3000")
        # 23 cycles = 220 simulated seconds of continuous failure.
        # Restarts #1 (3010), #2 (3030), #3 (3050) consume the 3-in-200s budget.
        # At 3070 backoff expires, rate limit blocks restarts until 3010 + 200 = 3210.
        # At 3210 oldest ages out -> restart #4 succeeds at 3210.
        res = self.watchdog(
            "first",
            23,
            FAKE_CLOCK_FILE=str(clock),
            FAIL_PROBES="all",
        )
        times = self._kickstart_times("first")
        self.assertEqual(times, [3010, 3030, 3050, 3210], res.stdout)
        rate_limit_lines = [
            line for line in res.stdout.splitlines() if "restart rate limit reached" in line
        ]
        self.assertEqual(len(rate_limit_lines), 1, res.stdout)
        self.assertIn("3 in 200s", rate_limit_lines[0])


if __name__ == "__main__":
    unittest.main()
