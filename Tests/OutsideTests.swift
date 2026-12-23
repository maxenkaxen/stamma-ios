import SwiftUI
import XCTest
@testable import Stamma

/// Widgetar, dela-knappen och mappen de delar med appen.
@MainActor
final class OutsideTests: XCTestCase {
    func testLoginCode() {
        XCTAssertEqual(ClaudeAccount.code(in: "  abc_DEF-123#prov-4567\n"), "abc_DEF-123#prov-4567")
        XCTAssertNil(ClaudeAccount.code(in: "abc_DEF-123"))
        XCTAssertNil(ClaudeAccount.code(in: "abc_DEF-123#prov 4567"))
        XCTAssertNotNil(DocText.safeURL(ClaudeAccount.link))
        XCTAssertNil(DocText.safeURL("stamma://koppla?kod=123456"))
    }

    func testFolderNameSurvivesSigning() {
        let mine = "group.se.stamma.app"
        XCTAssertEqual(Common.names([], []), [mine])
        XCTAssertEqual(Common.names([mine + ".ABC123", "group.annan"], [[mine + ".ABC123"], [mine + ".ABC123"]]), [mine + ".ABC123", mine])
        // Bara den som alla delar går att använda för att nå varandra.
        XCTAssertEqual(Common.names([mine, mine + ".X"], [[mine + ".X"]]).first, mine + ".X")
        XCTAssertEqual(Common.names(["group.se.stamma.apparat"], []), [mine])
    }

    func testListCard() throws {
        let list = try XCTUnwrap(Board.demo.list)
        XCTAssertEqual(list.rows.count, 6)
        XCTAssertEqual(list.sorted.map(\.label), ["Laddare till telefonen", "Regnjacka", "Skriv ut biljetterna", "Tandborste", "Pass", "Reseförsäkring"])
        let twice = ListCard(id: "a", threadId: "a", title: "Köp", text: "# Köp\n- [ ] Mjölk\n- [x] **Mjölk**\n- [ ] Mjölk", version: 1)
        XCTAssertEqual(twice.rows.map(\.tick.nth), [0, 0, 1])
        XCTAssertEqual(DocText.apply([twice.rows[2].tick], to: twice.text), "# Köp\n- [ ] Mjölk\n- [x] **Mjölk**\n- [x] Mjölk")
    }

    func testBoardFromServer() throws {
        let json = #"{"kort":{"id":"lugnt","sort":"lugnt","trad":"allt","namn":"Duet","symbol":"checkmark","rubrik":"Inget väntar på dig","text":"","val":[]},"sedan":[],"fler":0,"lista":{"id":"a.b","threadId":"a","title":"Packlista","text":"- [ ] Pass","version":4}}"#
        let now = try JSONDecoder().decode(RightNow.self, from: Data(json.utf8))
        let board = Board(now: now, list: Board.demo.list, at: 1)
        XCTAssertEqual(try JSONDecoder().decode(Board.self, from: JSONEncoder().encode(board)), board)
    }

    func testParcelBody() throws {
        let body = Parcel.body(id: "d1", text: "Läs", pieces: [(name: "a.jpg", picture: true, data: Data([1])), (name: "b.pdf", picture: false, data: Data([2]))])
        XCTAssertEqual(body["clientId"] as? String, "d1")
        XCTAssertEqual(body["images"] as? [String], ["data:image/jpeg;base64,AQ=="])
        XCTAssertEqual(body["files"] as? [[String: String]], [["name": "b.pdf", "data": "Ag=="]])
        XCTAssertNil(Parcel.body(id: "d1", text: "Läs", pieces: [])["images"])
    }

    /// Storlekarna på en vanlig iPhone. Bilderna hamnar bland byggets skärmbilder.
    func testFacesDraw() throws {
        let long = RightNow.Card(id: "s", sort: "svar", trad: "allt", namn: "Duet", symbol: "bubble.left", rubrik: "",
                                 text: String(repeating: "Hotellet är billigare i dag och går att avboka. ", count: 6), val: [.init(titel: "Läst", gor: "last"), .init(titel: "Öppna", gor: "oppna", stark: true)])
        let calm = RightNow.Card(id: "l", sort: "lugnt", trad: "allt", namn: "Duet", symbol: "checkmark", rubrik: "Inget väntar på dig", text: "", val: [])
        let boards = [("fraga", Board.demo),
                      ("svar", Board(now: RightNow(kort: long, sedan: Board.demo.now.sedan, fler: 1), list: nil, at: 0)),
                      ("lugnt", Board(now: RightNow(kort: calm, sedan: Board.demo.now.sedan, fler: 0), list: nil, at: 0)),
                      ("tomt", Board(now: RightNow(kort: calm, sedan: [], fler: 0), list: nil, at: 0))]
        for (name, board) in boards {
            for scheme in [ColorScheme.light, .dark] {
                let view = HStack(spacing: 14) {
                    NowFace(board: board).padding(16).frame(width: 170, height: 170).background(Look.page)
                    NowFace(board: board, wide: true).padding(16).frame(width: 364, height: 170).background(Look.page)
                    ListFace(list: board.list).padding(16).frame(width: 170, height: 170).background(Look.page)
                }
                .padding(14).background(Color.gray).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                try? image.pngData()?.write(to: URL(fileURLWithPath: "/tmp/nu-widget-\(name)-\(scheme == .dark ? "mork" : "ljus").png"))
            }
        }
    }
}
