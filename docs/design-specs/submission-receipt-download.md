# Design spec — Submission receipt PDF download

- Screen: `SubmissionSuccessView` ("Your catch record has been submitted")
- Figma: none supplied. Built from the user's written description and the existing screen's own
  GOV.UK-pattern conventions (see ADR-0029 for the engineering decision record).
- Read date: 2026-12-02.

## What's being added

A secondary "Download PDF" button directly beneath the existing green "View your catch records"
primary button. Tapping it downloads the just-submitted record's PDF receipt from the Catch Recording
Service and opens the system share sheet, so the user can save it to Files, AirDrop it, print it, etc.

```
┌───────────────────────────────┐
│   (green confirmation panel)  │
│   Your catch record has been  │
│   been submitted              │
│   Your catch record reference │
│   A1234520260727150815        │
└───────────────────────────────┘
 What happens next
  • ...
  • ...

 [ View your catch records   ]   ← PrimaryButton (unchanged)
 [ Download PDF              ]   ← NEW — SecondaryButton
```

- Hidden entirely (not disabled) when no `SubmissionReceiptLocator` is available.
- While downloading: the button shows a loading state (matches `PrimaryButton.isLoading`'s existing
  pattern — inline `ProgressView`, VoiceOver announces "Downloading PDF", taps ignored).
- On success: the system share sheet (`UIActivityViewController`) is presented.
- On failure: an inline error appears above the buttons, in the same style as
  `CheckYourAnswersView.submitFailedBanner` (icon + text, `AppColors.errorRed`, combined accessibility
  element prefixed with the shared "Error:" announcement) — never colour alone. The button itself is
  the retry action; it stays enabled.

## Copy (English — see the String Catalog for the Welsh `needs_review` placeholders)

| Key | English |
|---|---|
| `catchRecord.submissionSuccess.downloadPDF` | Download PDF |
| `catchRecord.submissionSuccess.downloadPDF.hint` | Downloads a PDF copy of your catch record so you can save or share it |
| `catchRecord.submissionSuccess.downloadPDF.loading` | Downloading PDF |
| `catchRecord.submissionSuccess.downloadPDF.ready` | PDF ready to save or share |
| `catchRecord.submissionSuccess.downloadPDF.error.offline` | You're offline. Connect to the internet and try again. |
| `catchRecord.submissionSuccess.downloadPDF.error.session` | Your session has expired. Sign in again, then try downloading the PDF. |
| `catchRecord.submissionSuccess.downloadPDF.error.generic` | Could not download your PDF. Try again. |

## Accessibility

- Button: standard button trait, `accessibilityHint` set to the `…downloadPDF.hint` copy above.
- Loading, ready and error states are each announced via `AccessibilityNotification.Announcement`
  (matches `HomeView`'s existing announcement pattern).
- Meets the 44×44pt minimum tap target (`SecondaryButton`'s existing `AppControlSize.buttonHeight`).
- Error is conveyed by icon + text + colour together, never colour alone.
- Verified at the largest Dynamic Type size (`.accessibility5`) with no clipping (see the view's
  Max Dynamic Type preview).

## Deviation register

None — this reuses the existing `SecondaryButton`/error-banner/`ConfirmationPanel` DesignSystem
components exactly as they already exist elsewhere in this journey (e.g.
`CheckYourAnswersView.submitFailedBanner`). `SecondaryButton` gains an additive `isLoading` parameter
mirroring `PrimaryButton`'s existing one; this is a DesignSystem component enhancement, not a deviation
from it.

## Non-negotiables confirmed

- **Security:** HTTPS/TLS only (no ATS exception), no PII/tokens logged, downloaded file protected at
  rest (`.completeFileProtection`) and removed once shared/dismissed — see ADR-0029 §4.
- **Offline-first:** tapping the button while offline never attempts a network call; it shows the
  `…error.offline` message immediately, with the button itself as the retry once back online.
