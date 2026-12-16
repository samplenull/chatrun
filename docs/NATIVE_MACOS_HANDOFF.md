# ChatRun — native macOS handoff

Historical design handoff, 12 December 2026. Native implementation is now the maintained application; the Alfred prototype has been retired from the working tree. Historical references below describe the original migration, not current build or maintenance requirements. See [current development notes](NATIVE_MACOS_DEV.md).

## Baseline and scope

The working Alfred prototype is v0.1.8, commit `11e85db3b04a9afbf7ac313d9e01ff9f8b4ad8a2`, in [PR #2](https://github.com/samplenull/chatrun/pull/2). All 29 Python tests passed on the user's Mac (exit 0); project registration, contextual execution and the improved interface have been used successfully. The Python tests emit ResourceWarning for detached Popen objects; do not mistake these warnings for a verified worker leak or carry the process model over blindly.

Native work starts in `feat/native-macos` from that exact commit. Keep the Alfred branch and installed workflow usable until native acceptance; no merge or removal of the legacy implementation is implied. Prefer a separate persistent sibling worktree rather than changing the existing checkout. Native implementation should live under a clearly separated macOS package. The Alfred prototype and its tests are a behavioral reference, not runtime dependencies.

ChatRun is a lightweight, local clipboard-to-shell-to-result utility, **not** a terminal emulator, agent, snippet manager or workspace IDE. No Alfred, Python, WebKit, browser extension, network API or background polling dependency in the native app. Do not implement snippet accumulation, parallel runs, hidden/automatic execution, terminal emulation, interactive stdin, cloud sync or broad settings infrastructure for the first native iteration.

## Interaction contract

- A resident macOS accessory app (no Dock icon by default) with a discoverable menu/settings entry and configurable global hotkey. Default hotkey must not silently steal an existing shortcut; report registration conflicts. Launch at login can be an explicit optional setting.
- Hotkey reads the current clipboard snapshot, opens/reuses one window on the appropriate display and presents fresh editable Input. Never execute on capture. Remember the previously active application and restore focus after dismissing, where possible without requiring Accessibility permission.
- Resolve the snippet's execution context, display project, actual path, worktree and branch clearly; Run remains disabled when the target is unresolved or inconsistent.
- Cmd+Return runs once. One active execution globally; do not replace the active input on a new hotkey invocation. Show the active run instead.
- Running: incremental output, prominent native progress indicator and elapsed time; red Stop at the far-right edge, visible only while a run is active. No Cmd+. shortcut. Esc dismisses the window rather than killing a job. Do not make cancellation implicit.
- On completion or failure, show real exit status, duration and output. Focus Copy & Close; Return performs that action only in the completion context, not while editing multiline text. Keep Cmd+Shift+Return as an explicit shortcut. Copying the report and closing are one action; no automatic clipboard overwrite on completion.
- New capture starts with clean Input/Output, no old unrelated log. Closing without copying preserves current input and result; Copy & Close ends the current task. Preserve immutable executed script and output in history. Viewing history shows the matching read-only Input/Output and historical context, without replacing the editable current input.
- Re-running identical completed input is normal. Display a nonblocking hint, e.g. Last run 10 minutes ago (12 Dec 2026, 11:19) · Exit 0, matched by script, directory and branch. Never require a second Run merely because of history.
- Capture invalid content into the editor and show an inline warning; no duplicate macOS notification in the normal visible path. Detect ChatRun reports, JSON, recognizable HTML/XML, standalone URLs, and leading Markdown fences as advisory only. Run anyway may bypass format heuristics, never shell syntax or context checks. Empty/unreadable clipboard shows empty Input and an error; never run stale input. Shell syntax check is not proof of safety.

## Context protocol

The user's custom instructions in [llm-system-prompts/GPT6.2.md](https://github.com/samplenull/llm-system-prompts/blob/main/GPT6.2.md) now require:

```sh
# Project: ChatRun
# Branch: feat/native-macos
git status --short
```

Optional `# Worktree: <name or path>` can appear on its own line between Project and Branch. Parse literal leading comments only; reject duplicate/empty headers and Worktree/Branch without Project. Do not evaluate shell substitutions or fuzzy-match project names. A project is a logical, case-insensitive exact alias for a user-registered local directory/repository; no hardcoded local paths or project names.

Git: discover worktrees via `git worktree list --porcelain -z`; register the primary checkout and Git common-directory identity, not just whichever feature worktree happens to be selected. Project alone selects the primary checkout, Branch selects a unique matching worktree, Worktree selects exact basename or absolute path (including ~/), both must agree. Missing/ambiguous/unavailable targets block execution. Unknown names require one-time explicit registration. Without Project, a literal `# CWD: <absolute or home-relative directory>` selects an existing directory; reject CWD combined with Project, Worktree or Branch. Without either header, default to the user's home directory, with an optional explicit folder override for that input only; never silently inherit the last project's directory. Directory mode performs no worktree preparation. Revalidate the resolved directory, repository identity and branch at Run and immediately before shell launch. Reject Git environment overrides for context discovery. This is accidental-context protection, not a sandbox; shell scripts may explicitly change directory, and Git state may change concurrently after validation.

## Design and responsiveness

SwiftUI for structure, AppKit for precise window/focus/keyboard and native text editing where appropriate. Aim for Spotlight/Raycast-like speed and a restrained macOS appearance; no web-rendered UI. Use system materials, native transparency and Liquid Glass where supported and appropriate, with availability guards for older macOS versions. Keep input/output surfaces readable, support dark/light and Reduce Motion/Reduce Transparency. Smooth short window and state transitions, no continuous animations or timer when idle/hidden. Use a draggable native split divider; remember its position. Two aligned headers and footers, editor and log fill the remaining height. Input history selector belongs to Input. All actionable controls have consistent real button styling. Stop is the only destructive visual emphasis while running. System font for chrome, monospaced code; native syntax highlighting, selection and scrolling. Avoid wholesale text replacement during streaming output; batch presentation updates, retain scroll position when the user scrolls away, and do not block the main actor on I/O or Git commands.

## Execution and storage

Use Swift Foundation Process/Pipe (and narrowly scoped POSIX process-group management as necessary). Execute a finite multiline script in a noninteractive login zsh process with errexit and pipefail, matching the prototype; preserve actual exit status, stdout/stderr and shell semantics, never interpolate input into an AppleScript/shell wrapper. Close stdin. Cancellation must target the run's own process group, with graceful termination and bounded escalation; do not kill unrelated processes. A detached process can escape cancellation; document limitations. Draining output and process completion must be coordinated to avoid deadlocks or lost tail bytes. Closing the window does not cancel a run; define explicit app-quit behavior while active and mark abandoned/unknown outcomes interrupted, not success. No PTY. Shell preflight is `zsh -f -n` without executing input. Keep the existing 60 KiB input and 64 KiB bounded preview as initial compatibility limits; retain full raw logs on disk. Use event-driven callbacks rather than periodic filesystem polling. Expose plain report format for pasting into chat:

```
[cwd] ...
[git] ...
[status] ...
[exit code] ...

[script]
...

[output]
...
```

Use owner-only Application Support directories/files, separate Dev and Stable data/preferences, no telemetry. Retain a run ID, immutable script, full output log and metadata (context, branch, timestamps, real status/exit, fingerprint). Treat all clipboard and output content as untrusted plain text. Keep full-log reveal and copy raw output available. Existing Alfred data must remain untouched: if an import is useful, make it an explicit, read-only-source, non-destructive operation, starting with project aliases; never silently import pending executable input or share mutable state. History import can wait. No credentials should be printed or committed.

## Build, signing, install (reuse existing projects)

Source references inspected:
- [EchoChronicles local signing and packaging](https://github.com/samplenull/ecco-chronicles/blob/main/docs/MENU_APP_INSTALL.md)
- [EchoChronicles build](https://github.com/samplenull/ecco-chronicles/blob/main/scripts/build-menubar.sh)
- [EchoChronicles install](https://github.com/samplenull/ecco-chronicles/blob/main/scripts/install-menubar.sh)
- [EchoChronicles signing commit #160](https://github.com/samplenull/ecco-chronicles/commit/f85baa39fc0fbc33b0f6fce03565a917b64b6e33)
- [Bluetti local signing](https://github.com/samplenull/bluetti-mac/blob/main/docs/LOCAL_SIGNING.md)
- [Bluetti build](https://github.com/samplenull/bluetti-mac/blob/main/scripts/build-app.sh)

Use SwiftPM and a real .app bundle with repeatable scripts, following the simpler EchoChronicles local GUI pattern. Proposed stable identifiers (keep unchanged after first install): `com.samplenull.chatrun` and `com.samplenull.chatrun.dev`; stable and dev bundles `~/Applications/ChatRun.app` and `~/Applications/ChatRunDev.app`. The existing Alfred bundle ID is a workflow identifier, not permission to overwrite its data directory. Dev must be clearly marked and not intercept Stable's hotkey; use separate configurable shortcuts or explicit conflict handling.

Signing is a requirement from the first native build:
1. Explicit nonempty SIGN_IDENTITY override has priority.
2. Otherwise on local machines read the existing single-line plain-text identity file at `${XDG_CONFIG_HOME:-$HOME/.config}/local-macos-signing/identity` (certificate name or SHA-1). Never source/eval it, log certificate details or commit private keys/identity config. Invalid, empty, unreadable or unavailable configured identity fails the build. Do not silently downgrade.
3. If no local identity is configured, or in hosted CI without override, use ad-hoc signing. SIGN_IDENTITY=- is an explicit ad-hoc override.
4. Local certificate signing uses codesign --force --timestamp=none --sign with the resolved identity. Existing Apple Development identity is sufficient; no new certificate or notarization setup required for local testing. Dev may use get-task-allow if debugging requires it; Stable must not. No App Sandbox entitlement for the unrestricted local shell-runner use case. Do not weaken OS security controls.
5. Verify with codesign --verify --strict; check bundle ID. Build and stage the complete bundle on the destination volume before replacing installed app, gracefully quit only the exact target bundle, refuse replacement during an active run, retain/restore previous bundle on installation failure. Keep Dev and Stable isolated. Show version/build, Git revision, build time in About; derive build number from git rev-list --count HEAD like the existing projects. Do not claim notarization or permission retention without local verification. Verify designated requirements across two rebuilds on the user's Mac.

Initial scripts: `scripts/build-app.sh`, `scripts/install-app.sh` with explicit Dev/Stable modes, and a concise test/info command. Dev first; no Stable rollout until acceptance. Verify Swift tests and packaging via macOS CI if configured, plus real local integration checks.

## Acceptance and implementation sequence

1. Native build/install/signing foundation, global hotkey and single responsive window with native split editor/output. No placeholder controls presented as working.
2. Port metadata parser, registry and resolver with tests first; port runner, cancellation, streamed output and immutable run storage; copy/report/history/inline validation. Retain all relevant regression tests from `tests/test_runner.py`, translate rather than deleting safety coverage.
3. Test on the actual Mac: first capture and project registration; automatic switching among real projects/worktrees; mismatch rejection; repeat Run; syntax/format warning; failure/stop; large output; keyboard completion and focus restoration; hotkey while running; hide/reopen; signed reinstall and Dev/Stable isolation. Check idle CPU/wakeups, responsiveness and scroll behavior.
4. Iterate visual details in real use, not speculative feature expansion. User-confirmed acceptance before replacing or retiring Alfred.

No native app code or tests have been implemented in this handoff commit. No new signing identity is needed if the shared config already works. Keep source and behavior claims grounded in actual tests.
