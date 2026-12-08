import XCTest
@testable import record_catch

final class ReceiptFileStoreTests: XCTestCase {

    /// A fresh, uniquely-named temp root per test — never the real `FileManager.default
    /// .temporaryDirectory` — so parallel test runs and `removeAllReceipts()` never collide with
    /// any other test's files.
    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ReceiptFileStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        super.tearDown()
    }

    func test_save_writesDataToAFileNamedFromTheReferenceNumber() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sut = ReceiptFileStore(rootDirectory: root)

        let url = try sut.save(.samplePDF, suggestedFileName: ReceiptFileStore.fileName(forReferenceNumber: "A123"))

        XCTAssertEqual(url.lastPathComponent, "catch-record-A123.pdf")
        XCTAssertEqual(try Data(contentsOf: url), SubmissionArtifactDownload.samplePDF.data)
    }

    func test_save_eachCall_writesToADistinctFolder() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sut = ReceiptFileStore(rootDirectory: root)
        let fileName = ReceiptFileStore.fileName(forReferenceNumber: "A123")

        let first = try sut.save(.samplePDF, suggestedFileName: fileName)
        let second = try sut.save(.samplePDF, suggestedFileName: fileName)

        XCTAssertNotEqual(first.deletingLastPathComponent(), second.deletingLastPathComponent())
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func test_removeDownloadFolder_removesOnlyThatDownloadsFolder() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sut = ReceiptFileStore(rootDirectory: root)
        let fileName = ReceiptFileStore.fileName(forReferenceNumber: "A123")
        let first = try sut.save(.samplePDF, suggestedFileName: fileName)
        let second = try sut.save(.samplePDF, suggestedFileName: fileName)

        sut.removeDownloadFolder(for: first)

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path), "must not remove an unrelated download's folder")
    }

    func test_removeDownloadFolder_whenFolderAlreadyGone_doesNotThrowOrCrash() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sut = ReceiptFileStore(rootDirectory: root)
        let fileName = ReceiptFileStore.fileName(forReferenceNumber: "A123")
        let url = try sut.save(.samplePDF, suggestedFileName: fileName)
        sut.removeDownloadFolder(for: url)

        sut.removeDownloadFolder(for: url) // second call: folder is already gone

        // No assertion needed beyond "did not throw" — `removeDownloadFolder` is `try?`-based.
    }

    func test_removeAllReceipts_removesEveryPreviouslySavedReceipt() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sut = ReceiptFileStore(rootDirectory: root)
        let fileName = ReceiptFileStore.fileName(forReferenceNumber: "A123")
        let first = try sut.save(.samplePDF, suggestedFileName: fileName)
        let second = try sut.save(.samplePDF, suggestedFileName: fileName)

        sut.removeAllReceipts()

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }

    func test_removeAllReceipts_whenNothingEverSaved_doesNotThrowOrCrash() {
        let sut = ReceiptFileStore(rootDirectory: makeRoot())

        sut.removeAllReceipts()

        // No assertion needed beyond "did not throw" — `removeAllReceipts` is `try?`-based.
    }

    func test_fileName_stripsCharactersOtherThanLettersDigitsAndHyphens() {
        XCTAssertEqual(ReceiptFileStore.fileName(forReferenceNumber: "A123/45 20260727"), "catch-record-A1234520260727.pdf")
    }

    func test_fileName_whenReferenceNumberSanitisesToEmpty_fallsBackToAFixedName() {
        XCTAssertEqual(ReceiptFileStore.fileName(forReferenceNumber: "/// "), "catch-record-receipt.pdf")
    }
}
