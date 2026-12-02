import Foundation
import SwiftUI

/// The result of attempting to submit one queued catch record right now (see
/// `CatchRecordSubmissionQueuing.submitNow(localID:timeout:)`).
nonisolated enum CatchRecordSubmissionOutcome: Equatable, Sendable {
    /// The backend accepted the submission. Safe to show the green "submitted" confirmation.
    /// Carries the identifiers needed to later download this submission's PDF receipt (ADR-0029) —
    /// `nil` only in the defensive case where neither the submit response's own `artifacts` nor its
    /// `progress.numberOfSubmissions` could resolve a submission number (should not happen on the
    /// real path; see `CatchRecordSubmissionCoordinator.makeReceiptLocator`).
    case submitted(SubmissionReceiptLocator?)
    /// Not yet submitted — genuinely offline, a retryable failure, the Catch Recording Service not
    /// (yet) being reachable/configured for this stage (`APIError.invalidConfiguration` —
    /// see `isRetryableForSubmission`), or the attempt did not finish within its timeout. None of
    /// these are something the user can fix, so the record stays queued and is retried
    /// automatically; the caller must show the truthful "saved on this device" screen, never the
    /// submitted one (BR-SUB-008/AC10/AC11).
    case queued
    /// A non-retryable failure the user **can** act on — bad/incomplete local data (validation or
    /// mapping). The record is no longer queued and now shows as **Draft** — the caller should
    /// surface an inline, recoverable error rather than navigating onward.
    case failedPermanently
}

/// Seam for queueing and sending catch-record submissions, so view models/screens never talk to
/// `CatchRecordServicing` directly (see ADR-0028). `@MainActor` — every call site already holds
/// `CatchRecordDraft`/the draft store on the main actor.
@MainActor
protocol CatchRecordSubmissionQueuing: AnyObject {
    /// Persists `draft` and marks it queued for submission (see
    /// `CatchRecordDraftStoring.enqueueForSubmission(_:)`). Always called **before** any network
    /// attempt, so a record is never lost even if the app is killed immediately afterwards.
    func enqueue(_ draft: CatchRecordDraft) async
    /// Attempts to send the already-queued record for `localID` right now, waiting up to
    /// `timeout` seconds. Only ever attempts a send while online; returns `.queued` immediately
    /// otherwise.
    func submitNow(localID: UUID, timeout: TimeInterval) async -> CatchRecordSubmissionOutcome
    /// Attempts every currently-queued record, in order. Used by the app-level triggers
    /// (connectivity restored, foreground, reaching Home) — see `RecordCatchApp`.
    func flushPending() async
}

/// Always-queues, never-sends `CatchRecordSubmissionQueuing` stub — the safe default wherever no
/// real queue has been configured (e.g. an unconfigured preview), mirroring
/// `StubConnectivityMonitor`'s "treat as a safe default" convention. Records enqueued here simply
/// stay **Complete/Pending** until a real `CatchRecordSubmissionCoordinator` is present.
@MainActor
final class StubCatchRecordSubmissionQueue: CatchRecordSubmissionQueuing {
    private let draftStore: CatchRecordDraftStoring

    /// `nonisolated` so this stub can be used as a default parameter value from any isolation
    /// context (e.g. `CheckYourAnswersView`'s non-`@MainActor` `init`), mirroring
    /// `InMemoryCatchRecordDraftStore`'s own `nonisolated init`.
    nonisolated init(draftStore: CatchRecordDraftStoring = InMemoryCatchRecordDraftStore()) {
        self.draftStore = draftStore
    }

    func enqueue(_ draft: CatchRecordDraft) async {
        try? await draftStore.enqueueForSubmission(draft)
    }

    func submitNow(localID _: UUID, timeout _: TimeInterval) async -> CatchRecordSubmissionOutcome {
        .queued
    }

    func flushPending() async {
        // Intentionally a no-op: `enqueue(_:)` already persists the record as Complete/Pending via
        // `CatchRecordDraftStoring`, and this stub never attempts to send — there is nothing to
        // flush until a real `CatchRecordSubmissionCoordinator` is injected.
    }
}

