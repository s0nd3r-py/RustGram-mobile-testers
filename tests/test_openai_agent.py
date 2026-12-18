"""Offline contracts: mocked APIs and shell integration with stub executables only."""
import contextlib
import copy
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import MagicMock, Mock, patch
import urllib.error


ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("openai_agent", ROOT / "scripts/android/openai_agent.py")
agent = importlib.util.module_from_spec(spec)
spec.loader.exec_module(agent)


def response(name, args, call_id="call_1"):
    return {"choices": [{"message": {"role": "assistant", "content": None, "tool_calls": [
        {"id": call_id, "type": "function", "function": {"name": name, "arguments": json.dumps(args)}}]}}]}


def finish(status="COMPLETED", screens=None):
    return {"status": status, "summary": "Onboarding inspected; authenticated areas unavailable.",
            "score": None, "issues": [], "coverage": [
                {"path": "Launch > onboarding", "status": "OBSERVED", "screens": screens or ["01"],
                 "notes": "Visible onboarding only; no verified passing assertion."}]}


class FakeAndroid:
    def __init__(self, out, fail_action=False):
        self.out, self.actions, self.captures = out, [], []
        self.fail_action = fail_action

    def capture(self, number):
        stem = f"{number:02d}"
        self.captures.append(stem)
        png = agent.sample_png()
        (self.out / (stem + ".png")).write_bytes(png)
        (self.out / (stem + ".xml")).write_text('<hierarchy><node bounds="[0,0][64,64]"/></hierarchy>')
        return {"id": stem, "png": png, "width": 64, "height": 64,
                "text": "onboarding at (32,32)", "xml": "<hierarchy/>"}

    def action(self, name, args):
        self.actions.append((name, args))
        if self.fail_action:
            raise subprocess.CalledProcessError(1, ["adb"], stderr="sensitive device data")


class FakeClient:
    def __init__(self, replies):
        self.replies, self.messages = iter(replies), []

    def complete(self, messages, tool_defs=None):
        self.messages.append(copy.deepcopy(messages))
        item = next(self.replies)
        if isinstance(item, Exception):
            raise item
        return item


class AgentTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.out = agent.output_dir(self.root, "rg01-login")
        self.persona = {"id": "rg01-login", "goal": "Explore onboarding", "locale": "ru-RU",
                        "device": {"name": "Configured device"}}
        self.public = io.StringIO()
        self.redirect = contextlib.redirect_stdout(self.public)
        self.redirect.__enter__()
        self.addCleanup(self.redirect.__exit__, None, None, None)

    def run_loop(self, replies, limit=3, android=None):
        android = android or FakeAndroid(self.out)
        client = FakeClient(replies)
        code = agent.run_agent(client, android, self.persona, "RustGram scoped brief", limit)
        return code, android, client

    def report(self):
        return json.loads((self.out / "findings.json").read_text())

    def test_vision_payload_fixed_endpoint_model_and_tool_protocol(self):
        opener = MagicMock()
        http = opener.open.return_value.__enter__.return_value
        http.read.return_value = json.dumps(response("back", {})).encode()
        client = agent.Client("offline-placeholder", opener=opener)
        message = agent.vision_message(agent.sample_png(), "Persona goal")
        answer = client.complete([message])
        request = opener.open.call_args.args[0]
        payload = json.loads(request.data)
        self.assertEqual(request.full_url, "https://sub.omniai.cc/v1/chat/completions")
        self.assertEqual(request.get_header("User-agent"), "OpenAI/Python")
        self.assertEqual(payload["model"], "gpt-6.1-sol")
        self.assertEqual(payload["tool_choice"], "required")
        self.assertFalse(payload["parallel_tool_calls"])
        self.assertFalse(payload["store"])
        self.assertEqual({t["function"]["name"] for t in payload["tools"]}, agent.ACTIONS)
        image = payload["messages"][0]["content"][1]["image_url"]["url"]
        self.assertTrue(image.startswith("data:image/png;base64,"))
        self.assertEqual(agent.parse_call(answer)[:2], ("back", {}))
        self.assertEqual(opener.open.call_args.kwargs["timeout"], 60)

    def test_parser_rejects_plain_text_multi_calls_bad_json_and_shell(self):
        multiple = response("back", {})
        multiple["choices"][0]["message"]["tool_calls"] *= 2
        malformed = response("tap", {})
        malformed["choices"][0]["message"]["tool_calls"][0]["function"]["arguments"] = "{"
        for value in ({"choices": [{"message": {"content": "PASS"}}]}, multiple, malformed,
                      response("shell", {"command": "anything"}), response("back", []), {}):
            with self.subTest(value=value), self.assertRaises(agent.AgentError):
                agent.parse_call(value)

    def test_invalid_actions_rejected_before_device_execution(self):
        invalid = [("tap", {"x": -1, "y": 0}), ("tap", {"x": True, "y": 1}),
                   ("tap", {"x": 64, "y": 1}), ("tap", {"x": 1, "y": 1, "shell": "x"}),
                   ("swipe", {"x1": 0, "y1": 0, "x2": 1, "y2": 64, "duration_ms": 400}),
                   ("swipe", {"x1": 0, "y1": 0, "x2": 1, "y2": 1, "duration_ms": 2001}),
                   ("wait", {"duration_ms": 5001}), ("wait", {"duration_ms": 0}),
                   ("type", {"text": "x" * 501}), ("type", {"text": "\0"}),
                   ("back", {"command": "echo"}), ("relaunch", {"app_id": "other"})]
        for name, args in invalid:
            with self.subTest(name=name, args=args), self.assertRaises(agent.AgentError):
                agent.validate_action(name, args, 64, 64)
        code, android, _ = self.run_loop([response("tap", {"x": 64, "y": 0})])
        self.assertEqual(code, 1)
        self.assertEqual(android.actions, [])
        self.assertEqual(self.report()["status"], "BLOCKED")

    def test_actions_valid_at_exact_limits(self):
        for name, args in [("tap", {"x": 63, "y": 63}), ("wait", {"duration_ms": 5000}),
                           ("type", {"text": "x" * 500}), ("type", {"text": ""}),
                           ("relaunch", {}), ("back", {})]:
            agent.validate_action(name, args, 64, 64)

    def test_only_selected_persona_is_sent_and_brief_is_included(self):
        rows = [dict(self.persona, platform="android"), {"id": "rg02", "goal": "DO_NOT_SEND_OTHER_GOAL"}]
        (self.root / "personas.json").write_text(json.dumps(rows))
        selected = agent.load_persona(self.root, "rg01-login")
        self.assertEqual(selected["goal"], self.persona["goal"])
        code, _, client = self.run_loop([response("finish", finish())])
        self.assertEqual(code, 0)
        text = json.dumps(client.messages)
        self.assertIn("Explore onboarding", text)
        self.assertIn("RustGram scoped brief", text)
        self.assertNotIn("DO_NOT_SEND_OTHER_GOAL", text)

    def test_success_captures_after_each_action_and_sends_tool_result(self):
        code, android, client = self.run_loop([
            response("tap", {"x": 12, "y": 30}), response("back", {}, "call_2"),
            response("finish", finish(screens=["02", "03"]), "call_3")])
        self.assertEqual(code, 0)
        self.assertEqual(android.captures, ["01", "02", "03"])
        self.assertEqual(len(android.actions), 2)
        self.assertEqual(self.report()["actions"], 2)
        self.assertEqual(self.report()["status"], "COMPLETED")
        self.assertTrue((self.out / "report.md").exists())
        self.assertTrue((self.out / "coverage.md").exists())
        self.assertIn("ASCII", (self.out / "report.md").read_text())
        self.assertIn("40 characters", (self.out / "report.md").read_text())
        tool_result = next(m for m in client.messages[1] if m["role"] == "tool")
        self.assertEqual(tool_result["tool_call_id"], "call_1")
        self.assertEqual(json.loads(tool_result["content"])["screenshot"], "02")

    def test_image_history_is_capped_and_navigation_ledger_remains(self):
        replies = [response("back", {}, f"call_{i}") for i in range(5)] + [response("finish", finish())]
        code, _, client = self.run_loop(replies, limit=5)
        self.assertEqual(code, 0)
        for messages in client.messages:
            images = [part for m in messages if isinstance(m.get("content"), list)
                      for part in m["content"] if part["type"] == "image_url"]
            self.assertLessEqual(len(images), 2)
        latest = client.messages[-1][-1]["content"][0]["text"]
        self.assertIn('"before": "01"', latest)
        self.assertIn('"before": "05"', latest)

    def test_budget_exhaustion_is_incomplete_with_nonzero_exit(self):
        code, android, _ = self.run_loop([response("back", {}), response("back", {})], limit=1)
        self.assertEqual(code, 1)
        self.assertEqual(len(android.actions), 1)
        self.assertEqual(android.captures, ["01", "02"])
        self.assertEqual(self.report()["status"], "BLOCKED")
        self.assertIn("action_limit", self.report()["summary"])
        self.assertIsNone(self.report()["score"])

    def test_finish_allowed_at_budget_boundary(self):
        code, android, _ = self.run_loop([response("back", {}), response("finish", finish())], limit=1)
        self.assertEqual(code, 0)
        self.assertEqual(len(android.actions), 1)

    def test_action_failure_still_captures_and_writes_sanitized_report(self):
        code, android, _ = self.run_loop([response("back", {})], android=FakeAndroid(self.out, True))
        self.assertEqual(code, 1)
        self.assertEqual(android.captures, ["01", "02"])
        self.assertEqual(self.report()["actions"], 1)
        self.assertNotIn("sensitive", (self.out / "report.md").read_text() + self.public.getvalue())

    def test_api_failure_is_blocked_with_report(self):
        code, android, _ = self.run_loop([agent.AgentError("api_http_failure")])
        self.assertEqual(code, 1)
        self.assertEqual(android.actions, [])
        self.assertIn("api_http_failure", self.report()["summary"])

    def test_finish_rejects_fake_evidence_unknown_keys_and_pass_claims(self):
        android = FakeAndroid(self.out)
        android.capture(1)
        variants = [finish(screens=["99"]), dict(finish(), arbitrary_file="../other"),
                    dict(finish(), status="PASS")]
        passed = finish()
        passed["coverage"][0]["status"] = "PASS"
        variants.append(passed)
        empty = finish()
        empty["coverage"][0]["screens"] = []
        variants.append(empty)
        for value in variants:
            with self.subTest(value=value), self.assertRaises(agent.AgentError):
                agent.validate_finish(value, {"01"}, self.out)
        (self.out / "01.png").unlink()
        with self.assertRaises(OSError):
            agent.validate_finish(finish(), {"01"}, self.out)

    def test_scoped_output_rejects_traversal_and_symlinks(self):
        for name in ("../rg02", "/absolute", "", "a/b", ".", ".."):
            with self.subTest(name=name), self.assertRaises(agent.AgentError):
                agent.output_dir(self.root, name)
        outside = self.root / "outside"
        outside.mkdir()
        (self.out.parent / "rg02").symlink_to(outside, target_is_directory=True)
        with self.assertRaises(agent.AgentError):
            agent.output_dir(self.root, "rg02")
        (self.out / "report.md").symlink_to(outside / "report.md")
        with self.assertRaises(agent.AgentError):
            agent.write_reports(self.out, self.persona, finish(), 0, {"01"})
        self.assertFalse((outside / "report.md").exists())
        self.assertFalse((self.out / "findings.json").exists())

    def test_http_errors_saved_privately_and_only_status_printed(self):
        opener = Mock()
        opener.open.side_effect = urllib.error.HTTPError(agent.ENDPOINT, 403, "SECRET error message", {},
                                                         io.BytesIO(b'{"error":"SECRET provider body"}'))
        client = agent.Client("offline-placeholder", private_dir=self.out, opener=opener)
        with self.assertRaisesRegex(agent.AgentError, "api_http_failure"):
            client.complete([])
        self.assertEqual(opener.open.call_count, 1)
        self.assertIn("status=403", self.public.getvalue())
        self.assertNotIn("SECRET", self.public.getvalue())
        error = json.loads((self.out / "api-error.json").read_text())
        self.assertEqual(error["status"], 403)
        self.assertIn("SECRET provider body", error["body"])
        self.assertEqual((self.out / "api-error.json").stat().st_mode & 0o777, 0o600)

    def test_transient_retries_are_bounded(self):
        opener = Mock()
        opener.open.side_effect = urllib.error.URLError("SECRET address")
        with patch.object(agent.time, "sleep") as sleep:
            with self.assertRaisesRegex(agent.AgentError, "api_transport_failure"):
                agent.Client("offline-placeholder", opener=opener).complete([])
        self.assertEqual(opener.open.call_count, 3)
        self.assertEqual(sleep.call_count, 2)
        self.assertNotIn("SECRET", self.public.getvalue())

    def test_redirects_are_rejected(self):
        with self.assertRaises(urllib.error.HTTPError):
            agent.NoRedirect().redirect_request(Mock(full_url=agent.ENDPOINT), None, 302, "", {},
                                                 "https://other.invalid")

    def test_preflight_requires_vision_and_two_tool_calls(self):
        client = FakeClient([response("finish", {"color": "red"}), response("finish", {"color": "red"})])
        self.assertEqual(agent.preflight(client), 0)
        self.assertEqual(len(client.messages), 2)
        self.assertIn("image_url", json.dumps(client.messages[0]))
        self.assertIn('"role": "tool"', json.dumps(client.messages[1]))
        for replies in ([response("finish", {"color": "blue"})],
                        [{"choices": [{"message": {"content": "red"}}]}],
                        [response("finish", {"color": "red"}), response("finish", {"color": "blue"})]):
            self.assertEqual(agent.preflight(FakeClient(replies)), 1)

    def test_command_execution_uses_lists_existing_type_helper_and_fixed_app(self):
        android = agent.Android(self.root, self.out)
        with patch.object(android, "run", return_value=None) as run, patch.object(agent.time, "sleep") as sleep:
            text = '$(touch secret); `anything` "quoted"'
            android.action("type", {"text": text})
            command = run.call_args.args[0]
            self.assertEqual(command, [agent.sys.executable, str(self.root / "scripts/android/type.py"), text])
            self.assertNotIn("ECR_ACTION_LOG", run.call_args.args[1])
            android.action("relaunch", {})
            self.assertEqual(run.call_args.args[0][1:5], ["shell", "monkey", "-p", agent.APP_ID])
            android.action("wait", {"duration_ms": 5000})
            sleep.assert_called_once_with(5)
        trace = android.log.read_text()
        self.assertIn("0\ttype\t", trace)
        self.assertIn("0\tadb\tshell\tmonkey\t-p\t" + agent.APP_ID, trace)

    def test_capture_uses_screen_helper_and_validates_saved_artifacts(self):
        android = agent.Android(self.root, self.out)
        def capture(command):
            self.assertEqual(command[1], str(self.root / "scripts/android/screen.py"))
            (self.out / "01.png").write_bytes(agent.sample_png())
            (self.out / "01.xml").write_text('<hierarchy><node bounds="[0,0][64,64]"/></hierarchy>')
            return Mock(stdout="screenshot: x (screen 64x64; image is half size: multiply positions read on it by 2)")
        with patch.object(android, "run", side_effect=capture):
            screen = android.capture(1)
        self.assertEqual((screen["width"], screen["height"]), (64, 64))
        self.assertEqual(screen["id"], "01")
        with self.assertRaisesRegex(agent.AgentError, "existing_run_artifacts"):
            android.capture(1)

    def test_main_setup_failure_writes_blocked_report_without_network(self):
        (self.root / "personas.json").write_text(json.dumps([self.persona]))
        with patch.object(agent, "ROOT", self.root), patch.dict(agent.os.environ, {}, clear=True), \
                patch.object(agent.urllib.request, "build_opener") as opener:
            self.assertEqual(agent.main(["--persona", "rg01-login"]), 1)
        opener.assert_not_called()
        self.assertEqual(self.report()["status"], "BLOCKED")
        self.assertIn("missing_api_key", self.report()["summary"])

    def test_invalid_limit_stops_before_device_or_api(self):
        (self.root / "personas.json").write_text(json.dumps([self.persona]))
        with patch.object(agent, "ROOT", self.root), \
                patch.dict(agent.os.environ, {"LLM_API_KEY": "offline-placeholder"}, clear=True), \
                patch.object(agent, "Client") as client, patch.object(agent, "Android") as android:
            self.assertEqual(agent.main(["--persona", "rg01-login", "--max-actions", "201"]), 1)
        android.assert_not_called()
        client.return_value.complete.assert_not_called()
        self.assertEqual(self.report()["status"], "BLOCKED")

    def test_shell_failure_reporting_needs_no_key_and_makes_no_requests(self):
        (self.root / "personas.json").write_text(json.dumps([self.persona]))
        with patch.object(agent, "ROOT", self.root), patch.dict(agent.os.environ, {}, clear=True), \
                patch.object(agent, "Client") as client:
            code = agent.main(["--persona", "rg01-login", "--record-failure", "install_failure"])
        self.assertEqual(code, 1)
        client.assert_not_called()
        self.assertEqual(self.report()["status"], "BLOCKED")
        self.assertIn("install_failure", self.report()["summary"])


