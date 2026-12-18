//
//  UITestRootView.swift
//  record-catch
//
//  Hosts the app root's UI-test-only launch-argument seams, kept out of `RecordCatchApp` so the
//  production entry point isn't dominated by test scaffolding.
//
//  Default app root stays whatever `productionRoot` builds (sign-in / app-lock / home). UI-test
//  launch arguments show the Home / Create-a-catch-record journey instead, for lightweight
//  UI-test hosting: `-uiTestHome` boots the root `TabView` at Home (see ADR-0006);
//  `-uiTestCatchRecordNew` seeds the journey's own stack at Select vessel (as if "Create a new
//  catch record" was tapped) hosted as a BARE `CatchRecordHostView` with no tab bar at all, so the
//  existing `CatchRecordUITests` continue to exercise the journey in isolation and do not regress;
//  `-uiTestCatchRecordDraft` seeds the stack at Draft action for a stubbed unsent record.
//  `-uiTestManageAccount` boots the root `TabView` on Settings with its own stack seeded straight
//  to "Manage your account" (see ADR-0007).
//

import SwiftUI

/// Wraps the app's real root view, substituting a UI-test-seeded screen when a recognised
/// `-uiTest*` launch argument is present.
struct UITestRootView<ProductionRoot: View>: View {
    private let launchArguments: LaunchArguments
    private let productionRoot: () -> ProductionRoot

    // The `-uiTest*` stub providers below are held in `@State` — created once the first time this
    // view appears, then preserved across any later re-render of `body` — rather than constructed
    // inline in `body` as plain expressions. `body` is a computed property: any ancestor
    // re-render (e.g. a scene-phase blip, or any `@Observable` change higher in the tree) causes
    // SwiftUI to re-evaluate it, which would otherwise re-run `StubFavouritePortsProvider()` and
    // hand `CatchRecordHostView` a brand-new, *empty* instance — silently discarding whatever a
    // mid-journey screen had just added (e.g. `-uiTestCatchRecordAddPort` adding "Newlyn" to
    // favourites on the Add-port screen, then losing it by the time the Select-port screen reads
    // favourites back). `@State`'s initial-value expression only runs once for a given view
    // identity, so this mirrors `CatchRecordHostView`'s own `autosaver` ("held in @State so the
    // same instance ... persists across view updates").
    @State private var addPortFavouritePorts = StubFavouritePortsProvider()
    @State private var selectPortFavouritePorts = StubFavouritePortsProvider(initialFavourites: [PortOption(name: "Hastings")])
    @State private var selectGearFavouriteGears = StubFavouriteGearProvider(initialFavourites: [
        GearOption.seineNets.withRequiredMeasurements([
            GearMeasurement(id: "meshSize", labelKey: "catchRecord.gear.measurement.meshSize", value: 100)
        ])
    ])
    @State private var speciesWeightsFavouriteSpecies = StubFavouriteSpeciesProvider(initialFavourites: [.atlanticCod])
    @State private var landingStorageFavouriteSpecies = StubFavouriteSpeciesProvider(initialFavourites: [.atlanticCod])
    @State private var recordSpeciesWeightsFavouriteSpecies = StubFavouriteSpeciesProvider(initialFavourites: Self.seedRemoveSpeciesList)
    @State private var removeGearFavouriteGears = StubFavouriteGearProvider(initialFavourites: [
        GearOption.seineNets.withRequiredMeasurements([
            GearMeasurement(id: "meshSize", labelKey: "catchRecord.gear.measurement.meshSize", value: 100)
        ]),
        GearOption(id: "OTB", name: "Bottom otter trawl")
    ])

    init(
        launchArguments: LaunchArguments = .current,
        @ViewBuilder productionRoot: @escaping () -> ProductionRoot
    ) {
        self.launchArguments = launchArguments
        self.productionRoot = productionRoot
    }

