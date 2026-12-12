# ChatRun

A native Alfred 6 workflow for quickly running a copied shell snippet in a chosen working directory and returning its result without opening a terminal.

**Status: v0.1.8 experimental.** The runner and native UI are in development; the first local Alfred import and lifecycle tests are required before relying on it for data-changing commands.

## Install from source

Requires Alfred 6 with Powerpack, macOS, Python 3.9+ (including a working `/usr/bin/python3`, usually installed with Command Line Tools), and `/bin/zsh`.

```sh
python3 -m unittest discover -s tests -v
python3 build.py
open dist/ChatRun.alfredworkflow
```

The build creates an importable package locally. No runtime Python dependencies, terminal emulator, browser extension or API key are required.

## Use

1. Assign the workflow's single global hotkey (e.g. ⌥⌘R). Copy a complete shell snippet and press it. ChatRun opens with fresh Input.
2. If the snippet contains a registered Project header, the target is resolved automatically. If not, choose the folder explicitly. For an unknown named project, this registers its name and repository root for future snippets.
3. Review Input and the resolved directory/branch. Press **Run** (⌘↩).
4. Once the run finishes, focus moves to **Copy & Close**. Press Return (or ⌘⇧↩), then paste the report into chat. Copy is explicit, including failed runs; the clipboard is never overwritten merely because a worker finished.

`chatrun` resumes the workspace without reading the clipboard; `chatrun-capture` loads fresh clipboard input. No shortcut executes code directly.

### Project context protocol

Put plain comments at the beginning of each project-specific executable shell block:

```sh
# Project: ChatRun
# Branch: feat/chatrun-v0.1
git status --short
```

Project names are matched case-insensitively against an explicitly registered local directory. For Git projects, registering a worktree registers its primary checkout and Git common directory. ChatRun discovers worktrees with `git worktree list --porcelain -z`. With no Worktree or Branch header, the primary checkout is used. Branch selects a unique matching worktree; Worktree selects an exact directory basename or absolute path (including ~/). If both are present, both must match. Missing, invalid, ambiguous, or conflicting context blocks execution until resolved. A headerless capture requires a new explicit directory choice every time, even if the previous snippet used that project.

Header values are literal, not evaluated as shell. Only leading comments are parsed, duplicates/empty headers are rejected, and Branch/Worktree require Project. The target is checked again at Run, and the worker checks the resolved path, Git common directory and actual branch before launching. This protects against accidental context errors; it is not a sandbox or a guarantee against concurrent Git changes after the final check or scripts that change directories themselves.

Projects are stored locally in workflow state; nothing is sent to an external service. A new capture does not append to previous input. Empty clipboard input opens an empty editor. ChatRun warns about its own reports, plain JSON, recognizable HTML/XML, standalone HTTP(S) URLs and leading Markdown fences in the workspace. These format checks are advisory: Run anyway is available when the shell syntax and execution context are valid. A shell syntax check (`zsh -f -n`) runs before execution. This is only a format/syntax check, not proof of safety or command validity. An active run cannot be replaced. Unexecuted replaced input can be recovered from `recovered-draft.txt`.

## First local smoke test

Copy this single block, press the capture hotkey, choose the ChatRun checkout on first use, and verify the exact script before Run.

```sh
# Project: ChatRun
printf 'working directory: %s\n' "$PWD"
git branch --show-current
label="ChatRun smoke test"
printf '%s\n' "$label"
printf 'stderr sample\n' >&2
sleep 2
printf 'done\n'
```

Expected: resolved directory and branch are correct, variable survives between lines, stderr and stdout are captured, final status is Succeeded / Exit 0, and the report pastes into chat. No repository changes are made.

Then check the following independently:
- Failure: `printf 'before\n'; exit 7` — failed, exit 7, output retained.
- Fail-fast: `false | true` followed on a new line by `printf 'NOT REACHED\n'` — failure, second line not executed.
- Cancellation: `printf 'starting\n'; sleep 30; printf 'done\n'` — Cancel, wait for final state.
- Close/reopen: run the same sleep test, close the window without Cancel, reopen with the hotkey. Check if the job and log survive and whether multiple windows are created.
- Environment: `pwd; printf '%s\n' "$PATH"; command -v python3; python3 --version; command -v php; command -v git` — compare to the shell in the normal terminal. Login zsh is not necessarily identical to interactive zsh.
- Large output: `head -c 100000 /dev/zero | tr '\000' x` — a bounded preview but a full 100000-byte file (unless login startup emits additional text).
- Context: select another directory and capture a snippet there, then switch back; the inputs should not be mixed. A path typed but not applied must never execute.
- Replay: execute an identical harmless script again. A single Run starts it again; the previous execution is displayed as informational history.
- Clipboard: verify that capture does not change clipboard before a run; copy report should not execute or send anything.

If something fails, open Alfred's workflow debugger and report the error, a screenshot or the generated log. Do not test mutating migrations or deployment commands until the smoke tests pass.

## Execution contract and intentional limitations

