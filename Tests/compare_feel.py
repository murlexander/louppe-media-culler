#!/usr/bin/env python3
"""Print one feel run as a table, or compare the interleaved rounds of two builds.

compare_feel.py RUN            one round, a folder with small.json and archive.json
compare_feel.py ROUNDS         the spread of one build's rounds (ROUNDS/1, ROUNDS/2, ...)
compare_feel.py A B            two builds, round against round
"""
import argparse
import itertools
import json
import pathlib
import statistics

# Differences below these cannot be told from timer and accounting noise. With
# some 200 rows, five rounds also separate a row or two by chance, by a percent or two.
FLOOR = {"ms": 0.3, "%": 1.0, "s": 0.05, "MB": 10.0}
RELATIVE_FLOOR = 0.03


def rounds(folder):
    folder = pathlib.Path(folder)
    found = [folder] if list(folder.glob("*.json")) else sorted(
        (p for p in folder.iterdir() if p.is_dir() and list(p.glob("*.json"))), key=lambda p: int(p.name))
    if not found:
        raise SystemExit(f"No feel results in {folder}")
    return found


def read(folder, busy_load):
    """{fixture: {(path, name): (unit, value, samples)}}, or None for a round run on a busy Mac."""
    result = {}
    for file in sorted(folder.glob("*.json")):
        load = file.with_suffix(".load")
        before = float(load.read_text().split()[0]) if load.exists() else 0
        if before > busy_load:
            busy = file.with_suffix(".busy")
            print(f"Dropped {file}: load {before} before it started; "
                  + ", ".join(busy.read_text().split("\n")[:3] if busy.exists() else []))
            continue
        document = json.loads(file.read_text())
        result[file.stem] = {(r["path"], r["name"]): (r["unit"], float(r["value"]), r["samples"]) for r in document["rows"]}
    return result


def number(value):
    return f"{value:,.0f}" if abs(value) >= 100 else f"{value:.1f}" if abs(value) >= 10 else f"{value:.2f}"


def spread(values):
    """Median distance from the median, scaled to a standard deviation."""
    middle = statistics.median(values)
    return 1.4826 * statistics.median(abs(v - middle) for v in values)


def separation(a, b):
    """Exact two-sided rank-sum p-value: 0.008 when five rounds each never overlap."""
    pooled = sorted(a + b)
    ranks = {v: statistics.mean(i for i, p in enumerate(pooled) if p == v) for v in set(pooled)}
    every, expected = [ranks[v] for v in a + b], len(a) * (len(pooled) - 1) / 2
    observed = abs(sum(every[:len(a)]) - expected)
    sums = [abs(sum(split) - expected) for split in itertools.combinations(every, len(a))]
    return sum(value >= observed - 1e-9 for value in sums) / len(sums)


def verdict(unit, a, b):
    if min(len(a), len(b)) < 5:
        return "too few rounds"
    difference = statistics.median(b) - statistics.median(a)
    if abs(difference) <= max(FLOOR.get(unit, 0.5), RELATIVE_FLOOR * statistics.median(a), 2 * max(spread(a), spread(b))) or separation(a, b) > 0.01:
        return "no difference"
    return "B LOWER" if difference < 0 else "B HIGHER"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folders", nargs="+")
    parser.add_argument("--busy-load", type=float, default=6, help="drop rounds that started above this load average")
    parser.add_argument("--changed", action="store_true", help="print only rows that differ")
    options = parser.parse_args()
    sides = [[r for r in (read(f, options.busy_load) for f in rounds(folder)) if r] for folder in options.folders]
    if not all(sides):
        raise SystemExit("Every round was dropped")
    counts = {}
    for fixture in sorted({f for side in sides for r in side for f in r}, reverse=True):
        rows = [[r[fixture] for r in side if fixture in r] for side in sides]
        print(f"\n{fixture} ({', '.join(str(len(r)) for r in rows)} rounds)")
        order = list(dict.fromkeys(key for side in rows for r in side for key in r))
        path = None
        for key in order:
            values = [[r[key][1] for r in side if key in r] for side in rows]
            unit = next(r[key][0] for side in rows for r in side if key in r)
            if not all(values):
                line = "missing from one build"
            elif len(values) == 2:
                a, b = map(statistics.median, values)
                result = verdict(unit, *values)
                counts[result] = counts.get(result, 0) + 1
                if options.changed and result == "no difference":
                    continue
                change = f"{100 * (b - a) / a:+.0f}%" if a else ""
                line = f"{number(a):>8} ±{number(spread(values[0])):<6} {number(b):>8} ±{number(spread(values[1])):<6} {unit:<6}{change:>6}  {result}"
            elif len(values[0]) > 1:
                line = f"{number(statistics.median(values[0])):>8} ±{number(spread(values[0])):<6} {number(min(values[0])):>8}–{number(max(values[0])):<8} {unit}"
            else:
                samples = rows[0][0][key][2]
                line = f"{number(values[0][0]):>8} {unit:<6}" + (f" {number(min(samples))}–{number(max(samples))}" if len(samples) > 1 else "")
            if key[0] != path:
                path = key[0]
                print(f"  {path}")
            print(f"    {key[1]:<72}{line}")
    if counts:
        print("\n" + ", ".join(f"{count} rows {result}" for result, count in sorted(counts.items())))


if __name__ == "__main__":
    main()