/// Deterministic, always-succeeding `CatchRecordSubmissionQueuing` test double — used only by UI
/// tests that need "Accept and submit trip details" to reach the real `submissionSuccess` screen
/// without depending on a reachable backend (see `UITestRootView`). Lives here, in-module,
/// mirroring every other `Stub*` seam (`StubConnectivityMonitor`, etc. — ADR-0004).
@MainActor
final class AlwaysSucceedingCatchRecordSubmissionQueue: CatchRecordSubmissionQueuing {
    private let draftStore: CatchRecordDraftStoring

    nonisolated init(draftStore: CatchRecordDraftStoring = InMemoryCatchRecordDraftStore()) {
        self.draftStore = draftStore
    }

    func enqueue(_ draft: CatchRecordDraft) async {
        try? await draftStore.enqueueForSubmission(draft)
    }

    func submitNow(localID: UUID, timeout _: TimeInterval) async -> CatchRecordSubmissionOutcome {
        try? await draftStore.markSubmissionSucceeded(localID: localID, submittedVersion: nil)
        return .submitted(.uiTestFixture)
    }

    func flushPending() async {
        // Intentionally a no-op: `submitNow(localID:timeout:)` always resolves synchronously to
        // `.submitted` above, so nothing is ever left queued for this double to flush later.
    }
}

/// Coordinates the on-device submission queue (ADR-0028): every "Accept and submit trip details"
/// enqueues the record, and this type is responsible for actually sending it — immediately if
/// possible, or later once a trigger (connectivity restored, app foregrounded, Home reached) calls
/// `flushPending()`.
///
/// Mirrors `ReferenceDataSyncCoordinator`'s shape (single in-flight run, a trailing "run again"
/// flag rather than a queue of pending runs) deliberately, since both solve the same
/// "attempt best-effort background work, never pile up concurrent attempts" problem.
///
/// Each attempt follows the Catch Recording Service's documented lifecycle (ADR-0025): create the
/// draft if no server id is yet known, replace its full content, then submit — reusing the same
/// `Idempotency-Key` across retries of one attempt cycle so a retried request is provably the same
/// logical submission if the backend already applied a response that was lost in transit.
@MainActor
@Observable
final class CatchRecordSubmissionCoordinator: CatchRecordSubmissionQueuing {

    /// When the most recent `flushPending()` run completed — observed by `HomeView` to reload its
    /// list once a Complete/Pending record resolves to Submitted (AC4).
    private(set) var lastFlushCompletedAt: Date = .distantPast

    private let service: CatchRecordServicing
    private let draftStore: CatchRecordDraftStoring
    private let vesselProvider: VesselProviding
    private let isOnline: () -> Bool
    private var isFlushing = false
    private var flushAgainRequested = false

    init(
        service: CatchRecordServicing,
        draftStore: CatchRecordDraftStoring,
        vesselProvider: VesselProviding = SyncedVesselSearchProvider(),
        isOnline: @escaping () -> Bool
    ) {
        self.service = service
        self.draftStore = draftStore
        self.vesselProvider = vesselProvider
        self.isOnline = isOnline
    }

    func enqueue(_ draft: CatchRecordDraft) async {
        try? await draftStore.enqueueForSubmission(draft)
    }