    var body: some View {
        if launchArguments.contains(.catchRecordDraft) {
            CatchRecordHostView(initialRoute: .draftAction(Self.seedDraftRow))
        } else if launchArguments.contains(.catchRecordNew) {
            CatchRecordHostView(initialRoute: .selectVessel)
        } else if launchArguments.contains(.catchRecordAddPort) {
            // No favourites yet → Add-port screen first.
            CatchRecordHostView(
                initialRoute: .addPort(vessel: "ACHILLES", referenceNumber: "A1234520260727150815", returnPhase: nil),
                favouritePorts: addPortFavouritePorts
            )
        } else if launchArguments.contains(.catchRecordSelectPort) {
            // Seeded favourites → Select-departure-port screen first.
            CatchRecordHostView(
                initialRoute: .selectPort(phase: .departure, vessel: "ACHILLES", referenceNumber: "A1234520260727150815"),
                favouritePorts: selectPortFavouritePorts
            )
        } else if launchArguments.contains(.catchRecordSelectGear) {
            // Seeded favourite gear → "What gear did you use?" screen first, for UI testing the
            // per-trip variable-measurement conditional reveal and its validation.
            CatchRecordHostView(
                initialRoute: .selectGear(vessel: "ACHILLES", referenceNumber: "A1234520260727150815"),
                favouriteGears: selectGearFavouriteGears
            )
        } else if launchArguments.contains(.catchRecordCatchLocationNearestAreas) {
            // Seeds straight to the "Select the statistical sub area…" nearest-areas screen
            // reached from the catch-location map's "Other" button, with a departure port (so the
            // bundled, offline nearest-areas lookup has a real coordinate to rank against) for UI
            // testing its radio list/"Other" option/validation without driving the map by hand.
            CatchRecordHostView(
                initialRoute: .catchLocationNearestAreas(
                    gear: .seineNets,
                    vessel: "ACHILLES",
                    referenceNumber: "A1234520260727150815"
                ),
                draft: Self.seedCatchLocationNearestAreasDraft
            )
        } else if launchArguments.contains(.catchRecordCatchLocationManualEntry) {
            // Seeds straight to the manual "Enter the statistical sub area…" screen reached from
            // the catch-location map's "Other" button, for UI testing its search/validation
            // without driving the map by hand.
            CatchRecordHostView(
                initialRoute: .catchLocationManualEntry(
                    gear: .seineNets,
                    vessel: "ACHILLES",
                    referenceNumber: "A1234520260727150815"
                )
            )
        } else if launchArguments.contains(.catchRecordSpeciesWeights) {
            // Seeded favourite species → "Which species did you catch with <gear>?" screen, for UI
            // testing the per-species weight fields (above/below/discarded reveal) and validation.
            CatchRecordHostView(
                initialRoute: .recordSpeciesWeights(
                    gear: .seineNets,
                    vessel: "ACHILLES",
                    referenceNumber: "A1234520260727150815"
                ),
                favouriteSpecies: speciesWeightsFavouriteSpecies
            )
        } else if launchArguments.contains(.catchRecordLandingStorage) {
            // Seeds straight to the "Is there any catch you will not be landing straight away?"
            // Yes/No screen, with a favourite species seeded so the "Yes" branch's species screen
            // has an option to tick.
            CatchRecordHostView(
                initialRoute: .landingStorage(referenceNumber: "A1234520260727150815"),
                favouriteSpecies: landingStorageFavouriteSpecies
            )
        } else if launchArguments.contains(.catchRecordSubmissionNudge) {
            // Seeds straight to the late-submission nudge screen (return date more than 24 hours
            // ago), for UI testing its heading, "Save and continue" and "Check the trip end date"
            // link without computing a late date by hand.
            CatchRecordHostView(
                initialRoute: .submissionNudge(
                    daysLate: 3,
                    vessel: "ACHILLES",
                    referenceNumber: "A1234520260727150815"
                )
            )
        } else if launchArguments.contains(.catchRecordCheckYourAnswers) {
            // Fully-populated draft → Check your answers screen, for UI testing the summary/Change
            // links without driving the whole journey by hand.
            CatchRecordHostView(
                initialRoute: .checkYourAnswers(referenceNumber: "A1234520260727150815"),
                draft: Self.seedCheckYourAnswersDraft,
                // Deterministic, always-succeeding submission queue (see ADR-0028) — otherwise the
                // app-wide `CatchRecordSubmissionCoordinator` injected by `RecordCatchApp` would
                // attempt a real network call with no reachable backend, so "Accept and submit
                // trip details" would never reach `submissionSuccess` in this UI test.
                submissionQueue: AlwaysSucceedingCatchRecordSubmissionQueue()
            )
        } else if launchArguments.contains(.catchRecordRecordSpeciesWeights) {
            // Seeded favourite species (also recorded to the draft) — the "Remove species" link is
            // always shown on this screen, for UI testing that it navigates to the Remove-species
            // screen and back.
            CatchRecordHostView(
                initialRoute: .recordSpeciesWeights(gear: .seineNets, vessel: "ACHILLES", referenceNumber: "A1234520260727150815"),
                favouriteSpecies: recordSpeciesWeightsFavouriteSpecies,
                draft: Self.seedRemoveSpeciesDraft
            )
        } else if launchArguments.contains(.catchRecordRemoveSpecies) {
            // Seeds straight to the Remove-species screen with two favourite species already saved
            // (also recorded to the draft, for the "delete the last one" draft-cleanup test), for
            // UI testing the multi-select delete/cancel flow (including the "delete the last one"
            // → Add-species routing) without driving the weights screen by hand.
            CatchRecordHostView(
                initialRoute: .removeSpecies(gear: .seineNets, vessel: "ACHILLES", referenceNumber: "A1234520260727150815"),
                favouriteSpecies: recordSpeciesWeightsFavouriteSpecies,
                draft: Self.seedRemoveSpeciesDraft
            )
        } else if launchArguments.contains(.catchRecordRemoveGear) {
            // Seeds straight to the Remove-gear screen with two favourite gears already saved, for
            // UI testing the multi-select Continue/confirm flow (including the "remove the last
            // one" → Add-gear routing) without driving the select-gear screen by hand.
            CatchRecordHostView(
                initialRoute: .removeGear(vessel: "ACHILLES", referenceNumber: "A1234520260727150815"),
                favouriteGears: removeGearFavouriteGears
            )
        } else if launchArguments.contains(.catchRecordSubmissionSuccess) || launchArguments.contains(.catchRecordSubmissionSuccessDownloadFails) {
            // Seeds straight to the final "Submitted" screen, for UI testing the confirmation
            // panel and "View your catch records" action without driving the whole journey by
            // hand. `-uiTestCatchRecordSubmissionSuccessDownloadFails` seeds the identical screen,
            // but `CatchRecordServicesFactory` wires the stub connector to fail the PDF download
            // (ADR-0029) so the "Download PDF" error banner can be UI tested deterministically.
            CatchRecordHostView(initialRoute: .submissionSuccess(referenceNumber: "A1234520260727150815", receipt: .uiTestFixture))
        } else if launchArguments.contains(.catchRecordSubmissionSaved) {
            // Seeds straight to the offline "Your catch record has been recorded" screen, used only
            // to regression-test that it never shows a "Download PDF" button (ADR-0029).
            CatchRecordHostView(initialRoute: .submissionSaved(referenceNumber: "A1234520260727150815"))
        } else if launchArguments.contains(.home) {
            RootTabView()
        } else if launchArguments.contains(.homePaged) {
            RootTabView(homeRecordsProvider: StubRecordsProvider(rows: Self.seedPagedRows))
        } else if launchArguments.contains(.settings) {
            RootTabView()
        } else if launchArguments.contains(.manageAccount) {
            // Seeds the Settings tab's own stack straight to "Manage your account" (see
            // ADR-0007), for UI testing that screen without driving Settings → My account by hand.
            RootTabView(initialSettingsRoute: .manageAccount)
        } else if launchArguments.contains(.notifications) {
            RootTabView()
        } else if launchArguments.contains(.tabBar) {
            RootTabView()
        } else {
            productionRoot()
        }
    }

