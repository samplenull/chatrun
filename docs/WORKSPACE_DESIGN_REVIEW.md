# ChatRun · Workspace design review

12 December 2026 · Native macOS 0.2.0 · [Source snapshot](../macos/ChatRun/Sources/ChatRun) at `ea0ac7b` · Design proposal

**Start with Midnight.** Give the two editors a shared ink-blue surface, pick up the mint prompt from the [app icon](../macos/ChatRun/Branding/render-icon.swift#L56), and give exactly one enabled action a strong silhouette. Leave the menu bar icon monochrome. Make the code the brightest large area in the window.

The supplied screenshot is a useful stress case. The command failed, the diagnostic has scrolled away, and the user can either run the command again or take the result back to chat. They should immediately see **what happened**, **what they will copy** and **where the command ran**.

## 1 · Changes in priority order

| Priority | What stands out today | Recommended change | Cost and risk |
|---|---|---|---|
| 1 | Run Again and Copy & Close look equally important. | Put a solid system-accent backing on the primary button. Leave Run Again neutral and group clipboard and More visually with a small gap before the actions. | Small, isolated to controls. Check actual accent and focus states. |
| 2 | Two rounded outlines meet at a third line down the middle. | Use one inset frame with a 12 pt outer radius, square inside corners and the existing draggable thin divider. Keep both editors opaque. | Moderate layout work. Verify resizing and scrollers. |
| 3 | A solid red label includes even the elapsed time. The previous run is barely legible. | Use a colored symbol and outcome, then neutral exit code and time in tabular digits. Raise the last-run hint to secondary contrast. | Small. Update elapsed text alone on ticks. |
| 4 | The resolved target reads as one long string. | Give the project medium weight, pair a branch symbol with the actual branch, and truncate the path in the middle first. Preserve the full value for hover and accessibility. | Moderate. Test validation errors and narrow windows. |
| 5 | App appearance and code colors are tied together. | Add an optional dark palette choice. Let the icon, syntax and text selection carry the identity. | Small if changes stay in presentation. No new runtime dependencies. |

**What I measured in the screenshot.** After converting the embedded display profile to sRGB, the approximate contrast was 11.8:1 for output, 6.5:1 for comments, 5.2:1 for the path, 3.9:1 for the red status text and 2.4:1 for the last-run hint. Both action titles measured about 9.1:1 against the same background. Making all the type brighter would miss the problem. These estimates use recurring bright text pixels against the local background. Verify the final colors in the app with Accessibility Inspector, targeting [at least 4.5:1 for small text](https://developer.apple.com/design/human-interface-guidelines/accessibility).

### The window at everyday sizes

- **Title area.** Keep the floating window, traffic lights, drag area and saved frame. Try a 15 pt semibold title in the existing 54 pt top region. Align the title and actions optically with the standard window buttons. Use a small amber DEV mark only in Dev. Keep the native accent user-selectable through macOS. The mint prompt is a brand detail, independent of the action tint.
- **Editors.** Keep the 14 pt outer inset. Try 38 pt pane headers in place of 43 pt, with the first text column and leading header symbol on the same visual edge. Account for text container padding. Keep 15 pt monospaced regular as the default and all eight existing sizes. Test an extra 1–2 pt of leading in Input only, retaining the current Output density. Drop the extra leading if it causes excessive wrapping or scroll churn.
- **Output.** Keep the existing Output / Compact control in the header, with a clearly filled selected segment. For the screenshot's 5,000-line build, Compact is the existing way to bring earlier diagnostics back into view. Keep it user-initiated. Retain numbered lines and omission labels as selectable text, with lower contrast than source lines. No automatic folding or inferred error coloring in Output.
- **Footer.** Keep resolved facts distinct from the header comments the user typed. For a blocked command, show the validation message and existing recovery buttons first. Preserve the complete warning, runner error and target in accessible text. Show last-run information only under the existing conditions. At 800 × 380 pt, compress the hint before the target. At a 300 pt pane width, prioritize outcome and exit code over duration and retain the complete status in its tooltip and accessibility value. Never force a wider window.

### One unmistakable action

| Existing state | Emphasis | Preserve |
|---|---|---|
| Empty, resolving or blocked | Quiet disabled Run | Existing reason, Choose Folder, Register Project or worktree actions as applicable |
| Valid input | **Run** | ⌘↩ and focus in Input. Keep Run Anyway and its confirmation for warnings. |
| Starting, running or stopping | **Stop** with square symbol and red treatment | Only the existing active controls. Stop disables during cancellation. Hiding keeps the process alive. |
| Completed, including failure | **Copy & Close** with neutral Run Again | ⌘⇧↩ copies the standard report. Plain Return remains conditional on completion focus outside Input. |
| Compact selected | **Copy Compact & Close** | Disabled while reading. Copy exactly the displayed excerpt. Switching back cancels pending work. |
| History | **Copy** with the existing format-specific label | Read-only input, Saved Run menu and Current Input restore. No rerun in inspection. |

[The current controls](../macos/ChatRun/Sources/ChatRun/main.swift#L1048) already choose the right action. [WorkspaceAppearance](../macos/ChatRun/Sources/ChatRun/WorkspaceAppearance.swift#L50) applies the same base bezel broadly and sets a tint. The screenshot alone cannot tell us why it looks flat. Within the existing compiler and macOS 26 guards, try [NSButton.tintProminence](https://developer.apple.com/documentation/appkit/nsbutton/tintprominence) on the primary control. Compare a tinted standard rounded button with the glass version on the target Mac. Prefer the clearer one and keep the rounded fallback on macOS 15. Leave secondary buttons quiet. Never assign Return to a new default button just to get a blue fill.

## 2 · Dark palettes worth keeping

**Midnight** is the signature choice for a cool, deep background and mint commands. **Graphite** stays close to today's neutral editor and familiar syntax. **Ember** is a warmer option for long evening sessions. I would ship Midnight alongside Graphite first and keep Ember if it feels different enough after a week of real work.

| sRGB role | Midnight | Graphite | Ember |
|---|---|---|---|
| Editor / header | `#101821` / `#16212C` | `#1B1D21` / `#1D2024` | `#201C1B` / `#292422` |
| Text / comments | `#DBE6EF` / `#8FA5BA` | `#E2E4E7` / `#929BAA` | `#EFE4DA` / `#B8A598` |
| Commands / strings | `#81DFCA` / `#B7DDA1` | `#8BCBE8` / `#A8D6A0` | `#93D7D1` / `#CFDA9B` |
| Keywords and operators | `#C3AEFF` | `#C5A9F5` | `#F2A9B8` |
| Variables and numbers / options | `#FFCC88` / `#A3C8FE` | `#E9C38B` / `#BCC9E1` | `#FFC280` / `#B7C9F6` |
| Lowest calculated text or syntax contrast on editor | 7.03:1 | 6.02:1 | 7.14:1 |

Keep the existing 16 dark ANSI colors. Their calculated minimum contrast is at least 6:1 on all three backgrounds. Arbitrary indexed and truecolor output can still have poor contrast. Preserve the source colors, native text selection and bold spans. The figures above cover opaque swatches, excluding selection, control materials and antialiasing.

**Native menu.** Keep [NSStatusItem and NSMenu](../macos/ChatRun/Sources/ChatRun/main.swift#L353), the template prompt, the current shortcut registrations and every command. Use [menu separators](https://developer.apple.com/design/human-interface-guidelines/menus) to make the two everyday commands quick to find. An optional monochrome symbol on each of those two commands is enough.

```text
Capture Clipboard
Show Workspace
────────────────────────
Import Alfred Projects…
Registered Projects    ›
────────────────────────
Global Shortcut        ›
Appearance             ›   System / Light / Dark
Dark Editor Palette    ›   Graphite / Midnight / Ember
Editor Font Size       ›
────────────────────────
About ChatRun
Quit ChatRun          ⌘Q
```

The palette submenu is the only proposed new preference. If zero new controls is a hard constraint, ship the visual polish with one dark palette. Otherwise persist the palette separately per build, retain Graphite for existing installs and honor System / Light / Dark independently. In Light, retain the saved dark choice for the next dark appearance. Keep Registered Projects conditional and preserve the shortcut-unavailable message.

Resolve colors once per palette or effective appearance change across [pane layers](../macos/ChatRun/Sources/ChatRun/WorkspaceAppearance.swift#L19), [text backgrounds](../macos/ChatRun/Sources/ChatRun/main.swift#L136), [syntax](../macos/ChatRun/Sources/ChatRun/EditorAppearance.swift#L4) and [output](../macos/ChatRun/Sources/ChatRun/OutputAppearance.swift#L4). Reuse existing token ranges where possible. Never put preference reads in the per-token or per-span loop. A palette change must preserve selection, scroll position, undo, marked text and the current report.

## 3 · How far to take text rendering

**Keep native text. Try a quiet current-line highlight in focused Input.** Draw one flat tint at about 5% opacity behind the caret's visual line. Invalidate only the old and new rectangles. Keep the highlight behind selection and turn it off for read-only inspection. Try a crisp accent caret and a static short accent stroke under the active pane heading. Use the real first responder so the stroke disappears when Copy receives focus. No animated cursor trail, full-text glow, live blur under text or per-line layers.

### Local measurements

I compiled the checkout's Swift sources with `swiftc -O` on arm64 macOS 27.2.1, Swift 6.4.2. Each case used 10 warm-ups and 100 timed iterations. Times are milliseconds, with median and 95th percentile. These are isolated synthetic measurements. They do not measure the running window, GPU frame times, energy, typing latency or a redesigned build.

| Operation | Median | p95 |
|---|---:|---:|
| Tokenize 999 bytes of shell input | 0.34 | 0.40 |
| Tokenize 61,420 bytes, 8,300 tokens | 12.30 | 12.72 |
| Build attributed preview, plain, 65,518 bytes | 0.99 | 1.14 |
| Build attributed preview, ANSI, 65,532 bytes and 3,048 spans | 10.38 | 10.71 |
| Parse ANSI spans alone, same fixture | 1.42 | 1.59 |
| Offscreen draw, plain log | 0.33 | 0.41 |
| Same draw plus one translucent row | 0.37 | 0.42 |
| Same draw plus a 3 pt soft shadow on text | 2.02 | 2.26 |
| Offscreen draw, ANSI log, plain / row / shadow | 0.30 / 0.37 / 2.06 | 0.33 / 0.41 / 2.28 |

**Method.** Repeat a short shell printf with a quoted variable and comment, or a numbered compilation line with and without green ANSI around the counter. Stop at the last complete line under each size limit. Time [tokenization](../macos/ChatRun/Sources/ChatRunCore/ShellHighlight.swift#L26) without applying temporary attributes. Preview timing includes the mutable copy in [renderCurrentOutput](../macos/ChatRun/Sources/ChatRun/main.swift#L1185). The span time is a component of that work. Draw the already laid-out first 760 glyphs with NSLayoutManager at 15 pt in a 520 × 396 pt bitmap at 2×. The row is one 18 pt rectangle at 5.5% alpha. The shadow has zero offset and 30% alpha. This isolates drawing and does not reproduce the live Output view's layout engine. Do not add these rows into a frame time.

### Where to spend performance work

1. **Protect Input.** [Highlighting](../macos/ChatRun/Sources/ChatRun/main.swift#L689) retokenizes the whole script and replaces temporary colors on each edit. The 180 ms delay applies to context work. Large input already spends meaningful time before drawing. If traces confirm typing stalls, test background tokenization on immutable snapshots with revision checks. Keep validation and Run eligibility independent of highlighting.
2. **Protect Output.** [ShellRunner](../macos/ChatRun/Sources/ChatRunCore/ShellRunner.swift#L274) coalesces publications over 80 ms. The visible workspace formats up to 64 KiB before [Pane.display](../macos/ChatRun/Sources/ChatRun/main.swift#L189) checks whether it can append. A rolling tail can invalidate the prefix. First profile attributed-string construction, comparison and layout separately. Try reusing fonts and indexed color attributes before changing the streaming algorithm. Preserve ANSI boundaries, wrapping, selection, scrollback and following the tail.
3. **Check TextKit before Metal.** Input explicitly accesses `layoutManager`. Apple documents that this can [switch a text view to compatibility mode](https://developer.apple.com/documentation/appkit/nstextview). Inspect each pane independently using [switch notifications](https://developer.apple.com/videos/play/wwdc2022/10090/). Avoid probing Output through that getter. If layout dominates, benchmark [TextKit 2 viewport layout](https://developer.apple.com/videos/play/wwdc2021/10061/) and rendering attributes separately from the visual refresh.
4. **Reserve Metal for a measured drawing bottleneck.** A shader cannot remove tokenization, ANSI parsing or attributed-string construction. A custom renderer also needs correct shaping, font fallback, emoji, combining marks, bidirectional text, hit testing, selection, copying and VoiceOver. Keep Input native. If traces consistently show drawing dominates missed frames after the earlier work, replay the same log in a separate read-only Output prototype. Use Core Text for shaped runs, cache visible glyphs with bounded memory and configure [MTKView for invalidation-driven drawing](https://developer.apple.com/documentation/metalkit/mtkview) with `isPaused` and `enableSetNeedsDisplay` both true. No idle render loop. Discard the prototype unless it decreases missed frames without impairing text fidelity, accessibility, memory or energy.

## 4 · Acceptance before shipping

Ship the window polish, palette support and optional line effect as independently measurable changes. Keep renderer experiments separate. Compare optimized builds of the same configuration on the same Mac and display. The supplied screenshot is Dev, which [normally builds in debug](../scripts/build-app.sh#L18).

| Check | Proposed gate |
|---|---|
| Open and edit | Alternate baseline and candidate over at least 30 warm captures each. Separate cold launches. Measure hotkey to first editable frame, paste to highlighted frame, and keystroke to paint at 1 and 60 KiB. Investigate any reproducible p95 regression beyond baseline variation. |
| Stream and scroll | Replay 5,000 lines, ANSI-heavy output, long lines and a rolling 64 KiB tail. Compare Time Profiler, animation hitches, peak memory and energy. No extra full-preview pass or repeatable increase in missed frames. Test selection while scrolled back. |
| Idle and hidden | Compare 60 seconds visible idle, hidden idle and hidden during a run. No new periodic wakeups or drawing while hidden. Keep the existing visible-only 250 ms elapsed timer. Preserve log writes and completion while hidden. |
| Fidelity | Compare standard, Compact and raw copies with fixed fixtures byte for byte. Test failed, cancelled, interrupted, warning, blocked and saved runs. Check Escape, focus restoration, plain Return, shortcut conflicts and draft restoration. |
| Appearance | Check 800 × 380, 1000 × 550 and larger, unequal splits, 12/15/22 pt, both scroller preferences, 1×/2× displays, System changes, Light, Dark, Increase Contrast, Reduce Transparency, Reduce Motion, keyboard navigation and VoiceOver. |

**First release recommendation**  
Start with the action hierarchy, shared frame and clearer status. Make Midnight the first optional palette. Test the line effect in isolation. Keep the [native acceptance checklist](NATIVE_MACOS_DEV.md#local-acceptance-checklist) as the behavior contract. This review does not change the app or establish end-to-end performance.
