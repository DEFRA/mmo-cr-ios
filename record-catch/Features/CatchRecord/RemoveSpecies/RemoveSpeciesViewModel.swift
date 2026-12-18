import Foundation

/// View model for the "Remove a species" screen.
///
/// Lists every species currently saved to the user's favourites (see `FavouriteSpeciesProviding`,
/// ADR-0023) — mirrors `RemoveGearViewModel` exactly. Always reachable from "Remove species" on
/// `RecordSpeciesWeightsView` whenever that screen has a favourite-species list to show (the
/// screen only appears once the user has at least one favourite species — see
/// `RecordSpeciesWeightsView`), not gated by whether anything has been saved to this trip's draft
/// yet. Lets the user tick one or more to remove, then "Save and continue" (validated, then
/// confirmed via a destructive confirmation dialog — see `RemoveGearViewModel`, the single-button
/// screen this mirrors). There is no separate "Cancel" step — the navigation bar's back button
/// returns to the weights screen with no changes, same as `RemoveGearView`.
///
/// Removing a species here permanently deletes it from the on-device favourites store (mirrors
/// `RemoveGearViewModel.confirmRemove`), and also takes it out of this trip's already-recorded
/// catch for this gear (`CatchRecordDraft.gearCatches[…].speciesCaught` — see ADR-0011), so the
/// in-progress record never references a favourite that no longer exists.
@MainActor
@Observable
final class RemoveSpeciesViewModel {

    /// The gear whose weights screen this was reached from, threaded onward so the journey can
    /// route back to it (or to Add-species) once removal completes.
    let gear: GearOption
    /// Selected vessel name, threaded onward for the Add-species header when the last species is
    /// removed.
    let vessel: String
    /// Display-only placeholder reference number shown at the top of the screen.
    let referenceNumber: String

    /// The species currently saved to favourites, captured at load time.
    private(set) var species: [SpeciesOption] = []
    /// The ids of the ticked species to remove.
    var selectedIDs: Set<String> = []
    /// String Catalog key for the inline "select at least one" validation error; `nil` hides it.
    private(set) var errorKey: String?
    /// Whether the destructive confirmation dialog is presented, following "Save and continue".
    private(set) var showDeleteConfirmation = false
    /// Set when removing a species from favourites fails, so the view can surface a recoverable
    /// error (mirrors `RemoveGearViewModel.removeFailed`).
    private(set) var removeFailed = false
    /// Set while a confirmed removal is being saved, so the view can disable "Save and continue".
    private(set) var isRemoving = false

    private let router: CatchRecordRouter
    private let favouriteSpecies: FavouriteSpeciesProviding
    /// Shared journey draft; a removed species is also taken out of this gear's already-recorded
    /// catch, if present (see type doc comment).
    private let draft: CatchRecordDraft

    init(
        gear: GearOption,
        vessel: String,
        referenceNumber: String,
        router: CatchRecordRouter,
        favouriteSpecies: FavouriteSpeciesProviding,
        draft: CatchRecordDraft
    ) {
        self.gear = gear
        self.vessel = vessel
        self.referenceNumber = referenceNumber
        self.router = router
        self.favouriteSpecies = favouriteSpecies
        self.draft = draft
    }

    /// Loads the user's favourite species for display. Failures leave the list empty.
    func loadFavourites() async {
        species = (try? await favouriteSpecies.favouriteSpecies()) ?? []
    }

    /// Whether a species is currently ticked for removal.
    func isSelected(_ id: String) -> Bool { selectedIDs.contains(id) }

    /// Toggles a species' ticked state, clearing any validation error once something is ticked.
    func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
        if !selectedIDs.isEmpty {
            errorKey = nil
        }
    }

    /// "Save and continue" tapped: validates a selection was made, then presents the confirmation
    /// dialog. Does not mutate anything yet — that happens on `confirmDelete()`.
    func delete() {
        guard !selectedIDs.isEmpty else {
            errorKey = "catchRecord.species.remove.error"
            return
        }
        errorKey = nil
        showDeleteConfirmation = true
    }

    /// Dismisses the confirmation dialog without making any change.
    func cancelDelete() {
        showDeleteConfirmation = false
    }

    /// Confirms the removal: deletes every ticked species from the on-device favourites store,
    /// takes any of them out of this gear's recorded catch in the current trip's draft, then
    /// routes back to the weights screen — or, if that empties favourites entirely, to the
    /// Add-species screen instead (mirrors `RemoveGearViewModel.confirmRemove`'s own entry-point
    /// rule). A removal failure (e.g. offline) leaves the ticked selection untouched and surfaces
    /// a recoverable error banner, without routing away from this screen.
    func confirmDelete() async {
        showDeleteConfirmation = false
        isRemoving = true
        defer { isRemoving = false }

        do {
            for id in selectedIDs {
                try await favouriteSpecies.removeFavourite(id: id)
            }
        } catch {
            removeFailed = true
            return
        }

        if let index = draft.gearCatchIndex(forGearID: gear.id) {
            draft.gearCatches[index].speciesCaught.removeAll { selectedIDs.contains($0.id) }
        }
        species.removeAll { selectedIDs.contains($0.id) }
        selectedIDs = []
        removeFailed = false

        if species.isEmpty {
            router.push(.addSpecies(
                gear: gear, vessel: vessel, referenceNumber: referenceNumber,
                returnPhase: .recordWeights, context: .addAnother
            ))
        } else {
            router.push(.recordSpeciesWeights(gear: gear, vessel: vessel, referenceNumber: referenceNumber))
        }
    }
}