    /// Stubbed unsent record used to seed `-uiTestCatchRecordDraft`.
    private static var seedDraftRow: SubmissionRow {
        SubmissionRow(dateText: "20 Nov 2020", vesselName: "ACHILLES", status: .unsent, createdBy: "J.Smith")
    }

    /// 6 stubbed rows (2 pages at `HomeViewModel`'s default pageSize of 4) used to seed
    /// `-uiTestHomePaged`, reproducing the reported bug's exact row count so a regression test can
    /// assert against it directly. Each row's vessel name is suffixed with its index so a UI test
    /// can assert the table's visible content actually changes between pages, not just the
    /// "Showing X to Y of Z" text.
    private static var seedPagedRows: [SubmissionRow] {
        (1...6).map { index in
            SubmissionRow(
                dateText: "20 Nov 2020",
                vesselName: "ACHILLES \(index)",
                status: .submitted,
                createdBy: "J.Smith",
                sortDate: Date(timeIntervalSince1970: TimeInterval(7 - index))
            )
        }
    }

    /// Draft with a known departure port (Plymouth) used to seed
    /// `-uiTestCatchRecordCatchLocationNearestAreas`, so the bundled, offline nearest-areas lookup
    /// (`BundledNearestSubrectangleProvider`) has a real coordinate to rank the sea-overlapping
    /// subrectangle layer against, producing a deterministic, non-empty radio list.
    @MainActor
    private static var seedCatchLocationNearestAreasDraft: CatchRecordDraft {
        let draft = CatchRecordDraft()
        draft.departurePort = PortOption(
            name: "Plymouth",
            coordinate: PortCoordinate(latitude: 50.3660, longitude: -4.1427)
        )
        return draft
    }

