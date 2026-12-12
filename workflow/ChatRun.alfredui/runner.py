"""ChatRun 0.1: local, non-interactive script runner and Alfred UI adapter."""
from __future__ import annotations

import contextlib
import datetime as dt
import fcntl
import hashlib
import html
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

# All colour values are local constants, never derived from command output.
THEMES = {
    "midnight": {"appearance": "dark", "base": "#151B25", "panel": "#1C2533", "code": "#101620",
                 "fg": "#DCE5F2", "muted": "#9BAFC7", "accent": "#82B6FF", "border": "#334258",
                 "green": "#8BD5A7", "red": "#FF969C", "amber": "#F2C879", "purple": "#C8A5F8"},
    "graphite": {"appearance": "dark", "base": "#202123", "panel": "#292B2E", "code": "#17181A",
                 "fg": "#E4E5E7", "muted": "#A5A9B1", "accent": "#9BCBFF", "border": "#40444B",
                 "green": "#9BD5A6", "red": "#F3A0A4", "amber": "#E8C58B", "purple": "#C9B1F2"},
    "paper": {"appearance": "light", "base": "#EAEFF5", "panel": "#F7F9FC", "code": "#FFFFFF",
              "fg": "#263448", "muted": "#52647D", "accent": "#245DA7", "border": "#CFD9E6",
              "green": "#207743", "red": "#B12B40", "amber": "#925B09", "purple": "#7547A6"},
}


def theme(state):
    return THEMES.get(state.get("theme"), THEMES["midnight"])


def escaped(text):
    # Also escape Alfred placeholder delimiters in untrusted log contents.
    return html.escape(text).replace("{", "&#123;").replace("}", "&#125;")


TOKENS = re.compile(r'(?P<key>"(?:\\.|[^"\\])*"(?=\s*:))|'
                    r'(?P<string>"(?:\\.|[^"\\])*")|'
                    r'(?P<literal>\b(?:true|false|null)\b)|'
                    r'(?P<number>(?<![\w.])-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?(?![\w.]))|'
                    r'(?P<bad>\b(?:error|failed|failure|fatal|exception|traceback)\b)|'
                    r'(?P<warn>\b(?:warning|warn|deprecated|ResourceWarning)\b)|'
                    r'(?P<good>\b(?:ok|passed|succeeded|success)\b)', re.IGNORECASE)


def output_html(text, palette, running=False):
    parts = []
    end = 0
    for match in TOKENS.finditer(text):
        parts.append(escaped(text[end:match.start()]))
        parts.append('<span class="' + match.lastgroup + '">' + escaped(match.group()) + '</span>')
        end = match.end()
    parts.append(escaped(text[end:]))
    # No remote resources, no executable log content, no navigation links.
    css = ("html,body{margin:0;background:" + palette["code"] + ";color:" + palette["fg"] + ";}"
           "pre{margin:0;padding:12px;font:14px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace;"
           "white-space:pre-wrap;overflow-wrap:anywhere;tab-size:4;}"
           ".key{color:" + palette["accent"] + ";}.string,.good{color:" + palette["green"] + ";}"
           ".literal,.number{color:" + palette["purple"] + ";}.bad{color:" + palette["red"] + ";}"
           ".warn{color:" + palette["amber"] + ";}")
    scroll = "<script>window.scrollTo(0,document.body.scrollHeight)</script>" if running else ""
    return ('<!doctype html><html><head><meta charset="utf-8">'
            '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; '
            'style-src \'unsafe-inline\'; script-src \'unsafe-inline\'">'
            '<style>' + css + '</style></head><body><pre>' + "".join(parts) + '</pre>' + scroll + '</body></html>')


def theme_ui(state):
    p = theme(state)
    ids = {
        "workspace": {"appearance": p["appearance"], "background": p["base"]},
        "toolbar": {"background": p["panel"], "border": {"width": 1, "colour": p["border"]}},
        "input_panel": {"background": p["panel"], "border": {"width": 1, "colour": p["border"]}},
        "output_panel": {"background": p["panel"], "border": {"width": 1, "colour": p["border"]}},
        "editor": {"background": p["code"], "colour": p["fg"]},
        "theme_picker": {"selected": state.get("theme", "midnight")},
        "context": {"colour": p["muted"]}, "run_context": {"colour": p["muted"]},
        "editor_label": {"colour": p["accent"]}, "output_heading": {"colour": p["accent"]},
        "message": {"colour": p["muted"]},
        "last_run": {"colour": p["muted"]},
    }
    return response(ids)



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
    return git_context(cwd, "symbolic-ref", "--quiet", "--short", "HEAD").strip()


