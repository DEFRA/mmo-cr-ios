import Foundation
import OSLog

/// Structured logging for offline map data loading failures.
///
/// A missing/corrupt bundled GeoJSON resource is a packaging/build defect, not user or catch
/// data, so it's safe to log the layer name and error description without redaction — see the
/// [security instructions](../../../.github/instructions/security.instructions.md) on never
/// logging personal data.
enum OfflineMapLogger {

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "uk.gov.defra.catchrecording",
        category: "OfflineMap"
    )

    static func logLoadFailure(layer: String, error: Error) {
        let description = String(describing: error)
        logger.error("Failed to load offline map layer \(layer, privacy: .public): \(description, privacy: .public)")
    }

    /// The base tile is synthesised with `UIGraphicsImageRenderer` at runtime; this almost never
    /// fails, but if the platform's graphics stack can't encode the PNG (e.g. under severe memory
    /// or GPU/WindowServer pressure), falling back to an empty `Data()` would silently hand MapKit
    /// a broken tile with no error raised anywhere — a blank offline map with no diagnostic trail.
    /// Log it so it's visible, even though a hardcoded fallback tile keeps the map itself showing.
    static func logTileRenderFallback() {
        logger.error("BlankOfflineTileOverlay failed to render its tile dynamically; using the built-in fallback PNG")
    }
}