    /// Fully-populated `CatchRecordDraft` used to seed `-uiTestCatchRecordCheckYourAnswers`, so the
    /// Check-your-answers screen can be UI-tested (headings, rows, Change navigation) without
    /// driving the whole journey by hand.
    @MainActor
    private static var seedCheckYourAnswersDraft: CatchRecordDraft {
        let draft = CatchRecordDraft()
        draft.vessel = "ACHILLES"
        draft.departureDate = Date(timeIntervalSince1970: 1_785_000_000)
        draft.returnDate = Date(timeIntervalSince1970: 1_785_100_000)
        draft.departurePort = PortOption(name: "Plymouth")
        draft.returnPort = PortOption(name: "Plymouth")
        let gear = GearOption.seineNets
            .withRequiredMeasurements([
                GearMeasurement(id: "meshSize", labelKey: "catchRecord.gear.measurement.meshSize", value: 80)
            ])
            .withVariableMeasurements([
                GearMeasurement(id: "timesShot", labelKey: "catchRecord.gear.variableMeasurement.timesShot", value: 5)
            ])
        draft.gearCatches = [
            GearCatch(
                gear: gear,
                statisticalArea: "27.7.e",
                speciesCaught: [SpeciesOption(name: "Atlantic cod (COD)").withWeights(above: "250", below: nil, discarded: nil)]
            )
        ]
        draft.speciesNotLanded = [SpeciesOption(name: "Atlantic cod (COD)").withWeights(above: "5", below: nil, discarded: nil)]
        return draft
    }

    /// The two species pre-recorded to seine nets' catch for `-uiTestCatchRecordRecordSpeciesWeights`
    /// and `-uiTestCatchRecordRemoveSpecies`.
    private static var seedRemoveSpeciesList: [SpeciesOption] {
        [
            SpeciesOption(name: "Atlantic cod (COD)").withWeights(above: "250", below: nil, discarded: nil),
            SpeciesOption(name: "Seabass (BSS)").withWeights(above: "40", below: nil, discarded: nil)
        ]
    }

    /// Draft with seine nets' catch already recording both `seedRemoveSpeciesList` species, used to
    /// seed both `-uiTestCatchRecordRecordSpeciesWeights` and `-uiTestCatchRecordRemoveSpecies`.
    @MainActor
    private static var seedRemoveSpeciesDraft: CatchRecordDraft {
        let draft = CatchRecordDraft()
        draft.gearCatches = [GearCatch(gear: .seineNets, speciesCaught: seedRemoveSpeciesList)]
        return draft
    }
}
