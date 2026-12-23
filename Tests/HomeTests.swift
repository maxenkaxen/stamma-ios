import XCTest
@testable import Stamma

@MainActor
final class HomeTests: XCTestCase {
    func testWakePacket() throws {
        let packet = try XCTUnwrap(WakeSignal.packet("02:00:00:00:00:0a"))
        XCTAssertEqual(packet.count, 102)
        XCTAssertEqual(Array(packet.prefix(12)), [255, 255, 255, 255, 255, 255, 2, 0, 0, 0, 0, 10])
        XCTAssertEqual(Array(packet.suffix(6)), [2, 0, 0, 0, 0, 10])
        XCTAssertNil(WakeSignal.packet("02:00:00"))
        XCTAssertNil(WakeSignal.packet("hej"))
    }

    func testFromServer() throws {
        let json = #"{"dator":{"ip":"192.0.2.10","mac":"02:00:00:00:00:01","vaken":true},"tv":{"ip":null,"mac":null,"vaken":false},"visar":"dator","finns":true}"#
        var home = try JSONDecoder().decode(HomeState.self, from: Data(json.utf8))
        XCTAssertEqual(home.visar, .dator)
        // En tv vi inte känner till kan ändå ta emot bilden. En känd som sover ska väckas först.
        XCTAssertTrue(home.ready(.tv))
        home.tv.mac = "02:00:00:00:00:02"
        XCTAssertFalse(home.ready(.tv))
        home.tv.vaken = true
        XCTAssertTrue(home.ready(.tv))
        home.dator.vaken = false
        XCTAssertFalse(home.ready(.tv))
    }

    /// Bubblan ska börja och sluta exakt på skärmarna, och aldrig hoppa däremellan.
    func testBubblePath() {
        let from = CGRect(x: 28, y: 70, width: 104, height: 60)
        let hover = CGRect(x: 100, y: 350, width: 200, height: 200)
        let to = CGRect(x: 149, y: 64, width: 121, height: 68)
        func pose(_ t: Double) -> FlyingBubble.Pose { FlyingBubble.pose(t, from: from, hover: hover, to: to) }
        XCTAssertEqual(pose(0).center.x, from.midX, accuracy: 0.01)
        XCTAssertEqual(pose(0).size.width, from.width, accuracy: 0.01)
        XCTAssertEqual(pose(1).round, 100, accuracy: 0.01)
        XCTAssertEqual(pose(2).center.y, to.midY, accuracy: 0.01)
        XCTAssertEqual(pose(2).size.height, to.height, accuracy: 0.01)
        var last = pose(0)
        for i in 1...400 {
            let next = pose(Double(i) / 200)
            XCTAssertLessThan(hypot(next.center.x - last.center.x, next.center.y - last.center.y), 8)
            XCTAssertLessThan(abs(next.size.width - last.size.width), 8)
            last = next
        }
    }
}
