import SwiftUI
import XCTest
@testable import record_catch

final class SubmissionReceiptDownloadingTests: XCTestCase {

    private let locator = SubmissionReceiptLocator(catchRecordId: "cr-1", submissionNumber: 2)
    private let referenceNumber = "A1234520260727150815"

    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SubmissionReceiptDownloadingTests-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - CatchRecordReceiptDownloader (real)

    func test_realDownloader_downloadsViaTheInjectedService_andWritesToTheFileStore() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = StubCatchRecordService(artifactDownload: .samplePDF)
        let sut = CatchRecordReceiptDownloader(service: service, fileStore: ReceiptFileStore(rootDirectory: root))

        let url = try await sut.downloadReceipt(locator: locator, referenceNumber: referenceNumber)

        XCTAssertEqual(try Data(contentsOf: url), SubmissionArtifactDownload.samplePDF.data)
        XCTAssertEqual(url.lastPathComponent, ReceiptFileStore.fileName(forReferenceNumber: referenceNumber))
    }

    func test_realDownloader_propagatesTheServicesError() async {
        let service = StubCatchRecordService(error: .response(status: 404, details: nil))
        let sut = CatchRecordReceiptDownloader(service: service, fileStore: ReceiptFileStore(rootDirectory: makeRoot()))

        await XCTAssertThrowsErrorAsync(try await sut.downloadReceipt(locator: locator, referenceNumber: referenceNumber)) {
            XCTAssertEqual($0 as? APIError, .response(status: 404, details: nil))
        }
    }

    // MARK: - StubSubmissionReceiptDownloading

    func test_stub_succeedsWithTheConfiguredDownload_writtenToTheFileStore() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sut = StubSubmissionReceiptDownloading(fileStore: ReceiptFileStore(rootDirectory: root))

        let url = try await sut.downloadReceipt(locator: locator, referenceNumber: referenceNumber)

        XCTAssertEqual(try Data(contentsOf: url), SubmissionArtifactDownload.samplePDF.data)
    }

    // MARK: - FailingSubmissionReceiptDownloading

    func test_failing_alwaysThrowsTheConfiguredError() async {
        let sut = FailingSubmissionReceiptDownloading(error: .invalidConfiguration)

        await XCTAssertThrowsErrorAsync(try await sut.downloadReceipt(locator: locator, referenceNumber: referenceNumber)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    func test_failing_defaultsToInvalidConfiguration() async {
        let sut = FailingSubmissionReceiptDownloading()

        await XCTAssertThrowsErrorAsync(try await sut.downloadReceipt(locator: locator, referenceNumber: referenceNumber)) {
            XCTAssertEqual($0 as? APIError, .invalidConfiguration)
        }
    }

    // MARK: - Environment default

    @MainActor
    func test_environmentDefault_isTheSafeStub_andNeverCallsANetwork() async throws {
        var environment = EnvironmentValues()
        let downloader = environment.submissionReceiptDownloader

        XCTAssertTrue(downloader is StubSubmissionReceiptDownloading)
    }
}
