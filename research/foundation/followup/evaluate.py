"""Run from any directory with python3 evaluate.py. No inference or network."""
import argparse
import itertools
import json
import re
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

from cases import corpus
from apple_checks import checks, large_build, numeric_control, verbose_checks

HERE = Path(__file__).resolve().parent
CORE = HERE.parents[2] / "macos/ChatRun/Sources/ChatRunCore"
METHODS = ["tail", "fold", "rules", "markers", "grouped", "adaptive"]
PROGRESS = re.compile(r"^\[\s*\d+\s*[/／]\s*\d+\s*\](?: Compiling (?:module \d+|[\w./-]+\.swift))?$")


def render(lines, selected, collapse):
    """Emit gaps with source IDs. Fold identical adjacent selected rows only."""
    output = []
    previous = 0
    for number in sorted(selected):
        if number != previous + 1:
            output.append(f"[omitted {previous + 1}-{number - 1}]")
        if collapse and previous and number == previous + 1 and lines[number - 1] == lines[previous - 1]:
            output[-1] = f"{start}-{number} [×{number - start + 1}]: {lines[number - 1]}"
        else:
            start = number
            output.append(f"{number}: {lines[number - 1]}")
        previous = number
    if previous < len(lines):
        output.append(f"[omitted {previous + 1}-{len(lines)}]")
    return "\n".join(output) + "\n"


def repeated_runs(lines, folded, protected, strict):
    """Exploratory only. Digit masking suggests gaps, never equality."""
    def shape(i):
        return re.sub(r"[0-9]+", "#", lines[i - 1])

    def accepts_counter(ids):
        first, second = (lines[i - 1] for i in ids[:2])
        for match in re.finditer(r"[0-9]+", first):
            if len(match.group()) > 9:
                continue
            prefix, suffix = first[:match.start()], first[match.end():]
            value = int(match.group())
            width = len(match.group())
            if second != f"{prefix}{value + 1:0{width}d}{suffix}":
                continue
            return all(lines[i - 1] == f"{prefix}{value + step:0{width}d}{suffix}"
                       for step, i in enumerate(ids))
        return False

    keep = folded.copy()
    for _, group in itertools.groupby(range(1, len(lines) + 1), key=shape):
        ids = list(group)
        if len(ids) >= 10 and (not strict or accepts_counter(ids)):
            keep.difference_update(ids[1:-1])
    return keep | protected


def evaluate(case, plan, show, method):
    lines = plan["lines"]
    assert len(lines) == len(case.raw.splitlines())
    all_ids = set(range(1, len(lines) + 1))
    assert all(set(group) <= all_ids for group in case.critical + case.useful + case.context)
    limit = plan["previewLimit"]
    preview = case.raw[-limit:]
    # Inputs use LF, with complete UTF-8 at the preview boundary. Exclude a cut first line.
    complete = len(preview.splitlines())
    if len(case.raw) > limit and case.raw[-limit - 1] != 10:
        complete -= 1
    ids = {
        "tail": set(range(len(lines) - complete + 1, len(lines) + 1)),
        "fold": {i for i in all_ids if not PROGRESS.fullmatch(lines[i - 1])},
        **{key: set(plan[key]) for key in ("rules", "markers", "grouped")},
    }
    assert ids["rules"] <= ids["markers"] <= ids["grouped"] <= all_ids
    ids["runs"] = repeated_runs(lines, ids["fold"], ids["grouped"], False)
    ids["counter"] = repeated_runs(lines, ids["fold"], ids["grouped"], True)
    # Upper bound on accessibility, ignoring the eight-ID output cap per chunk.
    reachable = ids["rules"].union(plan["eligible"])
    outside = sum(reachable.isdisjoint(group) for group in case.critical)
    counts = {}
    for key, chosen in ids.items():
        if key == "tail":
            size = len(re.sub(rb"\x1b\[[0-9;]*m", b"", preview))
        else:
            excerpt = render(lines, chosen, key in ("fold", "grouped", "runs", "counter"))
            size = len(excerpt.encode())
            if key == method and show == case.name:
                print(excerpt)
        critical = sum(bool(chosen.intersection(group)) for group in case.critical)
        useful = sum(bool(chosen.intersection(group)) for group in case.useful)
        context = sum(chosen.issuperset(group) for group in case.context)
        counts[key] = (critical, useful, context, len(chosen), size)
    # Retain the more complete view whenever it fits the soft target.
    counts["adaptive"] = counts["fold"] if counts["fold"][4] <= 4096 else counts["grouped"]
    return counts, outside


