# Native macOS development

The Alfred v0.1.8 prototype is unchanged. The native SwiftPM package is
under `macos/ChatRun`; see [handoff](NATIVE_MACOS_HANDOFF.md).

## First milestone — Dev UI foundation

This build captures and edits clipboard text, parses leading context
headers, displays a read-only Output pane, and resumes the current
workspace without reading the clipboard. It deliberately cannot execute
commands: registration, resolution, preflight, process lifecycle and
history are the next milestone. Parsed metadata is marked unresolved.
The Output pane explicitly states that the runner is not connected.

Default Dev hotkey: Control–Option–Command–R. Stable uses
Option–Command–R. The menu bar provides three selectable shortcuts;
registration failures are reported and a previously registered working
shortcut is retained when a replacement fails. No Accessibility
permission is intentionally requested. Escape or closing the window
dismisses it; the previous app is reactivated on a best-effort basis.
Capture starts fresh; Show Workspace preserves the current in-memory input.
The split view uses AppKit autosave. The app is an accessory and uses
native system material, native monospaced text views and SwiftUI headings.

Not implemented yet: arbitrary shortcut recording, syntax highlighting,
format warnings, resolved context, persistence of drafts, runner,
cancellation, copy/report, history, or run-dependent termination veto.
There is no Run button until the execution safeguards exist.

## Build and install

macOS 15 or newer with Swift/Xcode command-line tools. From the native
worktree:

```sh
swift test --package-path macos/ChatRun
bash scripts/install-app.sh --dev
```

The installer builds, verifies, stages the app in ~/Applications,
requests graceful termination of the exact installed target, and refuses
replacement if the running copy does not quit. It does not touch Alfred or
the Stable bundle. An existing shared local signing identity is used
automatically, as in EchoChronicles and Bluetti Monitor. A configured
identity that fails is not silently replaced by an ad-hoc signature.
Explicit SIGN_IDENTITY=- selects ad-hoc signing.

The Dev bundle is ~/Applications/ChatRunDev.app with ID
com.samplenull.chatrun.dev. Stable packaging is supported by --stable
but must not be installed until native acceptance.

Inspect the signature locally (do not paste certificate details into
public logs):

```sh
codesign --verify --strict "$HOME/Applications/ChatRunDev.app"
codesign -d -r- "$HOME/Applications/ChatRunDev.app"
```

## Dev smoke test

- Capture copied text with the Dev hotkey. Check that the input is
  editable, Output stays empty, and no command can run.
- Check malformed and duplicate headers, empty clipboard and multiline
  paste. Check smart quote and dash substitutions are disabled.
- Resize both panes, drag the divider, close with Escape, and use Show
  Workspace to resume. A fresh capture replaces the old input.
- Try the hotkey on both displays; verify previous-app focus restoration.
- Verify global hotkey registration conflicts, menu fallback and the
  Dev marker. Observe idle CPU and wakeups.
- Reinstall Dev twice and compare the designated requirements locally.

A successful macOS build is not proof of correct focus, shortcuts,
transparency, split persistence or signing behavior on the user's Mac.
