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
    private let statisticalAreaResolver: StatisticalAreaReferenceResolving
    private let gearReferenceResolver: GearReferenceResolving
    private let speciesReferenceResolver: SpeciesReferenceResolving
    private let isOnline: () -> Bool
    private let logSink: NetworkLogSink
    private var isFlushing = false
    private var flushAgainRequested = false
    /// Every submission attempt currently running, keyed by `localID` — so a reconnect-triggered
    /// `flushPending()` and a user-triggered `submitNow(localID:timeout:)` for the *same* record
    /// never start two independent attempts at once (ADR-0028 addendum "Safe retries"): a second
    /// caller simply joins the one already in flight. Each task is deliberately **not** a
    /// structured child of `submitNow`'s own task tree — see `raceAgainstTimeout(sendTask:timeout:)`
    /// for why that distinction is what makes the timeout race actually work.
    private var inFlightSubmissions: [UUID: Task<CatchRecordSubmissionOutcome, Never>] = [:]

    init(
        service: CatchRecordServicing,
        draftStore: CatchRecordDraftStoring,
        vesselProvider: VesselProviding = SyncedVesselSearchProvider(),
        statisticalAreaResolver: StatisticalAreaReferenceResolving = CachedStatisticalAreaReferenceResolver(),
        gearReferenceResolver: GearReferenceResolving = CachedGearReferenceResolver(),
        speciesReferenceResolver: SpeciesReferenceResolving = CachedSpeciesReferenceResolver(),
        isOnline: @escaping () -> Bool,
        logSink: NetworkLogSink = OSLogNetworkLogSink()
    ) {
        self.service = service
        self.draftStore = draftStore
        self.vesselProvider = vesselProvider
        self.statisticalAreaResolver = statisticalAreaResolver
        self.gearReferenceResolver = gearReferenceResolver
        self.speciesReferenceResolver = speciesReferenceResolver
        self.isOnline = isOnline
        self.logSink = logSink
    }

    func enqueue(_ draft: CatchRecordDraft) async {
        try? await draftStore.enqueueForSubmission(draft)
    }

    /// Attempts to send the already-queued record for `localID` right now, waiting up to
    /// `timeout` seconds for a definite result before falling back to `.queued`. The underlying
    /// attempt (tracked in `inFlightSubmissions`) is never cancelled when the timeout wins — it
    /// keeps running in the background and resolves the queue normally once it finishes, exactly as
    /// if a later `flushPending()` trigger had started it (see the addendum in ADR-0028 for why the
    /// original `withTaskGroup`-based race could not actually honour this).
    func submitNow(localID: UUID, timeout: TimeInterval = 20) async -> CatchRecordSubmissionOutcome {
        guard isOnline() else { return .queued }
        let sendTask = inFlightTask(for: localID)
        return await Self.raceAgainstTimeout(sendTask: sendTask, timeout: timeout)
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
            // Joins an already in-flight attempt for this record (e.g. one started by
            // `submitNow(localID:timeout:)` just before connectivity was restored) rather than
            // starting a second, duplicate one.
            _ = await inFlightTask(for: localID).value
        }
        isFlushing = false
        lastFlushCompletedAt = Date()
        if flushAgainRequested {
            flushAgainRequested = false
            await flushPending()
        }
    }

    /// Returns the already-running attempt for `localID`, or starts a new one — the single choke
    /// point that makes every caller (`submitNow`/`flushPending`) share one attempt per record at a
    /// time. The returned `Task` is intentionally **unstructured** (a plain `Task { }`, never a
    /// child of a task group or `async let`): callers that stop waiting on it early (the timeout
    /// branch of `raceAgainstTimeout`) must never block on, or force cancellation of, its remaining
    /// work.
    private func inFlightTask(for localID: UUID) -> Task<CatchRecordSubmissionOutcome, Never> {
        if let existing = inFlightSubmissions[localID] {
            return existing
        }
        let task = Task { [weak self] () -> CatchRecordSubmissionOutcome in
            guard let self else { return .queued }
            let outcome = await self.attemptSubmission(localID: localID)
            await self.clearInFlightTask(for: localID)
            return outcome
        }
        inFlightSubmissions[localID] = task
        return task
    }

    private func clearInFlightTask(for localID: UUID) {
        inFlightSubmissions[localID] = nil
    }

    /// Races an already-started, unstructured `sendTask` against a `timeout`-second sleep, without
    /// ever forcing `submitNow` to wait for `sendTask` once the timeout has won.
    ///
    /// Deliberately **not** implemented with `withTaskGroup`: a task group's scope cannot exit until
    /// every child task it spawned has completed, so wrapping `await sendTask.value` in a group
    /// child task would still block this function until the send itself finished — exactly the bug
    /// this replaces (see ADR-0028 addendum). A `CheckedContinuation` resumed at most once by
    /// whichever of two independent, unstructured `Task`s finishes first has no such requirement:
    /// the loser keeps running to completion on its own, entirely decoupled from this function
    /// having already returned.
    private static func raceAgainstTimeout(
        sendTask: Task<CatchRecordSubmissionOutcome, Never>,
        timeout: TimeInterval
    ) async -> CatchRecordSubmissionOutcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<CatchRecordSubmissionOutcome, Never>) in
            let box = SingleResumeBox(continuation)

            Task {
                let outcome = await sendTask.value
                box.resume(with: outcome)
            }

            Task {
                let timeoutNanoseconds = UInt64(max(timeout, 0) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                box.resume(with: .queued)
            }
        }
    }

    /// Runs one full create → replace → submit attempt for an already-queued record. Always
    /// resolves the queue to a definite end state (success, retryable failure left pending —
    /// including a not-yet-configured/unreachable backend, see the `.invalidConfiguration` handling
    /// below — or permanent failure reverted to Draft) — never leaves a record silently stuck.
    private func attemptSubmission(localID: UUID) async -> CatchRecordSubmissionOutcome {
        try? await draftStore.markSending(localID: localID)

        guard let payload = try? await draftStore.loadDraft(localID: localID) else {
            await revertToDraftAfterPermanentFailure(localID: localID, errorCode: "missing_local_draft")
            logSubmissionFailure(errorCode: "missing_local_draft", retry: false)
            return .failedPermanently
        }
        guard let progress = try? await draftStore.submissionProgress(localID: localID) else {
            await revertToDraftAfterPermanentFailure(localID: localID, errorCode: "missing_queue_progress")
            logSubmissionFailure(errorCode: "missing_queue_progress", retry: false)
            return .failedPermanently
        }

        let resolvedVessel = await resolveVessel(for: payload)
        let statisticalAreaCodes = Set(payload.gearCatches.compactMap(\.statisticalArea))
        let resolvedStatisticalAreas = await statisticalAreaResolver.resolve(codes: statisticalAreaCodes)
        let gearCodes = Set(payload.gearCatches.map(\.gear.id))
        let resolvedGearReferences = await gearReferenceResolver.resolve(codes: gearCodes)
        // Every species name across both landed-per-gear and not-landed catches — resolved fresh
        // from the currently-synced `species` dataset, never trusted from whatever `id` a
        // persisted `SpeciesOption` already carries (see `SpeciesReferenceResolver`'s doc comment;
        // ADR-0028 addendum "Species reference id fix").
        let speciesNames = Set(
            payload.gearCatches.flatMap { $0.speciesCaught.map(\.name) }
                + payload.speciesNotLanded.map(\.name)
        )
        let resolvedSpeciesReferences = await speciesReferenceResolver.resolve(names: speciesNames)

        let replacement: CompleteReplacementPayload
        do {
            replacement = try CatchRecordPayloadMapper.map(
                payload: payload,
                vessel: resolvedVessel,
                statisticalAreas: resolvedStatisticalAreas,
                gearReferences: resolvedGearReferences,
                speciesReferences: resolvedSpeciesReferences
            )
        } catch let mappingError as CatchRecordMappingError {
            await revertToDraftAfterPermanentFailure(localID: localID, errorCode: mappingError.errorCode)
            logSubmissionFailure(errorCode: mappingError.errorCode, retry: false)
            return .failedPermanently
        } catch {
            await revertToDraftAfterPermanentFailure(localID: localID, errorCode: "mapping_unknown_error")
            logSubmissionFailure(errorCode: "mapping_unknown_error", retry: false)
            return .failedPermanently
        }

        do {
            return try await submitAgainstServerRecord(localID: localID, progress: progress, payload: payload, replacement: replacement)
        } catch let apiError as APIError {
            // Root-cause fix: a misconfigured/unreachable Catch Recording Service
            // (`APIError.invalidConfiguration` — e.g. `BACKEND_BASE_URL` not yet set for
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
            //
            // A `409` carrying `IDEMPOTENCY_REQUEST_IN_PROGRESS` means the backend is still
            // processing an identical, already-in-flight request from a previous attempt of this
            // same cycle (e.g. a response that hasn't come back yet before this device gave up and
            // retried) — also nothing the user caused, so it is retried like any other transient
            // failure rather than treated as a genuine version conflict or a permanent failure
            // (ADR-0028 addendum "Safe retries against a real backend").
            let isRetryableForSubmission = apiError.isRetryable
                || apiError == .invalidConfiguration
                || apiError.isUnauthorized
                || Self.isIdempotencyRequestInProgress(apiError)
            let errorCode = apiError.errorCode ?? Self.fallbackErrorCode(for: apiError)
            if isRetryableForSubmission {
                try? await draftStore.markSubmissionFailed(localID: localID, permanent: false, errorCode: errorCode)
                // Always logged — this is the only visible signal that distinguishes "genuinely
                // offline" from a misconfigured/unreachable backend or an auth problem, both of
                // which also resolve to `.queued` here (see the comment above). Never includes the
                // draft's own content — only the machine-readable error code, the non-sensitive
                // `diagnosticDetail` (see `APIError`) and whether it will be retried.
                logSubmissionFailure(errorCode: errorCode, retry: true, traceId: apiError.traceId, detail: apiError.diagnosticDetail)
                return .queued
            }
            await revertToDraftAfterPermanentFailure(localID: localID, errorCode: errorCode)
            logSubmissionFailure(errorCode: errorCode, retry: false, traceId: apiError.traceId, detail: apiError.diagnosticDetail)
            return .failedPermanently
        } catch {
            await revertToDraftAfterPermanentFailure(localID: localID, errorCode: "submission_unknown_error")
            logSubmissionFailure(errorCode: "submission_unknown_error", retry: false)
            return .failedPermanently
        }
    }

    /// Logs one submission attempt's failure outcome via `logSink` (DEFRA mobile "must log
    /// errors" requirement — security.instructions.md). Deliberately carries only the
    /// already-non-sensitive, machine-readable `errorCode` (see `markSubmissionFailed`), an
    /// optional non-sensitive `detail` (`APIError.diagnosticDetail` — the client-side precondition
    /// reason, decode-failure description, or bare HTTP status behind a generic `errorCode` like
    /// `"unknown_api_error"`, so a genuinely unhelpful fallback code is still diagnosable from the
    /// log alone), the server's own correlation id (`traceId`, when the response carried one — e.g.
    /// a gateway-level `403` rejection with no decodable envelope still has a trace header to quote
    /// to the backend team) and whether the queue will retry — never the draft's own content, never
    /// the local record id (a device-local identifier with no diagnostic value on its own), so there
    /// is nothing here that could leak personal data into device logs.
    private func logSubmissionFailure(errorCode: String, retry: Bool, traceId: String? = nil, detail: String? = nil) {
        var message = "Catch record submission failed: errorCode=\(errorCode) retry=\(retry)"
        if let traceId {
            message += " traceId=\(traceId)"
        }
        if let detail {
            message += " detail=\(detail)"
        }
        logSink.log(message)
    }

    /// Resolves the vessel for an already-queued `payload` — the snapshot captured at selection
    /// time (every draft from ADR-0028 onwards), or a name lookup via `vesselProvider` for a draft
    /// persisted before `CatchRecordDraft.vesselSnapshot` existed.
    private func resolveVessel(for payload: CatchRecordDraftPayload) async -> VesselOption? {
        if let snapshot = payload.vesselSnapshot { return snapshot }
        guard let name = payload.vessel else { return nil }
        return await vesselProvider.vessel(named: name)
    }

    /// Ensures a server-side record exists for `localID` (creating one if this is the first attempt
    /// of this submission cycle), then replaces and submits it — reconciling against the backend's
    /// **live** state first whenever a server record from an earlier attempt already exists (ADR-0028
    /// addendum "Safe retries"), so a retry never trusts a cached version that may have moved, or
    /// wrongly re-submits a record the backend already accepted.
    private func submitAgainstServerRecord(
        localID: UUID,
        progress: CatchRecordSubmissionProgress,
        payload: CatchRecordDraftPayload,
        replacement: CompleteReplacementPayload
    ) async throws -> CatchRecordSubmissionOutcome {
        if let serverID = progress.serverID, let version = progress.serverVersion {
            switch try await resolveConflict(localID: localID, serverID: serverID) {
            case .alreadySubmitted(let locator):
                // The backend already shows this record as submitted — a previous attempt's
                // response was lost in transit, not a genuine retry target. Nothing left to send,
                // and nothing left on the server to abandon.
                return .submitted(locator)
            case .retry(let liveVersion):
                return try await sendReplacementAndSubmit(
                    localID: localID,
                    serverID: serverID,
                    version: liveVersion,
                    replacement: replacement,
                    idempotencyKey: progress.idempotencyKey,
                    allowConflictRetry: true
                )
            }
        }

        let created = try await service.createDraft(
            vesselId: replacement.vessel.id,
            catchRecordReference: Self.servicePatternCompatibleReference(payload.catchRecordReference),
            idempotencyKey: progress.idempotencyKey
        )
        try? await draftStore.recordServerProgress(localID: localID, serverID: created.id, version: created.version)
        return try await sendReplacementAndSubmit(
            localID: localID,
            serverID: created.id,
            version: created.version,
            replacement: replacement,
            idempotencyKey: progress.idempotencyKey,
            allowConflictRetry: true
        )
    }

    /// Only forwards `reference` to `service.createDraft` when it matches the Catch Recording
    /// Service's required `catchRecordReference` pattern (see
    /// `CatchRecordReferenceGenerator.matchesServicePattern(_:)`'s doc comment and ADR-0026,
    /// amended 2026-12). `CatchRecordReferenceGenerator.generate(rssNumber:)` always produces a
    /// matching reference since that amendment, so this is a defensive backward-compatibility
    /// guard for a draft whose `catchRecordReference` was generated and persisted **before** the
    /// amendment (the old `{RSS}-{DDMMYYYY}-{HHMMSS}` shape) — never sending that known-invalid
    /// value to the service, which would otherwise fail outright with `400 INVALID_REQUEST`. The
    /// service auto-generates its own canonical reference instead for that one case (documented as
    /// optional, "auto-generated when omitted", in the service's OpenAPI spec).
    private static func servicePatternCompatibleReference(_ reference: String?) -> String? {
        guard let reference, CatchRecordReferenceGenerator.matchesServicePattern(reference) else { return nil }
        return reference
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
        idempotencyKey: String,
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
    /// version, if the backend reports a genuine `409` conflict (another session/device moved the
    /// record's version between this attempt's replace and submit) — bounded so a persistent
    /// conflict still resolves definitively rather than looping forever (ADR-0028 "Conflict
    /// handling"). A replace-side conflict is not separately retried here: `replace` already
    /// received the latest version this attempt knew about, so a conflict there reflects a
    /// genuinely concurrent edit and is left to the outer `APIError` handling (queued/failed like
    /// any other error).
    ///
    /// `submit`'s own `Idempotency-Key` is **version-suffixed** (`<storedKey>:v<version>`), never
    /// the bare stored key: the backend scopes an idempotency key's request fingerprint to include
    /// `expectedVersion` and rejects a key reused with a different one (`IDEMPOTENCY_CONFLICT`), so
    /// a legitimate retry against a newly-resolved version needs its own key (ADR-0028 addendum).
    private func submitWithConflictRetry(
        localID: UUID,
        serverID: String,
        version: Int,
        idempotencyKey: String,
        allowConflictRetry: Bool
    ) async throws -> CatchRecordSubmissionOutcome {
        let submitKey = Self.submitIdempotencyKey(storedKey: idempotencyKey, version: version)
        do {
            let submission = try await service.submit(catchRecordId: serverID, expectedVersion: version, idempotencyKey: submitKey)
            try? await draftStore.markSubmissionSucceeded(localID: localID, submittedVersion: submission.standard.version)
            let locator = Self.makeReceiptLocator(
                catchRecordId: serverID,
                artifacts: submission.artifacts,
                numberOfSubmissions: submission.standard.progress.numberOfSubmissions
            )
            return .submitted(locator)
        } catch let apiError as APIError where apiError.isConflict && allowConflictRetry && !Self.isIdempotencyRequestInProgress(apiError) {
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
    /// already-submitted path). Used both pre-emptively, before replacing an already-known server
    /// record on a retry of an earlier attempt cycle, and reactively, after a `409` conflict on
    /// submit (ADR-0028 addendum "Safe retries against a real backend").
    private enum ConflictResolution {
        case retry(version: Int)
        case alreadySubmitted(SubmissionReceiptLocator?)
    }

    /// Fetches the record's current state from the backend — used both pre-emptively and
    /// reactively (see `ConflictResolution`'s doc comment). Returns `.retry` with its live version,
    /// or `.alreadySubmitted` (carrying a best-effort receipt locator) when the backend already
    /// shows it as `submitted` — in which case the record is marked submitted locally (matching the
    /// backend) and the caller sends nothing further (and, for the pre-emptive case, there is
    /// nothing left on the server to reconcile).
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

    /// Reverts a submission attempt to **Draft** after a permanent failure (ADR-0028 "Error
    /// handling"), and — since drafts are local-only by design — best-effort abandons any
    /// server-side DRAFT this attempt cycle created, so a drafts-are-local-only record never keeps
    /// pointing at a server record that should no longer exist (ADR-0028 addendum "Safe retries").
    /// The abandon call is genuinely best-effort: its own failure (e.g. the record was already
    /// abandoned, or the version has since moved) is ignored here — it never changes the outcome
    /// the user sees, and the attempt is already logged by `CatchRecordTransport`'s own request
    /// logging.
    private func revertToDraftAfterPermanentFailure(localID: UUID, errorCode: String) async {
        if let progress = try? await draftStore.submissionProgress(localID: localID),
           let serverID = progress.serverID, let version = progress.serverVersion {
            try? await service.abandonDraft(catchRecordId: serverID, expectedVersion: version)
            try? await draftStore.clearServerProgress(localID: localID)
        }
        try? await draftStore.markSubmissionFailed(localID: localID, permanent: true, errorCode: errorCode)
    }

    /// Whether `apiError` is the backend's "an identical request is already being processed"
    /// response (`409` + `IDEMPOTENCY_REQUEST_IN_PROGRESS`) — retryable, never a genuine conflict or
    /// a permanent failure (ADR-0028 addendum "Safe retries").
    private static func isIdempotencyRequestInProgress(_ apiError: APIError) -> Bool {
        apiError.isConflict && apiError.errorCode == "IDEMPOTENCY_REQUEST_IN_PROGRESS"
    }

    /// Derives `submit`'s own `Idempotency-Key` from the stored per-cycle key — see
    /// `submitWithConflictRetry`'s doc comment for why this must differ from `createDraft`'s key
    /// whenever the version being submitted against changes.
    private static func submitIdempotencyKey(storedKey: String, version: Int) -> String {
        "\(storedKey):v\(version)"
    }

    /// A non-sensitive, machine-readable fallback code for `markSubmissionFailed(errorCode:)` when
    /// the API response carried no decodable error envelope of its own.
    private static func fallbackErrorCode(for apiError: APIError) -> String {
        if apiError == .invalidConfiguration { return "catch_record_service_not_configured" }
        if apiError.isConflict { return "submission_conflict" }
        if apiError.isUnauthorized { return "submission_unauthorized" }
        if apiError.isForbidden { return "submission_forbidden" }
        return "unknown_api_error"
    }
}

/// Resumes a `CheckedContinuation` at most once — guards `raceAgainstTimeout(sendTask:timeout:)`
/// against both racing `Task`s (the send finishing, and the timeout firing) trying to resume it.
/// `@unchecked Sendable`, backed by a plain lock rather than actor isolation, so it can be safely
/// shared between two independent, unstructured `Task`s without needing either of them to hop onto
/// `CatchRecordSubmissionCoordinator`'s own `@MainActor` isolation just to settle the race.
/// Deliberately non-generic: Swift 6.3.3 (Xcode 26.6) crashes in the optimiser's `EarlyPerfInliner`
/// on the generic version's `deinit`, breaking every Release (`-O`) build.
private final class SingleResumeBox: @unchecked Sendable {
    private let continuation: CheckedContinuation<CatchRecordSubmissionOutcome, Never>
    private let lock = NSLock()
    private var hasResumed = false

    init(_ continuation: CheckedContinuation<CatchRecordSubmissionOutcome, Never>) {
        self.continuation = continuation
    }

    func resume(with outcome: CatchRecordSubmissionOutcome) {
        lock.lock()
        defer { lock.unlock() }
        guard !hasResumed else { return }
        hasResumed = true
        continuation.resume(returning: outcome)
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

private struct CatchRecordListingServiceKey: EnvironmentKey {
    /// `nil` by default, mirroring `CatchRecordSubmissionQueueKey` above — `CatchRecordHostView`
    /// falls back to `StubServerRecordsProvider` (no real backend call) when no real connector has
    /// been injected (e.g. an unconfigured preview), rather than requiring every call site to
    /// supply one.
    static let defaultValue: (any CatchRecordServicing)? = nil
}

extension EnvironmentValues {
    /// The app-wide Catch Recording Service connector (ADR-0025), seeded from
    /// `CatchRecordServicesFactory.make` in `RecordCatchApp` — shared with
    /// `CatchRecordSubmissionCoordinator` so Home's `RemoteServerRecordsProvider` (ADR-0015 "real
    /// server records" amendment) reads from the exact same signed-in session/configuration every
    /// other authenticated Catch Recording Service call in the app uses, never a second,
    /// independently-configured connector.
    var catchRecordListingService: (any CatchRecordServicing)? {
        get { self[CatchRecordListingServiceKey.self] }
        set { self[CatchRecordListingServiceKey.self] = newValue }
    }
}