def run(cases, scratch):
    binary = scratch / "research"
    sources = [CORE / f"{file}.swift" for file in ["Context", "Headers", "RunStore", "CompactOutput"]]
    sources.append(HERE / "LogHighlights.swift")
    subprocess.run(["swiftc", "-O", "-module-cache-path", scratch / "modules", *sources,
                    HERE / "main.swift", "-o", binary], check=True)
    inputs = []
    for case in cases:
        suffix = ".failed" if case.failed else ".ok"
        path = scratch / (case.name + (".oversize" if case.name == "large-build" else suffix))
        path.write_bytes(case.raw)
        inputs.append(path)
    raw = subprocess.check_output([binary, *inputs])
    return [json.loads(line) for line in raw.splitlines()]


def probe_large(binary, scratch):
    case = large_build()
    source = scratch / "large-build.oversize"
    assert source.read_bytes() == case.raw
    assert b"cannot find" not in case.raw[-65536:]
    rows = case.raw.splitlines(keepends=True)
    # Put the error exactly at a boundary. Use complete rows from this LF-only fixture.
    start = time.monotonic()
    windows = []
    offsets = []
    for offset in range(0, len(rows), 2691):
        last = offset + 2691 >= len(rows)
        path = scratch / (f"slice-{offset}" + (".failed" if last else ".ok"))
        first = max(0, offset - 40)
        path.write_bytes(b"".join(rows[first:offset + 2691 + 40]))
        windows.append(path)
        offsets.append(first)
    raw = subprocess.check_output([binary, *windows])
    plans = [json.loads(row) for row in raw.splitlines()]
    selected = set()
    for first, plan in zip(offsets, plans, strict=True):
        assert not plan["skipped"]
        assert all(rows[first + index].decode() == line + "\n" for index, line in enumerate(plan["lines"]))
        selected.update(first + number for number in plan["grouped"])
    elapsed = time.monotonic() - start
    print("Large build: bytes, windows, max window bytes, selected, critical, context, wall seconds")
    print(len(case.raw), len(plans), max(p.stat().st_size for p in windows), len(selected),
          sum(not selected.isdisjoint(group) for group in case.critical),
          sum(selected.issuperset(group) for group in case.context), round(elapsed, 3))


