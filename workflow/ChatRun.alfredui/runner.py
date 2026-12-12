"""ChatRun 0.1: local, non-interactive script runner and Alfred UI adapter."""
from __future__ import annotations

import contextlib
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time
import uuid

os.umask(0o077)
ROOT = Path(os.environ.get("alfred_workflow_data") or
            Path.home() / "Library/Application Support/Alfred/Workflow Data/com.samplenull.chatrun")
RUNS = ROOT / "runs"
LIMIT = 60 * 1024
PREVIEW = 64 * 1024
ACTIVE = {"starting", "running", "cancelling"}
SHELL = "/bin/zsh"


class UserError(Exception):
    pass


def now():
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="microseconds")


def init():
    RUNS.mkdir(parents=True, exist_ok=True, mode=0o700)
    ROOT.chmod(0o700)


def read(path, default=None):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return default


def write(path, value):
    fd, name = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(value, f, ensure_ascii=False, indent=2)
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


@contextlib.contextmanager
def locked():
    init()
    with (ROOT / "state.lock").open("a+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield read(ROOT / "state.json", {"current": "", "drafts": {}, "active": ""})


def persist(state):
    write(ROOT / "state.json", state)


def run_dir(run_id):
    if not re.fullmatch(r"[0-9a-f]{32}", run_id or ""):
        raise UserError("No run selected.")
    path = RUNS / run_id
    if not path.is_dir():
        raise UserError("Run no longer exists.")
    return path


def metadata(path):
    return read(path / "metadata.json")


def active_run(state):
    ident = state.get("active", "")
    if not ident:
        return ""
    path = run_dir(ident)
    # The inherited lease remains locked for the lifetime of the worker,
    # including the gap between submission and worker startup.
    with (path / "lease").open("a+b") as lease:
        try:
            fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return ident
        m = metadata(path)
        if m["status"] in ACTIVE:
            m.update(status="interrupted", finished_at=now(),
                     error="Worker disappeared; process outcome is unknown.")
            write(path / "metadata.json", m)
        state["active"] = ""
        persist(state)
        return ""


def context_path(value):
    if not value.strip():
        raise UserError("Choose a working directory first.")
    path = Path(value.strip()).expanduser()
    if not path.is_absolute():
        raise UserError("Use an absolute directory path or ~/...")
    path = path.resolve()
    if not path.is_dir():
        raise UserError("Directory does not exist: " + str(path))
    return str(path)


def git_branch(cwd):
    if not cwd:
        return ""
    try:
        p = subprocess.run(["/usr/bin/git", "-C", cwd, "rev-parse", "--abbrev-ref", "HEAD"],
                           capture_output=True, text=True, timeout=2)
        return p.stdout.strip() if p.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        return ""


def draft(state, cwd):
    return state["drafts"].setdefault(cwd, {"text": "", "revision": 0})


def check_text(text):
    if "\x00" in text:
        raise UserError("NUL bytes are not supported.")
    if len(text.encode("utf-8")) > LIMIT:
        raise UserError("Draft exceeds 60 KiB. Run a local script file instead.")


def save_draft(state, cwd, revision, text):
    if not cwd.strip():
        raise UserError("Choose a working directory first.")
    if cwd != state["current"]:
        raise UserError("Context changed in another window. Open ChatRun again.")
    d = draft(state, cwd)
    if str(d["revision"]) != revision:
        raise UserError("Draft changed outside this window. Open ChatRun again.")
    check_text(text)
    if d["text"] != text:
        d.update(text=text, revision=d["revision"] + 1, append_offsets={})
    return d


def append_text(d, block):
    if not block.strip():
        raise UserError("Clipboard is empty.")
    if d["text"] == block or d["text"].endswith("\n\n" + block):
        raise UserError("This block is already at the end of the draft.")
    text = d["text"] + ("\n\n" if d["text"] else "") + block
    check_text(text)
    # Remember offsets only for consecutive append operations. This allows a
    # manual edit racing an external clipboard append to preserve both.
    offsets = d.setdefault("append_offsets", {})
    offsets[str(d["revision"])] = len(d["text"])
    d.update(text=text, revision=d["revision"] + 1)


def editor_ui(d):
    return response({"editor": {"text": d["text"]}},
                    variables={"revision": str(d["revision"]), "confirm": ""})


def autosave(state, cwd, revision, text):
    if not cwd:
        return message("Select a working directory before editing.", True)
    if cwd != state["current"]:
        return merge(context_ui(state), message("Working directory changed.", True))
    check_text(text)
    d = draft(state, cwd)
    if str(d["revision"]) == revision:
        save_draft(state, cwd, revision, text)
        persist(state)
        return {"variables": {"revision": str(d["revision"]), "confirm": ""}}
    if d["text"] == text:
        return {"variables": {"revision": str(d["revision"]), "confirm": ""}}
    offset = d.get("append_offsets", {}).get(revision)
    if offset is not None:
        suffix = d["text"][offset:]
        if offset == 0 and text:
            suffix = "\n\n" + suffix
        elif not text:
            suffix = suffix.lstrip("\n")
        combined = text + suffix
        check_text(combined)
        d.update(text=combined, revision=d["revision"] + 1, append_offsets={})
        persist(state)
        return merge(editor_ui(d), message("Clipboard added."))
    # Another window modified the draft, or a delayed event came from a
    # previous run. Preserve the latest draft, and retain the attempted
    # text privately for recovery rather than overwriting newer commands.
    recovery = ROOT / "recovered-draft.txt"
    recovery.write_text(text, encoding="utf-8")
    return merge(editor_ui(d), message("Draft changed elsewhere. Your edit is saved in " + str(recovery), True))


def clipboard():
    return subprocess.check_output(["/usr/bin/pbpaste"], timeout=3).decode("utf-8")


def history():
    result = []
    for path in RUNS.iterdir():
        if path.is_dir() and re.fullmatch(r"[0-9a-f]{32}", path.name):
            m = metadata(path)
            if m:
                result.append(m)
    return sorted(result, key=lambda m: (m["started_at"], m["id"]), reverse=True)


def fingerprint(cwd, text):
    return hashlib.sha256(json.dumps([cwd, SHELL, text], ensure_ascii=False).encode()).hexdigest()


def submit(state, cwd, text):
    if active_run(state):
        raise UserError("A run is already active.")
    ident = uuid.uuid4().hex
    path = RUNS / ident
    path.mkdir(mode=0o700)
    (path / "script.sh").write_text(text, encoding="utf-8")
    (path / "output.log").touch()
    m = {"id": ident, "cwd": cwd, "branch": git_branch(cwd), "shell": SHELL,
         "fingerprint": fingerprint(cwd, text), "status": "starting",
         "started_at": now(), "exit_code": None}
    write(path / "metadata.json", m)
    with (path / "lease").open("a+b") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        state["active"] = ident
        persist(state)
        try:
            with (path / "worker.log").open("ab") as diagnostic:
                subprocess.Popen([sys.executable, str(Path(__file__).resolve()),
                                  "worker", ident, str(lease.fileno())],
                                 stdin=subprocess.DEVNULL, stdout=diagnostic,
                                 stderr=diagnostic, start_new_session=True,
                                 pass_fds=(lease.fileno(),))
        except OSError as exc:
            m.update(status="failed", finished_at=now(), error=str(exc))
            write(path / "metadata.json", m)
            state["active"] = ""
            persist(state)
            raise UserError("Could not start worker: " + str(exc))
    return ident


def worker(ident, lease_fd):
    # Do not unlock explicitly: the inherited open-file description is the lease.
    path = run_dir(ident)
    m = metadata(path)
    proc = None
    started = time.monotonic()
    cancelled = False
    sent_at = None
    try:
        if (path / "cancel").exists():
            m.update(status="cancelled")
            return
        env = dict(os.environ)
        # Remove Alfred-specific metadata and our UI variables from the child environment.
        env = {k: v for k, v in env.items() if not k.startswith("alfred_") and k not in
               {"cwd", "revision", "confirm", "view_run", "signature", "dirty"}}
        env.setdefault("PYTHONUNBUFFERED", "1")
        with (path / "output.log").open("ab", buffering=0) as log:
            proc = subprocess.Popen([m["shell"], "-l", "-e", "-o", "pipefail",
                                     str(path / "script.sh")],
                                    cwd=m["cwd"], env=env, stdin=subprocess.DEVNULL,
                                    stdout=log, stderr=subprocess.STDOUT,
                                    start_new_session=True)
            m.update(status="running")
            write(path / "metadata.json", m)
            while proc.poll() is None:
                if (path / "cancel").exists() and sent_at is None:
                    try:
                        os.killpg(proc.pid, signal.SIGTERM)
                        cancelled = True
                        sent_at = time.monotonic()
                        m.update(status="cancelling")
                        write(path / "metadata.json", m)
                    except ProcessLookupError:
                        pass
                elif sent_at is not None and time.monotonic() - sent_at >= 2:
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                time.sleep(0.1)
            rc = proc.wait()
            m.update(exit_code=rc, status="cancelled" if cancelled else
                     ("succeeded" if rc == 0 else "failed"))
    except Exception as exc:
        if proc is not None and proc.poll() is None:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
        m.update(status="failed", error=str(exc))
    finally:
        m.update(finished_at=now(), duration_seconds=round(time.monotonic() - started, 3))
        try:
            write(path / "metadata.json", m)
        finally:
            os.close(lease_fd)


def tail(path):
    with (path / "output.log").open("rb") as f:
        size = os.fstat(f.fileno()).st_size
        f.seek(max(0, size - PREVIEW))
        raw = f.read(PREVIEW)
    text = raw.decode("utf-8", errors="replace")
    # Raw bytes remain on disk. The UI is a text view, not a VT emulator.
    text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", text)
    text = re.sub(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)", "", text)
    text = "".join(c for c in text if c in "\n\t\r" or ord(c) >= 32)
    if size > PREVIEW:
        text = "[Preview: last 64 KiB; full output saved on disk]\n\n" + text
    return text, size


def response(ids=None, **extra):
    return {**({"update": {"ids": ids}} if ids else {}), **extra}


def message(text, error=False):
    return response({"message": {"text": text, "colour": "systemRedColor" if error else "secondaryLabelColor"}})


def merge(a, b):
    result = {**a, **b}
    for key in ("variables",):
        if key in a and key in b:
            result[key] = {**a[key], **b[key]}
    if "update" in a and "update" in b:
        result["update"] = {"ids": {**a["update"]["ids"], **b["update"]["ids"]}}
    return result


def context_ui(state):
    cwd = state["current"]
    d = draft(state, cwd) if cwd else {"text": "", "revision": 0}
    items = [{"text": "Choose a project…", "value": ""}]
    items.extend({"text": Path(p).name + " — " + p, "value": p} for p in state["drafts"] if p)
    branch = git_branch(cwd)
    return response({
        "directory": {"text": cwd},
        "context": {"text": (cwd + ("  ·  Git: " + branch if branch else "")) if cwd else "No working directory selected"},
        "recent": {"items": items, "selected": cwd},
        "editor": {"text": d["text"]},
    }, variables={"cwd": cwd, "revision": str(d["revision"]), "confirm": ""})


def run_ui(state, ident, previous=""):
    active = active_run(state)
    if not ident:
        return response({"run_status": {"text": "No runs yet", "colour": "secondaryLabelColor"},
                         "output": {"text": ""}},
                        variables={"view_run": "", "signature": ""})
    path = run_dir(ident)
    m = metadata(path)
    stat = (path / "output.log").stat()
    signature = json.dumps([ident, m["status"], m.get("exit_code"), stat.st_size, stat.st_mtime_ns])
    extra = {"variables": {"view_run": ident, "signature": signature}}
    if signature == previous:
        return {}
    text, size = tail(path)
    rc = m.get("exit_code")
    info = m["status"].capitalize() + (" · Exit " + str(rc) if rc is not None else "")
    if "duration_seconds" in m:
        info += " · %.2fs" % m["duration_seconds"]
    local_time = dt.datetime.fromisoformat(m["started_at"]).astimezone().strftime("%d %b, %H:%M:%S")
    info += " · " + (str(size) + " B" if size < 1024 else "%.1f KiB" % (size / 1024)) + " · " + local_time
    if m.get("error"):
        info += " · " + m["error"]
    colour = {"succeeded": "systemGreenColor", "failed": "systemRedColor",
              "interrupted": "systemOrangeColor", "cancelled": "systemOrangeColor"}.get(m["status"], "secondaryLabelColor")
    return response({"run_status": {"text": info, "colour": colour},
                     "run_context": {"text": m["cwd"] + (" · " + m["branch"] if m["branch"] else "")},
                     "output": {"text": text}}, **extra)


def notify(text):
    # Pass text as an argument, never interpolate clipboard contents into AppleScript.
    with contextlib.suppress(OSError, subprocess.TimeoutExpired):
        subprocess.run(["/usr/bin/osascript", "-e",
                        'on run argv\n display notification (item 1 of argv) with title "ChatRun"\nend run',
                        text], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3)


def execute(mode, args):
    with locked() as state:
        active = active_run(state)
        if mode in {"append-hotkey", "capture-open"}:
            cwd = state["current"]
            if not cwd:
                raise UserError("Open ChatRun and choose a directory first.")
            context_path(cwd)
            d = draft(state, cwd)
            append_text(d, clipboard())
            persist(state)
            return "Added to " + Path(cwd).name
        if mode == "load":
            runs = history()
            ident = active or (runs[0]["id"] if runs else "")
            return merge(context_ui(state), run_ui(state, ident))
        if mode == "poll":
            selected = args[0].strip() or active
            result = run_ui(state, selected, args[1]) if selected else {}
            if len(args) >= 4:
                cwd, rev = args[2:4]
                if cwd == state["current"] and cwd:
                    d = draft(state, cwd)
                    if str(d["revision"]) != rev:
                        return merge(result, editor_ui(d))
                elif cwd != state["current"]:
                    return merge(result, context_ui(state))
            return result
        if mode == "autosave":
            return autosave(state, *args)
        if mode == "switch":
            new, old, rev, text = args
            new = context_path(new)
            if old.strip():
                if old != state["current"]:
                    return merge(context_ui(state), message("Context updated."))
                if str(draft(state, old)["revision"]) == rev:
                    save_draft(state, old, rev, text)
            state["current"] = new
            draft(state, new)
            persist(state)
            return merge(context_ui(state), message("Working directory selected."))
        if mode in {"save", "append", "start", "clear"}:
            cwd, rev, text = args[:3]
            if mode == "start" and args[4] != cwd:
                raise UserError("Apply the directory field with Use directory before running.")
            if cwd == state["current"] and cwd and str(draft(state, cwd)["revision"]) != rev and mode in {"start", "append", "clear"}:
                if mode == "append":
                    d = draft(state, cwd)
                    append_text(d, clipboard())
                    persist(state)
                    return merge(context_ui(state), message(""))
                if mode == "start":
                    result = autosave(state, cwd, rev, text)
                    # Never execute a draft that changed since it was shown.
                    result = merge(result, editor_ui(draft(state, cwd)))
                    if "message" not in result.get("update", {}).get("ids", {}):
                        result = merge(result, message("Draft updated. Review before running."))
                    return result
                return merge(editor_ui(draft(state, cwd)), message("Draft updated. Review before clearing."))
            d = save_draft(state, cwd, rev, text)
            if mode == "save":
                persist(state)
                return merge(message(""), {"variables": {"revision": str(d["revision"]), "confirm": ""}})
            if mode == "append":
                append_text(d, clipboard())
                persist(state)
                return merge(context_ui(state), message("Clipboard appended."))
            if mode == "clear":
                d.update(text="", revision=d["revision"] + 1, append_offsets={})
                persist(state)
                return merge(context_ui(state), message("Draft cleared."))
            if active:
                raise UserError("A run is already active. Wait or cancel it.")
            if context_path(cwd) != cwd:
                raise UserError("Working directory changed; select it again.")
            if not text.strip():
                raise UserError("Nothing to execute.")
            fp = fingerprint(cwd, text)
            match = next((m for m in history() if m["fingerprint"] == fp), None)
            if match and args[3] != fp:
                persist(state)
                return merge(message("Already run on " + match["started_at"] + ". Press Run again to confirm.", True),
                             {"variables": {"confirm": fp, "revision": str(d["revision"])}})
            ident = submit(state, cwd, text)
            d.update(text="", revision=d["revision"] + 1, append_offsets={})
            persist(state)
            return merge(merge(context_ui(state), run_ui(state, ident)), message(""))
        if mode == "cancel":
            ident = args[0].strip()
            if not active or ident != active:
                raise UserError("Selected run is not active.")
            (run_dir(ident) / "cancel").touch()
            return message("Cancellation requested.")
        if mode in {"older", "newer"}:
            if active:
                raise UserError("History navigation is available after the active run finishes.")
            ids = [m["id"] for m in history()]
            if not ids:
                raise UserError("No history.")
            current = args[0].strip()
            index = ids.index(current) if current in ids else 0
            index = max(0, min(len(ids) - 1, index + (1 if mode == "older" else -1)))
            return run_ui(state, ids[index])
        if mode in {"copy-report", "copy-close", "copy-full", "reveal"}:
            path = run_dir(args[0].strip())
            if mode == "reveal":
                subprocess.run(["/usr/bin/open", "-R", str(path / "output.log")], check=True)
                return message("Log revealed in Finder.")
            if mode == "copy-full":
                with (path / "output.log").open("rb") as f:
                    subprocess.run(["/usr/bin/pbcopy"], stdin=f, check=True, timeout=30)
                return message("Full raw output copied.")
            m = metadata(path)
            output, _ = tail(path)
            report = ("[cwd] " + m["cwd"] + "\n[git] " + m["branch"] +
                      "\n[status] " + m["status"] + "\n[exit code] " + str(m["exit_code"]) +
                      "\n\n[script]\n" + (path / "script.sh").read_text(encoding="utf-8") +
                      "\n\n[output]\n" + output)
            subprocess.run(["/usr/bin/pbcopy"], input=report.encode("utf-8"), check=True, timeout=10)
            return merge(message("Report copied."), {"finish": {}}) if mode == "copy-close" else message("Report copied.")
        raise UserError("Unknown action: " + mode)


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "load"
    if mode == "worker":
        worker(sys.argv[2], int(sys.argv[3]))
        return
    try:
        result = execute(mode, sys.argv[2:])
        if mode == "append-hotkey":
            notify(result)
            return
        if mode == "capture-open":
            print("open")
            return
    except Exception as exc:
        if mode in {"append-hotkey", "capture-open"}:
            notify(str(exc))
            print(str(exc), file=sys.stderr)
            if mode == "capture-open":
                print("open")
            return
        result = message(str(exc), True)
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
