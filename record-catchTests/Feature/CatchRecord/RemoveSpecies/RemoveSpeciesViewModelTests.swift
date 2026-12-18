import XCTest
@testable import record_catch

/// Favourite-species provider whose `removeFavourite` always throws, for the removal-failure path.
private struct FailingFavouriteSpeciesProvider: FavouriteSpeciesProviding {
    struct Failure: Error {}
    private let species: [SpeciesOption]
    init(species: [SpeciesOption]) { self.species = species }
    func favouriteSpecies() async throws -> [SpeciesOption] { species }
    func addFavourite(_ species: SpeciesOption) async throws {}
    func removeFavourite(id: String) async throws { throw Failure() }
}

@MainActor
final class RemoveSpeciesViewModelTests: XCTestCase {

    private let vessel = "ACHILLES"
    private let referenceNumber = "A1234520260727150815"
    private let cod = SpeciesOption(name: "Atlantic cod (COD)")
    private let bass = SpeciesOption(name: "Seabass (BSS)")

    private func makeSUT(
        gear: GearOption = .seineNets,
        favourites: [SpeciesOption] = [],
        router: CatchRecordRouter,
        draft: CatchRecordDraft = CatchRecordDraft(),
        favouriteSpecies: FavouriteSpeciesProviding? = nil
    ) -> (sut: RemoveSpeciesViewModel, favouriteSpecies: FavouriteSpeciesProviding) {
        let provider = favouriteSpecies ?? StubFavouriteSpeciesProvider(initialFavourites: favourites)
        let sut = RemoveSpeciesViewModel(
            gear: gear,
            vessel: vessel,
            referenceNumber: referenceNumber,
            router: router,
            favouriteSpecies: provider,
            draft: draft
        )
        return (sut, provider)
    }

    // MARK: - Loading

    func test_loadFavourites_populatesSpecies() async {
        let (sut, _) = makeSUT(favourites: [cod, bass], router: CatchRecordRouter())

        await sut.loadFavourites()

        // Favourites are sorted alphabetically by name (see `StubFavouriteSpeciesProvider`), so
        // this compares as a set rather than coupling the test to that ordering.
        XCTAssertEqual(Set(sut.species.map(\.id)), Set([cod.id, bass.id]))
    }

    func test_loadFavourites_withNoFavourites_isEmpty() async {
        let (sut, _) = makeSUT(favourites: [], router: CatchRecordRouter())

        await sut.loadFavourites()

        XCTAssertTrue(sut.species.isEmpty)
    }

    // MARK: - Selection

    func test_toggleSelection_addsAndRemovesID() {
        let (sut, _) = makeSUT(router: CatchRecordRouter())

        sut.toggleSelection(cod.id)
        XCTAssertTrue(sut.isSelected(cod.id))

        sut.toggleSelection(cod.id)
        XCTAssertFalse(sut.isSelected(cod.id))
    }

    func test_toggleSelection_clearsExistingValidationError() {
        let (sut, _) = makeSUT(router: CatchRecordRouter())
        sut.delete()
        XCTAssertNotNil(sut.errorKey)

        sut.toggleSelection(cod.id)

        XCTAssertNil(sut.errorKey)
    }

    // MARK: - Delete validation

    func test_delete_withNoSelection_setsErrorKey_andDoesNotShowConfirmation() {
        let (sut, _) = makeSUT(router: CatchRecordRouter())

        sut.delete()

        XCTAssertEqual(sut.errorKey, "catchRecord.species.remove.error")
        XCTAssertFalse(sut.showDeleteConfirmation)
    }

    func test_delete_withSelection_showsConfirmation_andClearsError() {
        let (sut, _) = makeSUT(router: CatchRecordRouter())
        sut.toggleSelection(cod.id)

        sut.delete()

        XCTAssertTrue(sut.showDeleteConfirmation)
        XCTAssertNil(sut.errorKey)
    }

    func test_cancelDelete_dismissesConfirmation_withoutRemovingAnything() async {
        let (sut, favourites) = makeSUT(favourites: [cod], router: CatchRecordRouter())
        await sut.loadFavourites()
        sut.toggleSelection(cod.id)
        sut.delete()

        sut.cancelDelete()

        XCTAssertFalse(sut.showDeleteConfirmation)
        let remaining = try? await favourites.favouriteSpecies()
        XCTAssertEqual(remaining?.map(\.id), [cod.id])
    }

