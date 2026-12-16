# ChatRun

A lightweight native macOS utility for running copied shell snippets and returning their output to AI conversations — without searching for a terminal tab.

**Version 0.5.0 — Automatic worktree preparation, semantic output, and a keyboard-first review workflow.** No Alfred, Python runtime, model, API key or cloud service is required.

## Install from source

Requires macOS 15 or later and Swift/Xcode command-line tools.

```sh
swift test --package-path macos/ChatRun
bash scripts/install-app.sh --stable
```

The installer builds, signs, verifies and installs the release configuration into `~/Applications/ChatRun.app`. The configured local signing identity is used automatically. For a separate debug build, use `--dev` instead.

Stable and Dev have separate bundle identifiers, settings, project registries and run histories. Quit Dev before launching Stable if they share a global shortcut. Update the running app through Terminal or another runner, not through its own active command.

## Development

For quick changes run `swift test --package-path macos/ChatRun --skip 'ContextTests|ShellRunnerTests'`. For a full regression pass use `swift test --package-path macos/ChatRun --parallel --num-workers 4`. The full suite includes real Git and shell-process integration tests. See the [development notes](docs/NATIVE_MACOS_DEV.md).

## Use

Click the menu bar icon to open the workspace; right-click or Control-click for the menu. The Effects menu offers Light sweep, Aurora (Metal), Soft reveal, Phosphor and independently configurable motion cues. Preferences persist separately in Dev and Stable. Output follows the tail on each run until you scroll away; return to the bottom to resume. Child processes receive `NSUnbufferedIO=YES` by default unless explicitly configured otherwise; tools that honor it can stream output more promptly.

1. Copy a complete shell snippet and press the capture shortcut (Stable default Option–Command–R; Dev default Control–Option–Command–R).
2. Review the script and resolved project, worktree and branch. Register a project alias or explicitly choose a folder when needed.
3. Press **Run** or Command–Return. Output streams into the floating workspace. Stop cancels the active process group; hiding the window does not cancel it.
4. After completion, press Return or **Copy & Close** (Command–Shift–Return) to copy the selected report and close the workspace. Long output automatically opens in **Compact** only when the completed scan substantially reduces the output or the preview is truncated. Control–Tab switches between Output and Compact and returns focus to the copy action. **Raw** copies the full raw output; **Log** reveals the saved file in Finder. **Paste** in the Input header captures clipboard text for review.

### Background completion

The menu bar glyph switches to a static play marker while a command runs, including workspace preparation; no menu bar animation or timer is used. Enable **Completion Notifications** in the right-click menu to receive a local macOS notification for successful, failed or interrupted runs of any duration when the workspace is inactive. Success is silent; errors use the system notification sound if allowed. Cancelled runs are silent. Notifications are off by default, require macOS permission and are configured independently in Dev and Stable. Clicking a notification opens the workspace; copying the corresponding report or raw output clears its notification. Commands, paths and output are not included.

### Project context

```sh
# Project: ChatRun
# Branch: main
git status --short
```

An optional Worktree header selects an exact local worktree by basename or path. Project aliases are explicitly registered. Worktree and Branch must agree; unresolved or conflicting context blocks execution. For commands outside a registered project, use an absolute directory or a home-relative path (including `~`) in a literal CWD header:

```sh
# CWD: ~/Library/Developer
du -sh *
```

Headerless snippets start in your home directory. Choose Folder can override that default for the current input only; the last project's directory is never inherited. CWD cannot be combined with Project, Worktree or Branch. An invalid or unavailable explicit path blocks execution. Git metadata is displayed if present, but directory mode never prepares a worktree.

### Output and typography

Output highlights Git references and changes, build progress, test results and diagnostics without modifying the saved log or copied report. Explicit ANSI colors take precedence. Warnings and errors receive a small gutter marker; the Output border retains the run outcome until the next run or clear, including in History. The optional Outcome pulse briefly emphasizes the border before it settles; Reduce Motion and Effects off keep the static indicator.