def format_warning(text):
    """Advisory only: a suspicious format can still be valid shell."""
    stripped = text.strip()
    if re.match(r"^\[cwd\]\s", stripped) and re.search(r"(?m)^\[script\]\s*$", stripped) and re.search(r"(?m)^\[output\]\s*$", stripped):
        return "This looks like a ChatRun report."
    if re.match(r"^(?:```|~~~)", stripped):
        return "This looks like fenced Markdown."
    if re.match(r"(?is)^<(?:!doctype\s+html|html\b|\?xml\b|body\b|head\b)", stripped):
        return "This looks like HTML or XML."
    if stripped.startswith(("{", "[")):
        try:
            value = json.loads(stripped)
        except ValueError:
            pass
        else:
            if isinstance(value, (dict, list)):
                return "This looks like JSON."
    if re.fullmatch(r"https?://\S+", stripped):
        return "This looks like a URL."
    return ""


def validate_script(text):
    """Check shell syntax without executing the input."""
    check_text(text)
    if not text.strip():
        raise UserError("Input is empty.")
    env = {k: v for k, v in os.environ.items() if k not in {"BASH_ENV", "ENV", "ZDOTDIR"}}
    try:
        result = subprocess.run([SHELL, "-f", "-n"], input=text, text=True,
                                capture_output=True, timeout=3, env=env)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise UserError("Cannot check shell syntax: " + str(exc)) from exc
    if result.returncode:
        detail = result.stderr.strip().splitlines()
        raise UserError("Shell syntax: " + (detail[0][:200] if detail else "invalid input"))


def snippet_context(text):
    """Read literal metadata only in the leading comment block."""
    result = {}
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        if not line.startswith("#"):
            break
        match = re.fullmatch(r"#\s*(Project|Worktree|Branch)\s*:\s*(.*)", line, re.IGNORECASE)
        if not match:
            continue
        key, value = match.group(1).lower(), match.group(2).strip()
        if not value or key in result:
            raise UserError("Empty or duplicate " + key.title() + " header.")
        result[key] = value
    if ("worktree" in result or "branch" in result) and "project" not in result:
        raise UserError("Worktree and Branch require a Project header.")
    return result


def git_context(cwd, *args):
    env = {k: v for k, v in os.environ.items() if k not in
           {"GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_NAMESPACE"}}
    try:
        p = subprocess.run(["/usr/bin/git", "-C", cwd, *args],
                           capture_output=True, text=True, timeout=3, env=env)
        return p.stdout if p.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        return ""


def common_dir(cwd):
    value = git_context(cwd, "rev-parse", "--path-format=absolute", "--git-common-dir").strip()
    return str(Path(value).resolve()) if value else ""


def worktrees(cwd):
    raw = git_context(cwd, "worktree", "list", "--porcelain", "-z")
    result = []
    for record in raw.split("\0\0"):
        fields = {}
        for line in record.split("\0"):
            key, _, value = line.partition(" ")
            fields[key] = value
        if "worktree" in fields and "bare" not in fields and "prunable" not in fields:
            p = Path(fields["worktree"]).resolve()
            if p.is_dir():
                result.append({"path": str(p), "branch": fields.get("branch", "").removeprefix("refs/heads/")})
    return result


def project_entry(name, selected):
    selected = context_path(selected)
    common = common_dir(selected)
    if common:
        trees = worktrees(selected)
        if not trees or selected not in {item["path"] for item in trees}:
            raise UserError("Choose the root of a Git worktree, not a subdirectory.")
        root = trees[0]["path"]
    else:
        root = selected
    return {"name": name, "root": root, "common": common}


