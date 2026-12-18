//
//  RevealedContentStyleRenderingTests.swift
//  record-catchTests
//
//  Renders `View.revealedQuestionStyle()` so its body -- the leading-inset padding and the
//  left vertical-rule overlay (hidden from VoiceOver, since it is purely decorative) -- actually
//  executes under test. See `ViewRenderingHarness` and ADR-0016 §5.
//

import XCTest
import SwiftUI
@testable import record_catch

@MainActor
final class RevealedContentStyleRenderingTests: XCTestCase {

    func test_render_appliesRevealedQuestionStyle() {
        ViewRenderingHarness.render(
            Text("Conditionally revealed content")
                .revealedQuestionStyle()
        )
    }
}
