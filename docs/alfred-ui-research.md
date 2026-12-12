# Alfred UI: practical research for ChatRun

**Research date:** 2026-12-12  
**Scope:** Alfred 6 native UI workflows, shell execution, process lifecycle, output capture, and working contexts.  
**Status:** desk research, not a tested ChatRun implementation.

## 1. Summary

Alfred 6 is a credible platform for ChatRun. Two complementary existing workflows are particularly relevant: Vítor Galvão's Run Command demonstrates the shell-facing workflow and its ergonomics; Copper-Eye's yt-dlp workflow demonstrates a native Alfred UI front end controlling a long-running Python-managed command. The official Brain Outsourcing, Timers and Try Alfred UI workflows provide additional UI patterns.

The proposed architecture is a native Alfred UI with a small local Python runner, an append-only output file per execution, structured execution metadata and a short-lived polling script. No server, permanent daemon, browser extension or database is necessary for the first prototype. This is a proposal, not an implementation decision.

## 2. Reference implementations

Evidence levels: **source** = relevant source code inspected; **description** = README, official Gallery or author post inspected; **lead** = search result or secondary example index only. No workflows were executed on macOS for this report.

| Workflow | Evidence | Relevance |
| --- | --- | --- |
| [Run Command](https://alfred.app/workflows/vitor/run-command/) | Gallery description | Shell environment, working directory, execution history, exit status, saved output |
| [yt-dlp Media Extractor](https://github.com/Copper-Eye/yt-dlp-alfred) | UI and Python source | Background subprocess, live log, polling, cancellation |
| [Brain Outsourcing](https://github.com/alfredapp/brain-outsourcing-workflow) | README + secondary example index | Streaming responses, actions, attachments-related UI patterns to explore |
| [Timers](https://github.com/alfredapp/timers-workflow) | README + secondary index | External window, multiple stateful records, periodic refresh |
| [Try Alfred UI](https://github.com/alfredapp/try-alfred-ui-workflow/) | official documentation + secondary index | Fast native UI prototyping, testing JSON independently |
| [Text Transformer](https://alfred.app/workflows/alfredapp/) | Gallery listing + secondary index | List/detail, editable input, generated output, shortcuts |
| [Network Quality (community version)](https://www.alfredforum.com/topic/24289-network-quality-speed-test-workflow/) | author post | macOS CLI tool presented via Alfred UI; source implementation still to inspect |
| [Scratch'n'Stick](https://www.alfredforum.com/topic/24317-%F0%9F%93%9D-scratchnstick-%C2%A0stratchpad-and-sticky-notes/) | search result | Scratchpad / standalone windows; persistent drafts are worth exploring |
| [Whisper Alfred](https://www.alfredforum.com/topic/24308-whisper-alfred-090-talk-to-type/) | search result | Start/stop/cancel operation from recording window |
| [Clipboard History rebuild](https://www.reddit.com/r/Alfred/comments/1y29dxg/i_rebuilt_my_clipboard_history_workflow_with/) | search result | Clipboard-focused native UI discussion; exact implementation not verified |

### 2.1 Run Command: existing shell workflow

The [official Gallery page](https://alfred.app/workflows/vitor/run-command/) documents:
- Running a command without opening Terminal, with shell configuration loaded, including aliases/functions.
- The frontmost Finder window determines the working directory.
- A notification reports exit status; output appears in Text View.
- A modifier suppresses opening output, another opens command history.
- History supports rerunning commands and Quick Look of stored output.
- Universal Action accepts selected files/text as arguments and maintains a separate history.

This overlaps substantially with ChatRun. Before building everything from scratch, install and try Run Command on a real development project. Its main documented differences from our target are Finder-driven cwd, a single-command keyword entry, and Text View rather than a dedicated multi-line editor/live run view. These are differences in the documented interface, not proof that it cannot perform multiline input or live output. Inspect its source before adopting its shell invocation strategy; the [author's collection](https://github.com/vitorgalvao/alfred-workflows) is a starting point.

### 2.2 yt-dlp: concrete implementation

Reviewed:
- [DownloaderUI.alfredui/ui.json](https://github.com/Copper-Eye/yt-dlp-alfred/blob/main/DownloaderUI.alfredui/ui.json)
- [DownloaderUI.alfredui/scripts/ytdlp_ui.py](https://github.com/Copper-Eye/yt-dlp-alfred/blob/main/DownloaderUI.alfredui/scripts/ytdlp_ui.py)
- [Author's forum thread](https://www.alfredforum.com/topic/24234-alfred-ui-ytp-dlp-media-extractor/) and [Reddit post](https://www.reddit.com/r/Alfred/comments/1y0z83y/ytdlp_media_extractor_alfred_6_ui/).

Observed in source:
- Native window uses a vertical layout with a URL field, picker, status, progress bar, selectable read-only textarea and action buttons.
- The UI invokes Python with separate modes for fetch, download, poll, cancellation, toggling logs and cleanup.
- UI feedback is updated before async format fetching.
- A Pulse invokes the polling mode with a one-second delay.
- Download starts through subprocess.Popen, writes stdout and merged stderr to a file and creates a new session. Its PID is saved.
- Poll reads a short tail of the log (30 lines), calculates UI state and emits JSON updates. The interval can be changed or disabled.
- Cancellation attempts SIGTERM on the process group and falls back to the process PID.
- The UI log is monospace (Menlo), read-only and selectable, configured to follow the end.
- A quit event invokes cleanup. Do not infer from this alone that every child is stopped on window close.

What ChatRun should borrow: separation of execution and UI polling, immediate visual feedback, output-file-backed preview, cancellation of a process group, concise state updates and a reveal/open-folder action.

What not to copy:
- The downloader interprets domain-specific completion and error markers in text output. Arbitrary scripts require a real exit status from the waiting parent, not inference from log strings.
- Reading the entire file every poll is unnecessarily expensive for compiler or database logs. Read bounded bytes or track an offset.
- A PID alone is not a durable process identity. Guard against stale state and PID reuse; only signal the verified job group.
- A SIGTERM request is not proof of completed cancellation. Represent cancelling separately and record the final outcome after waiting.
- Shared temporary state and a single log fit one downloader job but do not fit durable multi-context run history.
- The fetched repository metadata did not identify a license. Treat as a reference for independent implementation, not code to copy, unless reuse rights are established.

### 2.3 First-party UI examples

[Brain Outsourcing](https://github.com/alfredapp/brain-outsourcing-workflow) is an official LLM interface (BSD-3-Clause according to repository metadata). The community example index identifies its Pulse and incremental Markdown updates as a streaming pattern. For ChatRun, test whether native textarea updates work similarly without sacrificing selection, scrolling or performance; raw logs are not Markdown.

[Timers](https://github.com/alfredapp/timers-workflow) is an official external window managing several timers (BSD-3-Clause according to repository metadata). The example index describes a one-second Pulse and reusable cells. Useful for understanding persistence and external-window lifecycle, not evidence that arbitrary subprocesses survive closing an Alfred window.

[Try Alfred UI](https://alfred.app/workflows/alfredapp/try-alfred-ui/) is the official live JSON playground. Prototype the editor, read-only log, picker and state updates here before building a full workflow. It reduces debugging ambiguity between the JSON schema and our Python code.

## 3. Community findings and developer aids

A particularly useful discovery is [Hemmingsson/alfred-ui-skill](https://github.com/Hemmingsson/alfred-ui-skill), an MIT-licensed third-party reference for agents. Its [examples index](https://github.com/Hemmingsson/alfred-ui-skill/blob/main/skills/alfred-ui/references/examples.md) maps public workflows by interaction pattern, including list/detail, polling, streaming, forms, dashboards, asynchronous jobs and reusable actions. Its README also describes a checker and schema reference files.

The index lists practical conventions: share button/shortcut actions; use initial loading feedback before slow work; refresh data only on change; modularize larger UI JSON; turn polling off when idle. It also identifies mistakes in existing examples (e.g. colour spelling, incorrect copy type, and confusion between sheet settings and JSON actions). Check these against the installed Alfred version and official API before using them.

Another useful lead is [adlio/alfrusco](https://github.com/adlio/alfrusco), a Rust library whose README describes Alfred 6 UI builders and script-response testing. The author reports that failed scripts or non-JSON stdout may be silently dropped in the UI, and notes uncertainty around notification delivery. This is a community observation to reproduce, not a guaranteed API behavior. No Rust dependency is proposed for ChatRun.

Community discussions:
- [How are you using the new Alfred UI Toolkit?](https://www.reddit.com/r/Alfred/comments/1ycmpag/how_are_you_using_the_new_alfred_ui_toolkit/)
- [Alfred 6's new workflow UI](https://www.reddit.com/r/Alfred/comments/1y25zmn/alfred_6s_new_workflow_ui_is_way_more_exciting/)
- [Availability Workflow](https://www.reddit.com/r/Alfred/comments/1y42e8y/alfred_60_availability_workflow/)
- [Option+Enter in custom windows](https://www.alfredforum.com/topic/24244-option-enter-in-custom-windows-from-alfred-ui/)
- [Per-window Show in Dock option](https://www.alfredforum.com/topic/24255-per-window-show-in-dock-option-for-alfred-uis/)

These are discovery leads, not tested implementation references. The [andreisuslov Clipboard History repository](https://github.com/andreisuslov/alfred-clipboard-history) README retrieved during this research documents a bundled Swift application and LaunchAgent, with Alfred 5 support. That conflicts with the apparent native UI rebuild discussed elsewhere; do not use it as a verified native Alfred 6 implementation until the correct branch/version is located.

The yt-dlp forum thread also records a distribution mistake: an initially empty release and inclusion of local prefs.plist. Keep machine-specific configuration and runtime data out of git and test the actual exported workflow artifact.

## 4. API map (only the parts relevant to ChatRun)

Primary references: [Toolkit](https://www.alfredapp.com/help/alfredui/), [Tutorials](https://www.alfredapp.com/help/alfredui/tutorials/), [Workflow object](https://www.alfredapp.com/help/workflows/user-interface/alfredui/), [Pulse](https://www.alfredapp.com/help/alfredui/pulse/), [JSON actions](https://www.alfredapp.com/help/alfredui/actions/json/), [Changelog](https://www.alfredapp.com/changelog/).

| Need | Candidate mechanism |
| --- | --- |
| Multi-line script editor | textarea |
| Output | selectable read-only textarea, bounded tail; open original log separately |
| Working directory | picker, searchable dataview, or native folder dialog (verify exact dialog API) |
| Start/Cancel | button and shared shortcuts |
| Status | label; indeterminate or elapsed status rather than invented percent |
| UI updates | JSON actions returned by backend scripts |
| Periodic refresh | pulse script; change interval to 0 when inactive |
| History | dataview plus detail area |
| Copy result | clipboard action or pbcopy; verify return focus and paste behavior |
| Exit/return value | finish to downstream Workflow objects |
| UI lifecycle | launched/quit events; test internal and external modes |

The Pulse documentation specifies that stdout JSON is applied on the UI event thread, its interval can be reconfigured, and arguments can use variables but not direct component values. Use a selected run ID variable, not direct textarea reads from Pulse. A delay-based interval avoids intentionally overlapping ticks. Start at ~0.5–1 s only during active execution and profile before lowering it. Exact keyboard focus, scrolling and native window behavior need on-device tests.

## 5. Working contexts: avoid pretending to be a terminal

The critical distinction: a terminal tab is a live shell session; a ChatRun job is a finite script. Separate jobs do not automatically share shell variables, cwd changes, aliases, functions or virtual environment activation.

Possible cwd strategies:
| Strategy | Benefit | Problem |
| --- | --- | --- |
| Global last cwd | very simple | unsafe when switching projects/threads |
| Named contexts | explicit, stable, reusable | manual selection |
| Frontmost Finder folder | established Run Command pattern | browser workflow often has no relevant Finder folder |
| Active iTerm2 cwd | bridge from existing terminal | selection ambiguous; shell integration required |
| ChatGPT thread URL mapping | automatic when recognized | Firefox active URL access may require permissions or an extension |
| Persistent shell per context | closer to real terminal | complex lifecycle, environment leakage, state and security |

**Proposed first prototype:** explicit named context with absolute cwd, last-selected context, and clear full path + detected Git branch before Run. If no context is configured, choose a folder; do not silently execute in home or workflow bundle. A context is per worktree, not per repository or branch name. Branch is a read-only display of the current Git state. Record resolved cwd and branch at submission time. A multiline script shares one shell for the duration of that job; future jobs begin at the configured cwd. No implicit persistence of `cd`, exports or shell state.

Explore browser context as a separate adapter only after the basic model works. If a recognized thread identifier is available, map it to a context; otherwise require explicit selection or visible last-used suggestion. Capture the source before Alfred steals focus. Do not read conversation content, transmit URLs, rely on screen scraping, or silently infer cwd from a command. Keep thread mapping optional and local.

Shell environment is a separate decision. Alfred is not an interactive terminal; test PATH, Homebrew, selected Python, virtualenvs, and login/non-login startup files against the existing iTerm2 setup. Consider explicit shell/environment profiles and an optional login-shell mode; avoid unconditionally sourcing interactive rc files (prompts, plugins, output, TTY assumptions).

## 6. Runner proposal

- Save immutable input script and metadata before execution; run exactly the reviewed script.
- Launch a per-run worker and execute the script in its own process group, with explicit cwd and no interactive stdin in v1. Worker waits and records actual exit/signal status even if the UI is closed, subject to lifecycle testing.
- Use stdout/stderr merged into one append-only file for display order. Python unbuffered mode is useful but not a universal buffering solution. Do not require a PTY for v1.
- Separate raw output from the runner's metadata. Preserve original bytes; decode safely for preview, bound preview size, and escape/control-filter terminal sequences for presentation.
- State transitions: queued/starting → running → succeeded/failed, or cancelling → cancelled/failed; interrupted/unknown if the worker dies without completion. Record UTC timestamps, cwd, shell, command fingerprint, duration and exit/signal status. Atomically update metadata.
- Cancel the verified process group, wait, optionally escalate after a grace period. Test child/grandchild behavior, no PID-reuse targeting. Escaped processes and interactive commands remain unsupported.
- Disable Run while submission is in flight; guard backend against duplicate starts. A fingerprint over script + cwd (and shell/profile where appropriate) can warn about repeated jobs, but never automatically block legitimate reruns.
- For multiline commands default to fail-fast, with a documented option to continue. Bash errexit is not a guarantee for every compound command; do not claim it detects all failures.
- Keep private run data in Alfred's workflow data directory, not cache if users expect persistence. Restrict permissions, keep data out of git, support deletion/retention. No automatic secret detection guarantee. Avoid xtrace by default; input scripts and outputs can contain secrets. Never auto-execute clipboard contents.
- Clipboard modes: copy full output; copy bounded report with clear truncation marker and metadata; reveal log file for large output. Avoid automatic paste/send to browser initially.

Illustrative storage (not an API contract):

```text
workflow-data/
  contexts.json
  runs/<unique-id>/
    script.sh
    output.log
    metadata.json
```

No database, persistent shell, network API or permanent daemon is proposed. One active job globally is a reasonable initial restriction if multi-window handling proves complicated; do not silently imply concurrency support.

## 7. Technical spike / acceptance checklist

These are tests to perform locally, not completed tests.

| ID | Test | Success condition |
| --- | --- | --- |
| UI-1 | Hotkey while Firefox active | Clipboard text opens in a multiline editor; nothing executes |
| UI-2 | Native input/output | Exact multiline text preserved, Unicode works, selectable output, keyboard shortcuts don't conflict |
| UI-3 | Pulse | Slow job leaves UI responsive; incremental preview updates; no idle polling |
| UI-4 | Close/reopen | Behavior documented; no silent orphan or duplicate run; recover status from disk |
| UI-5 | Large output | 100 MB synthetic log saved intact; preview remains bounded; full file can be revealed |
| RUN-1 | Shell/environment | Compare cwd, PATH, python3, shell startup and Git branch to iTerm2 |
| RUN-2 | Multiline | Variable assignment and subsequent use in same run; cwd changes local to job |
| RUN-3 | Failure | stdout+stderr captured; exit 7 recorded; subsequent command behavior matches policy |
| RUN-4 | Cancellation | Long-lived parent and child terminated appropriately; final status accurate |
| RUN-5 | Repetition | Double Run cannot submit same job twice; intentional rerun allowed |
| RUN-6 | Recovery | Worker killed or UI closed; incomplete job not falsely marked succeeded |
| CTX-1 | Two worktrees | Correct path and branch shown; switching context cannot run in wrong location |
| CTX-2 | Stale context | Deleted/moved folder fails visibly; no home-folder fallback |
| CLIP-1 | Return to chat | Copy result, reopen/focus browser manually; no auto-send |
| DIST-1 | Packaging | Clean .alfredworkflow imports; no prefs, secrets, or runtime logs committed |

Suggested sequence: try Run Command and official playground; create minimal native UI; build runner and tests independent of Alfred; connect start/poll/cancel; add contexts/history; test packaging. Browser mapping and auto-paste are optional follow-ups.

## 8. Research limits and maintenance

This is a living reference for implementation, not a specification or exhaustive market survey. Public sources were searched with web search and Exa; direct fetch failures on several pages were partly recovered through Exa after a Firecrawl unsupported-site error. The yt-dlp UI and relevant Python methods were inspected; other source-level claims are explicitly attributed to descriptions or the community index. Reddit/forum examples not fully accessible are marked as leads. No installed Alfred build, permissions, UI latency, lifecycle behavior, or third-party workflow binary has been tested. Links point to mutable branches; pin relevant commits when selecting implementation references. Verify licenses before copying code, and recheck the official changelog when upgrading Alfred.

Keep this document separate from architecture decisions. Promote validated choices into an implementation note or ADR after the local spike.
