import SwiftUI
import SwiftData

/// Hosts the single `NavigationStack` for the "Create a catch record" journey, rooted at `Home`.
///
/// Owns the `CatchRecordRouter`, binds it to the stack's `path`, and maps every
/// `CatchRecordRoute` to its screen (see ADR-0003). `HomeView` and the journey screens read the
/// router from the environment rather than receiving it as an explicit dependency at each call
/// site, matching how `AppLanguageStore` is shared today.
@MainActor
struct CatchRecordHostView: View {

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    /// The root `TabView`'s tab-selection model (see ADR-0006, amended 2026-12). Observed here
    /// (not just consumed by `RootTabView`) so this journey can react to the user navigating away
    /// from, or back to, the Home tab via the tab bar -- see the `onChange` handlers in `body`.
    @Environment(AppTabRouter.self) private var tabRouter
    /// The app-wide submission queue (see ADR-0028), injected by `RecordCatchApp` via
    /// `.environment(\.catchRecordSubmissionQueue, ...)`. Read here (not inside
    /// `CheckYourAnswersView.init`, where `@Environment` is not yet connected) and passed down as
    /// an explicit parameter — mirrors how `draftStore`/`modelContext` are already threaded
    /// through this view's `destination(for:)`.
    @Environment(\.catchRecordSubmissionQueue) private var injectedSubmissionQueue
    /// The app-wide Catch Recording Service connector, injected by `RecordCatchApp` via
    /// `.environment(\.catchRecordListingService, ...)` (see ADR-0015 "real server records"
    /// amendment, ADR-0025). Used to build the real `RemoteServerRecordsProvider` for `HomeView`'s
    /// records source, unless a `recordsProvider` override is injected directly (UI tests/
    /// previews).
    @Environment(\.catchRecordListingService) private var injectedListingService

    @State private var router: CatchRecordRouter
    /// Injectable override for the journey-scoped favourite ports store (see ADR-0023: favourites
    /// are per-user, not per-trip). `nil` by default, in which case a
    /// `SwiftDataFavouritePortsProvider` bound to the environment's `modelContext` is used —
    /// deferred to a computed property since `modelContext` is not available until the view
    /// resolves its environment (i.e. not yet at `init`), mirroring `draftStore` below. UI tests
    /// inject a seeded `StubFavouritePortsProvider` instead, to exercise the
    /// has-favourites/no-favourites branches deterministically.
    private let injectedFavouritePorts: FavouritePortsProviding?
    /// Injectable override for the journey-scoped favourite gears store — see
    /// `injectedFavouritePorts` above (mirrors it exactly).
    private let injectedFavouriteGears: FavouriteGearProviding?
    /// Injectable override for the journey-scoped favourite species store — see
    /// `injectedFavouritePorts` above (mirrors it exactly).
    private let injectedFavouriteSpecies: FavouriteSpeciesProviding?
    /// Injectable override for the Add-port screen's port search provider. Defaults to `nil`, in
    /// which case `SyncedPortSearchProvider` (reads the on-device reference-data sync store — see
    /// ADR-0024 "Consumers") is used in production. UI tests get the real, bundled
    /// `BundledPortSearchProvider` instead — the sync pipeline never runs during a `-uiTest*`
    /// launch, so the synced store would otherwise be empty and every port search would return no
    /// results (breaking e.g. `CatchRecordUITests`' "Newlyn" search).
    private let injectedPortSearch: PortSearchProviding?
    /// Injectable override for the Add-gear screen's gear search provider — see
    /// `injectedPortSearch` above (mirrors it exactly; UI tests fall back to `StubGearSearchProvider`).
    private let injectedGearSearch: GearSearchProviding?
    /// Injectable override for the Add-species screen's species search provider — see
    /// `injectedPortSearch` above (mirrors it exactly; UI tests fall back to
    /// `StubSpeciesSearchProvider`).
    private let injectedSpeciesSearch: SpeciesSearchProviding?
    /// Injectable override for the Select-vessel screen's vessel source — see `injectedPortSearch`
    /// above (mirrors it exactly; UI tests fall back to `StubVesselProvider`, the real,
    /// API-sourced `SyncedVesselSearchProvider` is used in production — see ADR-0024/ADR-0028).
    private let injectedVesselProvider: VesselProviding?
    /// Shared, journey-scoped draft accumulating the in-progress catch record (vessel, dates,
    /// ports, gear and species) so it is available to every screen in the stack without re-deriving
    /// it from route payloads. Offline-first, local source of truth — persisted on-device after
    /// every "Save and continue" via `draftStore` (see ADR-0014, `CatchRecordDraft`).
    @State private var draft: CatchRecordDraft
    /// Injectable on-device draft persistence (see ADR-0014). Defaults to `nil`, in which case a
    /// `SwiftDataCatchRecordDraftStore` bound to the environment's `modelContext` is used — deferred
    /// to a computed property since `modelContext` is not available until the view resolves its
    /// environment (i.e. not yet at `init`).
    private let injectedDraftStore: CatchRecordDraftStoring?
    /// Injectable override for `HomeView`'s records source. Defaults to `nil`, in which case the
    /// production `recordsProvider` computed property is used (local Unsent drafts merged with
    /// real backend records — see ADR-0015). UI tests use this to seed a deterministic row count
    /// (e.g. `-uiTestHomePaged`'s 6 rows) without depending on `draftStore`/network state.
    private let injectedRecordsProvider: RecordsProviding?
    /// Explicit override for the submission queue, taking priority over the environment-injected
    /// app-wide coordinator. `nil` in production (the environment coordinator is used). UI tests
    /// pass an `AlwaysSucceedingCatchRecordSubmissionQueue` for `-uiTestCatchRecordCheckYourAnswers`
    /// so "Accept and submit trip details" reaches the real `submissionSuccess` screen
    /// deterministically, without depending on a reachable backend (see ADR-0028).
    private let injectedSubmissionQueueOverride: CatchRecordSubmissionQueuing?

