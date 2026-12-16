# Native macOS development

The maintained application is the native package under
`macos/ChatRun`; see [handoff](NATIVE_MACOS_HANDOFF.md) for the product contract.
Native 0.5.0 supports separate Dev and Stable installations. The Stable build is intended for local use; complete the acceptance checks on the target Mac before relying on it for critical commands.

## Build and install

macOS 15 or newer with Swift/Xcode command-line tools.

```sh
swift test --package-path macos/ChatRun
bash scripts/install-app.sh --dev
```

The installer builds, signs, verifies and stages the replacement on the
destination volume before asking the exact installed bundle to quit.
The shared local signing identity is used automatically; a configured identity
that fails does not silently fall back to ad-hoc signing. SIGN_IDENTITY=-
explicitly selects ad-hoc signing. Dev is ~/Applications/ChatRunDev.app,
bundle ID com.samplenull.chatrun.dev. Stable has a separate identity,
preferences and Application Support directory. Install it from main with
`bash scripts/install-app.sh --stable`. Settings, registered projects and
run history are not automatically migrated from Dev. Quit Dev before launching
Stable if both use the same hotkey.

**Update an installed ChatRun bundle through Terminal or the other ChatRun variant, not through
an active command in that same bundle.** The app vetoes termination while a run is active,
including attempts by its own installer.

## Test workflow

Use the existing Swift package; no separate test harness is needed.

- Quick feedback for changes to parsing, output, highlighting and input policy:
  `swift test --package-path macos/ChatRun --skip 'ContextTests|ShellRunnerTests'`.
- Full regression check: `swift test --package-path macos/ChatRun --parallel --num-workers 4`.
  ContextTests and ShellRunnerTests use independent temporary fixtures and real
  subprocesses. The ordinary unfiltered `swift test --package-path macos/ChatRun`
  remains available for serial diagnosis.
- Run the full suite before merging. A successful full suite does not verify
  AppKit keyboard behavior; use Dev for a focused manual smoke test.
- Pull-request CI runs the full suite and compiles Release (without packaging).
  Main and manual CI also verify signed Dev and Stable bundles. Superseded
  runs for the same PR/ref are cancelled.

## Workflow

- Dev capture shortcut: Control–Option–Command–R. Stable default:
  Option–Command–R. Three selectable shortcuts are available from the menu.
  Registration conflicts are reported. Capture reads the clipboard but never
  executes it. The Paste action beside History in the Input header replaces the draft with
  clipboard text for review. The workspace does not inspect the clipboard
  before an explicit capture; an empty Paste leaves the existing draft intact. Show Workspace resumes the current in-memory task. Click the
  menu bar icon to show the workspace; right-click or Control-click for its menu.
- The floating workspace hides when it loses key focus, except during its own
  sheets/context mutation. Escape or closing the window hides it without
  terminating an active command. Focus restoration is best effort.
- Register a project alias once by choosing its checkout root. Git discovery
  selects worktrees by exact branch/path and common-directory identity.
  Headerless captures default to the home directory, with an optional per-input Choose Folder override. A literal `# CWD: /path` or `# CWD: ~/path` selects an existing directory without project registration or worktree preparation; conflicting or invalid headers block execution.
- Missing worktrees are planned during preflight and created only on Run. Local branches and unambiguous remote branches are resolved automatically; Configure Worktree permits an explicit path, remote or base. No default base is guessed. Git may invoke normal repository hooks during creation. Preparation is logged, and a failed preparation blocks the shell. Stop cancels at the next safe Git operation boundary.
- Registered Projects allows explicitly forgetting an alias without changing
  Git or deleting files. Existing project registrations are preserved.
- Review the actual resolved directory, branch and input. Cmd+Return or Run
  launches one finite script. Format warnings require explicit Run Anyway
  confirmation; syntax/context errors cannot be bypassed. Syntax is checked
  with zsh -f -n. The resolver and script are checked again on execution.
