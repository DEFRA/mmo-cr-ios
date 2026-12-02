//
//  ActivityShareSheet.swift
//  record-catch
//
//  Thin `UIViewControllerRepresentable` wrapper around `UIActivityViewController` (ADR-0029 §4).
//  Used instead of SwiftUI's `ShareLink` because the shared file is the result of an asynchronous
//  network download that must already have succeeded before there is anything to share — `ShareLink`
//  is the right tool once a file already exists, not for one that still needs a network round trip
//  first, which would otherwise surface the download's own errors inside the system sheet with no
//  accessible, app-owned retry.
//

import SwiftUI

struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {
        // Intentionally empty: `activityItems` never changes after the sheet is first presented —
        // each download/share cycle gets a fresh `ActivityShareSheet` instance (see
        // `SubmissionSuccessView`'s `.sheet` content closure).
    }
}
