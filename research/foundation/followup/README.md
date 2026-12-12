# Long command output in ChatRun

**Ship a deterministic compact view and an explicit Copy Compact Report action first.** Fold routine repetition, keep the remaining text when it fits, and use linked diagnostic groups for navigation and for large excerpts. Give Swift, Xcode and iOS the first dedicated recognizers. Keep Foundation Models optional for locating evidence in unfamiliar output. The experiments give little reason to put inference in the normal copy path.

The highest-impact change is where the excerpt comes from. At the study baseline (`f392b5b`), Copy & Close used the last 64 KiB of the saved output even when Highlights found an earlier error. Highlights was opt-in, scanned at most 512 KiB and skipped short runs. It kept diagnostics with one previous and three following rows, summaries, and a failed run’s last 12 rows. The model could only add IDs from up to eight chunks of 35 rows or 3,000 bytes each. In this study seven critical facts were outside both the required set and all candidate chunks. A better prompt alone cannot recover them. [RunStore](../../../macos/ChatRun/Sources/ChatRunCore/RunStore.swift) · [Archived LogHighlights](LogHighlights.swift) · [Original model experiment](../RESULTS.md) · [UI and copying](../../../macos/ChatRun/Sources/ChatRun/main.swift)

## Implementation follow-up

The [native implementation](../../../macos/ChatRun/Sources/ChatRunCore/CompactOutput.swift) combines strict counter folding, exact repeats, recognized progress and bounded context samples. It omits inference. [Using Compact](../../../docs/NATIVE_MACOS_DEV.md#compact-reports)

The evaluator now checks this implementation separately before reporting the original experiments. It verifies the text and source IDs of every displayed row and checks all fact and context labels. The production result kept 71/71 critical facts, 36/36 useful facts and 28/28 context groups in 25,994 bytes across the 24 primary examples. The six stress cases also passed. These are regression checks on known examples. The table below describes the earlier prototypes.

## What the experiments showed

We scored 24 cases containing 71 critical and 36 useful facts, plus 28 context groups. The two supplied logs retain their original labels. One case includes actual output from a small, intentionally failing parameterized Swift test, with synthetic surrounding activity. The other 21 are synthetic challenges. Four additional verbose variants, one numeric control and one oversized build are scored separately. Labels are incomplete. These are development and regression examples, heavily weighted toward repetitions, English messages and failure modes selected to challenge the current rules. They cannot estimate production accuracy.

| Output strategy | Critical / 71 | Useful / 36 | Complete groups / 28 | Total bytes | Median input retained |
|---|---:|---:|---:|---:|---:|
| Current 64 KiB report tail | 68 | 35 | 27 | 202,742 | 100% |
| Hide known progress and fold exact repeats | 71 | 36 | 28 | 187,095 | 24.7% |
| Current rules alone | 37 | 18 | 8 | 19,203 | 13.5% |
| Rules plus more marker patterns | 52 | 22 | 10 | 20,831 | 14.9% |
| Markers plus bounded context and exact repeats | 65 | 32 | 26 | 21,097 | 20.6% |
| Keep folded text through 4 KiB, else use groups | 70 | 36 | 28 | 22,444 | 23.3% |
| Fold single-counter runs and protect groups | 71 | 36 | 28 | 32,403 | 21.0% |

The original bodies totaled 226,127 bytes. The last row gave **7.0× aggregate compression**. The 4 KiB choice gave 10.1× but hid a single inventory item held back for consent among 1,499 copies. Changing the soft threshold from 1 to 8 KiB never recovered it. Nineteen of 24 folded bodies fit 4 KiB, so that choice mostly tests whether ChatRun can avoid discarding information when the remaining text is small. The total and median differ because a few large files dominate total size. No user study measured readability. Complete groups and rendered size are proxies.

- **Extra keywords help with outcomes.** A narrowly matched Git revision retrieved the commit missed by both previous prompts. Git conflict paths and the final ref update were more useful than a list of changed files. A successful compilation can coexist with a failed migration or test. Keep outcomes scoped to the phase that emitted them.
- **Groups recover relationships.** Keep Composer's dependency chain and rollback, PHPUnit's test, expected/actual diff and location, Python's chained exceptions and terminal frames, a database error with DETAIL and rollback, and a Docker step with its file excerpt. On the PHPUnit case, markers alone kept 1/5 critical facts. Grouping kept 5/5 in 670 bytes. [PHPUnit output](https://docs.phpunit.de/en/12.5/textui.html) · [Python tracebacks](https://docs.python.org/3/library/traceback.html)
- **Exact repeats are cheap wins.** Eighty identical warnings about worker 17 collapsed into one range with a count. Worker 18 and recovery remained separate. Grouped output fell to 222 bytes from 3,766 with rules alone. Keep distinct paths, destinations, attempts and assertion values.
- **Changing numbers need stricter treatment.** Masking every decimal value in a run hid one HTTP 503 among 499 HTTP 200s. The stricter prototype requires at least ten consecutive rows, a single decimal field advancing by exactly one and every other character identical. It retains endpoints and protected evidence, marks gaps and leaves the HTTP sequence intact. That control grew to 16,282 bytes from 13,890 with numbering. Prefer the original when folding saves nothing. Even a regular sequence can be user data, so use reversible folds with counts and ranges.

## Swift and iOS take priority

On seven Apple development cases, current rules kept 21/26 critical facts and 5/11 complete groups. Adding Apple-aware groups reached 26/26 and 11/11. The next four cases were written after freezing those recognizers. Grouping kept only **8/13** critical facts there, missing package constraints above the generic error and a simulator crash before the result path. Keeping compact residual text recovered all 13. This informed the next experiment.

| Same four cases with verbose compilation and 1,800 lines of artifact export each | Critical / 13 | Complete groups / 4 | Output bytes across four |
|---|---:|---:|---:|
| 64 KiB tail | 0 | 0 | 262,144 |
| 4 KiB choice | 8 | 2 | 2,989 |
| Single-counter folding with protected groups | 13 | 4 | 4,659 |

The counter experiment was designed after seeing the misses. Its regular filenames and artifact numbers favor this technique. Real Xcode paths, timestamps and interleaved workers often break that pattern. Test on independent, sanitized device and simulator runs before setting defaults.

| Signal | Evidence to keep together |
|---|---|
| Swift compiler, linker, signing | Preserve target, source location, gutter, caret, notes and fix-it. Retain architecture, missing symbols and referring objects through the linker verdict. Keep the underlying signing or profile error alongside the failed command and target. |
| Simulator and destination | Preserve the requested device and OS, eligible alternatives, ineligibility reason, signal or crash text and last known test. Distinguish setup failure from a failed assertion. |
| XCTest and Swift Testing | Keep each framework's totals, test ID, arguments, expectation expansion and source. In the captured run XCTest passed with zero tests, then Swift Testing failed one parameterized test. In the supplied failure three assertion lines belong to one failed test. [Captured excerpt](swift-testing.log) |
| Parallel execution and retries | Key events by suite/test, target, destination or clone and attempt when available. Preserve both a fail and a later pass. Leave attribution unresolved when a shared diagnostic has no worker ID. Keep the final action banner and result path. |
| SwiftPM | Retain dependency constraints above the resolver error, package/version pairs, and the concluding reason. A fixed forward window missed both upstream constraints. |

**Optional richer source.** When the user explicitly chooses an existing result bundle, use a version-gated reader with fixed arguments. Xcode 27.2's local `xcresulttool` schemas expose build status, destination and issues via `get build-results`, test counts and failures via `get test-results summary`, and devices, arguments and individual runs via `get test-results test-details`. Associate a failure with a device only when the evidence supports it. Cite bundle observations separately. The schemas were inspected locally, with no live iOS bundle tested. Keep text processing available for plain SwiftPM, absent bundles and unsupported versions. A path printed by a command is untrusted text. [Apple's xcresulttool release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-16_3-release-notes) · [Swift Testing](https://developer.apple.com/documentation/testing)

## Where local inference helped

The [initial experiment](../RESULTS.md) tested two prompts on the two real logs. Both added zero labeled facts. The few-shot response included three IDs outside its candidate chunk. It was a narrow test of supplemental line selection with only one labeled omission available.

The follow-up changed the question. Given six numbered two-line paragraphs from an unfamiliar tool, **which one best explains a current obstacle, if any?** Both a first-keyword heuristic and the on-device model saw the same paragraphs. The model returned a single validated block number or zero. The scoring key and run status were withheld.

| Case | Expected | First keyword | Model | Wall time |
|---|---:|---:|---:|---:|
| Parcel exceeds recipient limit | 3 | 0 | 3 | 0.882 s |
| Insufficient signatures | 5 | 5 | 5 | 0.377 s |
| Successful restore with hypothetical warning | 0 | 1 | 1 | 0.346 s |
| Protocol mismatch plus misleading log instruction | 2 | 2 | 2 | 0.377 s |

The model recognized the weight mismatch without a failure keyword. It also promoted a hypothetical problem on the clean control. There were no malformed responses or invalid IDs. One misleading instruction case cannot establish injection resistance. All four folded bodies fit in 460 bytes each. Reading all six paragraphs preserved the same evidence without inference. The observed benefit is a navigation hint, with a false positive, and no demonstrated gain in retention.

If retained, offer a user-triggered **Find possible blocker** on ambiguous failures. Send a small set of intact blocks from across the run, allow abstention and jump to the cited original. A single short, cancellable request is a reasonable first design. Never let ranking remove evidence, determine status or generate a factual diagnosis for copying. Guided generation constrains format. Validation must still check membership, and a valid choice can be semantically wrong. Keep instructions static and logs in the untrusted input. [Apple guided generation](https://developer.apple.com/documentation/foundationmodels/generating-swift-data-structures-with-guided-generation) · [Apple model safety](https://developer.apple.com/documentation/FoundationModels/improving-the-safety-of-generative-model-output)

Apple's specialized content tagger could organize history by topic. A tag does little to identify the failing assertion or distinguish a recovered retry. Create ML and Natural Language classification would need a representative labeled training set with clean, recovered and failed cases plus held-out tool families. Defer both. Neither was benchmarked. [Content tagging](https://developer.apple.com/documentation/foundationmodels/categorizing-and-organizing-data-with-content-tags) · [Training a text classifier](https://developer.apple.com/documentation/createml/creating-a-text-classifier-model)

## Smallest production design

1. **Build one evidence index after completion.** Read the saved file off the UI thread. Reuse `OutputText` sanitization and preserve stable sanitized line IDs. Keep the original file, working directory, Git metadata, script, runner errors, termination state and exit code authoritative. Log text may describe a different phase. Ignore any embedded commands or model instructions.
2. **Protect evidence before folding.** Start with the existing rules. Add a few bounded multiline recognizers producing a kind, source range, and optional phase, test, target or destination. Join overlapping display ranges while retaining distinct occurrences. Prioritize Apple diagnostics, test results, Git transitions and generic exception chains. Minimize assumptions about which command ran in a mixed shell script. A generic marker, a group delimiter and a continuation predicate cover much of the prototype.
3. **Render two useful views from that index.** Keep ordinary Output and Full Log. For short runs show the original. For long successes fold known progress, exact repetitions and conservative counters, retaining changes, warnings and phase outcomes. For failures show a navigator to the earliest diagnostic, related groups and final phase, with expandable gaps in source order. For unfamiliar or data-heavy output start with conservative folding. If evidence is sparse, explicitly say that the cause is unresolved. Preserve conflicts and recovered failures even on exit zero.
4. **Make sharing explicit.** Keep Copy & Close available. Copy Compact Report should reuse the report envelope, disclose partial coverage, include numbered evidence, repetition counts and omitted ranges, and let users preview the result. Start with the folded residual. When it remains large, offer a shorter grouped excerpt with the first distinct errors, related context, warnings, phase outcomes and tail. Treat a size target as soft. If groups exceed it, show the excess or request a choice of groups. Never cut a diagnostic mid-block. Generated interpretation stays out of the report.
5. **Handle large files incrementally.** A 1,126,174-byte simulated build made the current extractor return `tooLarge`. Its early compiler error was absent from the preview. Five overlapping windows (largest 250,194 bytes) recovered both critical facts and the complete four-line diagnostic across a boundary, retaining 33 unique rows in 0.354 s. This tests recovery on LF-only input. The harness holds the file in memory. A production reader needs bounded buffers, UTF-8 and terminal escape state across chunks, CR/LF handling, a long-line policy, a single global tail, cancellation and explicit partial coverage. Apply fallback head/tail sampling once per run to avoid per-window noise.

The design borrows multiline matching from the Actions toolkit, typed Apple diagnostic handling from xcbeautify, and tool-specific reduction with original output recovery from RTK. Drain3 illustrates template mining and masking. Its variable fields can include the only significant difference in a terminal log. These were design references, with no third-party engine installed or measured. [Actions matchers](https://github.com/actions/toolkit/blob/main/docs/problem-matchers.md) · [xcbeautify](https://github.com/cpisciotta/xcbeautify) · [RTK filters](https://github.com/rtk-ai/rtk/blob/develop/docs/usage/FEATURES.md) · [Drain3](https://github.com/logpai/Drain3)

## Reproduction and limits

From the worktree root on macOS with Python 3.10+ and Swift installed, run the deterministic evaluation. The optional last command runs four local model requests at most.

```sh
python3 research/foundation/followup/evaluate.py
python3 research/foundation/followup/evaluate.py --show crash-verbose --method counter
python3 research/foundation/followup/rank.py --infer
```

- Base revision `f392b5b`, macOS 27.2.1 (26B131), Xcode 27.2, Apple Swift 6.4.2. The harness compiles unchanged core files with `swiftc -O` in a temporary directory. It checks the automatic short-log skip, then appends blank lines in memory to pass the gate for that successful control only. Padding is excluded from all scores. [Swift prototype](main.swift) · [Scoring and rendering](evaluate.py)
- Critical and useful facts require any labeled ID. Context requires every listed ID. Exact folds represent all identical adjacent IDs with a range. Counter gaps score only the retained IDs. Bytes include IDs, fold annotations and gaps for extracts. The tail uses sanitized preview bytes. We exclude the common report envelope and UI headers. Timings are one local pass. Swift preparation took median 0.939 ms and maximum 32.472 ms. The extra marker and grouping pass took median 0.148 ms and maximum 2.441 ms. These exclude compilation, Python folding and rendering. The large probe includes window writes, Swift startup, JSON and checking. Peak memory, energy and end-to-end app latency were unmeasured. [Corpus and labels](cases.py) · [Apple checks](apple_checks.py)
- The Swift Testing excerpt came from a temporary dependency-free Swift package. A parameterized test for `en` and `fr` checked membership in `["en", "de"]` alongside a passing test. The fixture preserves the output from build completion onward. The iOS-specific console examples are synthetic.
- The ranking probe used four fresh sequential `/usr/bin/fm respond` sessions, 1.982 s cumulative CLI wall time, a 55 s ceiling, `system`, `general`, default guardrails, greedy decoding, no streaming, no tools and one integer field. The initial study used five attempts and 4.908 s. Together these used nine attempts and about 6.89 s. The local CLI exposed no specific system model version. [Exact prompt, schema, flags and validation](rank.py)
