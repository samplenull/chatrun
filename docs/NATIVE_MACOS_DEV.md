# Native macOS development

The Alfred v0.1.8 prototype is unchanged. The native SwiftPM package is
under `macos/ChatRun`; see [handoff](NATIVE_MACOS_HANDOFF.md).

## Dev milestone — UI and Git context

This build captures and edits clipboard text, resolves registered project
headers against Git worktrees, displays a read-only Output pane, and resumes
the current workspace without reading the clipboard. It deliberately cannot
execute clipboard commands yet: process lifecycle and
history are the next milestone. The Output pane explicitly states that
execution is not connected.

Default Dev hotkey: Control–Option–Command–R. Stable uses
Option–Command–R. The menu bar provides three selectable shortcuts;
registration failures are reported and a previously registered working
shortcut is retained when a replacement fails. No Accessibility
permission is intentionally requested. Escape or closing the window
dismisses it; the previous app is reactivated on a best-effort basis.
Capture starts fresh; Show Workspace preserves the current in-memory input.
The split view uses AppKit autosave. The app is an accessory and uses
native system material, native monospaced text views and SwiftUI headings.

Appearance is selectable from the menu bar: System, Light or Dark.
Dark uses a graphite editor background. The input uses lightweight lexical
shell coloring (comments, strings, variables, command words, options,
keywords and operators) via TextKit temporary attributes; it does not modify
the script. Complex shell grammar, heredoc bodies and nested substitutions
are not fully parsed. ANSI output rendering is deferred. Editor Font Size
in the menu applies to both panes (12–22 pt, default 15), persisted per build
identity. The original app icon is rendered at build time from Swift artwork;
Dev has a separate badge and compact two-line menu glyph. Format warnings are advisory; zsh -f -n checks syntax without
running the script. No clipboard script runs in this build.

### Context

- Register an exact project alias once by choosing the root of its main or
  linked checkout. The primary checkout and Git common directory are stored.
- Headerless captures require a fresh Choose Folder action. Named contexts
  select an exact branch/worktree; mismatches cannot be bypassed with an
  unrelated folder selection. Git discovery runs off the UI thread.
- For a missing worktree with an explicit Branch header, choose Create
  Worktree, select the path and confirm. Existing local branches and fetched
  remote-tracking branches are supported. No automatic fetch, checkout of
  another worktree, or clipboard script execution occurs. Git may run its
  normal repository hooks as part of worktree creation. To create a brand-new
  branch, use Git explicitly for now; base-branch selection is not implemented.
- Dev and Stable keep distinct project registries in Application Support.
  The Alfred registry has not been imported or changed.

Not implemented yet: arbitrary shortcut recording, grammar-aware syntax highlighting,
ANSI rendering, persistence of drafts, runner, cancellation,
copy/report, history, or run-dependent termination veto. The app does refuse
termination while a context mutation is active. There is no Run button until
execution safeguards exist.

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
- Register a real project from a linked worktree, resolve its primary and
  feature checkouts, check mismatched headers, and create a disposable
  worktree for an existing branch. Verify a new capture without Project
  does not inherit the previous folder.
- Change Appearance to Dark, Light and System; confirm the selected mode
  persists on relaunch. Check long lines and left-edge padding.
- Resize both panes, drag the divider, close with Escape, and use Show
  Workspace to resume. A fresh capture replaces the old input.
- Try the hotkey on both displays; verify previous-app focus restoration.
- Verify global hotkey registration conflicts, menu fallback and the
  Dev marker. Observe idle CPU and wakeups.
- Reinstall Dev twice and compare the designated requirements locally.

A successful macOS build is not proof of correct focus, shortcuts,
transparency, split persistence or signing behavior on the user's Mac.