- Output streams in bounded batches. ANSI foreground colors (standard,
  bright, 256-color and RGB) and bold are supported. Other terminal control
  sequences are discarded rather than interpreted. Stop targets the run's own
  process group, TERM followed by KILL after two seconds. A new capture while
  running shows the active task, not new clipboard content.
- Completion shows real exit status and duration. Copy & Close copies an
  immutable report and ends the task. Cmd+Shift+Return is the explicit
  shortcut; plain Return copies in completion focus, not in the input editor.
  Copy Raw and Full Log are available for saved results. History is selected
  from Input and is read-only; returning to Current Input restores its draft.
  Run Again replays a saved script in its exact saved context, revalidated by the runner. Edit & Run loads it into editable Input without executing; changing headers or choosing a folder releases the saved target. Replacing unsaved input requires confirmation. New runs create separate history entries.
- System/Light/Dark and Editor Font Size (12–22 pt, default 15) are persisted.
  TextKit lexical syntax coloring does not modify the script; complex
  heredocs and nested substitutions are not a full zsh grammar parse.
  The floating workspace uses an inset split editor, a compact title-area
  action strip and native rounded primary buttons. Midnight is the dark editor
  palette. The Effects menu offers Light sweep (default), Aurora (Metal-baked
  artwork), Soft reveal, Phosphor and independent focus, caret, running and
  outcome cues. Choices persist independently in Dev and Stable. Effects are
  decorative, respect Reduce Motion and stop when hidden. See the
  [motion study](WORKSPACE_MOTION.md) for experimental measurements and limitations. Run is emphasized for a fresh task; Stop replaces it while
  running; Copy & Close takes precedence after completion, alongside Run
  Again. Raw and Log are secondary buttons beside Copy & Close. History opens a native
  menu without consuming editor width. Context and the last-run hint are
  separated in the footer. No continuous timer/spinner while hidden or idle.

## Background completion

The status item changes its template glyph on the transition into or out of a run, including workspace preparation, without starting a timer or animation. The opt-in Completion Notifications menu item requests local notification authorization. Only terminal success, failure or interruption while the workspace is inactive can produce a notification, regardless of duration; cancellation is silent. Successful report or raw output copy clears the matching notification. No script, path or output is sent to Notification Center. Notification clicks reopen the current workspace. macOS notification settings and Focus may suppress delivery.

Acceptance: enable the menu option in Dev, allow notifications, run `sleep 12` and switch to another app; repeat with `sleep 12; exit 7`. Check distinct titles, exit and duration, click-to-reopen, notification for short inactive runs, no notification when focused, cancelled or disabled, and clearing the matching notification after copying output, and no persistent menu bar animation. Verify Dev and Stable settings are independent.

## Compact reports

The output header shows Output until a compact report is ready. After
completion, runs with at least 4 KiB or 40 line breaks are scanned in the
background. The Output / Compact tabs appear only after a useful scan (or when the Output preview is truncated). For a complete preview, Compact must save at least five lines and 10% of lines with a net byte reduction, or at least 1 KiB and 10% of bytes. Automatic selection additionally requires at least 40% reduction with ten lines saved or 4 KiB saved. Control+Tab switches between the two available tabs and returns focus to Copy & Close. Return copies the selected report and closes the workspace
in completion review; Return in the Input editor continues editing.
New runs are candidates for automatic Compact at 16 KiB, 120 line breaks or a truncated preview; the main copy action waits for that scan and selects Compact only if the result qualifies.
Smaller runs and historical results open in Output. Copy & Close copies
the usual report with its 64 KiB preview. A failed scan leaves Output
available.
Inspect the numbered evidence, then use **Copy Compact & Close** or
Cmd+Shift+Return to copy that exact body with the saved script, working
directory, Git branch, status, exit code and any runner error. Switching
back to Output preserves the prepared compact report. Copy Raw Output and Reveal Full Log
in Finder remain available as the Raw and Log buttons beside Copy & Close.