def verify_compact(binary, scratch, cases):
    """Check the app's rendered evidence against the source, including repeated rows."""
    paths = []
    for case in cases:
        path = scratch / (case.name + ".compact")
        path.write_bytes(case.raw)
        paths.append(path)
    results = subprocess.check_output([binary, *paths]).splitlines()
    size = 0
    for case, result in zip(cases, results, strict=True):
        body = json.loads(result)
        size += len(body.encode())
        source = re.sub(r"\x1b\[[0-9;]*m", "", case.raw.decode()).splitlines()
        kept = set()
        for line in body.splitlines()[1:]:
            if re.fullmatch(r"\[lines \d+–\d+ omitted\]", line):
                continue
            label, text = line.split(": ", 1)
            first, _, last = label.split(" ")[0].partition("–")
            for i in range(int(first), int(last or first) + 1):
                assert 1 <= i <= len(source) and source[i - 1] == text, (case.name, i)
                kept.add(i)
        for fact in case.critical + case.useful:
            assert kept.intersection(fact), (case.name, "missing fact", fact)
        for group in case.context:
            assert kept.issuperset(group), (case.name, "missing context", group)
    print(f"Compact verified {len(cases)} cases, {sum(len(c.raw) for c in cases)} → {size} bytes")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--show", help="also print a numbered excerpt for a named case")
    parser.add_argument("--method", choices=["fold", "rules", "markers", "grouped", "runs", "counter"],
                        default="grouped", help="excerpt to show (default: grouped)")
    args = parser.parse_args()
    cases = [*corpus(), *checks()]
    verbose = [*verbose_checks(), numeric_control()]
    with tempfile.TemporaryDirectory() as directory:
        scratch = Path(directory)
        *all_plans, oversized = run([*cases, *verbose, large_build()], scratch)
        plans, stress = all_plans[:len(cases)], all_plans[len(cases):]
        assert oversized["skipped"]
        verify_compact(scratch / "research", scratch, cases)
        verify_compact(scratch / "research", scratch, [*verbose, large_build()])
        probe_large(scratch / "research", scratch)
    assert [c.name for c, p in zip(cases, plans, strict=True) if p["skipped"]] == ["install"]
    print("case             C/U/context     tail          fold          rules         markers       grouped       adaptive      unreachable critical")
    results = []
    for case, plan in zip(cases, plans):
        scores, outside = evaluate(case, plan, args.show, args.method)
        results.append(scores)
        cells = [f"{len(case.critical)}/{len(case.useful)}/{len(case.context)}"]
        for key in METHODS:
            c, u, ctx, _, size = scores[key]
            cells.append(f"{c}/{u}/{ctx} {size}B")
        print(f"{case.name:16}", " ".join(f"{cell:13}" for cell in cells), outside)
    print("Totals: critical, useful, context, source lines represented, rendered bytes")
    print("source", sum(len(c.critical) for c in cases), sum(len(c.useful) for c in cases),
          sum(len(c.context) for c in cases), sum(len(p["lines"]) for p in plans),
          sum(len(c.raw) for c in cases))
    for key in METHODS:
        sums = [sum(column) for column in zip(*(result[key] for result in results))]
        fractions = [r[key][4] / len(c.raw) for c, r in zip(cases, results)]
        print(key, *sums, f"median bytes retained {statistics.median(fractions):.1%}")
    for key in ("rulesMS", "extraMS"):
        times = [p[key] for p in plans]
        print(key, f"median {statistics.median(times):.3f}, max {max(times):.3f}")
    for budget in (1024, 2048, 4096, 8192):
        selected = [r["fold"] if r["fold"][4] <= budget else r["grouped"] for r in results]
        print("Fold threshold", budget, "cases folded", sum(r["fold"][4] <= budget for r in results),
              "totals", [sum(column) for column in zip(*selected)])
    for label, subset in [("Apple development", slice(0, 7)), ("Other development", slice(7, -4)),
                          ("Apple checks", slice(-4, None))]:
        print(label, [sum(len(getattr(c, field)) for c in cases[subset])
                      for field in ("critical", "useful", "context")])
        for key in METHODS:
            print(key, [sum(column) for column in zip(*(r[key] for r in results[subset]))])
    for key in ("runs", "counter"):
        fractions = [r[key][4] / len(c.raw) for c, r in zip(cases, results)]
        print(key, "primary totals", [sum(col) for col in zip(*(r[key] for r in results))],
              f"median bytes retained {statistics.median(fractions):.1%}")
    print("Paired verbose stress cases and numeric control, excluded from primary totals")
    for case, plan in zip(verbose, stress, strict=True):
        scores, _ = evaluate(case, plan, args.show, args.method)
        print(case.name, len(case.raw), {k: scores[k] for k in ("tail", "adaptive", "runs", "counter")})


if __name__ == "__main__":
    main()
