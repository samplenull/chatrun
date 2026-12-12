import importlib.util
import os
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

    def test_repeat_requires_confirmation(self):
        text = "printf hello"
        ident = self.start(text)["variables"]["view_run"]
        self.assertEqual(self.wait(ident)["exit_code"], 0)
        warning = self.start(text)
        self.assertNotIn("view_run", warning["variables"])
        fp = warning["variables"]["confirm"]
        second = self.start(text, fp)["variables"]["view_run"]
        self.assertNotEqual(ident, second)
        self.assertEqual(self.wait(second)["exit_code"], 0)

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
            self.assertEqual(runner.draft(state, str(self.cwd))["text"], "echo not executed")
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

    def test_empty_capture_preserves_input(self):
        runner.execute("autosave", [str(self.cwd), self.revision(), "echo existing"])
        with patch.object(runner, "clipboard", return_value="   "):
            with self.assertRaises(runner.UserError):
                runner.execute("capture-open", [])
        self.assertEqual(runner.execute("load", [])["update"]["ids"]["editor"]["text"], "echo existing")

    def test_edited_path_must_be_applied(self):
        with self.assertRaises(runner.UserError):
            runner.execute("start", [str(self.cwd), self.revision(), "echo nope", "", "/tmp"])


if __name__ == "__main__":
    unittest.main()
