#!/usr/bin/env python3
"""Exercise the real backup shell against isolated Docker, systemd and ZFS state."""

import json
import os
import shutil
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import unittest

PREPARE, BASH = sys.argv[1:3]
del sys.argv[1:3]
UNIT_TO_NAME = {
    "docker-paperless_webserver.service": "paperless_webserver",
    "docker-paperless_postgres.service": "paperless_postgres",
    "docker-paperless_broker.service": "paperless_broker",
    "docker-paperless_tika.service": "paperless_tika",
    "docker-paperless_gotenberg.service": "paperless_gotenberg",
}

# Each intercepted command updates shared JSON state and records transaction ordering.
STUB = r'''
import json, os, signal, sys, time
from pathlib import Path
state_file = Path(os.environ["TEST_STATE"])
state = json.loads(state_file.read_text())
args = sys.argv[1:]
command = Path(sys.argv[0]).name
scenario = os.environ.get("TEST_SCENARIO", "success")
code = 0
output = ""
interrupt = False
state["events"].append([command, *args])

UNIT_TO_NAME = {
    "docker-paperless_webserver.service": "paperless_webserver",
    "docker-paperless_postgres.service": "paperless_postgres",
    "docker-paperless_broker.service": "paperless_broker",
    "docker-paperless_tika.service": "paperless_tika",
    "docker-paperless_gotenberg.service": "paperless_gotenberg",
}

def container(name):
    for item in state["containers"]:
        if item["name"] == name:
            return item
    raise ValueError(f"missing container: {name}")

try:
    if command == "systemctl":
        op = args[0]
        units = [a for a in args[1:] if not a.startswith("-")]
        if op == "is-active":
            unit = units[0]
            if unit == "paperless.target":
                code = 0 if state["target_active"] else 3
            else:
                code = 0 if container(UNIT_TO_NAME[unit])["running"] else 3
        elif op == "stop":
            for unit in units:
                if unit == "paperless.target":
                    state["target_active"] = False
                else:
                    cname = UNIT_TO_NAME[unit]
                    if scenario == "stop-webserver-fails" and cname == "paperless_webserver":
                        code = 1
                    elif scenario == "stop-deps-fails" and cname == "paperless_broker":
                        code = 1
                    else:
                        container(cname)["running"] = False
                        if scenario == "interrupted-stop" and cname == "paperless_webserver":
                            interrupt = True
        elif op == "start":
            for unit in units:
                if unit == "paperless.target":
                    state["target_active"] = True
                else:
                    cname = UNIT_TO_NAME[unit]
                    state["resumed"] = True
                    if scenario == "resume-fails" and cname == "paperless_webserver" and not state.get("resume_failed"):
                        state["resume_failed"] = True
                        code = 1
                    else:
                        if cname == "paperless_webserver":
                            assert all(other["running"] for other in state["containers"] if other["name"] != "paperless_webserver")
                        container(cname)["running"] = True
        else:
            raise ValueError(f"unexpected systemctl command: {op}")
    elif command == "docker":
        if args[0] == "inspect":
            item = container(args[-1])
            template = args[args.index("--format") + 1]
            if template == "{{.State.Running}}":
                output = str(item["running"]).lower()
            elif ".State.Health" in template:
                output = "healthy" if item["running"] else "starting"
                if scenario == "unhealthy-resume" and state["resumed"] and item["name"] == "paperless_webserver":
                    output = "unhealthy"
                if scenario == "partial-dependency-unhealthy" and state.get("dump_quiesced") and item["name"] == "paperless_postgres":
                    output = "unhealthy"
            else:
                raise ValueError(f"unexpected docker inspect format: {template}")
        else:
            raise ValueError(f"unexpected docker command: {args[0]}")
    elif command == "zfs":
        if args[0] == "list":
            code = 0 if state["snapshot"] else 1
        elif args[0] == "snapshot":
            state["snapshot_quiesced"] = (not state["target_active"]) and (not any(item["running"] for item in state["containers"]))
            if scenario == "snapshot-fails":
                code = 1
            else:
                state["snapshot"] = True
                if scenario == "snapshot-fails-after":
                    code = 1
        elif args[0] == "destroy":
            state["snapshot"] = False
        else:
            raise ValueError(f"unexpected zfs command: {args[0]}")
    elif command == "paperless-logical-under-test":
        if scenario == "dump-hangs":
            time.sleep(5)
        state["dump_quiesced"] = not container("paperless_webserver")["running"]
        assert container("paperless_postgres")["running"]
        if scenario in ("dump-fails", "partial-dependency-unhealthy", "partial-dependency-stopped"):
            code = 1
            if scenario == "partial-dependency-stopped":
                container("paperless_postgres")["running"] = False
        elif scenario == "unhealthy-deps-on-dump":
            container("paperless_postgres")["running"] = False
    elif command == "paperless-health-under-test":
        assert all(item["running"] for item in state["containers"])
        if scenario == "post-health-fails" and state["resumed"]:
            code = 1
    elif command in ("flock", "sleep"):
        pass
    else:
        raise ValueError(f"unexpected command: {command}")
except (ValueError, KeyError, AssertionError) as exc:
    code = 98
    print(f"invalid simulated operation: {exc}", file=sys.stderr)
state_file.write_text(json.dumps(state))
if interrupt:
    os.kill(int(os.environ["TEST_SHELL_PID"]), signal.SIGTERM)
if output:
    print(output)
sys.exit(code)
'''