def resolve_context(state, headers, chosen=""):
    project = headers.get("project")
    if not project:
        if chosen:
            return context_path(chosen)
        raise UserError("No Project header. Select a working directory for this input.")
    entry = state.get("projects", {}).get(project.casefold())
    if not entry:
        raise UserError("Unregistered project: " + project + ". Choose its directory once.")
    root = context_path(entry["root"])
    common = common_dir(root)
    if common != entry.get("common", ""):
        raise UserError("Registered repository identity changed: " + project)
    branch = headers.get("branch")
    wanted = headers.get("worktree")
    if not common:
        if wanted or branch:
            raise UserError("Project is not a Git repository: " + project)
        candidates = [{"path": root, "branch": ""}]
    else:
        candidates = worktrees(root)
        if not candidates:
            raise UserError("Cannot discover Git worktrees for " + project)
        if wanted:
            if wanted.startswith(("/", "~/")):
                target = str(Path(wanted).expanduser().resolve())
                candidates = [item for item in candidates if item["path"] == target]
            else:
                candidates = [item for item in candidates if Path(item["path"]).name == wanted]
        if branch:
            candidates = [item for item in candidates if item["branch"] == branch]
        if not wanted and not branch:
            candidates = [item for item in candidates if item["path"] == root]
    if chosen and len(candidates) > 1:
        candidates = [item for item in candidates if item["path"] == chosen]
    if len(candidates) != 1:
        raise UserError(("Ambiguous worktree" if candidates else "No matching worktree") +
                        " for " + project + ". Check Worktree and Branch.")
    target = candidates[0]["path"]
    if common and common_dir(target) != common:
        raise UserError("Worktree belongs to a different repository.")
    if branch and git_branch(target) != branch:
        raise UserError("Git branch changed: expected " + branch)
    return target


def input_context(state, cwd, text, d):
    headers = snippet_context(text)
    if headers:
        target = resolve_context(state, headers, d.get("manual_context", ""))
        if target != cwd:
            raise UserError("Input targets " + target + ". Select the matching directory.")
    elif d.get("manual_context") != cwd:
        raise UserError("No Project header. Select a working directory for this input.")
    if not cwd or context_path(cwd) != cwd:
        raise UserError("Choose a valid working directory.")
    return headers


def context_problem(state, cwd, d):
    try:
        if not d["text"].strip():
            return d.get("capture_error") or ("Clipboard is empty." if d.get("captured") else ("" if cwd else "Select a working directory."))
        validate_script(d["text"])
        input_context(state, cwd, d["text"], d)
        return ""
    except UserError as exc:
        return str(exc)


def preserve_input(d, replacement):
    if d["text"] and d["text"] != replacement and not d.get("run_id"):
        (ROOT / "recovered-draft.txt").write_text(d["text"], encoding="utf-8")


def capture_input(state, text):
    check_text(text)
    if not text.strip():
        text = ""
    old = draft(state, state["current"])
    preserve_input(old, text)
    try:
        target = resolve_context(state, snippet_context(text))
    except UserError:
        target = ""
    d = draft(state, target)
    if d is not old:
        preserve_input(d, text)
    reset_session(d)
    d.update(text=text, captured=True, manual_context="")
    state["current"] = target
    persist(state)


def draft(state, cwd):
    return state["drafts"].setdefault(cwd, {"text": "", "revision": 0})


def check_text(text):
    if "\x00" in text:
        raise UserError("NUL bytes are not supported.")
    if len(text.encode("utf-8")) > LIMIT:
        raise UserError("Input exceeds 60 KiB. Run a local script file instead.")


def save_draft(state, cwd, revision, text):
    if not cwd.strip() and not draft(state, cwd).get("captured"):
        raise UserError("Choose a working directory first.")
    if cwd != state["current"]:
        raise UserError("Context changed in another window. Open ChatRun again.")
    d = draft(state, cwd)
    if str(d["revision"]) != revision:
        raise UserError("Input changed outside this window. Open ChatRun again.")
    check_text(text)
    if d["text"] != text:
        d.update(text=text, revision=d["revision"] + 1, append_offsets={}, run_id="", capture_error="")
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
    d.update(text=text, revision=d["revision"] + 1, run_id="")


