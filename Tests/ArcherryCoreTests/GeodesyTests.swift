import XCTest
@testable import ArcherryCore

final class GeodesyTests: XCTestCase {

    func testLocalFrameRoundTripsOverAKilometre() {
        let origin = GeoPoint(latitude: 37.7749, longitude: -122.4194, altitude: 12)
        let plane = LocalTangentPlane(origin: origin)

        for local in [Vec3(0, 0, 0), Vec3(100, 250, 3), Vec3(-1000, 500, -25), Vec3(1000, -1000, 0)] {
            let geo = plane.toGeodetic(local)
            let back = plane.toLocal(geo)
            XCTAssertEqual(back.distance(to: local), 0, accuracy: 0.01,
                           "round trip failed for \(local)")
        }
    }

    func testOriginMapsToZero() {
        let origin = GeoPoint(latitude: 51.5, longitude: -0.12, altitude: 30)
        let plane = LocalTangentPlane(origin: origin)
        let local = plane.toLocal(origin)
        XCTAssertEqual(local.length, 0, accuracy: 1e-9)
    }

    func testLocalFrameAxesPointEastAndNorth() {
        let origin = GeoPoint(latitude: 0, longitude: 0)
        let plane = LocalTangentPlane(origin: origin)

        let north = plane.toLocal(GeoPoint(latitude: 0.001, longitude: 0))
        XCTAssertGreaterThan(north.y, 100)
        XCTAssertEqual(north.x, 0, accuracy: 1e-9)

        let east = plane.toLocal(GeoPoint(latitude: 0, longitude: 0.001))
        XCTAssertGreaterThan(east.x, 100)
        XCTAssertEqual(east.y, 0, accuracy: 1e-9)
    }

    func testLocalFrameAgreesWithHaversineOverShortDistances() {
        let origin = GeoPoint(latitude: 45.0, longitude: 8.0)
        let plane = LocalTangentPlane(origin: origin)
        let target = plane.toGeodetic(Vec3(300, 400, 0))

        // 300 east, 400 north is a 500 m leg.
        XCTAssertEqual(Bearing.distance(from: origin, to: target), 500, accuracy: 1.0)
    }

    func testDistanceAndBearingAlongAMeridian() {
        let a = GeoPoint(latitude: 0, longitude: 0)
        let b = GeoPoint(latitude: 1, longitude: 0)
        XCTAssertEqual(Bearing.distance(from: a, to: b), 111_195, accuracy: 100)
        XCTAssertEqual(Bearing.initialBearing(from: a, to: b).degrees, 0, accuracy: 1e-6)
    }

    func testBearingDueEastAtTheEquator() {
        let a = GeoPoint(latitude: 0, longitude: 0)
        let b = GeoPoint(latitude: 0, longitude: 1)
        XCTAssertEqual(Bearing.initialBearing(from: a, to: b).degrees, 90, accuracy: 1e-6)
    }

    func testRelativeTurnTakesTheShortWayRound() {
        XCTAssertEqual(Bearing.relativeTurn(from: .degrees(350), to: .degrees(10)).degrees,
                       20, accuracy: 1e-9)
        XCTAssertEqual(Bearing.relativeTurn(from: .degrees(10), to: .degrees(350)).degrees,
                       -20, accuracy: 1e-9)
        XCTAssertEqual(Bearing.relativeTurn(from: .degrees(0), to: .degrees(90)).degrees,
                       90, accuracy: 1e-9)
    }

    func testAngleNormalisation() {
        XCTAssertEqual(Angle.degrees(370).normalizedPositive.degrees, 10, accuracy: 1e-9)
        XCTAssertEqual(Angle.degrees(-10).normalizedPositive.degrees, 350, accuracy: 1e-9)
        XCTAssertEqual(Angle.degrees(190).normalizedSigned.degrees, -170, accuracy: 1e-9)
        XCTAssertEqual(Angle.degrees(-190).normalizedSigned.degrees, 170, accuracy: 1e-9)
    }
}
