# ChatRun

A native Alfred 6 workflow for collecting shell command blocks from a chat, reviewing them, running them in a chosen working directory, and returning complete results without opening a terminal.

**Status: v0.1.3 experimental.** The runner and native UI are in development; the first local Alfred import and lifecycle tests are required before relying on it for data-changing commands.

## Install from source

Requires Alfred 6 with Powerpack, macOS, Python 3.9+ (including a working `/usr/bin/python3`, usually installed with Command Line Tools), and `/bin/zsh`.

```sh
python3 -m unittest discover -s tests -v
python3 build.py
open dist/ChatRun.alfredworkflow
```

The build creates an importable package locally. No runtime Python dependencies, terminal emulator, browser extension or API key are required.

## Use

1. Invoke Alfred with `chatrun`. Type an absolute working directory (or `~/...`) and press **Use folder**. Check the resolved path and Git branch.
2. Copy a command block in the browser. Click **Add clipboard**, or use the separate append hotkey after configuring it. Each clipboard block is appended to the selected directory's Input, separated by blank lines. Repeated identical last blocks are rejected.
3. Repeat for additional blocks. Open ChatRun and review/edit the combined script. Edits are saved automatically as you type. Clipboard additions appear automatically while the window is open, and the active session is restored on reopening. No Save or Refresh action is required.
4. Press **Run** (⌘↩). The script is saved as an immutable per-run input; it remains visible beside its own Output. Editing Input disconnects the old result, so no unrelated output is shown. An identical script in the same directory warns and requires a second explicit Run.
5. **Copy & close** copies the report and, when viewing the active completed run, finishes the session. The next window opens with empty Input and Output, retaining the working directory. **Copy** copies the report without closing; **Raw** copies the raw log; **Log** reveals the full log. The Output picker lets you inspect earlier runs with their exact read-only input; choose **Current input** to return to editing. **New** explicitly starts a fresh session.

Three Hotkey Trigger objects are initially unassigned. Open (e.g. ⌥⌘R) shows the active session; Append (e.g. ⌥⌘A) adds clipboard text without opening a window; optional Capture & Open combines appending and opening for single-block runs (e.g. ⌥⌘C). Keyword equivalents: `chatrun`, `chatrun-add`, `chatrun-capture`. Capture requires an already selected working directory. No hotkey executes clipboard content. Plain Open never imports clipboard text automatically.

## First local smoke test

Choose the local ChatRun checkout as the working directory. Copy these as two separate blocks; append each with the hotkey, then open the workflow and verify the exact script before Run.

```sh
printf 'working directory: %s\n' "$PWD"
git branch --show-current
label="ChatRun smoke test"
```

```sh
printf '%s\n' "$label"
printf 'stderr sample\n' >&2
sleep 2
printf 'done\n'
```

Expected: resolved directory and branch are correct, variable survives between blocks, stderr and stdout are captured, final status is Succeeded / Exit 0, and the report pastes into chat. No repository changes are made.

Then check the following independently:
- Failure: `printf 'before\n'; exit 7` — failed, exit 7, output retained.
- Fail-fast: `false | true` followed on a new line by `printf 'NOT REACHED\n'` — failure, second line not executed.
- Cancellation: `printf 'starting\n'; sleep 30; printf 'done\n'` — Cancel, wait for final state.
- Close/reopen: run the same sleep test, close the window without Cancel, reopen with the hotkey. Check if the job and log survive and whether multiple windows are created.
- Environment: `pwd; printf '%s\n' "$PATH"; command -v python3; python3 --version; command -v php; command -v git` — compare to the shell in the normal terminal. Login zsh is not necessarily identical to interactive zsh.
- Large output: `head -c 100000 /dev/zero | tr '\000' x` — a bounded preview but a full 100000-byte file (unless login startup emits additional text).
- Context: select another directory, append a block there, then switch back; the inputs should not be mixed. A path typed but not applied must never execute.
- Replay: execute an identical harmless script again. First Run warns, second Run confirms.
- Clipboard: verify that append does not change clipboard or switch focus; copy report should not execute or send anything.

If something fails, open Alfred's workflow debugger and report the error, a screenshot or the generated log. Do not test mutating migrations or deployment commands until the smoke tests pass.

## Execution contract and intentional limitations

- A finite multiline script executes in one noninteractive login zsh process, with errexit and pipefail. This is **not** a persistent terminal session; cwd changes, variables and activated virtual environments do not carry across runs. Shell fail-fast has normal zsh exceptions.
- One active run globally, an editable session per resolved working directory, explicit context selection. Last selection is remembered. No automatic extraction of all chat code, browser inspection or automatic execution.
- UI is a native text editor and an HTML output preview with local lexical highlighting of JSON-like tokens, error/warning/success terms and numbers. Midnight, Graphite and Paper palettes are persisted. No ANSI colour emulation, editor token highlighting, PTY or interactive stdin in v0.1. The two native panes stretch with the window; a draggable divider and true tab control are not documented by Alfred. The preview is bounded to 64 KiB, control sequences are filtered for the display/report, and raw output is saved separately.
- Input is limited to 60 KiB (safe argument size). Edits autosave on change. External appends are synchronized while the window is open. During a run, editing and switching context are disabled. A stale Run refreshes the editor instead of executing unseen commands. Conflicting edits from another window are retained locally for recovery. Separate block reordering is via editing the combined script.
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