def editor_ui(d):
    return response({"editor": {"text": d["text"]}},
                    variables={"revision": str(d["revision"]), "confirm": ""})


def autosave(state, cwd, revision, text):
    if not cwd and not draft(state, cwd).get("captured"):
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
        d.update(text=combined, revision=d["revision"] + 1, append_offsets={}, run_id="")
        persist(state)
        return merge(editor_ui(d), message("Clipboard added."))
    # Another window modified the draft, or a delayed event came from a
    # previous run. Preserve the latest draft, and retain the attempted
    # text privately for recovery rather than overwriting newer commands.
    recovery = ROOT / "recovered-draft.txt"
    recovery.write_text(text, encoding="utf-8")
    return merge(editor_ui(d), message("Input changed elsewhere. Your edit is saved in " + str(recovery), True))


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


def relative_time(when, now=None):
    now = now or dt.datetime.now(dt.timezone.utc)
    seconds = max(0, int((now - when).total_seconds()))
    if seconds < 60:
        return "just now"
    for unit, length in (("day", 86400), ("hour", 3600), ("minute", 60)):
        if seconds >= length:
            count = seconds // length
            return f"{count} {unit}{'s' if count != 1 else ''} ago"


def last_run_ui(state, cwd, text, *, branch=None, inspection=False):
    label = ""
    if cwd and text.strip() and not inspection:
        branch = git_branch(cwd) if branch is None else branch
        fp = fingerprint(cwd, text)
        match = next((m for m in history()
                      if m.get("fingerprint") == fp and m.get("branch", "") == branch
                      and m.get("status") not in ACTIVE), None)
        if match:
            when = dt.datetime.fromisoformat(match["started_at"])
            date = when.astimezone().strftime("%d %b %Y, %H:%M")
            rc = match.get("exit_code")
            outcome = f"Exit {rc}" if rc is not None else match["status"].capitalize()
            label = f"Last run {relative_time(when)} ({date}) · {outcome}"
    return response({"last_run": {"text": label, "hidden": not bool(label),
                                  "colour": theme(state)["muted"]}})


