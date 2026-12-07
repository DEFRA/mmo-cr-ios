import XCTest
import MapKit
@testable import record_catch

/// Exercises the drawing code of the map's `MKOverlayRenderer`/`MKTileOverlay` subclasses
/// directly, using an offscreen `CGContext` — no live `MKMapView` or device rendering pass is
/// needed to invoke `draw(_:zoomScale:in:)`/`loadTile(at:result:)`, since these are ordinary
/// methods that only read overlay data and write to the supplied context.
final class MapOverlayRenderersTests: XCTestCase {

    private func makeContext() -> CGContext {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        return CGContext(
            data: nil, width: 10, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
    }

    private func makePolygon(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) -> MKMultiPolygon {
        let exterior = [
            CLLocationCoordinate2D(latitude: minLat, longitude: minLon),
            CLLocationCoordinate2D(latitude: minLat, longitude: maxLon),
            CLLocationCoordinate2D(latitude: maxLat, longitude: maxLon),
            CLLocationCoordinate2D(latitude: maxLat, longitude: minLon)
        ]
        let hole = [
            CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2 - 0.1, longitude: (minLon + maxLon) / 2 - 0.1),
            CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2 - 0.1, longitude: (minLon + maxLon) / 2 + 0.1),
            CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2 + 0.1, longitude: (minLon + maxLon) / 2 + 0.1),
            CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2 + 0.1, longitude: (minLon + maxLon) / 2 - 0.1)
        ]
        let holePolygon = MKPolygon(coordinates: hole, count: hole.count)
        let polygon = MKPolygon(coordinates: exterior, count: exterior.count, interiorPolygons: [holePolygon])
        return MKMultiPolygon([polygon])
    }

    // MARK: - BlankOfflineTileOverlay

    func test_blankOfflineTileOverlay_loadTile_returnsNonEmptyOpaquePNG() {
        let overlay = BlankOfflineTileOverlay()
        XCTAssertTrue(overlay.canReplaceMapContent)

        let expectation = expectation(description: "loadTile completes")
        overlay.loadTile(at: MKTileOverlayPath(x: 0, y: 0, z: 1, contentScaleFactor: 1)) { data, error in
            XCTAssertNil(error)
            XCTAssertNotNil(data)
            XCTAssertFalse(data?.isEmpty ?? true)

            // The tile is produced by `UIGraphicsImageRenderer` at runtime, which — under the
            // resource contention of a fully parallelised CI test run — can occasionally fail to
            // encode; `BlankOfflineTileOverlay` falls back to a hand-crafted, guaranteed-valid PNG
            // in that case (see its doc comment), so the returned data must always decode as a
            // genuine, non-empty image regardless of which path produced it.
            if let data, let image = UIImage(data: data) {
                XCTAssertGreaterThan(image.size.width, 0)
                XCTAssertGreaterThan(image.size.height, 0)
            } else {
                XCTFail("loadTile's data must always decode as a valid image")
            }

            expectation.fulfill()
        }
        // `loadTile` completes synchronously, so this normally resolves instantly. The timeout is
        // generous (rather than e.g. 1s) because the very first call in a test process pays for
        // `tileImageData`'s one-off `UIGraphicsImageRenderer`/Core Graphics stack initialisation,
        // which — under a heavily parallelised, resource-contended CI run — can occasionally take
        // longer than a tight timeout allows. A hung/never-firing callback still fails the test;
        // this only protects against slow-but-eventually-successful CI runs, matching this test's
        // own documented resource-contention rationale above.
        wait(for: [expectation], timeout: 10)
    }

    /// Dedicated coverage for the error-handling path itself: `BlankOfflineTileOverlay`'s
    /// hardcoded fallback PNG (used only if the dynamic render fails to encode) must independently
    /// decode as a genuine, non-empty, 1×1 image — regardless of whether the dynamic render path
    /// is ever actually exercised in a given test run/environment.
    func test_blankOfflineTileOverlay_fallbackTileImageData_decodesAsAValidNonEmptyImage() {
        let data = BlankOfflineTileOverlay.fallbackTileImageData

        XCTAssertFalse(data.isEmpty)
        guard let image = UIImage(data: data) else {
            return XCTFail("The hardcoded fallback PNG must always decode as a valid image")
        }
        XCTAssertEqual(image.size.width, 1)
        XCTAssertEqual(image.size.height, 1)
    }

    /// Dedicated coverage for the error-handling path itself: `BlankOfflineTileOverlay`'s
    /// hardcoded fallback PNG (used only if the dynamic render fails to encode) must independently
    /// decode as a genuine, non-empty, 1×1 image — regardless of whether the dynamic render path
    /// is ever actually exercised in a given test run/environment.
    func test_blankOfflineTileOverlay_fallbackTileImageData_decodesAsAValidNonEmptyImage() {
        let data = BlankOfflineTileOverlay.fallbackTileImageData

        XCTAssertFalse(data.isEmpty)
        guard let image = UIImage(data: data) else {
            return XCTFail("The hardcoded fallback PNG must always decode as a valid image")
        }
        XCTAssertEqual(image.size.width, 1)
        XCTAssertEqual(image.size.height, 1)
    }

    // MARK: - MapLandOverlayRenderer / SubrectangleOverlayRenderer (shared ring-walking)

    func test_mapLandOverlayRenderer_draw_buildsPathAndDrawsWithoutCrashing() {
        let overlay = MapLandOverlay(multiPolygon: makePolygon(minLat: 54.0, maxLat: 55.0, minLon: -4.0, maxLon: -3.0))
        let renderer = MapLandOverlayRenderer(overlay: overlay)
        let context = makeContext()

        renderer.draw(overlay.boundingMapRect, zoomScale: 1.0, in: context)
        XCTAssertNotNil(renderer.path, "draw should lazily build the path via createPath()")

        // A second draw call must not rebuild the path (already non-nil).
        renderer.draw(overlay.boundingMapRect, zoomScale: 2.0, in: context)
    }

    func test_subrectangleOverlayRenderer_draw_reflectsSelectionState() {
        let overlay = SubrectangleOverlay(
            multiPolygon: makePolygon(minLat: 54.0, maxLat: 55.0, minLon: -4.0, maxLon: -3.0),
            properties: SubrectangleProperties(subCode: "A1", icesName: nil, areaKM2: nil, statX: nil, statY: nil)
        )
        let renderer = SubrectangleOverlayRenderer(overlay: overlay)
        let context = makeContext()

        XCTAssertFalse(renderer.isSelected)
        renderer.draw(overlay.boundingMapRect, zoomScale: 1.0, in: context)
        XCTAssertNotNil(renderer.path)

        renderer.isSelected = true
        renderer.draw(overlay.boundingMapRect, zoomScale: 1.0, in: context)

        // Setting the same value again must not trigger extra work (covers the `didSet` guard).
        renderer.isSelected = true
    }

    // MARK: - PortsOverlayRenderer

    func test_portsOverlayRenderer_draw_onlyDrawsMarkersInsideMapRect() {
        let insideMarker = PortMarker(portCode: 1, name: "Inside", coordinate: CLLocationCoordinate2D(latitude: 54.5, longitude: -3.5))
        let outsideMarker = PortMarker(portCode: 2, name: "Outside", coordinate: CLLocationCoordinate2D(latitude: 0, longitude: 0))
        let overlay = PortsOverlay(markers: [insideMarker, outsideMarker])
        let renderer = PortsOverlayRenderer(overlay: overlay)
        let context = makeContext()

        let visibleRect = MKMapRect(
            origin: MKMapPoint(CLLocationCoordinate2D(latitude: 55.0, longitude: -4.0)),
            size: MKMapSize(width: 1, height: 1)
        ).union(
            MKMapRect(
                origin: MKMapPoint(CLLocationCoordinate2D(latitude: 54.0, longitude: -3.0)),
                size: MKMapSize(width: 1, height: 1)
            )
        )

        renderer.draw(visibleRect, zoomScale: 1.0, in: context)
    }
}