    func submitNow(localID: UUID, timeout: TimeInterval = 20) async -> CatchRecordSubmissionOutcome {
        guard isOnline() else { return .queued }
        return await withTaskGroup(of: CatchRecordSubmissionOutcome?.self) { group in
            group.addTask { await self.attemptSubmission(localID: localID) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(timeout, 0) * 1_000_000_000))
                return nil
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            // The timeout branch finished first (returned `nil`): the attempt is still running in
            // the background and will complete via the normal queue/flush path — truthful, never
            // claims success it hasn't confirmed.
            return .queued
        }
    }

    func flushPending() async {
        guard isOnline() else { return }
        guard !isFlushing else {
            flushAgainRequested = true
            return
        }
        isFlushing = true
        let ids = (try? await draftStore.pendingSubmissionLocalIDs()) ?? []
        for localID in ids {
            _ = await attemptSubmission(localID: localID)
        }
        isFlushing = false
        lastFlushCompletedAt = Date()
        if flushAgainRequested {
            flushAgainRequested = false
            await flushPending()
        }
    }

    /// Runs one full create → replace → submit attempt for an already-queued record. Always
    /// resolves the queue to a definite end state (success, retryable failure left pending —
    /// including a not-yet-configured/unreachable backend, see the `.invalidConfiguration` handling
    /// below — or permanent failure reverted to Draft) — never leaves a record silently stuck.
    private func attemptSubmission(localID: UUID) async -> CatchRecordSubmissionOutcome {
        try? await draftStore.markSending(localID: localID)

        guard let payload = try? await draftStore.loadDraft(localID: localID) else {
            try? await draftStore.markSubmissionFailed(localID: localID, permanent: true, errorCode: "missing_local_draft")
            return .failedPermanently
        }
        guard let progress = try? await draftStore.submissionProgress(localID: localID) else {
            try? await draftStore.markSubmissionFailed(localID: localID, permanent: true, errorCode: "missing_queue_progress")
            return .failedPermanently
        }

        let resolvedVessel = await resolveVessel(for: payload)

        let replacement: CompleteReplacementPayload
        do {
            replacement = try CatchRecordPayloadMapper.map(payload: payload, vessel: resolvedVessel)
        } catch let mappingError as CatchRecordMappingError {
            try? await draftStore.markSubmissionFailed(localID: localID, permanent: true, errorCode: mappingError.errorCode)
            return .failedPermanently
        } catch {
            try? await draftStore.markSubmissionFailed(localID: localID, permanent: true, errorCode: "mapping_unknown_error")
            return .failedPermanently
        }

        do {
            let (serverID, version) = try await ensureServerRecord(
                localID: localID,
                progress: progress,
                payload: payload,
                replacement: replacement
            )
            return try await sendReplacementAndSubmit(
                localID: localID,
                serverID: serverID,
                version: version,
                replacement: replacement,
                idempotencyKey: progress.idempotencyKey,
                allowConflictRetry: true
            )
        } catch let apiError as APIError {
            // Root-cause fix: a misconfigured/unreachable Catch Recording Service
            // (`APIError.invalidConfiguration` — e.g. `CATCH_RECORD_API_BASE_URL` not yet set for
            // this stage/build, see `CatchRecordServicesFactory`'s `FailingCatchRecordService`
            // fallback) is an environment/deployment problem, never something the user caused or
            // can fix on this screen. `APIError.isRetryable` correctly reports it as `false` for
            // *other* callers (e.g. the reference-data sync status banner, which should surface a
            // real configuration problem rather than retry silently forever) — but for *this*
            // queue it must behave exactly like "genuinely offline": queue it, retry automatically,
            // never show the misleading "check your connection" banner for a backend/config issue
            // that has nothing to do with the device's connectivity (DEFRA offline-first mandate:
            // never lose work, never dead-end the user with an error they cannot act on).
            //
            // `401 Unauthorized` (an expired/not-yet-ready sign-in session) is treated the same
            // way: it is nothing the user can fix from this screen either, and the queue retries
            // automatically once the app's normal silent-session-refresh/re-sign-in flow restores
            // a valid token — never reverted to Draft for an auth problem (ADR-0028 "Auth
            // handling").
            let isRetryableForSubmission = apiError.isRetryable || apiError == .invalidConfiguration || apiError.isUnauthorized
            try? await draftStore.markSubmissionFailed(
                localID: localID,
                permanent: !isRetryableForSubmission,
                errorCode: apiError.errorCode ?? Self.fallbackErrorCode(for: apiError)
            )
            return isRetryableForSubmission ? .queued : .failedPermanently
        } catch {
            try? await draftStore.markSubmissionFailed(localID: localID, permanent: true, errorCode: "submission_unknown_error")
            return .failedPermanently
        }
    }

    /// Resolves the vessel for an already-queued `payload` — the snapshot captured at selection
    /// time (every draft from ADR-0028 onwards), or a name lookup via `vesselProvider` for a draft
    /// persisted before `CatchRecordDraft.vesselSnapshot` existed.
    private func resolveVessel(for payload: CatchRecordDraftPayload) async -> VesselOption? {
        if let snapshot = payload.vesselSnapshot { return snapshot }
        guard let name = payload.vessel else { return nil }
        return await vesselProvider.vessel(named: name)
    }

    /// Replaces the record's content, then submits it — reusing the version `replaceCatchRecord`
    /// itself returns for `submit`'s own `If-Match` (never the stale version `createDraft`/a
    /// previous attempt returned — see ADR-0028 "Version handling": the service bumps the version
    /// on every successful write, so submitting against the pre-replace version would always
    /// conflict).
    private func sendReplacementAndSubmit(
        localID: UUID,
        serverID: String,
        version: Int,
        replacement: CompleteReplacementPayload,
        idempotencyKey: String?,
        allowConflictRetry: Bool
    ) async throws -> CatchRecordSubmissionOutcome {
        let replaced = try await service.replaceCatchRecord(catchRecordId: serverID, expectedVersion: version, payload: replacement)
        try? await draftStore.recordServerProgress(localID: localID, serverID: serverID, version: replaced.version)
        return try await submitWithConflictRetry(
            localID: localID,
            serverID: serverID,
            version: replaced.version,
            idempotencyKey: idempotencyKey,
            allowConflictRetry: allowConflictRetry
        )
    }

    /// Submits the already-replaced record, retrying **once**, against a freshly retrieved
    /// version, if the backend reports a `409` conflict (another session/device moved the
    /// record's version between this attempt's replace and submit) — bounded so a persistent
    /// conflict still resolves definitively rather than looping forever (ADR-0028 "Conflict
    /// handling"). A replace-side conflict is not separately retried here: `replace` already
    /// received the latest version this attempt knew about, so a conflict there reflects a
    /// genuinely concurrent edit and is left to the outer `APIError` handling (queued/failed like
    /// any other `409`).
    private func submitWithConflictRetry(
        localID: UUID,
        serverID: String,
        version: Int,
        idempotencyKey: String?,
        allowConflictRetry: Bool
    ) async throws -> CatchRecordSubmissionOutcome {
        do {
            let submission = try await service.submit(catchRecordId: serverID, expectedVersion: version, idempotencyKey: idempotencyKey)
            try? await draftStore.markSubmissionSucceeded(localID: localID, submittedVersion: submission.standard.version)
            let locator = Self.makeReceiptLocator(
                catchRecordId: serverID,
                artifacts: submission.artifacts,
                numberOfSubmissions: submission.standard.progress.numberOfSubmissions
            )
            return .submitted(locator)
        } catch let apiError as APIError where apiError.isConflict && allowConflictRetry {
            switch try await resolveConflict(localID: localID, serverID: serverID) {
            case .alreadySubmitted(let locator):
                // The backend already shows this record as submitted — a previous attempt's
                // response was lost in transit, not a genuine conflict. Nothing left to send.
                return .submitted(locator)
            case .retry(let resolvedVersion):
                return try await submitWithConflictRetry(
                    localID: localID,
                    serverID: serverID,
                    version: resolvedVersion,
                    idempotencyKey: idempotencyKey,
                    allowConflictRetry: false
                )
            }
        }
    }

    /// The two ways a `409`-triggered re-fetch of the record's current state can resolve (ADR-0028
    /// "Conflict handling", extended by ADR-0029 to also carry the receipt locator through the
    /// already-submitted path).
    private enum ConflictResolution {
        case retry(version: Int)
        case alreadySubmitted(SubmissionReceiptLocator?)
    }

    /// Fetches the record's current state after a `409` conflict. Returns `.retry` with its live
    /// version, or `.alreadySubmitted` (carrying a best-effort receipt locator) when the backend
    /// already shows it as `submitted` — in which case the record is marked submitted locally
    /// (matching the backend) and the caller sends nothing further.
    private func resolveConflict(localID: UUID, serverID: String) async throws -> ConflictResolution {
        let current = try await service.retrieveCatchRecord(catchRecordId: serverID)
        if current.record.status == .submitted {
            try? await draftStore.markSubmissionSucceeded(localID: localID, submittedVersion: current.record.version)
            let locator = Self.makeReceiptLocator(
                catchRecordId: current.record.id,
                artifacts: current.record.artifacts,
                numberOfSubmissions: current.record.numberOfSubmissions
            )
            return .alreadySubmitted(locator)
        }
        try? await draftStore.recordServerProgress(localID: localID, serverID: serverID, version: current.record.version)
        return .retry(version: current.record.version)
    }

    /// Resolves the `SubmissionReceiptLocator` for a just-(re)confirmed submission (ADR-0029):
    /// prefers the submission number the response's own `PDF_RECEIPT` artifact metadata carries,
    /// falling back to `numberOfSubmissions` (the count after this submission, which equals this
    /// submission's own number) when no matching artifact entry is present. `nil` only in the
    /// defensive case where neither source yields a usable (≥1) submission number — the caller then
    /// hides the "Download PDF" button rather than offering a download that cannot succeed.
    private static func makeReceiptLocator(
        catchRecordId: String,
        artifacts: [ArtifactMetadataDTO],
        numberOfSubmissions: Int
    ) -> SubmissionReceiptLocator? {
        let submissionNumber = artifacts.first { $0.type == .pdfReceipt }?.submissionNumber
            ?? (numberOfSubmissions > 0 ? numberOfSubmissions : nil)
        guard let submissionNumber else { return nil }
        return SubmissionReceiptLocator(catchRecordId: catchRecordId, submissionNumber: submissionNumber)
    }

    /// A non-sensitive, machine-readable fallback code for `markSubmissionFailed(errorCode:)` when
    /// the API response carried no decodable error envelope of its own.
    private static func fallbackErrorCode(for apiError: APIError) -> String {
        if apiError == .invalidConfiguration { return "catch_record_service_not_configured" }
        if apiError.isConflict { return "submission_conflict" }
        if apiError.isUnauthorized { return "submission_unauthorized" }
        return "unknown_api_error"
    }

    /// Ensures a server-side record exists for `localID`, creating one (and recording its id/
    /// version) if this is the first attempt for this submission cycle.
    private func ensureServerRecord(
        localID: UUID,
        progress: CatchRecordSubmissionProgress,
        payload: CatchRecordDraftPayload,
        replacement: CompleteReplacementPayload
    ) async throws -> (serverID: String, version: Int) {
        if let serverID = progress.serverID, let version = progress.serverVersion {
            return (serverID, version)
        }
        let created = try await service.createDraft(
            vesselId: replacement.vessel.id,
            catchRecordReference: payload.catchRecordReference,
            idempotencyKey: progress.idempotencyKey
        )
        try? await draftStore.recordServerProgress(localID: localID, serverID: created.id, version: created.version)
        return (created.id, created.version)
    }
}

private struct CatchRecordSubmissionQueueKey: EnvironmentKey {
    /// `nil` by default, mirroring `ConnectivityMonitorKey` — `CheckYourAnswersView` falls back to
    /// a safe `StubCatchRecordSubmissionQueue` when no real coordinator has been injected (e.g. an
    /// unconfigured preview), rather than requiring every call site to supply one.
    static let defaultValue: (any CatchRecordSubmissionQueuing)? = nil
}

extension EnvironmentValues {
    /// The app-wide catch-record submission queue, seeded from `CatchRecordSubmissionCoordinator`
    /// in `RecordCatchApp` (see ADR-0028).
    var catchRecordSubmissionQueue: (any CatchRecordSubmissionQueuing)? {
        get { self[CatchRecordSubmissionQueueKey.self] }
        set { self[CatchRecordSubmissionQueueKey.self] = newValue }
    }
}