FAKE_ADB = r'''
import json, os, signal, sys, time
from pathlib import Path
a = sys.argv[1:]
root = Path.cwd()
with open(os.environ["EVENTS"], "a") as f:
    f.write(json.dumps(["adb", *a]) + "\n")
mode = os.environ.get("FAIL_MODE", "")
if a[:2] == ["shell", "getprop"]:
    print("en-US" if a[-1] == "persist.sys.locale" else "1")
elif a[:2] == ["logcat", "-b"]:
    if "-d" in a:
        print("private snapshot")
    else:
        if mode == "logcat":
            sys.exit(3)
        print("continuous bytes preserved before screen.py clears buffers", flush=True)
        (root / "stream-ready").touch()
        while True:
            signal.pause()
elif a and a[0] == "install":
    if mode == "install":
        print("private installation failure", file=sys.stderr)
        sys.exit(8)
elif a[:2] == ["shell", "monkey"]:
    if mode == "launch":
        sys.exit(6)
elif a[:2] == ["shell", "pidof"]:
    if mode == "pid":
        sys.exit(1)
    print("1234")
elif a[:3] == ["shell", "wm", "size"]:
    print("Physical size: 1080x1920")
elif a[:2] == ["shell", "screenrecord"]:
    (root / "record-start").write_text(a[-1])
    for _ in range(200):
        if (root / "record-stop").exists():
            break
        time.sleep(0.01)
elif a[:3] == ["shell", "pkill", "-INT"]:
    (root / "record-stop").touch()
elif a[:3] == ["shell", "ls", "/data/local/tmp/"]:
    if (root / "record-start").exists():
        print(Path((root / "record-start").read_text()).name)
elif a[:1] == ["pull"]:
    (Path(a[2]) / Path(a[1]).name).write_bytes(b"fake recording")
elif a[:2] == ["exec-out", "screencap"]:
    sys.stdout.buffer.write(b"mock terminal screenshot")
elif a[:2] == ["exec-out", "cat"]:
    print("<hierarchy/>")
'''