- A finite multiline script executes in one noninteractive login zsh process, with errexit and pipefail. This is **not** a persistent terminal session; cwd changes, variables and activated virtual environments do not carry across runs. Shell fail-fast has normal zsh exceptions.
- One active run globally, an editable session per resolved working directory, explicit context selection. The project registry is remembered; fresh captures never implicitly inherit the last directory. No automatic extraction of all chat code, browser inspection or automatic execution.
- UI is a native text editor and an HTML output preview with local lexical highlighting of JSON-like tokens, error/warning/success terms and numbers. Midnight, Graphite and Paper palettes are persisted. No ANSI colour emulation, editor token highlighting, PTY or interactive stdin in v0.1. The two native panes stretch with the window; a draggable divider and true tab control are not documented by Alfred. The preview is bounded to 64 KiB, control sequences are filtered for the display/report, and raw output is saved separately.
- Input is limited to 60 KiB (safe argument size). Edits autosave on change. Input changes are synchronized while the window is open. During a run, editing and switching context are disabled. A stale Run refreshes the editor instead of executing unseen commands. Conflicting edits from another window are retained locally for recovery. New clipboard captures replace the current input rather than accumulating blocks.
- Closing a window is intended not to cancel a job. Cancellation sends a request to its worker, which signals its own child process group. It cannot guarantee termination of processes that deliberately detach or outlive a failed worker. Commands spawning independent background daemons or requiring a TTY are outside the supported scope.
- A worker disappearing without final status is marked interrupted, not succeeded. Local UI/process lifecycle still needs validation on the installed Alfred/macOS build.
- Raw log copy may contain control sequences or large amounts of data; prefer a report or attaching the full log file for very large output. Clipboard, script and logs may contain secrets. Review before sharing.
- State and run artifacts are local, under Alfred's workflow data directory (fallback: `~/Library/Application Support/Alfred/Workflow Data/com.samplenull.chatrun`). Each run has `script.sh`, `output.log`, `metadata.json` and worker diagnostics. Logs are not automatically pruned in v0.1; remove unwanted run data only when no job is active. No telemetry.

## Development

```text
workflow/ChatRun.alfredui/ui.json    Native UI definition
workflow/ChatRun.alfredui/runner.py  UI adapter, state and runner
build.py                            Generates info.plist and workflow ZIP
tests/test_runner.py                Runner tests with isolated temporary storage
docs/alfred-ui-research.md          Research and reference implementations
```

See [Alfred UI research](docs/alfred-ui-research.md) for source references and the implementation rationale.

### v0.1.1 UI iteration

Based on the first successful local smoke test, this iteration reduces the window size, groups actions, uses the documented system monospace font, and shows concise local timestamps. As of v0.1.2, polling runs every half-second while the window is open (not a background daemon). Edits autosave, and external appends refresh the editor without manual action. The real Alfred event ordering, focus after Copy & close, and Capture & Open wiring still need a local test. Close the old window before importing an updated workflow; check hotkey assignments after re-import.

### v0.1.2 draft workflow

Save and Refresh controls were removed. Local validation: keep the editor open, append a clipboard block using the global hotkey, then edit the text and close/reopen the window. Both the new block and the manual edit should persist without additional actions. Check typing responsiveness and that programmatic text updates do not trigger unwanted user-edit events. Run always requires an explicit confirmation of the displayed script.

### v0.1.3 workspace redesign

The native layout uses a Border root and a weighted two-column Flex center. Both panes fill the available height. Three palettes can be selected in the top toolbar. Output is rendered locally as escaped HTML with a restrictive content security policy; raw output and copied reports are not modified by the visual highlighting. The Output picker groups runs from the active session and recent history. History inspection is read-only and does not replace stored Input. Closing without copying preserves the session. Quick Run is deliberately not implemented. Validate pane resizing, colour rendering, WebKit output updates/selection, and session reopening on a real Alfred installation.

### v0.1.4 scope reduction

Focus on a single copied snippet, a visible run, and returning the result. Accumulation is deferred. The original Open hotkey identifier is retained but now loads the clipboard before opening. Reimport may require checking the hotkey assignment. The existing two-pane UI and execution engine are unchanged apart from removing the append control. Test fresh capture with a previous input and output present, and verify that copying and closing the result returns focus to the browser.

### v0.1.6 execution feedback

History selection is in the Input header. Output has a separate large status line, elapsed time and result detail. Stop is red and visible only while the selected run is active; there is no dedicated Stop shortcut. The status glyph advances with the existing half-second pulse, without reloading the output on timer-only updates. Completed runs request focus on Copy & Close; Return is scoped to the Output pane so it does not intercept multiline editor input. The original ⌘⇧↩ shortcut remains available. The Return action is ignored before completion and for stale results. Native focus, Return routing and rendering need verification in Alfred. As of v0.1.8, capture warnings and ordinary clipboard errors are shown in the workspace instead of a notification.

### v0.1.7 repeat execution

An identical completed script can be run again immediately. The Input footer shows the most recent completed matching run in the same directory and branch, using relative time, local date and exit code (or terminal status if no exit code is available). This is informational, not a confirmation. One globally active run remains enforced. The previous-run line is refreshed when input/context changes or a run completes.

### v0.1.8 compact workspace

Both panels use matching header and footer heights. Output status shares its heading row, and the elapsed/result detail shares the second row with the Input history hint. The duplicate output path is hidden; the top context bar shows the selected workspace or historical run. All actions use bordered native buttons. The active Stop button sits in the far-right header region with a red accent container. Clipboard capture opens the workspace with the captured text and an advisory format warning or blocking syntax/context error. Empty or unreadable clipboard input cannot expose old executable input as the newly captured snippet.
