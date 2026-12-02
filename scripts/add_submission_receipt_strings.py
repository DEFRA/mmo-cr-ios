#!/usr/bin/env python3
"""Add the submission-success "Download PDF" button's localisation keys to
Localizable.xcstrings (see ADR-0029 and
docs/design-specs/submission-receipt-download.md).

Idempotent: skips any key that already exists. Welsh values are placeholder
translations pending confirmation by a Welsh speaker and are marked
`needs_review` (never a `[CY-TODO]` prefix in rendered copy).
"""
import json
import pathlib
import sys

CATALOG = pathlib.Path(__file__).resolve().parents[1] / "record-catch" / "Resources" / "Localizable.xcstrings"

# key -> (comment, english, welsh_placeholder)
NEW_KEYS = {
    "catchRecord.submissionSuccess.downloadPDF": (
        "Secondary button on the submission success screen that downloads this "
        "submission's PDF receipt and opens the share sheet (ADR-0029). Hidden "
        "entirely (not shown disabled) when no receipt locator is available.",
        "Download PDF",
        "Lawrlwytho PDF",
    ),
    "catchRecord.submissionSuccess.downloadPDF.hint": (
        "Accessibility hint for the 'Download PDF' button.",
        "Downloads a PDF copy of your catch record so you can save or share it",
        "Yn lawrlwytho copi PDF o'ch cofnod dalfa fel y gallwch ei gadw neu ei "
        "rannu",
    ),
    "catchRecord.submissionSuccess.downloadPDF.loading": (
        "Shown in place of the button title, and announced to VoiceOver, while "
        "the PDF receipt is downloading.",
        "Downloading PDF",
        "Wrthi'n lawrlwytho PDF",
    ),
    "catchRecord.submissionSuccess.downloadPDF.ready": (
        "VoiceOver announcement posted once the PDF receipt has downloaded and "
        "the share sheet is about to appear.",
        "PDF ready to save or share",
        "PDF yn barod i'w gadw neu ei rannu",
    ),
    "catchRecord.submissionSuccess.downloadPDF.error.offline": (
        "Inline error shown above the buttons when 'Download PDF' is tapped "
        "while the device has no network path.",
        "You're offline. Connect to the internet and try again.",
        "Rydych All-lein. Cysylltwch â'r rhyngrwyd a rhowch gynnig arall arni.",
    ),
    "catchRecord.submissionSuccess.downloadPDF.error.session": (
        "Inline error shown when the PDF download fails because the user's "
        "sign-in session has expired (401/403).",
        "Your session has expired. Sign in again, then try downloading the PDF.",
        "Mae eich sesiwn wedi dod i ben. Mewngofnodwch eto, yna ceisiwch "
        "lawrlwytho'r PDF eto.",
    ),
    "catchRecord.submissionSuccess.downloadPDF.error.generic": (
        "Inline error shown for every other PDF download failure (5xx, an "
        "unexpected response, or a device file-write failure). The button "
        "itself is the retry action.",
        "Could not download your PDF. Try again.",
        "Methwyd lawrlwytho'ch PDF. Rhowch gynnig arall arni.",
    ),
}


def entry(comment, english, welsh):
    return {
        "comment": comment,
        "extractionState": "manual",
        "localizations": {
            "cy": {"stringUnit": {"state": "needs_review", "value": welsh}},
            "en": {"stringUnit": {"state": "translated", "value": english}},
        },
    }


def main():
    data = json.loads(CATALOG.read_text(encoding="utf-8"))
    strings = data["strings"]
    added = 0
    for key, (comment, english, welsh) in NEW_KEYS.items():
        if key in strings:
            print(f"skip (exists): {key}")
            continue
        strings[key] = entry(comment, english, welsh)
        added += 1
        print(f"added: {key}")

    data["strings"] = dict(sorted(strings.items()))
    CATALOG.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"done: {added} key(s) added")
    return 0


if __name__ == "__main__":
    sys.exit(main())