class BackupTransaction(unittest.TestCase):
    def run_prepare(self, scenario="success"):
        with tempfile.TemporaryDirectory(prefix="paperless-backup-") as directory:
            root = Path(directory)
            containers = [{"name": name, "running": True} for name in UNIT_TO_NAME.values()]
            state = {
                "target_active": True,
                "snapshot": False,
                "resumed": False,
                "containers": containers,
                "events": [],
            }
            state_file = root / "state.json"
            state_file.write_text(json.dumps(state))
            bin_dir = root / "bin"
            bin_dir.mkdir()
            for command in (
                "docker",
                "systemctl",
                "zfs",
                "flock",
                "sleep",
                "paperless-logical-under-test",
                "paperless-health-under-test",
            ):
                executable = bin_dir / command
                executable.write_text(f"#!{sys.executable}\n" + STUB)
                executable.chmod(0o755)
            if scenario == "dump-hangs":
                deadline = bin_dir / "timeout"
                deadline.write_text(
                    f"#!{sys.executable}\nimport os, sys\n"
                    "args = sys.argv[1:]\n"
                    "if args[-1] == 'paperless-logical-under-test':\n"
                    "    assert args[:2] == ['--kill-after=30', '900']\n"
                    "    args[:2] = ['--kill-after=1', '0.1']\n"
                    f"os.execv({shutil.which('timeout')!r}, ['timeout', *args])\n"
                )
                deadline.chmod(0o755)
            environment = dict(
                os.environ,
                PATH=str(bin_dir) + os.pathsep + os.environ["PATH"],
                TEST_STATE=str(state_file),
                TEST_SCENARIO=scenario,
                PAPERLESS_MAINTENANCE_LOCK=str(root / "lock"),
            )
            if scenario == "post-snapshot-fails":
                environment["PAPERLESS_BACKUP_TEST_FAIL_AFTER_SNAPSHOT"] = "1"
            result = subprocess.run(
                [BASH, "-c", 'export TEST_SHELL_PID=$$; exec "$@"', "test", BASH, "-euo", "pipefail", PREPARE],
                env=environment,
                capture_output=True,
                text=True,
                timeout=45,
            )
            final = json.loads(state_file.read_text())
            self.assertNotIn("invalid simulated operation", result.stderr, result.stderr)
            return result, final

    def assert_recovered(self, state):
        self.assertTrue(all(item["running"] for item in state["containers"]))
        self.assertFalse(state["snapshot"])

    def test_dump_and_snapshot_have_quiesced_writers(self):
        result, state = self.run_prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(state["dump_quiesced"], "logical dump must follow application writer shutdown")
        self.assertTrue(state["snapshot_quiesced"], "snapshot requires every container and target stopped")
        self.assertTrue(state["target_active"])
        self.assertTrue(all(item["running"] for item in state["containers"]))
        self.assertTrue(state["snapshot"])

    def test_failures_recover_services_and_clean_snapshot(self):
        for scenario in (
            "stop-webserver-fails",
            "stop-deps-fails",
            "dump-fails",
            "snapshot-fails",
            "snapshot-fails-after",
            "post-snapshot-fails",
            "resume-fails",
            "unhealthy-resume",
            "post-health-fails",
            "interrupted-stop",
        ):
            with self.subTest(scenario=scenario):
                result, state = self.run_prepare(scenario)
                self.assertNotEqual(result.returncode, 0)
                if scenario not in ("resume-fails", "unhealthy-resume"):
                    self.assert_recovered(state)
                self.assertFalse(state["snapshot"])

    def test_dump_timeout_recovers_writer(self):
        result, state = self.run_prepare("dump-hangs")
        self.assertEqual(result.returncode, 124)
        self.assert_recovered(state)

    def test_partial_stop_recovery_checks_untouched_dependencies(self):
        for scenario in ("partial-dependency-unhealthy", "partial-dependency-stopped"):
            with self.subTest(scenario=scenario):
                result, state = self.run_prepare(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(state["containers"][0]["running"])
                self.assertFalse(
                    any(
                        event[:2] == ["systemctl", "start"] and "docker-paperless_webserver.service" in event
                        for event in state["events"]
                    )
                )
                self.assertFalse(state["snapshot"])


if __name__ == "__main__":
    unittest.main()