    // MARK: - Confirm delete (species remain)

    func test_confirmDelete_whenSpeciesRemain_removesOnlyTickedFromFavourites() async {
        let router = CatchRecordRouter()
        let (sut, favourites) = makeSUT(favourites: [cod, bass], router: router)
        await sut.loadFavourites()
        sut.toggleSelection(cod.id)
        sut.delete()

        await sut.confirmDelete()

        let remaining = try? await favourites.favouriteSpecies()
        XCTAssertEqual(remaining?.map(\.id), [bass.id])
        XCTAssertEqual(sut.species.map(\.id), [bass.id])
    }

    func test_confirmDelete_whenSpeciesRemain_pushesRecordSpeciesWeights() async {
        let router = CatchRecordRouter()
        let (sut, _) = makeSUT(favourites: [cod, bass], router: router)
        await sut.loadFavourites()
        sut.toggleSelection(cod.id)
        sut.delete()

        await sut.confirmDelete()

        XCTAssertEqual(
            router.path,
            [.recordSpeciesWeights(gear: .seineNets, vessel: vessel, referenceNumber: referenceNumber)]
        )
    }

    /// Removing a species also takes it out of the current trip's already-recorded catch for this
    /// gear, so the in-progress record never references a favourite that no longer exists.
    func test_confirmDelete_alsoRemovesSpeciesFromCurrentDraftsGearCatch() async {
        let router = CatchRecordRouter()
        let draft = CatchRecordDraft()
        draft.gearCatches = [GearCatch(gear: .seineNets, speciesCaught: [cod, bass])]
        let (sut, _) = makeSUT(favourites: [cod, bass], router: router, draft: draft)
        await sut.loadFavourites()
        sut.toggleSelection(cod.id)
        sut.delete()

        await sut.confirmDelete()

        XCTAssertEqual(draft.gearCatches.first?.speciesCaught.map(\.id), [bass.id])
    }

    // MARK: - Confirm delete (last species removed)

    func test_confirmDelete_whenLastSpeciesRemoved_pushesAddSpecies_withRecordWeightsReturnPhase() async {
        let router = CatchRecordRouter()
        let (sut, favourites) = makeSUT(favourites: [cod], router: router)
        await sut.loadFavourites()
        sut.toggleSelection(cod.id)
        sut.delete()

        await sut.confirmDelete()

        let remaining = try? await favourites.favouriteSpecies()
        XCTAssertTrue(remaining?.isEmpty ?? false)
        XCTAssertEqual(
            router.path,
            [
                .addSpecies(
                    gear: .seineNets, vessel: vessel, referenceNumber: referenceNumber,
                    returnPhase: .recordWeights, context: .addAnother
                )
            ]
        )
    }

    func test_confirmDelete_removingMultipleTickedSpecies_leavesOnlyUntickedBehind() async {
        let herring = SpeciesOption(name: "Herring (HER)")
        let router = CatchRecordRouter()
        let (sut, favourites) = makeSUT(favourites: [cod, bass, herring], router: router)
        await sut.loadFavourites()
        sut.toggleSelection(cod.id)
        sut.toggleSelection(bass.id)
        sut.delete()

        await sut.confirmDelete()

        let remaining = try? await favourites.favouriteSpecies()
        XCTAssertEqual(remaining?.map(\.id), [herring.id])
    }

    // MARK: - Removal failure

    func test_confirmDelete_whenRemovalFails_setsRemoveFailed_andDoesNotRoute() async {
        let router = CatchRecordRouter()
        let (sut, _) = makeSUT(
            router: router,
            favouriteSpecies: FailingFavouriteSpeciesProvider(species: [cod])
        )
        await sut.loadFavourites()
        sut.toggleSelection(cod.id)
        sut.delete()

        await sut.confirmDelete()

        XCTAssertTrue(sut.removeFailed)
        XCTAssertTrue(router.path.isEmpty)
    }
}
