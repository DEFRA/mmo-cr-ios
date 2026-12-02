//
//  SubmissionReceiptLocator.swift
//  record-catch
//
//  Identifies one submission's artifacts on the Catch Recording Service — just enough to call
//  `CatchRecordServicing.downloadSubmissionArtifact(catchRecordId:submissionNumber:type:)` (ADR-0029).
//
//  Carried from `CatchRecordSubmissionCoordinator` (the only place that knows both values at the
//  moment a submission succeeds) through `CatchRecordSubmissionOutcome.submitted(_:)` and
//  `CatchRecordRoute.submissionSuccess(referenceNumber:receipt:)` to `SubmissionSuccessViewModel` —
//  see ADR-0029 §1 for why this is threaded through the navigation route rather than persisted.
//

import Foundation

nonisolated struct SubmissionReceiptLocator: Hashable, Sendable {
    let catchRecordId: String
    let submissionNumber: Int

    /// Fixed value used to seed `-uiTestCatchRecordSubmissionSuccess` and
    /// `AlwaysSucceedingCatchRecordSubmissionQueue` — deterministic, so the "Download PDF" button's
    /// UI tests never depend on a real submission having happened first.
    static let uiTestFixture = SubmissionReceiptLocator(catchRecordId: "cr-ui-test-1", submissionNumber: 1)
}
