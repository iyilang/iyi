#!/usr/bin/env python3
"""Check that each recorded example moved into one named, active test."""

import csv
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LEDGER = ROOT / "test" / "MOVED.tsv"
FIELDS = ["spec_file", "example", "class", "test_file", "case"]


def spec_lines():
    """Every stripped line of every spec file, by its path relative to the root."""
    lines = {}
    for path in sorted((ROOT / "spec").rglob("*.cr")):
        if path.is_file():
            texts = path.read_text(encoding="utf-8", errors="replace").splitlines()
            lines[path.relative_to(ROOT).as_posix()] = [text.strip() for text in texts]
    return lines


def main():
    errors = []
    counts = Counter()
    seen_examples = set()
    seen_cases = set()
    specs = spec_lines()
    with LEDGER.open(encoding="utf-8", newline="") as stream:
        reader = csv.DictReader(stream, delimiter="\t")
        if reader.fieldnames != FIELDS:
            print("test/MOVED.tsv: invalid header", file=sys.stderr)
            return 1
        for line, row in enumerate(reader, start=2):
            if None in row or any(not row.get(field) for field in FIELDS):
                errors.append(f"line {line}: expected five nonempty fields")
                continue
            spec_file, example, cls, test_file, case = (row[field] for field in FIELDS)
            label = f"line {line} ({case})"
            if cls not in "ABCDEFGH" or len(cls) != 1:
                errors.append(f"{label}: invalid class {cls!r}")
            else:
                counts[cls] += 1
            example_key = (spec_file, example)
            case_key = (test_file, case)
            if example_key in seen_examples or case_key in seen_cases:
                errors.append(f"{label}: duplicate example or case")
            seen_examples.add(example_key)
            seen_cases.add(case_key)
            path = ROOT / test_file
            if not path.is_file():
                errors.append(f"{label}: missing {test_file}")
            else:
                matches = [text for text in path.read_text(encoding="utf-8").splitlines()
                           if text.startswith(f'test "{case}"')]
                if len(matches) != 1 or "skip:" in matches[0]:
                    errors.append(f"{label}: expected one unskipped case in {test_file}")
            # The example's opening, `it "<description>"`, anywhere under spec/: moved back, to another file, or
            # with other arguments (`, tags: ...`) it still runs twice.
            opening = example[:-len(" do")] if example.endswith(" do") else example
            for spec, texts in specs.items():
                if any(text == opening or text.startswith((opening + " ", opening + ",")) for text in texts):
                    errors.append(f"{label}: example remains in {spec}")
    if errors:
        for error in errors:
            print(error, file=sys.stderr)
        return 1
    if not counts:
        print("test/MOVED.tsv: no examples recorded", file=sys.stderr)
        return 1
    classes = ", ".join(f"{cls} {count}" for cls, count in sorted(counts.items()))
    print(f"{sum(counts.values())} moved examples ({classes}), none of those left in spec/")
    return 0


if __name__ == "__main__":
    sys.exit(main())
