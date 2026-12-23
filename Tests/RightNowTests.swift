import SwiftUI
import XCTest
@testable import Stamma

@MainActor
final class RightNowTests: XCTestCase {
    private func card(_ sort: String, _ title: String, _ text: String, _ replies: [String] = [], rows: Int = 0) -> RightNow {
        RightNow(kort: .init(id: "a", sort: sort, trad: "allt", namn: "Duet", symbol: "bell", rubrik: title, text: text,
                             val: replies.map { .init(titel: $0, gor: "svara", meddelande: "a", state: $0, stark: $0 == replies.last) }),
                 sedan: (0..<rows).map { .init(id: "\($0)", trad: "allt", symbol: "calendar", sort: "snart", titel: "Fika med Vera på Kajen", under: "i morgon kl. 14:30") }, fler: 0)
    }

    func testFromServer() throws {
        let json = #"{"kort":{"id":"a","sort":"fraga","trad":"b","namn":"Bord","symbol":"hand.raised","rubrik":"Bokar bord","text":"","val":[{"titel":"Nej","gor":"svara","meddelande":"a","state":"no"},{"titel":"Öppna","gor":"oppna","stark":true}]},"sedan":[{"id":"c","trad":"allt","symbol":"calendar","sort":"snart","titel":"Lunch","under":"om 20 min"}],"fler":2}"#
        let now = try JSONDecoder().decode(RightNow.self, from: Data(json.utf8))
        XCTAssertEqual(now.kort.val.map(\.stark), [nil, true])
        XCTAssertEqual(now.sedan.first?.under, "om 20 min")
        XCTAssertFalse(now.working)
    }

    /// iOS visar högst 340 punkter. Bilderna hamnar bland byggets skärmbilder.
    func testFitsAndLooksRight() throws {
        let long = String(repeating: "Det tar ungefär en minut att läsa det här svaret på mobilen. ", count: 7)
        let cases: [(String, RightNow)] = [
            ("fraga", .demo),
            ("svar", card("svar", "", long, ["Läst", "Öppna"], rows: 2)),
            ("val", card("fraga", "Vill du ha en lugnare lördag, eller en utflykt till Tivoli?", "", ["Lugnare lördag", "Utflykt till Tivoli", "Överraska mig"], rows: 1)),
            ("jobbar", card("jobbar", "Söker på webben", "", ["Öppna"])),
            ("lugnt", card("lugnt", "Inget väntar på dig", "", rows: 2)),
            ("fel", .trouble("Jag når inte servern", "Kolla att telefonen har nät och att Tailscale är på.")),
        ]
        for (name, now) in cases {
            for scheme in [ColorScheme.light, .dark] {
                let view = RightNowView(now: now).frame(width: 370).background(scheme == .dark ? Color(white: 0.13) : .white).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertLessThanOrEqual(image.size.height, 340, name)
                try? image.pngData()?.write(to: URL(fileURLWithPath: "/tmp/nu-\(name)-\(scheme == .dark ? "mork" : "ljus").png"))
            }
        }
    }
}