Compact is deterministic and scans only completed logs. It replaces the experimental
local model and requires no Apple Intelligence setup. Numbers refer to
sanitized lines. Consecutive identical lines use a range and repetition
count. Routine build/test progress and runs of ten or more rows differing
only by a single incrementing number keep the endpoints. Gaps in original line numbers identify
omitted ranges. Treat the result as an excerpt, especially for tabular data,
parallel tasks or unfamiliar tools.

The scanner reads 64 KiB chunks, preserving UTF-8 and terminal escape state.
It clips the middle of individual lines over 8 KiB with an explicit marker.
When folded rows exceed an estimated 16 KiB, it keeps the beginning and
end plus bounded early and recent samples of diagnostics, their context,
and outcomes. The 16 KiB threshold selects this strategy, not a clipboard
size limit. Dense diagnostics can exceed the samples. The full file stays
available on disk. Only the runner determines execution status.

## Execution and data

A narrowly scoped POSIX launcher creates a process group atomically,
sets the child's cwd and stdin to /dev/null, and starts noninteractive
login zsh with errexit/pipefail. The Swift runner reads combined stdout/stderr
through an event-driven pipe (with `NSUnbufferedIO=YES` by default unless inherited explicitly), retains a 64 KiB tail preview and writes raw
output to disk. Input is limited to 60 KiB. No PTY, interactive stdin,
terminal emulation, parallel runs, background polling, telemetry or network API.

Run data is owner-only under ~/Library/Application Support/ChatRun Dev
(or ChatRun for Stable). Each run has script.sh, output.log and metadata.json.
A per-build store lock prevents duplicate native instances from running against
the same store. Dev and Stable are isolated; do not run both against shared
projects simultaneously. A previous active record without a verified outcome
is recovered as interrupted. An intentionally detached process may escape
group cancellation. Descendants retaining the output pipe after the shell
exits are given a bounded drain period; an incomplete drain is interrupted,
not reported as success. Git identity checks protect against accidental
context mistakes, not malicious commands or concurrent Git changes.

Run data is retained without automatic pruning. Raw output copy decodes bytes
as UTF-8; output.log preserves the bytes. ANSI preview beginning mid-sequence
after truncation can lose the earlier style. Clipboard and logs may contain
secrets; review before sharing. No automatic clipboard overwrite or execution.

## Local acceptance checklist

1. Capture a harmless multiline script, register or import the project,
   verify actual worktree/branch and Run. Check stdout/stderr, exit 0,
   Return / Copy & Close and focus restoration.
2. Repeat the same input; check last-run hint and separate history entries.
   Inspect an old run and return to Current Input; draft must survive.
3. Test exit 7, false | true, invalid syntax, report/JSON/URL warnings,
   missing or conflicting worktree/branch, headerless home default, folder override, explicit CWD and invalid/conflicting CWD.
4. Run a sleep command, hide/reopen during execution, capture again, Stop;
   check progress, real cancelled status and no unrelated processes killed.
5. Run a harmless large-output command; check bounded preview, full raw log,
   scrolling and ANSI coloring. Check Copy Raw and Full Log. Confirm that Run
   Again starts tail-follow, scrolling up pauses it, and returning to the bottom
   resumes it. Check Effects off/on, persistence after relaunch and Reduce Motion.
6. Check both monitors, light/dark, font sizes, floating focus behavior,
   primary buttons and workspace layout on the installed macOS, idle CPU/wakeups and permission stability.
7. Reinstall from Terminal or the other ChatRun variant. Compare designated requirements locally:
   codesign -d -r- ~/Applications/ChatRunDev.app
   codesign --verify --strict ~/Applications/ChatRunDev.app

A successful build or core test suite does not establish GUI integration,
focus behavior, local login shell configuration, process escape behavior,
performance or signing permission retention on the user's Mac.