Right-click the menu bar icon and choose **Typography** to configure the shared Input and Output font family, style, size, line height, character spacing and ligatures. The optional Victor Mono preset uses an installed SemiBold face, 18 pt and 115% line height; system monospaced remains the default. Dev and Stable keep independent preferences.

If the requested branch has no worktree, ChatRun previews a preparation plan and creates the worktree only on Run. An existing local branch is reused. Otherwise ChatRun selects the explicit remote or base, the repository-local Git `checkout.defaultRemote` preference, `origin`, an unambiguous cached tracking ref, or the sole configured remote, in that order. A missing tracking ref triggers a targeted fetch of the requested branch, not a fetch of all branches. Forks with both `origin` and `upstream` work without manual preparation.

Optional preparation headers, when the branch does not yet exist locally:

```sh
# Project: Demo
# Branch: fix/feature
# Remote: upstream

git status --short
```

To explicitly create a new branch from an existing local or remote-tracking ref, use `# Base: main` or `# Base: origin/main` instead of Remote. Remote and Base are mutually exclusive and require Project and Branch. They do not change an existing local branch, worktree or upstream configuration. Base creation is blocked if a tracking ref for the requested branch already exists. For a different default remote in a specific repository, run `git config --local checkout.defaultRemote upstream` there; remove that setting with `git config --local --unset checkout.defaultRemote` to restore automatic selection.

Configure Worktree allows an explicit path, remote or new branch base when needed. Multiple remotes without a clear default still require a choice. No branch is silently created from main, no automatic retry against another remote is attempted after a failed fetch, and preview never performs network or Git mutation. A failed preparation blocks the script; preparation messages are included in the run log.

### Project directories

Use the menu bar's **Registered Projects → Configure <project>…** to edit the registered repository path and optionally set an absolute worktrees directory (home-relative paths are supported). Existing registrations without this setting keep the legacy sibling layout.

For example:

```text
~/Projects/ChatRun/
├── chatrun/
└── worktrees/
    └── fix-context/
```

With the worktrees directory configured, newly prepared worktrees use the branch name with slashes replaced by hyphens, without repeating the repository name. A Worktree basename selects the name in that directory; an absolute Worktree path remains authoritative. Existing worktrees are discovered through Git regardless of their location. If the configured directory does not exist but its parent does, it is created only on Run, after successful fetch when needed. Preview and saving project settings are read-only with respect to the Git repository and worktrees.

To relocate a project, stop active runs and other agents, move the primary checkout outside ChatRun, repair linked worktrees using `git worktree repair`, and use `git worktree move` for linked worktrees. Then explicitly update the repository and worktrees paths in Configure. ChatRun does not move or delete files or change old run records. Replay of an old absolute context fails closed after relocation; edit the saved command and resolve the new context before executing. Dev and Stable have independent registries.

### Run history

Saved runs remain immutable. **Run Again** runs the saved script in its original directory and Git context after revalidation; a changed or unavailable target blocks replay. **Edit & Run** loads the saved script into editable Input without executing it, preserving the saved context until you explicitly change the headers or choose a folder. Replacing unsaved input requires confirmation. Every execution creates a new history entry.

### Compact reports

Compact scans eligible completed logs in the background, folds routine progress and repetition, and preserves sampled diagnostics and outcomes. Gaps in original line numbers identify omitted ranges. It requires no AI inference. Compact is hidden if the scan produces no useful reduction (unless the Output preview is truncated). It is an excerpt, not a guarantee that every relevant line survived; use the full saved log for dense or unfamiliar output.

### Execution and privacy

ChatRun runs one finite noninteractive login-zsh script at a time, with errexit and pipefail. It never automatically executes clipboard content or overwrites the clipboard on completion. It is not a sandbox, persistent terminal, or PTY. Scripts and logs can contain secrets; review them before sharing. There is no telemetry or external inference.

See [native development and acceptance notes](docs/NATIVE_MACOS_DEV.md) for details, limitations, signing and verification, and [output-processing research](research/foundation/followup/README.md) for the Compact design and experiments.
