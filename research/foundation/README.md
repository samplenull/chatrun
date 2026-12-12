# Foundation Models: initial log extraction experiment

Two real ChatRun outputs, with local home-directory paths and remote account names anonymized, live in `fixtures/`. These are saved output only, without the outer ChatRun report or executable script.

- `build-install-success.log`: successful build, eight passing tests, installation.
- `xctest-cancellation-failure.log`: successful compilation with warnings, one failed test and three failed assertions.
- `expected.json`: manually labeled critical and useful facts, using 1-based output line numbers. A fact is recalled if at least one of its listed line IDs is selected. Labels are not exhaustive; do not pass the answer key to the model.

## Initial experiment

1. Check the installed macOS version, local model availability and `fm --help`. Use Apple's built-in CLI if available. Do not build a new framework or download a model.
2. Evaluate the existing deterministic extraction in `macos/ChatRun/Sources/ChatRunCore/LogHighlights.swift`. The short successful log is also a control for automatic skipping; force evaluation separately for comparison, without modifying production thresholds.
3. Compare the existing prompt with one short, task-specific few-shot prompt. Use separate sessions and only local inference. Select source line IDs; verify them against the input. Do not use the reference labels in the prompt or examples taken verbatim from the evaluation fixtures.
4. Report critical-fact recall, useful-fact recall, compression ratio, invalid IDs, wall-clock latency and any errors. Include the exact prompts and model settings. Distinguish semantic improvements from rules-only results. Do not infer general reliability from two fixtures.

**Budget:** at most 12 sequential inference requests and 5 minutes of cumulative inference wall time, whichever comes first; cancel if the budget is reached. No parallel inference, large benchmarks, external AI services, or production code modifications. Stop with a concise report, including any blocker. Keep raw private logs and experimental output containing local secrets out of Git.

Use the already collected public documentation and existing benchmark findings for generic model capabilities; this experiment only asks whether the local model adds value for ChatRun's output.
