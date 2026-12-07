import MapKit
import UIKit

/// A minimal, fully offline base-map tile overlay.
///
/// Synthesises a single solid-colour tile image **in memory** for every tile request — it never
/// performs a network request (no `URLSession`, no remote `url(forTilePath:)`), and setting
/// `canReplaceMapContent = true` tells MapKit to skip fetching Apple's own base-map tiles
/// entirely. This is what guarantees the map works with no connectivity: there is nothing
/// underneath the app's own GeoJSON-derived layers that could ever need the network.
final class BlankOfflineTileOverlay: MKTileOverlay {

    /// The sea backdrop. The land, subrectangle and port layers are drawn on top of this by their
    /// own renderers.
    private static let backgroundColor = MapColorPalette.sea

    /// A minimal, hand-encoded 1×1 opaque white PNG (no filter, uncompressed-then-deflated RGB
    /// pixel — no `UIGraphicsImageRenderer`/`CoreGraphics` involved in producing these bytes).
    ///
    /// `tileImageData` below renders the tile dynamically so the colour always matches
    /// `MapColorPalette.sea`. That rendering path depends on the platform's graphics stack being
    /// available, which — on a heavily loaded CI simulator or a genuinely memory-constrained
    /// device — can occasionally fail to encode (`UIImage.pngData()` returning `nil`). Falling
    /// back to an empty `Data()` in that case would silently hand MapKit a broken tile with no
    /// error raised anywhere, which breaks the "nothing underneath ever needs the network, and the
    /// map is never left blank offline" guarantee this type exists to provide. This constant is
    /// the guaranteed-valid fallback used only on that rare failure path (see `tileImageData`).
    /// Not `private` so it can be asserted on directly as a dedicated unit (its bytes are an
    /// error-handling-critical path — see the testing instructions on 100% coverage there).
    static let fallbackTileImageData = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mP4//8/AAX+Av4zEpUUAAAAAElFTkSuQmCC"
    )!

    private static let tileImageData: Data = {
        let size = CGSize(width: 1, height: 1)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            backgroundColor.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        guard let data = image.pngData(), !data.isEmpty else {
            OfflineMapLogger.logTileRenderFallback()
            return fallbackTileImageData
        }
        return data
    }()

    init() {
        // `urlTemplate: nil` — there is deliberately no remote tile source at all.
        super.init(urlTemplate: nil)
        canReplaceMapContent = true
    }

    override func loadTile(at _: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        // Synchronous, in-memory only — never touches the network.
        result(Self.tileImageData, nil)
    }
}
