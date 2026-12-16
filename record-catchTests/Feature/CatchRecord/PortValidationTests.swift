import XCTest
@testable import record_catch

final class AddPortValidationTests: XCTestCase {

    func test_message_whenQueryBlank_asksUserToEnter() {
        XCTAssertEqual(
            AddPortValidation.message(query: "", selectedPort: nil),
            ValidationMessage("catchRecord.addPort.validation.enter")
        )
    }

    func test_message_whenWhitespaceOnly_treatedAsBlank() {
        XCTAssertEqual(
            AddPortValidation.message(query: "   ", selectedPort: nil),
            ValidationMessage("catchRecord.addPort.validation.enter")
        )
    }

    func test_message_whenTypedButNothingSelected_asksUserToSelectFromList() {
        XCTAssertEqual(
            AddPortValidation.message(query: "Hast", selectedPort: nil),
            ValidationMessage("catchRecord.addPort.validation.none")
        )
    }

    func test_message_withValidSelection_isNil() {
        XCTAssertNil(
            AddPortValidation.message(query: "Hastings", selectedPort: PortOption(name: "Hastings"))
        )
    }

    // MARK: - Phase-aware blank-field copy (departure vs return)

    func test_message_whenQueryBlank_defaultsToDepartureKey() {
        XCTAssertEqual(
            AddPortValidation.message(query: "", selectedPort: nil, returnPhase: nil),
            ValidationMessage("catchRecord.addPort.validation.enter")
        )
    }

    func test_message_whenQueryBlank_departurePhase_usesDepartureKey() {
        XCTAssertEqual(
            AddPortValidation.message(query: "", selectedPort: nil, returnPhase: .departure),
            ValidationMessage("catchRecord.addPort.validation.enter")
        )
    }

    func test_message_whenQueryBlank_returnPhase_usesReturnKey() {
        XCTAssertEqual(
            AddPortValidation.message(query: "", selectedPort: nil, returnPhase: .return),
            ValidationMessage("catchRecord.addPort.return.validation.enter")
        )
    }
}

final class SelectPortValidationTests: XCTestCase {

    func test_departure_withNoSelection_returnsDepartureKey() {
        XCTAssertEqual(
            SelectPortValidation.errorKey(for: nil, phase: .departure),
            "catchRecord.selectPort.departure.validation.none"
        )
    }

    func test_return_withNoSelection_returnsReturnKey() {
        XCTAssertEqual(
            SelectPortValidation.errorKey(for: nil, phase: .return),
            "catchRecord.selectPort.return.validation.none"
        )
    }

    func test_withSelection_returnsNil_forBothPhases() {
        XCTAssertNil(SelectPortValidation.errorKey(for: "Hastings", phase: .departure))
        XCTAssertNil(SelectPortValidation.errorKey(for: "Hastings", phase: .return))
    }
}
