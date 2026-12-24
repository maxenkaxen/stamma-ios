import CoreLocation
import XCTest
@testable import Stamma

final class HomewardTests: XCTestCase {
    func testFromHanoiOperaHouseToHoanKiem() {
        let opera = CLLocationCoordinate2D(latitude: 21.02432, longitude: 105.85740)
        let lake = CLLocationCoordinate2D(latitude: 21.03140, longitude: 105.85250)
        let meters = Way.distance(from: opera, to: lake)
        XCTAssertGreaterThan(meters, 850)
        XCTAssertLessThan(meters, 1050)
        XCTAssertEqual(Way.distance(from: lake, to: opera), meters, accuracy: 0.001)
        XCTAssertEqual(Way.distance(from: lake, to: lake), 0)
        XCTAssertEqual(Way.bearing(from: opera, to: lake), 327, accuracy: 1)
    }

    func testCardinalDirections() {
        let origin = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let north = CLLocationCoordinate2D(latitude: 1, longitude: 0)
        let east = CLLocationCoordinate2D(latitude: 0, longitude: 1)
        let south = CLLocationCoordinate2D(latitude: -1, longitude: 0)
        let west = CLLocationCoordinate2D(latitude: 0, longitude: -1)
        XCTAssertEqual(Way.bearing(from: origin, to: north), 0, accuracy: 0.001)
        XCTAssertEqual(Way.bearing(from: origin, to: east), 90, accuracy: 0.001)
        XCTAssertEqual(Way.bearing(from: origin, to: south), 180, accuracy: 0.001)
        XCTAssertEqual(Way.bearing(from: origin, to: west), 270, accuracy: 0.001)
    }

    func testShortestTurnAcrossNorth() {
        XCTAssertEqual(Way.turn(359, to: 0), 1)
        XCTAssertEqual(Way.turn(0, to: 359), -1)
        XCTAssertEqual(Way.turn(350, to: 10), 20)
        XCTAssertEqual(Way.turn(10, to: 350), -20)
        XCTAssertEqual(Way.turn(721, to: -1), -2)
        XCTAssertEqual(Way.turn(180, to: 180), 0)
        XCTAssertEqual(abs(Way.turn(0, to: 180)), 180)
    }

    func testNeedleCrossesNorthAndSettles() {
        for rate in [30, 60, 120] {
            var needle = NeedleMotion(angle: 359, form: 1)
            var furthest: Double = 0
            for frame in 0...rate {
                needle.advance(to: Double(frame) / Double(rate), target: 0, goal: 1)
                let travel = Way.turn(359, to: needle.angle)
                XCTAssertGreaterThanOrEqual(travel, 0)
                furthest = max(furthest, travel)
                if needle.still(at: 0, form: 1) { break }
            }
            XCTAssertGreaterThan(furthest, 1)
            XCTAssertLessThan(furthest, 1.5)
            XCTAssertTrue(needle.still(at: 0, form: 1))
        }
    }

    func testArrivalFoldsNeedleBeforeOneLap() {
        var needle = NeedleMotion(angle: 35, form: 1)
        for frame in 0...180 {
            needle.advance(to: Double(frame) / 60, target: 90, goal: -1)
            if needle.form > -1 { XCTAssertEqual(needle.lap, 0) }
            if frame == 90 {
                XCTAssertGreaterThan(needle.lap, 0)
                XCTAssertLessThan(needle.lap, 1)
            }
        }
        XCTAssertEqual(needle.lap, 1)
        XCTAssertTrue(needle.still(at: 90, form: -1))
    }

    func testWalkingTimeIncludesDetour() {
        XCTAssertEqual(Way.minutes(0), 1)
        XCTAssertEqual(Way.minutes(40), 1)
        XCTAssertEqual(Way.minutes(640), 10)
        XCTAssertEqual(Way.minutes(800), 13)
        XCTAssertEqual(Way.minutes(1200), 20)
    }

    func testSwedishDistances() {
        XCTAssertEqual(Way.text(78), "80 m")
        XCTAssertEqual(Way.text(644), "640 m")
        XCTAssertEqual(Way.text(645), "650 m")
        XCTAssertEqual(Way.text(995), "1,0 km")
        XCTAssertEqual(Way.text(1230), "1,2 km")
        XCTAssertEqual(Way.text(10_000), "10 km")
        XCTAssertEqual(Way.text(13_800), "14 km")
    }

    func testDirectionsInWords() {
        XCTAssertEqual(Way.words(0), "Rakt fram")
        XCTAssertEqual(Way.words(-12), "Rakt fram")
        XCTAssertEqual(Way.words(12), "Rakt fram")
        XCTAssertEqual(Way.words(35), "Snett åt höger")
        XCTAssertEqual(Way.words(90), "Åt höger")
        XCTAssertEqual(Way.words(135), "Snett bakåt åt höger")
        XCTAssertEqual(Way.words(180), "Bakom dig")
        XCTAssertEqual(Way.words(-180), "Bakom dig")
        XCTAssertEqual(Way.words(-135), "Snett bakåt åt vänster")
        XCTAssertEqual(Way.words(-90), "Åt vänster")
        XCTAssertEqual(Way.words(-35), "Snett åt vänster")
    }

    @MainActor
    func testDemoCompass() async throws {
        let compass = Compass(demo: true)
        compass.start()
        var home = try XCTUnwrap(compass.home)
        let here = try XCTUnwrap(compass.here).coordinate
        let heading = try XCTUnwrap(compass.heading)
        XCTAssertEqual(home.name, "Hotellet")
        XCTAssertEqual(Way.distance(from: here, to: home.coordinate), 640, accuracy: 0.1)
        let bearing = Way.bearing(from: here, to: home.coordinate)
        XCTAssertEqual(Way.turn(heading, to: bearing), 35, accuracy: 0.001)

        home.name = "Vandrarhemmet"
        compass.save(home)
        compass.saveHere()
        let saved = try XCTUnwrap(compass.home)
        XCTAssertEqual(saved.name, home.name)
        XCTAssertEqual(Way.distance(from: here, to: saved.coordinate), 0)
        compass.save(nil)
        XCTAssertNil(compass.home)
        compass.stop()
        XCTAssertNil(compass.here)
        XCTAssertNil(compass.heading)
    }
}