FAKE_PYTHON = r'''
import importlib.util, json, os, subprocess, sys, time
from pathlib import Path
a = sys.argv[1:]
with open(os.environ["EVENTS"], "a") as f:
    f.write(json.dumps(["python3", *a]) + "\n")
if a[0] == "scripts/android/openai_agent.py":
    if "--record-failure" in a:
        spec = importlib.util.spec_from_file_location("agent", a[0])
        agent = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(agent)
        sys.exit(agent.main(a[1:]))
    if os.environ.get("RECORD_VIDEO") == "true":
        for _ in range(100):
            if Path("record-start").exists():
                break
            time.sleep(0.01)
    # Simulate screen.py's buffer clear, without losing the continuous file.
    subprocess.run(["adb", "logcat", "-c"], check=True)
    if os.environ.get("AGENT_DELAY"):
        Path("agent-active").touch()
        time.sleep(float(os.environ["AGENT_DELAY"]))
    print("private loop detail")
    sys.exit(int(os.environ.get("AGENT_EXIT", "0")))
'''


@unittest.skipUnless(shutil.which("bash"), "bash unavailable")
class ShellRunnerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        scripts = self.root / "scripts/android"
        scripts.mkdir(parents=True)
        for name in ("run_agent.sh", "openai_agent.py"):
            shutil.copyfile(ROOT / "scripts/android" / name, scripts / name)
        (self.root / "personas.json").write_text(json.dumps([
            {"id": "rg01-login", "goal": "Onboarding", "platform": "android"}]))
        self.events = self.root / "events.jsonl"
        self.events.touch()
        self.executable("adb", FAKE_ADB)
        self.executable("python3", FAKE_PYTHON)
        self.executable("sleep", '''
import sys, time
from pathlib import Path
if sys.argv[1] == "1":
    for _ in range(100):
        if Path("stream-ready").exists(): break
        time.sleep(0.01)
''')
        self.executable("claude", '''
import json, os, sys
with open(os.environ["EVENTS"], "a") as f: f.write(json.dumps(["claude"]) + "\\n")
sys.exit(9)
''')
        # Any accidental sourcing on the OpenAI path becomes visible in events.
        (self.root / "scripts/llm_env.sh").write_text(
            "printf '[\"anthropic_source\"]\\n' >> \"$EVENTS\"\n"
            "export AGENT_TOOLS=stub AGENT_SYSTEM_PROMPT=stub\n")
        self.env = {"PATH": str(self.bin) + os.pathsep + str(Path(sys.executable).parent) + os.pathsep + os.defpath,
                    "PERSONA": "rg01-login", "AGENT_BACKEND": "openai", "APP_ID": agent.APP_ID,
                    "BLOCK_HOSTS": "", "LOCALE": "en-US", "DEVICE": "stub", "GEO": "0,0",
                    "ANDROID_HOME": str(self.root / "no-sdk"), "EVENTS": str(self.events), "BRIEF": "stub"}
        # Termux command wrappers need these runtime paths; never inherit API keys.
        for key in ("LD_PRELOAD", "LD_LIBRARY_PATH", "PREFIX", "TMPDIR"):
            if key in os.environ:
                self.env[key] = os.environ[key]
        self.out = self.root / "results/rg01-login"

    def executable(self, name, body):
        path = self.bin / name
        path.write_text("#!" + sys.executable + "\n" + body)
        path.chmod(0o755)

    def run_shell(self, **env):
        return subprocess.run([shutil.which("bash"), "scripts/android/run_agent.sh"], cwd=self.root,
                              env=dict(self.env, **env), capture_output=True, text=True, timeout=20)

    def read_events(self):
        return [json.loads(line) for line in self.events.read_text().splitlines()]

    def test_openai_branch_skips_anthropic_and_preserves_loop_exit_and_recording(self):
        run = self.run_shell(AGENT_EXIT="7", RECORD_VIDEO="true")
        self.assertEqual(run.returncode, 7, run.stdout + run.stderr)
        events = self.read_events()
        self.assertNotIn(["anthropic_source"], events)
        self.assertNotIn(["claude"], events)
        stream = events.index(["adb", "logcat", "-b", "all", "-v", "threadtime"])
        install = next(i for i, e in enumerate(events) if e[:2] == ["adb", "install"])
        launch = next(i for i, e in enumerate(events) if e[:3] == ["adb", "shell", "monkey"])
        self.assertLess(stream, install)
        self.assertLess(stream, launch)
        self.assertIn(["adb", "logcat", "-c"], events)
        self.assertIn("continuous bytes preserved", (self.out / "logcat-continuous.txt").read_text())
        self.assertTrue((self.out / "logcat-after.txt").exists())
        self.assertTrue((self.out / "runner-final.png").exists())
        self.assertTrue((self.out / "runner-final.xml").exists())
        self.assertTrue((self.root / "record-stop").exists())
        self.assertEqual(len(list((self.out / "video").glob("*.mp4"))), 1)
        self.assertNotIn("private loop detail", run.stdout + run.stderr)
        report = json.loads((self.out / "findings.json").read_text())
        self.assertEqual(report["status"], "BLOCKED")
        self.assertIn("runner_failure", report["summary"])

    def test_failed_install_never_runs_agent_and_writes_blockage(self):
        run = self.run_shell(FAIL_MODE="install")
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        events = self.read_events()
        installs = [e for e in events if e[:2] == ["adb", "install"]]
        self.assertEqual(len(installs), 2)
        self.assertFalse(any(e[:3] == ["adb", "shell", "monkey"] for e in events))
        self.assertFalse(any(e[:2] == ["python3", "scripts/android/openai_agent.py"] and
                             "--record-failure" not in e for e in events))
        report = json.loads((self.out / "findings.json").read_text())
        self.assertEqual(report["status"], "BLOCKED")
        self.assertIn("install_failure", report["summary"])
        self.assertTrue((self.out / "logcat-after.txt").exists())

    def test_launch_command_failure_never_runs_agent(self):
        run = self.run_shell(FAIL_MODE="launch")
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        report = json.loads((self.out / "findings.json").read_text())
        self.assertIn("cold_launch_failure", report["summary"])
        self.assertFalse(any(e[:2] == ["python3", "scripts/android/openai_agent.py"] and
                             "--record-failure" not in e for e in self.read_events()))

    def test_zero_launch_exit_without_live_process_is_failure(self):
        run = self.run_shell(FAIL_MODE="pid")
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        report = json.loads((self.out / "findings.json").read_text())
        self.assertIn("cold_launch_failure", report["summary"])

    def test_existing_claude_branch_keeps_its_setup_and_propagates_exit(self):
        run = self.run_shell(AGENT_BACKEND="claude")
        self.assertEqual(run.returncode, 9, run.stdout + run.stderr)
        events = self.read_events()
        self.assertIn(["anthropic_source"], events)
        self.assertIn(["claude"], events)
        self.assertFalse(any(e[:2] == ["python3", "scripts/android/openai_agent.py"] for e in events))

    def test_successful_stub_agent_exits_zero_and_stops_continuous_reader(self):
        run = self.run_shell(AGENT_EXIT="0")
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertIn("exit=0", run.stdout)
        self.assertTrue((self.out / "logcat-after.txt").exists())
        self.assertFalse(any("--record-failure" in e for e in self.read_events()))

    def test_dead_logcat_reader_blocks_before_install(self):
        run = self.run_shell(FAIL_MODE="logcat")
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertFalse(any(e[:2] == ["adb", "install"] for e in self.read_events()))
        report = json.loads((self.out / "findings.json").read_text())
        self.assertIn("logcat_failure", report["summary"])

    def test_term_trap_stops_recording_and_saves_failure_evidence(self):
        process = subprocess.Popen([shutil.which("bash"), "scripts/android/run_agent.sh"], cwd=self.root,
                                   env=dict(self.env, RECORD_VIDEO="true", AGENT_DELAY="0.5"),
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            deadline = time.monotonic() + 10
            while not (self.root / "agent-active").exists() and time.monotonic() < deadline:
                if process.poll() is not None:
                    break
                time.sleep(0.01)
            self.assertTrue((self.root / "agent-active").exists())
            process.send_signal(signal.SIGTERM)
            stdout, stderr = process.communicate(timeout=10)
            self.assertEqual(process.returncode, 143, stdout + stderr)
            self.assertTrue((self.root / "record-stop").exists())
            self.assertTrue((self.out / "runner-final.xml").exists())
            self.assertTrue((self.out / "logcat-after.txt").exists())
            self.assertEqual(len(list((self.out / "video").glob("*.mp4"))), 1)
            report = json.loads((self.out / "findings.json").read_text())
            self.assertIn("runner_interrupted", report["summary"])
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate(timeout=5)


if __name__ == "__main__":
    unittest.main()
