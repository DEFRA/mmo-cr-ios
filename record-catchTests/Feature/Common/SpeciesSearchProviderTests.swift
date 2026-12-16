import XCTest
@testable import record_catch

/// Covers `StubSpeciesSearchProvider`'s pure filtering, mirroring `PortSearchProviderTests`.
final class SpeciesSearchProviderTests: XCTestCase {

    func test_searchSpecies_belowMinimumCharacters_returnsEmpty() async throws {
        let sut = StubSpeciesSearchProvider(minimumCharacters: 2, names: ["Atlantic cod"])

        let results = try await sut.searchSpecies(matching: "a")

        XCTAssertTrue(results.isEmpty)
    }

    func test_searchSpecies_matchesCaseInsensitively() async throws {
        let sut = StubSpeciesSearchProvider(names: ["Atlantic cod", "Haddock"])

        let results = try await sut.searchSpecies(matching: "atlan")

        XCTAssertEqual(results.map(\.name), ["Atlantic cod"])
    }

    func test_searchSpecies_doesNotMatchMidWord() async throws {
        // "Starts with" (anchored prefix), not "contains": "cod" must not match "Atlantic cod"
        // (which contains it mid-word, not at the start) or "Haddock".
        let sut = StubSpeciesSearchProvider(names: ["Atlantic cod", "Haddock"])

        let results = try await sut.searchSpecies(matching: "cod")

        XCTAssertTrue(results.isEmpty)
    }

    func test_allSpecies_returnsFullProvidedList() async throws {
        let sut = StubSpeciesSearchProvider(names: ["Atlantic cod", "Haddock"])

        let results = try await sut.allSpecies()

        XCTAssertEqual(results.map(\.name), ["Atlantic cod", "Haddock"])
    }

    func test_filtered_isPureAndDeterministic() {
        let species = [SpeciesOption(name: "Haddock"), SpeciesOption(name: "Halibut")]

        XCTAssertEqual(
            StubSpeciesSearchProvider.filtered(query: "hal", minimumCharacters: 2, species: species).map(\.name),
            ["Halibut"]
        )
        XCTAssertTrue(
            StubSpeciesSearchProvider.filtered(query: "h", minimumCharacters: 2, species: species).isEmpty
        )
    }

    func test_filtered_doesNotMatchMidWord() {
        let species = [SpeciesOption(name: "Atlantic cod"), SpeciesOption(name: "Haddock")]

        XCTAssertTrue(
            StubSpeciesSearchProvider.filtered(query: "cod", minimumCharacters: 2, species: species).isEmpty
        )
    }

    func test_filtered_trimsWhitespace() {
        let species = [SpeciesOption(name: "Haddock")]

        let results = StubSpeciesSearchProvider.filtered(query: "  had  ", minimumCharacters: 2, species: species)

        XCTAssertEqual(results.map(\.name), ["Haddock"])
    }
}
