#!/usr/bin/env python3
"""Build an importable Alfred 6 workflow from checked-in sources."""
import json
from pathlib import Path
import plistlib
import uuid
import zipfile

ROOT = Path(__file__).resolve().parent
SOURCE = ROOT / "workflow"
BUNDLE = "ChatRun.alfredui"
VERSION = "0.1.1"


def uid(name):
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "https://github.com/samplenull/chatrun/" + name)).upper()


def obj(name, kind, version, config):
    return {"uid": uid(name), "type": "alfred.workflow." + kind, "version": version, "config": config}


def keyword(name, title, description):
    return obj(name, "input.keyword", 1, {"keyword": name, "argumenttype": 2,
                                         "withspace": False, "text": title, "subtext": description,
                                         "skipuniversalaction": True})


def hotkey(name):
    # Leave shortcuts unassigned at import; don't steal existing user shortcuts.
    return obj(name, "trigger.hotkey", 2, {"action": 0, "argument": 0,
               "focusedappvariable": False, "focusedappvariablename": "",
               "hotkey": 0, "hotmod": 0, "leftcursor": False, "modsmode": 0,
               "relatedAppsMode": 0})


def connection(target):
    return {"destinationuid": uid(target), "modifiers": 0,
            "modifiersubtext": "", "vitoclose": False}


def plist():
    objects = [
        keyword("chatrun", "ChatRun", "Open the command draft and recent run"),
        hotkey("open-hotkey"),
        obj("ui", "userinterface.alfredui", 1,
            {"path": BUNDLE, "launchmode": 1, "stackview": False}),
        keyword("chatrun-add", "ChatRun: Append Clipboard", "Append to the selected directory's draft"),
        hotkey("append-hotkey"),
        obj("append", "action.script", 2, {"type": 11, "scriptargtype": 1,
            "scriptfile": "", "script": 'exec /usr/bin/python3 "$PWD/ChatRun.alfredui/runner.py" append-hotkey',
            "escaping": 0, "concurrently": False}),
        keyword("chatrun-capture", "ChatRun: Capture & Open", "Append clipboard and show the draft"),
        hotkey("capture-hotkey"),
        obj("capture", "action.script", 2, {"type": 11, "scriptargtype": 1,
            "scriptfile": "", "script": 'exec /usr/bin/python3 "$PWD/ChatRun.alfredui/runner.py" capture-open',
            "escaping": 0, "concurrently": False}),
    ]
    layout = {"chatrun": (80, 80), "open-hotkey": (80, 190), "ui": (360, 80),
              "chatrun-add": (80, 330), "append-hotkey": (80, 440), "append": (360, 330),
              "chatrun-capture": (80, 560), "capture-hotkey": (80, 670), "capture": (250, 560)}
    return {
        "bundleid": "com.samplenull.chatrun",
        "name": "ChatRun",
        "description": "Local command drafts, execution and output history",
        "createdby": "samplenull",
        "version": VERSION,
        "webaddress": "https://github.com/samplenull/chatrun",
        "disabled": False,
        "objects": objects,
        "connections": {uid(n): [connection(t)] for n, t in [
            ("chatrun", "ui"), ("open-hotkey", "ui"),
            ("chatrun-add", "append"), ("append-hotkey", "append"),
            ("chatrun-capture", "capture"), ("capture-hotkey", "capture"), ("capture", "ui")]},
        "uidata": {uid(n): {"xpos": x, "ypos": y} for n, (x, y) in layout.items()},
        "readme": "Open with chatrun. Select a directory, append clipboard blocks, review and Run. Assign preferred hotkeys in the workflow editor. See the GitHub README for setup and limitations.",
    }


def build():
    ui = SOURCE / BUNDLE / "ui.json"
    runner = SOURCE / BUNDLE / "runner.py"
    json.loads(ui.read_text(encoding="utf-8"))
    compile(runner.read_text(encoding="utf-8"), str(runner), "exec")
    out = ROOT / "dist" / "ChatRun.alfredworkflow"
    out.parent.mkdir(exist_ok=True)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("info.plist", plistlib.dumps(plist(), sort_keys=False))
        for path in (ui, runner):
            z.write(path, path.relative_to(SOURCE).as_posix())
    with zipfile.ZipFile(out) as z:
        assert z.testzip() is None
        plistlib.loads(z.read("info.plist"))
    print(out)


if __name__ == "__main__":
    build()