def submit(state, cwd, text):
    validate_script(text)
    headers = input_context(state, cwd, text, draft(state, cwd))
    actual_branch = git_branch(cwd)
    if headers.get("branch") and headers["branch"] != actual_branch:
        raise UserError("Git branch changed before submission.")
    if active_run(state):
        raise UserError("A run is already active.")
    ident = uuid.uuid4().hex
    path = RUNS / ident
    path.mkdir(mode=0o700)
    (path / "script.sh").write_text(text, encoding="utf-8")
    (path / "output.log").touch()
    m = {"id": ident, "cwd": cwd, "session_id": draft(state, cwd).setdefault("session_id", uuid.uuid4().hex),
         "branch": actual_branch, "git_common": common_dir(cwd), "context_headers": headers, "shell": SHELL,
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
        if context_path(m["cwd"]) != m["cwd"]:
            raise UserError("Working directory changed before execution.")
        if "git_common" in m and common_dir(m["cwd"]) != m["git_common"]:
            raise UserError("Git repository changed before execution.")
        if "branch" in m and git_branch(m["cwd"]) != m["branch"]:
            raise UserError("Git branch changed before execution.")
        env = dict(os.environ)
        # Remove Alfred-specific metadata and our UI variables from the child environment.
        env = {k: v for k, v in env.items() if not k.startswith("alfred_") and k not in
               {"cwd", "revision", "confirm", "view_run", "signature", "dirty", "inspection",
                "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_NAMESPACE"}}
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
        left, right = a["update"]["ids"], b["update"]["ids"]
        result["update"] = {"ids": {key: {**left.get(key, {}), **right.get(key, {})}
                                    for key in left.keys() | right.keys()}}
    return result


def reset_session(d):
    d.update(text="", revision=d["revision"] + 1, append_offsets={},
             run_id="", session_id=uuid.uuid4().hex, captured=False, manual_context="", capture_error="")


def current_run(state):
    cwd = state["current"]
    return draft(state, cwd).get("run_id", "") if cwd else ""


def run_items(state):
    cwd = state["current"]
    session = draft(state, cwd).get("session_id") if cwd else None
    entries = [{"text": "Current input", "value": ""}]
    runs = history()
    current = [m for m in runs if session and m.get("session_id") == session]
    previous = [m for m in runs if not session or m.get("session_id") != session]
    for group, title in ((current, "Session"), (previous[:30], "History")):
        if group:
            entries.append({"type": "separator"})
        for index, m in enumerate(group):
            stamp = dt.datetime.fromisoformat(m["started_at"]).astimezone().strftime("%d %b %H:%M:%S")
            name = str(len(group) - index) if title == "Session" else Path(m["cwd"]).name
            entries.append({"text": title + " · " + name + " · " + stamp + " · " + m["status"],
                            "value": m["id"]})
    return entries


def workspace_ui(state):
    result = merge(merge(context_ui(state), run_ui(state, current_run(state))), theme_ui(state))
    result = merge(result, message(""))
    cwd = state["current"]
    if not draft(state, cwd)["text"].strip() or context_problem(state, cwd, draft(state, cwd)):
        result = merge(result, response({"run": {"enabled": False}}))
    return result


def validation_ui(state, cwd, d, problem=None):
    problem = context_problem(state, cwd, d) if problem is None else problem
    warning = format_warning(d["text"])
    text = " · ".join(part for part in (warning, problem) if part)
    return response({"context_warning": {"text": text, "hidden": not bool(text)},
                     "run": {"text": "Run anyway  ⌘↩" if warning and not problem else "Run  ⌘↩"}})


def context_ui(state):
    cwd = state["current"]
    d = draft(state, cwd)
    items = [{"text": "Choose a project…", "value": ""}]
    registered = {entry["root"]: entry["name"] for entry in state.get("projects", {}).values()}
    paths = sorted(({p for p in state["drafts"] if p} | registered.keys()))
    items.extend({"text": registered.get(p, Path(p).name) + " — " + p, "value": p} for p in paths)
    branch = git_branch(cwd)
    problem = context_problem(state, cwd, d)
    try:
        project = snippet_context(d["text"]).get("project", "")
    except UserError:
        project = ""
    title = ("Project: " + project + "  ·  " if project else "") + (cwd + ("  ·  Git: " + branch if branch else "") if cwd else "Select a directory")
    return merge(validation_ui(state, cwd, d, problem), merge(last_run_ui(state, cwd, d["text"], branch=branch), response({
        "directory": {"text": cwd},
        "context": {"text": title},
        "recent": {"items": items, "selected": cwd},
        "editor": {"text": d["text"], "editable": not bool(active_run(state))},
        "run_picker": {"items": run_items(state), "selected": ""},
        "editor_label": {"text": "Input"},
    }, variables={"cwd": cwd, "revision": str(d["revision"]), "confirm": "", "inspection": ""})))


def run_ui(state, ident, previous="", inspection=""):
    active = active_run(state)
    p = theme(state)
    controls = {
        "run": {"enabled": not active and not inspection and bool(state["current"])},
        "clear": {"enabled": not active and not inspection},
        "new_session": {"enabled": not active},
        "editor": {"editable": not active and not inspection},
        "recent": {"enabled": not active and not inspection},
        "directory": {"enabled": not active and not inspection},
        "use_directory": {"enabled": not active and not inspection},
        "run_picker": {"enabled": not active},
        "cancel": {"enabled": bool(active and ident == active), "hidden": not bool(active and ident == active)},
        "stop_group": {"hidden": not bool(active and ident == active)},
        "copy_close": {"enabled": bool(ident and not active)},
        "copy_report": {"enabled": bool(ident)},
        "copy_full": {"enabled": bool(ident)},
        "reveal": {"enabled": bool(ident)},
    }
    if not ident:
        if previous == "empty":
            return {}
        cwd = state["current"]
        controls["run"]["enabled"] = controls["run"]["enabled"] and bool(draft(state, cwd)["text"].strip()) and not context_problem(state, cwd, draft(state, cwd))
        return response({**controls, "run_status": {"text": "Ready", "colour": p["muted"]},
                         "run_detail": {"text": "Output will appear here", "colour": p["muted"]},
                         "run_context": {"text": ""},
                         "output": {"text": output_html("", p)}},
                        variables={"view_run": "", "signature": "empty"})
    path = run_dir(ident)
    m = metadata(path)
    stat = (path / "output.log").stat()
    running = bool(active and ident == active)
    base = [ident, m["status"], m.get("exit_code"), stat.st_size,
            stat.st_mtime_ns, state.get("theme"), inspection, bool(active)]
    elapsed = max(0, (dt.datetime.now(dt.timezone.utc) -
                      dt.datetime.fromisoformat(m["started_at"])).total_seconds())
    tick = int(elapsed * 2) if running else None
    signature = json.dumps(base + [tick])
    if signature == previous:
        return {}
    try:
        old = json.loads(previous)
        if not isinstance(old, list):
            old = []
    except ValueError:
        old = []
    rc = m.get("exit_code")
    label = m["status"].capitalize()
    if running:
        label = ("◐", "◓", "◑", "◒")[tick % 4] + "  " + label
        detail = "Elapsed %.1fs" % elapsed
    else:
        label = {"succeeded": "✓  Succeeded", "failed": "✕  Failed",
                 "cancelled": "Cancelled", "interrupted": "Interrupted"}.get(m["status"], label)
        detail = "Exit " + str(rc) if rc is not None else "No exit code"
        if "duration_seconds" in m:
            detail += " · %.2fs" % m["duration_seconds"]
    size = stat.st_size
    detail += " · " + (str(size) + " B" if size < 1024 else "%.1f KiB" % (size / 1024))
    if m.get("error"):
        detail += " · " + m["error"]
    colour = {"succeeded": p["green"], "failed": p["red"],
              "interrupted": p["amber"], "cancelled": p["amber"]}.get(m["status"], p["accent"])
    ids = {"run_status": {"text": label, "colour": colour},
           "run_detail": {"text": detail, "colour": p["muted"]}}
    # Tick the status independently: never reload WebKit or the history picker
    # merely to animate the spinner or update the elapsed time.
    if old[:8] != base:
        ids.update(controls)
        ids["run_picker"] = {**controls["run_picker"], "items": run_items(state), "selected": inspection}
        ids["run_context"] = {"text": m["cwd"] + (" · " + m["branch"] if m["branch"] else "")}
        if not active:
            cwd = state["current"]
            ids.update(last_run_ui(state, cwd, draft(state, cwd)["text"], inspection=bool(inspection))["update"]["ids"])
        if old[:7] != base[:7] or (len(old) > 7 and old[7] != base[7]):
            text, _ = tail(path)
            ids["output"] = {"text": output_html(text, p, running)}
        if not active and not inspection and len(old) >= 8 and old[0] == ident and old[7]:
            ids["copy_close"] = {**controls["copy_close"], "focus": True}
    return response(ids, variables={"view_run": ident, "signature": signature})


def notify(text):
    # Pass text as an argument, never interpolate clipboard contents into AppleScript.
    with contextlib.suppress(OSError, subprocess.TimeoutExpired):
        subprocess.run(["/usr/bin/osascript", "-e",
                        'on run argv\n display notification (item 1 of argv) with title "ChatRun"\nend run',
                        text], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3)


def execute(mode, args):
    with locked() as state:
        active = active_run(state)
        if mode == "capture-open":
            if active:
                return "Active run"
            try:
                capture_input(state, clipboard())
            except (UserError, OSError, subprocess.SubprocessError, UnicodeError) as exc:
                # Do not open old executable input on a failed capture.
                capture_input(state, "")
                draft(state, state["current"])["capture_error"] = str(exc)
                persist(state)
            return "Input loaded"
        if mode == "append-hotkey":
            # Retained for legacy installations and compatibility tests only.
            if active:
                raise UserError("A run is active.")
            cwd = state["current"]
            if not cwd:
                raise UserError("Choose a working directory first.")
            context_path(cwd)
            d = draft(state, cwd)
            append_text(d, clipboard())
            persist(state)
            return "Added to " + Path(cwd).name
        if mode == "load":
            # Recover a run started by an older installed version before reimport.
            if active and not current_run(state):
                path = run_dir(active)
                m = metadata(path)
                state["current"] = m["cwd"]
                d = draft(state, m["cwd"])
                d.update(text=(path / "script.sh").read_text(encoding="utf-8"),
                         revision=d["revision"] + 1, append_offsets={}, run_id=active)
                persist(state)
            return workspace_ui(state)
        if mode == "theme":
            if args[0] not in THEMES:
                raise UserError("Unknown theme.")
            state["theme"] = args[0]
            persist(state)
            inspection = args[1].strip()
            return merge(theme_ui(state), run_ui(state, inspection or current_run(state), inspection=inspection))
        if mode == "inspect":
            if active:
                raise UserError("Wait for the active run.")
            ident = args[0].strip()
            if not ident:
                return workspace_ui(state)
            path = run_dir(ident)
            m = metadata(path)
            return merge(run_ui(state, ident, inspection=ident), response(
                {"editor": {"text": (path / "script.sh").read_text(encoding="utf-8"), "editable": False},
                 "context": {"text": m["cwd"] + ("  ·  Git: " + m["branch"] if m["branch"] else "")},
                 "context_warning": {"text": "", "hidden": True},
                 "run": {"text": "Run  ⌘↩"},
                 "last_run": {"text": "", "hidden": True},
                 "editor_label": {"text": "Executed input"}, "message": {"text": "Viewing saved run"}},
                variables={"inspection": ident, "confirm": ""}))
        if mode == "new-session":
            if active:
                raise UserError("Wait for the active run.")
            cwd = state["current"]
            reset_session(draft(state, cwd))
            persist(state)
            return merge(workspace_ui(state), message(""))
        if mode == "poll":
            if len(args) >= 4:
                cwd, rev = args[2:4]
                if cwd != state["current"] or str(draft(state, cwd)["revision"]) != rev:
                    return workspace_ui(state)
            inspection = args[4].strip() if len(args) >= 5 else ""
            ident = inspection or current_run(state)
            # No implicit history lookup: a new session starts with empty output.
            if not ident and not args[0].strip() and args[1] in ("", "empty"):
                return {}
            return run_ui(state, ident, args[1], inspection)
        if mode == "autosave":
            if active or (len(args) > 3 and args[3].strip()):
                return {}
            before = current_run(state)
            result = autosave(state, *args[:3])
            cwd = state["current"]
            d = draft(state, cwd)
            problem = context_problem(state, cwd, d)
            result = merge(result, last_run_ui(state, cwd, d["text"]))
            result = merge(result, validation_ui(state, cwd, d, problem))
            result = merge(result, response({"run": {"enabled": bool(cwd) and bool(d["text"].strip()) and not problem}}))
            if before and not current_run(state):
                result = merge(result, run_ui(state, ""))
                if problem:
                    result = merge(result, response({"run": {"enabled": False}}))
            return result
        if mode == "switch":
            if active:
                raise UserError("Wait for the active run.")
            new, old, rev, text = args[:4]
            inspection = args[4].strip() if len(args) > 4 else ""
            new = context_path(new)
            if inspection:
                raise UserError("Select Current input before changing context.")
            if not inspection and old == state["current"] and (draft(state, old).get("captured") or (text.strip() and (not old or snippet_context(text)))):
                d = draft(state, old)
                if str(d["revision"]) != rev:
                    return merge(workspace_ui(state), message("Input changed. Review before selecting a directory."))
                headers = snippet_context(text)
                project = headers.get("project")
                if project and project.casefold() not in state.get("projects", {}):
                    state.setdefault("projects", {})[project.casefold()] = project_entry(project, new)
                    target = resolve_context(state, headers, new)
                else:
                    target = resolve_context(state, headers, new)
                    if target != new:
                        raise UserError("Input targets " + target + ", not the selected directory.")
                check_text(text)
                if target != old:
                    dest = draft(state, target)
                    preserve_input(dest, text)
                    reset_session(dest)
                    dest.update(text=text, captured=True, manual_context=target)
                    reset_session(d)
                else:
                    save_draft(state, old, rev, text)
                    d["manual_context"] = target
                state["current"] = target
                persist(state)
                return merge(workspace_ui(state), message(""))
            if old.strip():
                if old != state["current"]:
                    return merge(context_ui(state), message("Context updated."))
                if not inspection and str(draft(state, old)["revision"]) == rev:
                    save_draft(state, old, rev, text)
            state["current"] = new
            draft(state, new)["manual_context"] = new
            persist(state)
            return merge(workspace_ui(state), message(""))
        if mode in {"save", "append", "start", "clear"}:
            if active:
                raise UserError("A run is already active. Wait or cancel it.")
            cwd, rev, text = args[:3]
            if len(args) > (5 if mode == "start" else 3) and args[-1].strip():
                raise UserError("Select Current input before editing or running.")
            if mode == "start" and not cwd:
                raise UserError("Select a working directory before running.")
            if mode == "start" and args[4] != cwd:
                raise UserError("Apply the directory field with Use directory before running.")
            if cwd == state["current"] and cwd and str(draft(state, cwd)["revision"]) != rev and mode in {"start", "append", "clear"}:
                if mode == "append":
                    d = draft(state, cwd)
                    append_text(d, clipboard())
                    persist(state)
                    return merge(workspace_ui(state), message(""))
                if mode == "start":
                    result = autosave(state, cwd, rev, text)
                    # Never execute a draft that changed since it was shown.
                    result = merge(result, editor_ui(draft(state, cwd)))
                    if "message" not in result.get("update", {}).get("ids", {}):
                        result = merge(result, message("Input updated. Review before running."))
                    return result
                return merge(editor_ui(draft(state, cwd)), message("Input updated. Review before clearing."))
            d = save_draft(state, cwd, rev, text)
            if mode == "save":
                persist(state)
                return merge(message(""), {"variables": {"revision": str(d["revision"]), "confirm": ""}})
            if mode == "append":
                append_text(d, clipboard())
                persist(state)
                return merge(workspace_ui(state), message(""))
            if mode == "clear":
                d.update(text="", revision=d["revision"] + 1, append_offsets={}, run_id="", capture_error="")
                persist(state)
                return merge(workspace_ui(state), message(""))
            if active:
                raise UserError("A run is already active. Wait or cancel it.")
            if context_path(cwd) != cwd:
                raise UserError("Working directory changed; select it again.")
            if not text.strip():
                raise UserError("Nothing to execute.")
            validate_script(text)
            input_context(state, cwd, text, d)
            ident = submit(state, cwd, text)
            d.update(revision=d["revision"] + 1, append_offsets={}, run_id=ident)
            persist(state)
            result = workspace_ui(state)
            # Only focus here if the returned UI actually represents a finished run.
            if result.get("update", {}).get("ids", {}).get("copy_close", {}).get("enabled"):
                result = merge(result, response({"copy_close": {"enabled": True, "focus": True}}))
            return result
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
        if mode == "copy-on-return":
            # Return is scoped to the Output pane, never to the editor.
            ident = args[0].strip()
            inspection = args[1].strip() if len(args) > 1 else ""
            if active or not ident or (inspection or current_run(state)) != ident:
                return {}
            mode = "copy-close"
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
            if mode == "copy-close":
                if active:
                    raise UserError("Wait for the active run before closing.")
                inspection = args[1].strip() if len(args) > 1 else ""
                if (inspection or current_run(state)) != m["id"]:
                    raise UserError("Selected result changed. Review it before copying.")
            output, _ = tail(path)
            report = ("[cwd] " + m["cwd"] + "\n[git] " + m["branch"] +
                      "\n[status] " + m["status"] + "\n[exit code] " + str(m["exit_code"]) +
                      "\n\n[script]\n" + (path / "script.sh").read_text(encoding="utf-8") +
                      "\n\n[output]\n" + output)
            subprocess.run(["/usr/bin/pbcopy"], input=report.encode("utf-8"), check=True, timeout=10)
            if mode == "copy-close":
                cwd = state["current"]
                inspection = args[1].strip() if len(args) > 1 else ""
                if cwd and not inspection and current_run(state) == m["id"]:
                    reset_session(draft(state, cwd))
                    persist(state)
                return {"finish": {}}
            return message("Report copied.")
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
                # Do not launch the previous input on a failed clipboard capture.
                raise SystemExit(1)
            return
        result = message(str(exc), True)
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
