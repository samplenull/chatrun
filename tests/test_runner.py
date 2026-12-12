import importlib.util
import json
import os
import subprocess
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[1] / "workflow/ChatRun.alfredui/runner.py"
spec = importlib.util.spec_from_file_location("runner", SOURCE)
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        self.cwd = self.root / "project"
        self.cwd.mkdir()
        data = self.root / "data"
        self.env = patch.dict(os.environ, {"alfred_workflow_data": str(data)})
        self.env.start()
        self.config = patch.multiple(runner, ROOT=data, RUNS=data / "runs", SHELL="/bin/zsh" if Path("/bin/zsh").exists() else "/bin/bash")
        self.config.start()
        runner.execute("switch", [str(self.cwd), "", "0", ""])

    def tearDown(self):
        # Clean up a still-running test even after an assertion failure.
        with runner.locked() as state:
            ident = runner.active_run(state)
        if ident:
            runner.execute("cancel", [ident])
            self.wait(ident)
        self.config.stop()
        self.env.stop()
        self.temp.cleanup()

    def revision(self):
        with runner.locked() as state:
            return str(runner.draft(state, str(self.cwd))["revision"])

    def start(self, text, confirm=""):
        return runner.execute("start", [str(self.cwd), self.revision(), text, confirm, str(self.cwd)])

    def wait(self, ident):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            with runner.locked() as state:
                active = runner.active_run(state)
            if not active:
                return runner.metadata(runner.run_dir(ident))
            time.sleep(.05)
        self.fail("Worker did not finish")

    def test_multiline_cwd_and_failure(self):
        text = 'value="hello world"\nprintf "%s\\n" "$value"\npwd\nprintf "stderr\\n" >&2\nexit 7\nprintf "not reached"'
        response = self.start(text)
        ident = response["variables"]["view_run"]
        result = self.wait(ident)
        self.assertEqual(result["exit_code"], 7)
        self.assertEqual(result["status"], "failed")
        output = (runner.run_dir(ident) / "output.log").read_text()
        self.assertIn("hello world\n", output)
        self.assertIn(str(self.cwd.resolve()), output)
        self.assertIn("stderr\n", output)
        self.assertNotIn("not reached", output)
        self.assertEqual((runner.run_dir(ident) / "script.sh").read_text(), text)

    def test_fail_fast_and_pipefail(self):
        ident = self.start("false | true\nprintf 'not reached'")["variables"]["view_run"]
        self.assertNotEqual(self.wait(ident)["exit_code"], 0)
        self.assertNotIn("not reached", (runner.run_dir(ident) / "output.log").read_text())

    def test_full_log_preview_is_bounded(self):
        ident = self.start("head -c 100000 /dev/zero | tr '\\000' x")["variables"]["view_run"]
        self.assertEqual(self.wait(ident)["exit_code"], 0)
        preview, count = runner.tail(runner.run_dir(ident))
        self.assertEqual(count, 100000)
        self.assertIn("Preview:", preview)
        self.assertLess(len(preview), count)

    def test_cancel_and_concurrent_submission(self):
        ident = self.start("printf 'ready\\n'; sleep 20")["variables"]["view_run"]
        path = runner.run_dir(ident)
        deadline = time.monotonic() + 5
        while "ready" not in (path / "output.log").read_text():
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        with self.assertRaises(runner.UserError):
            self.start("echo second")
        runner.execute("cancel", [ident])
        result = self.wait(ident)
        self.assertEqual(result["status"], "cancelled")

    def test_repeat_runs_immediately_and_shows_last_run(self):
        text = "printf hello"
        ident = self.start(text)["variables"]["view_run"]
        self.assertEqual(self.wait(ident)["exit_code"], 0)
        loaded = runner.execute("load", [])
        info = loaded["update"]["ids"]["last_run"]
        self.assertFalse(info["hidden"])
        self.assertIn("Last run just now", info["text"])
        self.assertIn("Exit 0", info["text"])
        second = self.start(text)["variables"]["view_run"]
        self.assertNotEqual(ident, second)
        self.assertEqual(self.wait(second)["exit_code"], 0)
        with runner.locked() as state:
            self.assertTrue(runner.last_run_ui(state, str(self.cwd), text,
                                               branch="different")["update"]["ids"]["last_run"]["hidden"])
            self.assertTrue(runner.last_run_ui(state, str(self.cwd), "pwd")["update"]["ids"]["last_run"]["hidden"])
        edited = runner.execute("autosave", [str(self.cwd), self.revision(), "pwd"])
        self.assertTrue(edited["update"]["ids"]["last_run"]["hidden"])

    def test_relative_time_is_human_readable(self):
        now = runner.dt.datetime(2026, 12, 12, 12, 0, tzinfo=runner.dt.timezone.utc)
        for seconds, label in ((0, "just now"), (60, "1 minute ago"),
                               (600, "10 minutes ago"), (3600, "1 hour ago"),
                               (172800, "2 days ago")):
            self.assertEqual(runner.relative_time(now - runner.dt.timedelta(seconds=seconds), now), label)

    def test_drafts_and_stale_revision(self):
        rev = self.revision()
        with patch.object(runner, "clipboard", return_value="echo first"):
            runner.execute("append-hotkey", [])
        with self.assertRaises(runner.UserError):
            runner.execute("save", [str(self.cwd), rev, "stale"])
        with patch.object(runner, "clipboard", return_value="echo second"):
            runner.execute("append-hotkey", [])
        loaded = runner.execute("load", [])
        self.assertEqual(loaded["update"]["ids"]["editor"]["text"], "echo first\n\necho second")
        other = self.root / "other"
        other.mkdir()
        runner.execute("switch", [str(other), str(self.cwd), self.revision(), "echo first\n\necho second"])
        self.assertEqual(runner.execute("load", [])["update"]["ids"]["editor"]["text"], "")
        runner.execute("switch", [str(self.cwd), str(other), "0", ""])
        self.assertEqual(runner.execute("load", [])["update"]["ids"]["editor"]["text"], "echo first\n\necho second")

    def test_poll_refreshes_draft_without_manual_reload(self):
        rev = self.revision()
        with patch.object(runner, "clipboard", return_value="echo captured"):
            runner.execute("append-hotkey", [])
        fresh = runner.execute("poll", ["", "", str(self.cwd), rev])
        self.assertEqual(fresh["update"]["ids"]["editor"]["text"], "echo captured")
        self.assertEqual(fresh["variables"]["revision"], self.revision())
        self.assertEqual(runner.execute("poll", ["", "", str(self.cwd), self.revision()]), {})

    def test_autosave_survives_reopen(self):
        rev = self.revision()
        saved = runner.execute("autosave", [str(self.cwd), rev, "echo edited"])
        self.assertEqual(saved["variables"]["revision"], self.revision())
        self.assertEqual(runner.execute("load", [])["update"]["ids"]["editor"]["text"], "echo edited")

    def test_edit_racing_clipboard_preserves_both(self):
        runner.execute("autosave", [str(self.cwd), self.revision(), "echo first"])
        rev = self.revision()
        with patch.object(runner, "clipboard", return_value="echo captured"):
            runner.execute("append-hotkey", [])
        with patch.object(runner, "clipboard", return_value="echo next"):
            runner.execute("append-hotkey", [])
        merged = runner.execute("autosave", [str(self.cwd), rev, "echo edited"])
        self.assertEqual(merged["update"]["ids"]["editor"]["text"],
                         "echo edited\n\necho captured\n\necho next")
        self.assertEqual(runner.execute("load", [])["update"]["ids"]["editor"]["text"],
                         "echo edited\n\necho captured\n\necho next")

    def test_run_never_executes_unseen_append(self):
        runner.execute("autosave", [str(self.cwd), self.revision(), "echo first"])
        rev = self.revision()
        with patch.object(runner, "clipboard", return_value="echo new"):
            runner.execute("append-hotkey", [])
        result = runner.execute("start", [str(self.cwd), rev, "echo first", "", str(self.cwd)])
        self.assertEqual(result["update"]["ids"]["editor"]["text"], "echo first\n\necho new")
        self.assertFalse(runner.history())

    def test_capture_open_does_not_submit(self):
        with patch.object(runner, "clipboard", return_value="echo not executed"):
            runner.execute("capture-open", [])
        with runner.locked() as state:
            self.assertFalse(runner.active_run(state))
            self.assertEqual(state["current"], "")
            self.assertEqual(runner.draft(state, "")["text"], "echo not executed")
        self.assertEqual(runner.history(), [])

    def test_session_keeps_executed_input_and_archives_on_copy_close(self):
        text = "printf 'session result'"
        ident = self.start(text)["variables"]["view_run"]
        self.wait(ident)
        reopened = runner.execute("load", [])
        self.assertEqual(reopened["update"]["ids"]["editor"]["text"], text)
        self.assertEqual(reopened["variables"]["view_run"], ident)
        with patch.object(runner.subprocess, "run", return_value=None):
            self.assertEqual(runner.execute("copy-close", [ident, ""]), {"finish": {}})
        fresh = runner.execute("load", [])
        self.assertEqual(fresh["update"]["ids"]["editor"]["text"], "")
        self.assertEqual(fresh["variables"]["view_run"], "")
        self.assertEqual(len(runner.history()), 1)
        inspected = runner.execute("inspect", [ident])
        self.assertEqual(inspected["update"]["ids"]["editor"]["text"], text)
        self.assertFalse(inspected["update"]["ids"]["editor"]["editable"])

    def test_editing_input_does_not_keep_unrelated_output(self):
        ident = self.start("printf 'first'")["variables"]["view_run"]
        self.wait(ident)
        result = runner.execute("autosave", [str(self.cwd), self.revision(), "printf 'second'"])
        self.assertEqual(result["variables"]["view_run"], "")
        reopened = runner.execute("load", [])
        self.assertEqual(reopened["update"]["ids"]["editor"]["text"], "printf 'second'")
        self.assertEqual(reopened["variables"]["view_run"], "")
        self.assertEqual(len(runner.history()), 1)

    def test_history_inspection_does_not_replace_current_input(self):
        ident = self.start("printf 'old'")["variables"]["view_run"]
        self.wait(ident)
        runner.execute("new-session", [])
        runner.execute("autosave", [str(self.cwd), self.revision(), "printf 'new'"])
        inspected = runner.execute("inspect", [ident])
        self.assertEqual(inspected["variables"]["inspection"], ident)
        self.assertEqual(inspected["update"]["ids"]["editor"]["text"], "printf 'old'")
        current = runner.execute("inspect", [""])
        self.assertEqual(current["update"]["ids"]["editor"]["text"], "printf 'new'")
        self.assertEqual(current["variables"]["view_run"], "")

    def test_theme_persists_and_output_is_escaped(self):
        runner.execute("theme", ["paper", ""])
        opened = runner.execute("load", [])
        self.assertEqual(opened["update"]["ids"]["workspace"]["appearance"], "light")
        self.assertEqual(opened["update"]["ids"]["editor"]["background"], "#FFFFFF")
        result = runner.output_html('{"key": 42, "html": "<script>alert(1)</script>"}\nERROR',
                                    runner.THEMES["paper"])
        self.assertIn('class="key"', result)
        self.assertIn('class="number"', result)
        self.assertIn('class="bad"', result)
        self.assertNotIn("<script>alert(1)</script>", result)
        self.assertIn("&lt;script&gt;", result)

    def test_capture_replaces_previous_input_and_clears_output(self):
        ident = self.start("printf 'old result'")["variables"]["view_run"]
        self.wait(ident)
        with patch.object(runner, "clipboard", return_value="printf 'new command'"):
            runner.execute("capture-open", [])
        loaded = runner.execute("load", [])
        self.assertEqual(loaded["update"]["ids"]["editor"]["text"], "printf 'new command'")
        self.assertEqual(loaded["variables"]["view_run"], "")
        self.assertEqual(len(runner.history()), 1)
        with patch.object(runner, "clipboard", return_value="echo replacement"):
            runner.execute("capture-open", [])
        self.assertEqual(runner.execute("load", [])["update"]["ids"]["editor"]["text"], "echo replacement")
        self.assertEqual((runner.ROOT / "recovered-draft.txt").read_text(), "printf 'new command'")

    def test_empty_capture_shows_empty_input_and_recovers_old_edit(self):
        runner.execute("autosave", [str(self.cwd), self.revision(), "echo existing"])
        with patch.object(runner, "clipboard", return_value="   "):
            runner.execute("capture-open", [])
        opened = runner.execute("load", [])
        ids = opened["update"]["ids"]
        self.assertEqual(ids["editor"]["text"], "")
        self.assertFalse(ids["run"]["enabled"])
        self.assertIn("Clipboard is empty", ids["context_warning"]["text"])
        self.assertEqual((runner.ROOT / "recovered-draft.txt").read_text(), "echo existing")

    def git(self, directory, *args):
        return subprocess.run(["/usr/bin/git", "-C", str(directory), *args],
                              check=True, capture_output=True, text=True).stdout.strip()

    def make_repo(self, directory):
        directory.mkdir(exist_ok=True)
        self.git(directory, "init", "-b", "main")
        self.git(directory, "-c", "user.name=ChatRun Test", "-c", "user.email=test@example.invalid",
                 "commit", "--allow-empty", "-m", "Initial commit")

    def capture(self, text):
        with patch.object(runner, "clipboard", return_value=text):
            runner.execute("capture-open", [])
        return runner.execute("load", [])

    def choose(self, loaded, directory):
        return runner.execute("switch", [str(directory), loaded["variables"]["cwd"],
                              loaded["variables"]["revision"], loaded["update"]["ids"]["editor"]["text"]])

    def test_metadata_literal_header_only(self):
        self.assertEqual(runner.snippet_context("# Project: My Project\n# Worktree: tree with spaces\n# Branch: main\nprintf 'x'\n# Project: ignored"),
                         {"project": "My Project", "worktree": "tree with spaces", "branch": "main"})
        with self.assertRaises(runner.UserError):
            runner.snippet_context("# Project: A\n# Project: B\npwd")
        with self.assertRaises(runner.UserError):
            runner.snippet_context("# Branch: main\npwd")

    def test_headerless_capture_requires_explicit_choice(self):
        opened = self.capture("pwd")
        self.assertEqual(opened["variables"]["cwd"], "")
        self.assertFalse(opened["update"]["ids"]["run"]["enabled"])
        with self.assertRaises(runner.UserError):
            runner.execute("start", ["", opened["variables"]["revision"], "pwd", "", ""])
        selected = self.choose(opened, self.cwd)
        self.assertTrue(selected["update"]["ids"]["run"]["enabled"])
        ident = self.start("pwd")["variables"]["view_run"]
        self.assertEqual(self.wait(ident)["exit_code"], 0)
        self.assertEqual((runner.run_dir(ident) / "output.log").read_text().strip(), str(self.cwd))

    def test_project_registration_and_switch_between_projects(self):
        self.make_repo(self.cwd)
        second = self.root / "different"
        self.make_repo(second)
        first = self.choose(self.capture("# Project: First\npwd"), self.cwd)
        self.assertEqual(first["variables"]["cwd"], str(self.cwd))
        unknown = self.capture("# Project: Second\npwd")
        self.assertEqual(unknown["variables"]["cwd"], "")
        self.assertFalse(unknown["update"]["ids"]["run"]["enabled"])
        self.choose(unknown, second)
        resolved = self.capture("# Project: FIRST\n# Branch: main\npwd")
        self.assertEqual(resolved["variables"]["cwd"], str(self.cwd))
        self.assertTrue(resolved["update"]["ids"]["run"]["enabled"])
        ident = runner.execute("start", [str(self.cwd), resolved["variables"]["revision"],
                    "# Project: FIRST\n# Branch: main\npwd", "", str(self.cwd)])["variables"]["view_run"]
        self.assertEqual(self.wait(ident)["exit_code"], 0)
        self.assertEqual((runner.run_dir(ident) / "output.log").read_text().strip(), str(self.cwd))

    def test_branch_and_worktree_resolution_and_revalidation(self):
        self.make_repo(self.cwd)
        wt = self.root / "feature tree"
        self.git(self.cwd, "worktree", "add", "-b", "feature", str(wt))
        self.choose(self.capture("# Project: Demo\npwd"), self.cwd)
        text = "# Project: Demo\n# Worktree: feature tree\n# Branch: feature\npwd"
        resolved = self.capture(text)
        self.assertEqual(resolved["variables"]["cwd"], str(wt))
        by_branch = self.capture("# Project: Demo\n# Branch: feature\npwd")
        self.assertEqual(by_branch["variables"]["cwd"], str(wt))
        mismatch = self.capture("# Project: Demo\n# Worktree: feature tree\n# Branch: main\npwd")
        self.assertFalse(mismatch["update"]["ids"]["run"]["enabled"])
        self.assertEqual(mismatch["variables"]["cwd"], "")
        resolved = self.capture(text)
        self.git(wt, "switch", "-c", "changed")
        with self.assertRaises(runner.UserError):
            runner.execute("start", [str(wt), resolved["variables"]["revision"], text, "", str(wt)])
        self.assertFalse(runner.history())

    def test_wrong_directory_cannot_override_registered_project(self):
        self.choose(self.capture("# Project: Demo\npwd"), self.cwd)
        other = self.root / "other"
        other.mkdir()
        opened = self.capture("# Project: Demo\npwd")
        with self.assertRaises(runner.UserError):
            self.choose(opened, other)
        self.assertEqual(runner.execute("load", [])["variables"]["cwd"], str(self.cwd))

    def test_clipboard_formats_are_advisory_and_syntax_is_required(self):
        report = "[cwd] /tmp\n[git] main\n[status] succeeded\n[exit code] 0\n\n[script]\npwd\n\n[output]\n/tmp"
        for text, warning in ((report, "ChatRun report"), ('{"ok": true}', "JSON"),
                              ('[1, 2]', "JSON"), ('<html>hello</html>', "HTML"),
                              ('```sh\npwd\n```', "Markdown"), ("https://example.invalid", "URL")):
            with self.subTest(text=text):
                self.assertIn(warning, runner.format_warning(text))
                opened = self.capture(text)
                ids = opened["update"]["ids"]
                self.assertEqual(ids["editor"]["text"], text)
                self.assertIn(warning, ids["context_warning"]["text"])
                self.assertFalse(ids["run"]["enabled"])
        opened = self.capture("https://example.invalid")
        selected = self.choose(opened, self.cwd)
        self.assertTrue(selected["update"]["ids"]["run"]["enabled"])
        self.assertIn("Run anyway", selected["update"]["ids"]["run"]["text"])
        ident = self.start("https://example.invalid")["variables"]["view_run"]
        self.assertNotEqual(self.wait(ident)["exit_code"], 0)
        broken = self.choose(self.capture("if true; then\n"), self.cwd)
        self.assertIn("Shell syntax", broken["update"]["ids"]["context_warning"]["text"])
        self.assertFalse(broken["update"]["ids"]["run"]["enabled"])
        with self.assertRaises(runner.UserError):
            self.start("if true; then\n")

    def test_failed_clipboard_read_never_exposes_old_executable_input(self):
        runner.execute("autosave", [str(self.cwd), self.revision(), "echo existing"])
        with patch.object(runner, "clipboard", side_effect=OSError("Cannot read clipboard")):
            runner.execute("capture-open", [])
        ids = runner.execute("load", [])["update"]["ids"]
        self.assertEqual(ids["editor"]["text"], "")
        self.assertFalse(ids["run"]["enabled"])
        self.assertIn("Cannot read clipboard", ids["context_warning"]["text"])

    def test_shell_preflight_does_not_execute_and_allows_heredoc(self):
        sentinel = self.root / "must-not-exist"
        runner.validate_script("touch " + str(sentinel))
        self.assertFalse(sentinel.exists())
        runner.validate_script("cat <<'EOF'\n```php\nhello\n```\nEOF")
        with self.assertRaises(runner.UserError):
            self.start("if true; then")
        self.assertFalse(runner.history())

    def test_running_status_ticks_without_reloading_output(self):
        started = self.start("sleep 2")
        ident = started["variables"]["view_run"]
        deadline = time.monotonic() + 5
        while runner.metadata(runner.run_dir(ident))["status"] == "starting":
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.02)
        with runner.locked() as state:
            first = runner.run_ui(state, ident)
            old = json.loads(first["variables"]["signature"])
            self.assertFalse(first["update"]["ids"]["cancel"]["hidden"])
            self.assertFalse(first["update"]["ids"]["stop_group"]["hidden"])
            self.assertFalse(first["update"]["ids"]["copy_close"]["enabled"])
            self.assertIn("Elapsed", first["update"]["ids"]["run_detail"]["text"])
            old[-1] = -1
            tick = runner.run_ui(state, ident, json.dumps(old))
            self.assertIn("run_status", tick["update"]["ids"])
            self.assertNotIn("output", tick["update"]["ids"])
            self.assertNotIn("run_picker", tick["update"]["ids"])
        self.assertEqual(runner.execute("copy-on-return", [ident, ""]), {})
        self.wait(ident)
        with runner.locked() as state:
            completed = runner.run_ui(state, ident, first["variables"]["signature"])
        ids = completed["update"]["ids"]
        self.assertTrue(ids["cancel"]["hidden"])
        self.assertTrue(ids["stop_group"]["hidden"])
        self.assertTrue(ids["copy_close"]["focus"])
        self.assertIn("Succeeded", ids["run_status"]["text"])
        self.assertIn("Exit 0", ids["run_detail"]["text"])
        with patch.object(runner.subprocess, "run", return_value=None) as copy:
            self.assertEqual(runner.execute("copy-on-return", [ident, ""]), {"finish": {}})
            self.assertEqual(copy.call_args.args[0], ["/usr/bin/pbcopy"])
        self.assertEqual(runner.execute("copy-on-return", [ident, ""]), {})

    def test_history_return_clears_stale_message(self):
        ident = self.start("printf old")["variables"]["view_run"]
        self.wait(ident)
        viewing = runner.execute("inspect", [ident])
        self.assertEqual(viewing["update"]["ids"]["message"]["text"], "Viewing saved run")
        current = runner.execute("inspect", [""])
        self.assertEqual(current["update"]["ids"]["message"]["text"], "")
        self.assertEqual(current["variables"]["inspection"], "")

    def test_edited_path_must_be_applied(self):
        with self.assertRaises(runner.UserError):
            runner.execute("start", [str(self.cwd), self.revision(), "echo nope", "", "/tmp"])


if __name__ == "__main__":
    unittest.main()