    private var draftStore: CatchRecordDraftStoring {
        injectedDraftStore ?? SwiftDataCatchRecordDraftStore(modelContext: modelContext)
    }

    /// The records source for `HomeView` — the injected override (UI tests/previews — see
    /// `injectedRecordsProvider`'s own doc comment), or the production `MergingRecordsRepository`:
    /// local drafts merged with real backend records via `RemoteServerRecordsProvider` once the
    /// app-wide Catch Recording Service connector has been injected, falling back to
    /// `StubServerRecordsProvider` only if it hasn't (e.g. an unconfigured preview) — see ADR-0015
    /// "real server records" amendment.
    private var recordsProvider: RecordsProviding {
        if let injectedRecordsProvider { return injectedRecordsProvider }
        let serverRecords: ServerRecordsProviding = injectedListingService.map(RemoteServerRecordsProvider.init(service:))
            ?? StubServerRecordsProvider()
        return MergingRecordsRepository(draftStore: draftStore, serverRecords: serverRecords)
    }

    /// The submission queue for this journey — the injected app-wide coordinator (production), or
    /// a `StubCatchRecordSubmissionQueue` bound to this journey's own `draftStore` for previews/
    /// tests that never configured one (see ADR-0028).
    private var submissionQueue: CatchRecordSubmissionQueuing {
        injectedSubmissionQueueOverride ?? injectedSubmissionQueue ?? StubCatchRecordSubmissionQueue(draftStore: draftStore)
    }

    /// The favourite ports store for this journey - the injected override (tests/previews), or a
    /// `SwiftDataFavouritePortsProvider` bound to the environment's `modelContext` in production
    /// (see `injectedFavouritePorts`, ADR-0023). Recomputed, not cached: every instance wraps the
    /// same `modelContext`, so reads/writes from any screen in the stack stay consistent without
    /// needing a single shared object identity (unlike the old in-memory `StubFavouriteGearProvider`).
    private var favouritePorts: FavouritePortsProviding {
        injectedFavouritePorts ?? SwiftDataFavouritePortsProvider(modelContext: modelContext)
    }
    /// The favourite gears store for this journey — see `favouritePorts` above (mirrors it exactly).
    private var favouriteGears: FavouriteGearProviding {
        injectedFavouriteGears ?? SwiftDataFavouriteGearProvider(modelContext: modelContext)
    }
    /// The favourite species store for this journey — see `favouritePorts` above (mirrors it
    /// exactly).
    private var favouriteSpecies: FavouriteSpeciesProviding {
        injectedFavouriteSpecies ?? SwiftDataFavouriteSpeciesProvider(modelContext: modelContext)
    }

