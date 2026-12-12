# ChatRun Motion · native workspace study

12 December 2026 · [Issue 5](https://github.com/samplenull/chatrun/issues/5) · [Original design review](WORKSPACE_DESIGN_REVIEW.md) · [Native acceptance checklist](NATIVE_MACOS_DEV.md#local-acceptance-checklist)

> **Integration update:** The separate Motion application was a research prototype only. The effects are now part of ordinary ChatRun Dev and Stable builds. Use `bash scripts/install-app.sh --dev` or `--stable`; there is no third build mode. Light sweep is the default for new preferences; Aurora remains selectable. The original study below describes the historical prototype and its measurements. Existing Motion preferences and run history are not automatically migrated.

**Try Aurora first.** Watch a narrow blue and mint wave follow new output while a separate light travels along the header. Then switch to Light sweep with the same input. My everyday choice is the sweep with the focus accent and outcome pulse. Aurora is the more expressive option. Keep it optional given its memory cost.

![Metal ribbon rendered on Midnight](motion/aurora.gif)

The animation above plays the shader’s actual 24 frames on Midnight, slowed to 0.96 s per pass for inspection. The workspace plays them over 390 ms. This is an export from [ribbon.sh](../research/motion/ribbon.sh), independent of display capture.

## Run the experiment

From the research worktree, on macOS 15 or later with Xcode command-line tools, run

```sh
bash scripts/build-app.sh --motion
codesign --verify --strict build/ChatRunMotion.app
open build/ChatRunMotion.app
```

1. The floating workspace opens in dark mode on first use with an editable sample. **Nothing runs automatically.** Choose **Effects → Preview light · no command** to audition a style. Selecting a style while idle also previews it. **Effects off** disables the decorations, retaining the same Midnight chrome, standard spinner and editor. Use **Effects on** to restore the selected combination.
2. To watch a real command, inspect the script and choose a scratch folder. Press **⌘↩**. The script itself prints paced output for about nine seconds. The runner adds no pacing. Change styles while it runs. Scroll up, select text, hide with Escape, and use **Show Workspace** in the menu bar. Try Stop, exit 1 instead of 0, and the normal and Compact copy actions.
3. After Copy & Close, use Show Workspace and **Effects → Load example input** on empty Input. Standard clipboard capture is still available via **⌃⌥⌘R** by default. If regular Dev already has that shortcut, use the native menu or choose another free shortcut. Motion has its own registry, so use a fresh folder choice or register aliases explicitly.

This is an optimized Dev experiment, compiled with `MOTION_LAB`. Bundle ID `com.samplenull.chatrun.motion`, preferences and `~/Library/Application Support/ChatRun Motion` are separate from both regular Dev and Stable. Ordinary builds exclude the experimental rendering code. The normal signing identity lookup, strict verification and Dev icon are reused. For an **optional** local installation use `bash scripts/install-app.sh --motion` from outside a running Motion command. This targets only `~/Applications/ChatRunMotion.app`. The worktree build runs directly without installation. Do not run simultaneous jobs against the same project from separate app instances.

### Actual workspace snapshots

These 2× AppKit content-view captures use a temporary project and a deliberately failed build. The macOS window buttons and transient compositor layers are outside the snapshots.

![Midnight with failed ANSI output](motion/output.png)

[Inspect the Compact state with the same run](motion/compact.png)

## How the effects work

| Region | Experiment | Limits |
|---|---|---|
| Input | Static caret-row wash, 130 ms focus accent. | A single overlay ignores hits and accessibility navigation. Hide the row with marked text, a selection, read-only content or lost focus. No per-key animation. |
| Header | Mint and indigo light traverses a two-point line every 2.4 s. Existing progress indicator and elapsed label remain. | Infinite CA travel exists only during an active visible run. A manual preview uses one finite pass. Reduce Motion stops decorative motion and uses a static status glyph. |
| Output | **Soft reveal** fades a tint in 140 ms. **Light sweep** travels across the last row in 180 ms. **Phosphor** briefly overprints a mint glow for 150 ms. | Reveal never hides or defers real text. The glow skips wrapped, long or non-ASCII rows, avoiding a second shaping engine. It approximates glyph alignment. No persistent change to ANSI attributes. |
| Output | **Aurora** combines two fine oscillating filaments with a softer interference pattern. | One off-main-thread Metal compute pass generates 768 × 96 × 24 premultiplied RGBA pixels. CA reuses about 6.75 MiB of source images. Sweep substitutes during initialization or on failure. No live drawable or display link in the app. |
| Scroll | Optional 75 ms ease over at most four points for small tail steps. | Scroll position commits immediately. No queued scroll commands. Live scroll or selection cancels decoration. A rolled-out line still disappears at the existing 64 KiB preview limit. Inspect the saved log for evicted text. |
| Completion | A 350 ms color wash and 160 ms status settle. | Success, failure, interrupted and cancelled use the real record. Stop the repeating light and clear batch layers first. Copy availability and focus do not wait for the transition. |

[MotionLab](../macos/ChatRun/Sources/ChatRun/MotionLab.swift) keeps fixed layers and replaces animations by key. Batches are coalesced at 130 ms or 390 ms for Aurora. Hiding, occlusion, cancellation completion, disabling effects and accessibility preference changes reset animation state. The one-time [Metal bake](../macos/ChatRun/Sources/ChatRun/Aurora.swift) can finish after hiding. Its cache stays resident for reuse. No shader sees a script or log. Input and Output remain native text views. The runner, parser, store, copy format and compact scanner have no changes.

## Component evaluation

Pins below are the commits inspected, with last commit dates as a maintenance signal only. The standalone probes have separate SwiftPM lockfiles. None of these dependencies link into ChatRun. Sizes are optimized arm64 executable bytes for these particular test programs, excluding resources and symbols. They are not incremental app-size estimates.

| Candidate | Verified surface and requirements | Result, risks and fallback |
|---|---|---|
| Existing AppKit | macOS 15. `NSTextView`, temporary syntax ranges in Input, attributed ANSI spans in Output. Native selection, undo, marked text and accessibility. | Retain. The highlighter explicitly uses `layoutManager`, which [can activate compatibility mode](https://developer.apple.com/documentation/appkit/nstextview). Avoid forcing a new text engine in the effects experiment. |
| [Neon 38cf4a6](https://github.com/ChimeHQ/Neon/tree/38cf4a6a05a6aa1e038b65a16f773c77d4145efc), 2026-08-27 | BSD-3-Clause, Swift 6, manifest macOS 10.15. `TextViewHighlighter` on the same TextKit 1 Input surface. SwiftTreeSitter, Rearrange and Tree-sitter plus [MIT Bash a06c2e4](https://github.com/tree-sitter/tree-sitter-bash/tree/a06c2e4415e9bc0346c6b86d401879ffb44058f7). | **Best incremental candidate.** 2,845,480 B. Observed stock query coloring `printf` as label text. A small disjoint query passed command color, Unicode insert and undo. It takes the storage delegate and defers invalidation. Preserve native accessibility. Bash highlighting cannot decide zsh validity. Retain the lexical fallback. |
| [CodeEditSourceEditor 1fa4d3c](https://github.com/CodeEditApp/CodeEditSourceEditor/tree/1fa4d3c3ffba007482111466cb9721416f97ae00), 2025-12-31 | MIT, Swift 5.9, macOS 13. `SourceEditor` / `TextViewController` use CodeEditTextView, CodeEditLanguages 0.1.20, CodeEditSymbols 0.2.3 and TextFormation. Also declares lint and testing dependencies. | Source review only. Replacing the editor to obtain syntax colors requires revalidating completions, input methods, focus, delegate and accessibility behavior. Binary cost and VoiceOver parity unmeasured. Neon tests the narrower integration. |
| [Penumbra edd46a1](https://github.com/alex-cova/Penumbra/tree/edd46a1d60d529b86cc5a8c4c0a9ce45dd295335), 2026-12-11 | Apache-2.0, Swift 6, macOS 14. `TextView` uses EditorIntelligence, PenumbraLuna and vendored Tree-sitter. The package also resolves a larger language-tooling graph. `TextInputView+Accessibility` implements text and selection APIs. | 19,152,392 B. Verified `isMetalRenderingActive` with 5,000 Unicode rows and exact string readback. Atlas reported 4,194,304 B. Core Graphics fallback and `onMetalRenderingFailure` are available. An editor replacement needs new ANSI, selection, undo, focus and accessibility tests. No measured speed advantage here. |
| [SwiftTerm edc7e02](https://github.com/migueldeicaza/SwiftTerm/tree/edc7e020c9f49437c5bf51032a474306f3635bd8), 2026-12-10 | MIT, Swift 6.2, macOS 11. Package declares ArgumentParser, DocC and conditional PNG dependencies. `TerminalRenderView` accepts `TerminalExternalFrameSource`, separate from the terminal emulator. | 5,965,176 B. `setUseMetal(true)` and `isUsingMetalRenderer` succeeded with 20 external ASCII rows. Core Graphics is available. The host must provide grapheme-to-cell mapping, scrollback, accessible text, selection and copying. Reject the grid for normal logs. No PTY, emulator, or need for libghostty. |

### Reproduce the optional probes

The probes require dependency downloads and a recent toolchain. Tested with Swift 6.4.2. Use the committed resolutions. Omit `--check` to leave each window open for inspection.

```sh
cd research/motion
swift build --package-path NeonProbe -c release --disable-automatic-resolution
NeonProbe/.build/release/NeonProbe --check
swift build --package-path GPUProbe -c release --disable-automatic-resolution
GPUProbe/.build/release/Editor --check
GPUProbe/.build/release/Grid --check
```

The probes establish working APIs and renderer activation. They do not establish relative FPS, production quality or VoiceOver parity.

## Optimized comparison

Apple M4 Pro, arm64 macOS 27.2.1, Swift 6.4.2, 1080 × 610 pt workspace, 2× backing scale, dark appearance. Three fresh processes per configuration in fixed order, 12 total. The timed build used the workspace at `168a86c` with the temporary harness. A further four-process smoke pass after the glyph bounds and Reduce Motion changes also passed, including every style menu action and disabling effects. The table excludes that pass.

**Important limitation.** macOS reported every window occluded. In a preliminary run the normal guard prevented the effects from running. The comparison therefore used `FORCE_VISIBLE=1` only in the temporary package, treating an ordered-in window as visible. Order-out still stops effects. There were **no display-link samples**. We measured actual AppKit calls, layout, CPU and layer submission, but cannot report presented FPS, display hitches, perceived scroll smoothness or full GPU composition cost. This is insufficient evidence for a production rollout.

### Responsiveness

Milliseconds, p50 / p95, nearest rank pooled by configuration. At n=3 the p95 is simply the largest observation. Cold means first workspace capture after process startup, excluding launch and registration. The harness calls capture with a private pasteboard, checks the first responder and flushes AppKit and CA. Typing uses a one-character insert at the beginning. These boundaries exclude physical key delivery, display scanout and asynchronous context resolution. Copy measures Copy & Close to completion with 1 ms polling.

| Operation | n per mode | Base | Motion off | CA sweep | Metal Aurora |
|---|---:|---:|---:|---:|---:|
| Cold capture | 3 | 71.32 / 72.07 | 79.98 / 81.77 | 78.63 / 79.09 | 81.08 / 85.84 |
| Warm capture, ~1 KiB | 30 | 8.18 / 42.46 | 7.79 / 42.08 | 7.76 / 42.03 | 8.55 / 41.37 |
| Edit, ~1 KiB | 30 | 7.06 / 42.51 | 6.66 / 44.98 | 6.84 / 43.38 | 7.18 / 41.25 |
| Warm capture, ~60 KiB | 30 | 28.45 / 43.09 | 28.27 / 44.63 | 28.29 / 44.86 | 28.16 / 44.00 |
| Edit, ~60 KiB | 30 | 31.57 / 35.65 | 31.66 / 36.11 | 31.47 / 36.13 | 31.59 / 36.09 |
| First output, paced stream | 3 | 143.72 / 143.85 | 145.01 / 147.00 | 145.93 / 209.55 | 151.80 / 152.44 |
| First output, unpaced burst | 3 | 61.95 / 62.90 | 65.35 / 66.12 | 64.75 / 65.23 | 63.69 / 66.65 |
| Run event through submission | 45 | 28.48 / 34.59 | 28.06 / 35.08 | 28.74 / 43.95 | 28.32 / 43.95 |
| Copy & Close | 15 | 3.54 / 15.46 | 4.20 / 16.04 | 4.42 / 14.31 | 4.25 / 14.16 |

The warm edit and copy results are close. The experiment adds roughly 9–10 ms to median cold capture compared with Base, mostly present with effects disabled. The most consequential cost is still the 28 ms median to handle an event during the dense stream. The animated paths both reached 44 ms p95. That is a responsiveness risk even though the runner coalesces output. The isolated 210 ms first-output observation needs more trials before attributing it to sweep.

### Resource cost

Medians of three runs. The stream prints 25 groups of 200 ANSI-colored lines and a final Unicode failure, crossing the rolling 64 KiB boundary. All three Aurora trials submitted four flights each and all three sweep trials submitted eleven sweeps each. Off submitted zero. The rapid fixture prints 5,000 rows without sleeps. First output starts at the runner handoff, including launch and validation, ending after the first nonempty update and flush.

| Metric | Base | Off | Sweep | Aurora |
|---|---:|---:|---:|---:|
| Stream wall time, s | 1.92 | 1.93 | 1.95 | 1.93 |
| App CPU, ms | 433 | 438 | 454 | 462 |
| Process peak footprint through stream, MiB | 83.4 | 88.9 | 89.1 | 105.5 |
| App energy counter, mJ | 695 | 739 | 658 | 669 |
| WindowServer CPU, s | 0.32 | 0.32 | 0.34 | 0.32 |
| Hidden execution, app CPU ms | 62.0 | 71.0 | 70.9 | 61.4 |
| Ordered-in idle, CPU ms / interrupt wakeups | 0.94 / 5 | 1.13 / 6 | 1.15 / 5 | 1.16 / 6 |
| Hidden idle, CPU ms / interrupt wakeups | 1.02 / 3 | 0.60 / 2 | 0.52 / 2 | 0.43 / 2 |

The one-time Aurora compute command measured **0.306 ms** median using Metal command buffer timestamps. This excludes compilation, buffer allocation, CPU image creation and CA playback. Peak footprint reached 117.4 MiB in one run. The instrumented executables measured 1,034,648 B for Base and 1,122,696 B for Motion. The latter includes all choices.

The harness uses `CACurrentMediaTime`, `proc_pid_rusage` v6 with Mach timebase conversion, and two `ps` snapshots of cumulative WindowServer time. The latter includes every client. App counters exclude child shell CPU and system-wide energy. Energy was noisy, reaching 1,225 mJ on one Aurora stream. Do not rank modes by energy here. Idle windows were sampled for roughly two seconds each after settling. Every idle sample recorded zero package-idle wakeups. The short samples cannot exclude rare wakeups.

### Reproduce and inspect

```sh
swift test --package-path macos/ChatRun -c release
bash research/motion/bench.sh
# Substitute the results directory printed by the harness.
python3 research/motion/summarize.py /tmp/chatrun-metrics.XXXXXXXX
bash research/motion/ribbon.sh /tmp/chatrun-ribbon.gif
```

Use an awake, unobstructed display first. The harness opens temporary windows, activates ChatRun, runs only the fixed local zsh fixtures in [Benchmark.swift](../research/motion/Benchmark.swift), and leaves the temporary package, snapshots and logs under the printed directory. It uses a unique pasteboard and temporary run stores. As in normal execution, login shell startup files run. Set `REPEATS=1` for a smoke pass. Only if occluded, `FORCE_VISIBLE=1 bash research/motion/bench.sh` reproduces the submission comparison above. The installed and signed app never reads that override. See [all measured percentiles and counts](motion/results.md).

All 31 optimized core tests passed. For every comparison process, the harness checked first responder, Unicode editing and undo, failure and cancellation, the final rolling preview against the stored tail, a 90,000-character line, combining marks and joined emoji, completion while hidden, selection and origin across a scrollback append, raw UTF-8 copy, and standard and Compact pasteboard bytes against the store. The original alert and hotkey registration path is bypassed by the harness. No new execution path is compiled into the app.

### Recommendation

Keep the existing text views. Start with the CA focus cue, status transition and sweep. Offer Aurora as a Dev option for users who prefer more motion. Profile preview construction, prefix comparison and TextKit layout separately before considering a GPU text replacement. Use the standalone Neon probe for a future incremental-highlighting comparison, especially near the 60 KiB input limit.

Before any rollout, repeat on a visible desktop with Instruments Animation Hitches, Metal System Trace and Power Profiler. Inspect terminal-size changes, actual scrollback under rollover, focus restoration, IME, VoiceOver, multi-display transitions, live Reduce Motion changes, and at least 60 s each of visible and hidden idle. Validate the signed app on macOS 15 as well. No merge, installation or release is part of this study.
