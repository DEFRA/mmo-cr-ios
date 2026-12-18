//
//  AppTabRouter.swift
//  record-catch
//
//  Tab-selection model for the root `TabView` (see ADR-0006, amended 2026-12 for the "Home tab
//  always returns Home" behaviour). Deliberately free of any View types so it stays trivially
//  unit-testable and can be seeded from launch arguments.
//

import Foundation

/// The three top-level tabs of the app's root `TabView`.
enum AppTab: String, CaseIterable, Hashable {
    case home
    case notifications
    case settings
}

/// Owns the currently-selected root tab.
///
/// Injected once (via `.environment(_:)`) at the app root and bound to `RootTabView`'s
/// `TabView(selection:)`. Kept separate from `CatchRecordRouter` (ADR-0003), which continues to
/// own only the in-journey navigation stack nested inside the Home tab.
@MainActor
@Observable
final class AppTabRouter {

    var selection: AppTab

    /// Incremented every time the user taps the Home tab bar item -- whether switching to it from
    /// another tab, or re-tapping it while it is already selected (ADR-0006 amendment: "the Home
    /// tab always goes to the Home screen").
    ///
    /// A plain `selection` change is not enough to drive this: SwiftUI's `onChange(of:)` only
    /// fires when the observed value actually changes, so re-tapping the already-selected Home
    /// tab (`selection` staying `.home`) would otherwise be silently ignored. `CatchRecordHostView`
    /// observes this token (not `selection`) to decide when to pop its journey stack back to Home.
    private(set) var homeTabTapToken = 0

    init(selection: AppTab = .home) {
        self.selection = selection
    }

    /// Selects the Home tab, always signalling "return to Home" via `homeTabTapToken` -- call this
    /// from the Home tab bar item's tap, in place of assigning `selection` directly, so every tap
    /// (not just a tab *change*) is observable.
    func selectHome() {
        selection = .home
        homeTabTapToken += 1
    }

    /// Resets `selection` to `.home` without incrementing `homeTabTapToken` -- call this when the
    /// app itself navigates to Home programmatically (e.g. `RecordCatchApp`'s arrival at the
    /// signed-in Home phase: cold launch already signed in, a fresh sign-in, or an app-lock
    /// unlock), as opposed to the user tapping the Home tab bar item (`selectHome()` above), which
    /// also drives the "re-tap scrolls to top" signal via `homeTabTapToken`. Without this, a
    /// freshly-signed-in user could silently land on whatever tab was selected before a previous
    /// sign-out (e.g. Settings) instead of Home.
    func resetToHome() {
        selection = .home
    }
}