    /// The port search provider for this journey — the injected override (tests/previews), the
    /// real bundled fixture for `-uiTest*` launches, or `SyncedPortSearchProvider` in production
    /// (see `injectedPortSearch`).
    private var portSearch: PortSearchProviding {
        if let injectedPortSearch { return injectedPortSearch }
        return LaunchArguments.current.isUITesting ? BundledPortSearchProvider() : SyncedPortSearchProvider()
    }
    /// The gear search provider for this journey — see `portSearch` above (mirrors it exactly).
    private var gearSearch: GearSearchProviding {
        if let injectedGearSearch { return injectedGearSearch }
        return LaunchArguments.current.isUITesting ? StubGearSearchProvider() : SyncedGearSearchProvider()
    }
    /// The species search provider for this journey — see `portSearch` above (mirrors it exactly).
    private var speciesSearch: SpeciesSearchProviding {
        if let injectedSpeciesSearch { return injectedSpeciesSearch }
        return LaunchArguments.current.isUITesting ? StubSpeciesSearchProvider() : SyncedSpeciesSearchProvider()
    }
    /// The vessel source for this journey — see `portSearch` above (mirrors it exactly).
    private var vesselProvider: VesselProviding {
        if let injectedVesselProvider { return injectedVesselProvider }
        return LaunchArguments.current.isUITesting ? StubVesselProvider() : SyncedVesselSearchProvider()
    }

    /// Debounced autosave for in-progress, not-yet-routed edits (see `DraftAutosaver`,
    /// BR-SUB-008/AC14). Created once, lazily, the first time it is needed - `modelContext` (via
    /// `draftStore`) is not available until the view resolves its environment, i.e. not yet at
    /// `init` — and held in `@State` so the same instance (and its debounce timer) persists across
    /// view updates for the lifetime of this journey.
    @State private var autosaver: DraftAutosaver?

    private func autosaverInstance() -> DraftAutosaver {
        if let autosaver { return autosaver }
        let created = DraftAutosaver(store: draftStore)
        autosaver = created
        return created
    }

    /// - Parameters:
    ///   - initialRoute: optional route to seed the stack with at launch, used by UI tests to jump
    ///     straight to a screen (see `-uiTestCatchRecord*`).
    ///   - favouritePorts: injectable override for the per-user favourite ports store. Defaults to
    ///     `nil`, in which case a `SwiftDataFavouritePortsProvider` is used (see ADR-0023). UI tests
    ///     pass a seeded `StubFavouritePortsProvider` to exercise the has-favourites vs
    ///     no-favourites branches deterministically.
    ///   - favouriteGears: injectable override for the per-user favourite gears store; see
    ///     `favouritePorts` above.
    ///   - favouriteSpecies: injectable override for the per-user favourite species store; see
    ///     `favouritePorts` above.
    ///   - draft: injectable journey draft; UI tests can seed it to jump into a mid-journey state.
    ///   - draftStore: injectable on-device draft persistence; UI tests/previews can supply an
    ///     `InMemoryCatchRecordDraftStore` instead of a real `ModelContainer`.
    ///   - recordsProvider: injectable override for `HomeView`'s records source; UI tests use this
    ///     to seed a deterministic row count (e.g. for pagination) without depending on
    ///     `draftStore` state.
    init(
        initialRoute: CatchRecordRoute? = nil,
        favouritePorts: FavouritePortsProviding? = nil,
        favouriteGears: FavouriteGearProviding? = nil,
        favouriteSpecies: FavouriteSpeciesProviding? = nil,
        portSearch: PortSearchProviding? = nil,
        gearSearch: GearSearchProviding? = nil,
        speciesSearch: SpeciesSearchProviding? = nil,
        vesselProvider: VesselProviding? = nil,
        draft: CatchRecordDraft? = nil,
        draftStore: CatchRecordDraftStoring? = nil,
        recordsProvider: RecordsProviding? = nil,
        submissionQueue: CatchRecordSubmissionQueuing? = nil
    ) {
        let router = CatchRecordRouter()
        if let initialRoute {
            router.push(initialRoute)
        }
        _router = State(wrappedValue: router)
        injectedFavouritePorts = favouritePorts
        injectedFavouriteGears = favouriteGears
        injectedFavouriteSpecies = favouriteSpecies
        injectedPortSearch = portSearch
        injectedGearSearch = gearSearch
        injectedSpeciesSearch = speciesSearch
        injectedVesselProvider = vesselProvider
        _draft = State(wrappedValue: draft ?? CatchRecordDraft())
        injectedDraftStore = draftStore
        injectedRecordsProvider = recordsProvider
        injectedSubmissionQueueOverride = submissionQueue
    }

