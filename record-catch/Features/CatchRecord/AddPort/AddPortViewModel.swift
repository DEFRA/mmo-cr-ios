import Foundation

/// View model for the Add-port screen (type-to-search, save to favourites).
///
/// UI-shaped but backed by stubbed, API-shaped providers (see ADR-0004). On a valid selection it
/// adds the port to the user's favourites, then routes back to the correct select screen.
@MainActor
@Observable
final class AddPortViewModel {

    /// Selected vessel name, shown in the header ("Add port to vessel <VESSEL>").
    let vessel: String
    /// Display-only placeholder reference number shown at the top of the screen.
    let referenceNumber: String
    /// Which select screen to return to after saving (`nil` = first-time entry → departure).
    let returnPhase: SelectPortPhase?

    /// The current search text.
    var query: String = ""
    /// The port name selected from the results list (nil until one is chosen).
    var selectedName: String?
    /// Number of "Save and continue" attempts. A monotonic counter rather than a `Bool` so the
    /// shared `SearchDropdownField` can re-announce its error to VoiceOver on every attempt — the
    /// `false → true` edge of a flag fires only once, leaving a VoiceOver user with silence on a
    /// second blank submit.
    private(set) var submitAttempt = 0
    /// Whether a submit has been attempted, derived from `submitAttempt` so every existing call
    /// site and test keeps working unchanged.
    var didAttemptSubmit: Bool { submitAttempt > 0 }
    private(set) var isSaving = false
    /// Set when saving to favourites fails, so the view can surface a recoverable error.
    private(set) var saveFailed = false

    /// Ports available to the search field, loaded from the ports provider (includes coordinates
    /// for later use once a catch record needs them — see `PortOption.coordinate`).
    private(set) var ports: [PortOption] = []

    /// Port names available to the search field, derived from `ports`.
    var portNames: [String] { ports.map(\.name) }

    private let router: CatchRecordRouter
    private let portSearch: PortSearchProviding
    private let favouritePorts: FavouritePortsProviding

    init(
        vessel: String,
        referenceNumber: String,
        returnPhase: SelectPortPhase?,
        router: CatchRecordRouter,
        portSearch: PortSearchProviding = BundledPortSearchProvider(),
        favouritePorts: FavouritePortsProviding = StubFavouritePortsProvider()
    ) {
        self.vessel = vessel
        self.referenceNumber = referenceNumber
        self.returnPhase = returnPhase
        self.router = router
        self.portSearch = portSearch
        self.favouritePorts = favouritePorts
    }

    /// The selected `PortOption`, if the user has chosen one from the list. Matched against the
    /// loaded `ports` (by name) so the saved favourite carries its real coordinate; falls back to
    /// a coordinate-less option if the loaded list doesn't (yet) contain a match.
    var selectedPort: PortOption? {
        guard let selectedName else { return nil }
        return ports.first { $0.name == selectedName } ?? PortOption(name: selectedName)
    }

    /// String Catalog key for this screen's H1, matching which port is being added. `nil`
    /// `returnPhase` (first-time entry, no favourites yet) reads as departure — mirrors
    /// `completionRoute`'s own treatment of `nil`.
    var headingKey: String {
        returnPhase == .return ? "catchRecord.addPort.return.heading" : "catchRecord.addPort.heading"
    }

    /// Current validation message, once a submit has been attempted.
    var validationMessage: ValidationMessage? {
        guard didAttemptSubmit else { return nil }
        return AddPortValidation.message(query: query, selectedPort: selectedPort, returnPhase: returnPhase)
    }

    /// The route to push after a successful save. Pure and independent of async work, so it is
    /// unit-testable directly.
    ///
    /// First-time entry (`returnPhase == nil`, no favourites yet) always continues straight to the
    /// departure select screen — there is no "Was `<port>` your departure and return port?"
    /// confirmation step (removed to match the approved design: a user whose trip left from and
    /// returned to the same port picks it again on the return select screen). Returning from an
    /// existing select screen (`returnPhase` set) keeps the previous behaviour and routes straight
    /// back to that screen.
    var completionRoute: CatchRecordRoute {
        guard let returnPhase else {
            return .selectPort(phase: .departure, vessel: vessel, referenceNumber: referenceNumber)
        }
        return .selectPort(phase: returnPhase, vessel: vessel, referenceNumber: referenceNumber)
    }

    /// Loads the searchable port list up front so the field can filter locally. Failures leave the
    /// list empty (the search simply returns no results) rather than blocking the screen.
    func loadPorts() async {
        ports = (try? await portSearch.allPorts()) ?? []
    }

    /// Validates, adds the selected port to favourites, and routes to the correct select screen.
    func submit() async {
        submitAttempt += 1
        saveFailed = false
        guard AddPortValidation.message(query: query, selectedPort: selectedPort) == nil,
              let port = selectedPort else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await favouritePorts.addFavourite(port)
            router.push(completionRoute)
        } catch {
            saveFailed = true
        }
    }
}
