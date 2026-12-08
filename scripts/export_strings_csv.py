#!/usr/bin/env python3
"""Export Localizable.xcstrings to a CSV for translators: Key, Context, English, Welsh.

Read-only: never modifies the catalog. Output is written to build/ (git-ignored) by default.
Usage: python3 scripts/export_strings_csv.py [--catalog PATH] [--output PATH]
"""
import argparse
import csv
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
DEFAULT_CATALOG = ROOT / "record-catch" / "Resources" / "Localizable.xcstrings"
DEFAULT_OUTPUT = ROOT / "build" / "localisation" / "strings-export.csv"
FORMULA_PREFIXES = ("=", "+", "-", "@", "\t", "\r")  # OWASP CSV-injection guard


def localized_value(entry: dict, language: str) -> str:
    unit = entry.get("localizations", {}).get(language, {}).get("stringUnit", {})
    return unit.get("value", "")


def safe_cell(text: str) -> str:
    return "'" + text if text.startswith(FORMULA_PREFIXES) else text


def export(catalog: pathlib.Path, output: pathlib.Path) -> int:
    data = json.loads(catalog.read_text(encoding="utf-8"))
    source = data.get("sourceLanguage", "en")
    rows = []
    for key in sorted(data.get("strings", {})):
        entry = data["strings"][key]
        if entry.get("shouldTranslate") is False:
            continue
        english = localized_value(entry, source) or key  # key is the source text if no en unit
        rows.append([key, entry.get("comment", ""), english, localized_value(entry, "cy")])

    output.parent.mkdir(parents=True, exist_ok=True)
    # utf-8-sig adds a BOM so Excel renders Welsh diacritics (ŵ, ŷ) correctly.
    with output.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.writer(handle, quoting=csv.QUOTE_ALL)
        writer.writerow(["Key", "Context", "English", "Welsh"])
        writer.writerows([[safe_cell(cell) for cell in row] for row in rows])
    return len(rows)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog", type=pathlib.Path, default=DEFAULT_CATALOG)
    parser.add_argument("--output", type=pathlib.Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()
    if not args.catalog.is_file():
        print(f"Catalog not found: {args.catalog}", file=sys.stderr)
        return 1
    count = export(args.catalog, args.output)
    print(f"Exported {count} strings to {args.output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
