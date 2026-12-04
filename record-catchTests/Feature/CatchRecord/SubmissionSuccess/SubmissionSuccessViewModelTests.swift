import XCTest
@testable import record_catch

@MainActor
final class SubmissionSuccessViewModelTests: XCTestCase {

    private let referenceNumber = "A1234520260727150815"
    private let locator = SubmissionReceiptLocator(catchRecordId: "cr-1", submissionNumber: 1)

    func test_referenceNumber_isExposedUnchanged() {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, router: CatchRecordRouter())

        XCTAssertEqual(sut.referenceNumber, referenceNumber)
    }

    func test_viewCatchRecords_popsToRoot() {
        let router = CatchRecordRouter()
        router.startNew()
        router.push(.submissionSuccess(referenceNumber: referenceNumber, receipt: nil))
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, router: router)

        sut.viewCatchRecords()

        XCTAssertTrue(router.path.isEmpty)
    }

    // MARK: - canDownloadReceipt

    func test_canDownloadReceipt_isFalse_whenNoReceiptLocatorIsAvailable() {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: nil, router: CatchRecordRouter())

        XCTAssertFalse(sut.canDownloadReceipt)
    }

    func test_canDownloadReceipt_isTrue_whenAReceiptLocatorIsAvailable() {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())

        XCTAssertTrue(sut.canDownloadReceipt)
    }

    // MARK: - downloadReceipt(using:isOnline:)

    func test_downloadReceipt_whenNoReceiptLocatorIsAvailable_doesNothing() async {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: nil, router: CatchRecordRouter())

        await sut.downloadReceipt(using: StubSubmissionReceiptDownloading())

        XCTAssertEqual(sut.downloadState, .idle)
    }

    func test_downloadReceipt_whenOffline_failsWithoutCallingTheDownloader() async {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())
        let spy = SpyReceiptDownloader()

        await sut.downloadReceipt(using: spy, isOnline: false)

        XCTAssertEqual(sut.downloadState, .failed(.offline))
        XCTAssertEqual(spy.callCount, 0, "must never attempt a network call while offline")
    }

    func test_downloadReceipt_whenOnlineAndSucceeds_endsReady() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())

        await sut.downloadReceipt(using: StubSubmissionReceiptDownloading(fileStore: ReceiptFileStore(rootDirectory: root)))

        guard case .ready(let url) = sut.downloadState else {
            return XCTFail("expected .ready, got \(sut.downloadState)")
        }
        XCTAssertEqual(try Data(contentsOf: url), SubmissionArtifactDownload.samplePDF.data)
    }

    func test_downloadReceipt_whenUnauthorized_failsWithSessionReason() async {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())

        await sut.downloadReceipt(using: FailingSubmissionReceiptDownloading(error: .response(status: 401, details: nil)))

        XCTAssertEqual(sut.downloadState, .failed(.session))
    }

    func test_downloadReceipt_whenForbidden_failsWithSessionReason() async {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())

        await sut.downloadReceipt(using: FailingSubmissionReceiptDownloading(error: .response(status: 403, details: nil)))

        XCTAssertEqual(sut.downloadState, .failed(.session))
    }

    func test_downloadReceipt_whenServerError_failsWithGenericReason() async {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())

        await sut.downloadReceipt(using: FailingSubmissionReceiptDownloading(error: .response(status: 500, details: nil)))

        XCTAssertEqual(sut.downloadState, .failed(.generic))
    }

    func test_downloadReceipt_whenANonAPIErrorIsThrown_failsWithGenericReason() async {
        struct FileWriteFailure: Error {}
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())

        await sut.downloadReceipt(using: ThrowingReceiptDownloader(error: FileWriteFailure()))

        XCTAssertEqual(sut.downloadState, .failed(.generic))
    }

    func test_downloadReceipt_whileAlreadyDownloading_isIgnored() async {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())
        let gate = DownloadGate()
        let slow = SlowReceiptDownloader(gate: gate)

        let firstTask = Task { await sut.downloadReceipt(using: slow) }
        await gate.waitUntilEntered()
        await sut.downloadReceipt(using: SpyReceiptDownloader()) // ignored: a download is already in flight

        await gate.release()
        await firstTask.value

        XCTAssertEqual(slow.callCount, 1)
    }

    // MARK: - receiptShareSheetDismissed(fileStore:)

    func test_receiptShareSheetDismissed_whenStateWasReady_removesTheFileAndResetsToIdle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileStore = ReceiptFileStore(rootDirectory: root)
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())
        await sut.downloadReceipt(using: StubSubmissionReceiptDownloading(fileStore: fileStore))
        guard case .ready(let url) = sut.downloadState else {
            return XCTFail("expected .ready")
        }

        sut.receiptShareSheetDismissed(fileStore: fileStore)

        XCTAssertEqual(sut.downloadState, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func test_receiptShareSheetDismissed_whenStateWasFailed_justResetsToIdle() {
        let sut = SubmissionSuccessViewModel(referenceNumber: referenceNumber, receipt: locator, router: CatchRecordRouter())
        let fileStore = ReceiptFileStore(rootDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))

        sut.receiptShareSheetDismissed(fileStore: fileStore)

        XCTAssertEqual(sut.downloadState, .idle)
    }
}

// MARK: - Test doubles

private final class SpyReceiptDownloader: SubmissionReceiptDownloading, @unchecked Sendable {
    private(set) var callCount = 0

    func downloadReceipt(locator: SubmissionReceiptLocator, referenceNumber: String) async throws -> URL {
        callCount += 1
        return FileManager.default.temporaryDirectory
    }
}

private struct ThrowingReceiptDownloader: SubmissionReceiptDownloading {
    let error: Error

    func downloadReceipt(locator: SubmissionReceiptLocator, referenceNumber: String) async throws -> URL {
        throw error
    }
}

/// Lets a test deterministically observe "a download is in flight" without a real race/sleep —
/// `downloadReceipt` suspends on `enter()` until the test explicitly `release()`s it.
private actor DownloadGate {
    private var entered = false
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var enteredContinuation: CheckedContinuation<Void, Never>?

    func enter() async {
        entered = true
        enteredContinuation?.resume()
        enteredContinuation = nil
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredContinuation = $0 }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private final class SlowReceiptDownloader: SubmissionReceiptDownloading, @unchecked Sendable {
    private let gate: DownloadGate
    private(set) var callCount = 0

    init(gate: DownloadGate) {
        self.gate = gate
    }

    func downloadReceipt(locator: SubmissionReceiptLocator, referenceNumber: String) async throws -> URL {
        callCount += 1
        await gate.enter()
        return FileManager.default.temporaryDirectory
    }
}