    var body: some View {
        NavigationStack(path: Binding(get: { router.path }, set: { router.setPath($0) })) {
            HomeView(recordsProvider: recordsProvider)
                .navigationDestination(for: CatchRecordRoute.self) { route in
                    // ADR-0006 amendment (2026-12): the tab bar now stays visible for every
                    // journey screen (previously hidden via a single
                    // `.toolbar(.hidden, for: .tabBar)` call here) so the user can switch tabs
                    // mid-journey; see the `homeTabTapToken`/`tabRouter.selection` `onChange`
                    // handlers below for how "Home always returns Home" and draft persistence are
                    // preserved despite the tab bar now being reachable from every screen.
                    destination(for: route)
                }
        }
        .environment(router)
        .environment(\.headerNavigator, router)
        .environment(draft)
        // Persists the draft after every "Save and continue" (any route push — see ADR-0014
        // decision #5), so a journey survives app termination and can be resumed as an Unsent
        // Home row. `CatchRecordRouter.shouldPersistDraft` gates this on the vessel step having
        // actually been **committed** (not merely shown) and on not having just reached
        // `.submissionSuccess` — see that function's doc comment, and ADR-0014 §4 (amended).
        .onChange(of: router.path) { _, newPath in
            guard CatchRecordRouter.shouldPersistDraft(path: newPath, vessel: draft.vessel) else { return }
            // Reaching Check your answers is the last section boundary before submission, and is
            // reachable from several places (the landing-storage "No" answer, the
            // landing-storage-species screen, and every "Change" link) — a single, DRY hook here
            // covers all of them, rather than duplicating `draft.advance(to:)` at each call site
            // (see `CatchRecordCheckpoint`, ADR-0014 decision #5, amended).
            if case .checkYourAnswers = newPath.last {
                draft.advance(to: .checkYourAnswers)
            }
            Task { try? await draftStore.save(draft) }
        }
        // Debounced autosave of in-progress edits on the *current* screen — i.e. before the user
        // reaches the next route boundary above (see `DraftAutosaver`, BR-SUB-008/AC14). Reading
        // `draft.payload` (rather than each individual property) makes the `@Observable` draft's
        // entire persisted surface the dependency, so this fires on every field change without
        // per-property wiring. Gated by the same `shouldPersistDraft` rule as the route-change save
        // above, so an abandoned journey (still on `.selectVessel`, or just past
        // `.submissionSuccess`) never creates or resurrects a row.
        .onChange(of: draft.payload) { _, _ in
            guard CatchRecordRouter.shouldPersistDraft(path: router.path, vessel: draft.vessel) else { return }
            autosaverInstance().schedule(draft)
        }
        // Flushes any pending debounced save immediately when the app leaves the foreground, so an
        // edit mid-debounce is not lost if the process is suspended or terminated before the
        // debounce interval elapses (BR-SUB-008/AC15 — "no saved data is lost").
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase != .active,
                  CatchRecordRouter.shouldPersistDraft(path: router.path, vessel: draft.vessel) else { return }
            autosaverInstance().flush(draft)
        }
        // "The Home tab always goes to the Home screen" (ADR-0006 amendment): every tap of the
        // Home tab bar item -- including re-tapping it while already selected -- increments
        // `homeTabTapToken` (see `AppTabRouter.selectHome()`), which a plain `tabRouter.selection`
        // `onChange` would miss when the value doesn't actually change. Popping the journey's own
        // `CatchRecordRouter` stack to root here (not `tabRouter`'s concern) returns to `HomeView`
        // without discarding the in-progress draft, which has already been persisted by the
        // handlers above/below.
        .onChange(of: tabRouter.homeTabTapToken) { _, _ in
            router.popToRoot()
        }
        // Flushes any pending debounced draft save the instant the user switches away from the
        // Home tab mid-journey (tab bar is now reachable from every journey screen -- see the
        // ADR-0006 amendment above), so an in-progress record is never lost and reappears as an
        // Unsent/draft row on Home once the Home tab is reselected. Mirrors the `scenePhase`
        // flush above, gated by the same `shouldPersistDraft` rule.
        .onChange(of: tabRouter.selection) { _, newSelection in
            guard newSelection != .home,
                  CatchRecordRouter.shouldPersistDraft(path: router.path, vessel: draft.vessel) else { return }
            autosaverInstance().flush(draft)
        }
    }

    /// Dispatches to the four journey-section helpers below, each covering a contiguous run of
    /// `CatchRecordRoute` cases. Split out of a single 21-case switch (see ADR-0003) purely to
    /// keep cyclomatic complexity low per function (`cyclomatic_complexity`, `.swiftlint.yml`) —
    /// the routing behaviour is unchanged, just grouped by journey section for readability.
    @ViewBuilder
    private func destination(for route: CatchRecordRoute) -> some View {
        switch route {
        case .draftAction, .selectVessel, .tripStartedToday, .tripDate, .submissionNudge:
            vesselAndTripDestination(for: route)
        case .addPort, .selectPort, .selectGear, .addGear, .removeGear, .gearMeasurements:
            portAndGearDestination(for: route)
        case .catchLocation, .catchLocationNearestAreas, .catchLocationManualEntry,
             .recordSpeciesWeights, .addSpecies, .removeSpecies:
            speciesDestination(for: route)
        case .landingStorage, .landingStorageSpecies, .checkYourAnswers,
             .submissionSuccess, .submissionSaved:
            landingAndSubmissionDestination(for: route)
        }
    }

    /// Draft resumption through to the trip-date/submission-nudge screens (start of the journey).
    @ViewBuilder
    private func vesselAndTripDestination(for route: CatchRecordRoute) -> some View {
        switch route {
        case .draftAction(let row):
            DraftActionView(
                row: row,
                router: router,
                draft: draft,
                draftStore: draftStore,
                favouritePorts: favouritePorts,
                favouriteGears: favouriteGears,
                vesselProvider: vesselProvider
            )
        case .selectVessel:
            SelectVesselView(router: router, provider: vesselProvider, draft: draft)
        case .tripStartedToday(let vessel, let referenceNumber):
            TripStartedTodayView(
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouritePorts: favouritePorts,
                draft: draft
            )
        case .tripDate(let phase, let vessel, let referenceNumber, let departureDate):
            TripDateView(
                phase: phase,
                vessel: vessel,
                referenceNumber: referenceNumber,
                departureDate: departureDate,
                router: router,
                favouritePorts: favouritePorts,
                draft: draft
            )
        case .submissionNudge(let daysLate, let vessel, let referenceNumber):
            SubmissionNudgeView(
                daysLate: daysLate,
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                draft: draft
            )
        default:
            fatalError("vesselAndTripDestination received an unhandled route: \(route)")
        }
    }

    /// Port selection/confirmation through to gear selection and measurements.
    @ViewBuilder
    private func portAndGearDestination(for route: CatchRecordRoute) -> some View {
        switch route {
        case .addPort(let vessel, let referenceNumber, let returnPhase):
            AddPortView(
                vessel: vessel,
                referenceNumber: referenceNumber,
                returnPhase: returnPhase,
                router: router,
                portSearch: portSearch,
                favouritePorts: favouritePorts
            )
        case .selectPort(let phase, let vessel, let referenceNumber):
            SelectPortView(
                phase: phase,
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouritePorts: favouritePorts,
                favouriteGears: favouriteGears,
                draft: draft
            )
        case .selectGear(let vessel, let referenceNumber):
            SelectGearView(
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouriteGears: favouriteGears,
                draft: draft
            )
        case .addGear(let vessel, let referenceNumber):
            AddGearView(
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                gearSearch: gearSearch,
                favouriteGears: favouriteGears
            )
        case .removeGear(let vessel, let referenceNumber):
            RemoveGearView(
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouriteGears: favouriteGears,
                draft: draft
            )
        case .gearMeasurements(let gear, let vessel, let referenceNumber):
            GearMeasurementsView(
                gear: gear,
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouriteGears: favouriteGears,
                draft: draft
            )
        default:
            fatalError("portAndGearDestination received an unhandled route: \(route)")
        }
    }

    /// Statistical-area capture through to per-gear species weights and removal.
    @ViewBuilder
    private func speciesDestination(for route: CatchRecordRoute) -> some View {
        switch route {
        case .catchLocation(let gear, let vessel, let referenceNumber):
            CatchLocationView(
                gear: gear,
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouriteSpecies: favouriteSpecies,
                draft: draft
            )
        case .catchLocationNearestAreas(let gear, let vessel, let referenceNumber):
            CatchLocationNearestAreasView(
                gear: gear,
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouriteSpecies: favouriteSpecies,
                draft: draft
            )
        case .catchLocationManualEntry(let gear, let vessel, let referenceNumber):
            CatchLocationManualEntryView(
                gear: gear,
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouriteSpecies: favouriteSpecies,
                draft: draft
            )
        case .recordSpeciesWeights(let gear, let vessel, let referenceNumber):
            RecordSpeciesWeightsView(
                gear: gear,
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouriteSpecies: favouriteSpecies,
                draft: draft
            )
        case .addSpecies(let gear, let vessel, let referenceNumber, let returnPhase, let context):
            AddSpeciesView(
                gear: gear,
                vessel: vessel,
                referenceNumber: referenceNumber,
                returnPhase: returnPhase,
                context: context,
                router: router,
                speciesSearch: speciesSearch,
                favouriteSpecies: favouriteSpecies
            )
        case .removeSpecies(let gear, let vessel, let referenceNumber):
            RemoveSpeciesView(
                gear: gear,
                vessel: vessel,
                referenceNumber: referenceNumber,
                router: router,
                favouriteSpecies: favouriteSpecies,
                draft: draft
            )
        default:
            fatalError("speciesDestination received an unhandled route: \(route)")
        }
    }

    /// Landing/storage questions through to final submission and success.
    @ViewBuilder
    private func landingAndSubmissionDestination(for route: CatchRecordRoute) -> some View {
        switch route {
        case .landingStorage(let referenceNumber):
            LandingStorageView(referenceNumber: referenceNumber, router: router, draft: draft)
        case .landingStorageSpecies(let referenceNumber):
            LandingStorageSpeciesView(
                referenceNumber: referenceNumber,
                router: router,
                favouriteSpecies: favouriteSpecies,
                draft: draft
            )
        case .checkYourAnswers(let referenceNumber):
            CheckYourAnswersView(referenceNumber: referenceNumber, router: router, draft: draft, submissionQueue: submissionQueue)
        case .submissionSuccess(let referenceNumber, let receipt):
            SubmissionSuccessView(referenceNumber: referenceNumber, receipt: receipt, router: router)
        case .submissionSaved(let referenceNumber):
            SubmissionSavedView(referenceNumber: referenceNumber, router: router)
        default:
            fatalError("landingAndSubmissionDestination received an unhandled route: \(route)")
        }
    }
}

#Preview("English") {
    CatchRecordHostView()
        .environment(AppLanguageStore.preview)
        .environment(AppTabRouter())
}

#Preview("Welsh") {
    CatchRecordHostView()
        .environment({
            let store = AppLanguageStore.preview
            store.language = .welsh
            return store
        }())
        .environment(AppTabRouter())
}

#Preview("Max Dynamic Type") {
    CatchRecordHostView()
        .environment(AppLanguageStore.preview)
        .environment(\.dynamicTypeSize, .accessibility5)
        .environment(AppTabRouter())
}
