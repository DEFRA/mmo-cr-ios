import Foundation

/// Pure, static validation for the Add-port screen.
///
/// Two rules, in GOV.UK priority order (missing → fails another rule):
/// 1. The search field must not be left blank ("Enter the port or closest port you set off
///    from"/"...you returned to" — see `returnPhase`).
/// 2. Once typed, a port must be picked from the results list ("Select a port from the list").
///
/// Mirrors `AddSpeciesValidation`. GOV.UK's "Be specific" guidance warns against reusing one
/// generic message for every failure state, so the blank case gets its own instruction rather
/// than telling a user who has typed nothing to "select from the list".
nonisolated enum AddPortValidation {

    /// Returns the current validation message, or `nil` when a valid port is selected.
    ///
    /// Checks the selection first, rather than the query text: in normal use
    /// `SearchDropdownField` keeps `query` and the selection in lock-step (choosing a result sets
    /// both together), but a valid selection must never be second-guessed by a merely-stale query
    /// value — e.g. a caller (or test) that sets the selection directly.
    ///
    /// - Parameter returnPhase: which port is being added (`nil`/`.departure` → "...set off
    ///   from", `.return` → "...returned to" — mirrors `AddPortViewModel.completionRoute`'s own
    ///   treatment of `nil` as the departure leg), so the blank-field message matches the
    ///   screen's own heading rather than always reading the departure wording.
    static func message(query: String, selectedPort: PortOption?, returnPhase: SelectPortPhase? = nil) -> ValidationMessage? {
        guard selectedPort == nil else { return nil }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return ValidationMessage(returnPhase == .return ? "catchRecord.addPort.return.validation.enter" : "catchRecord.addPort.validation.enter")
        }
        return ValidationMessage("catchRecord.addPort.validation.none")
    }
}

