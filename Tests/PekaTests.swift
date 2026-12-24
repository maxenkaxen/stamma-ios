import SwiftUI
import XCTest
@testable import Stamma

final class PointingTests: XCTestCase {
    private func spot(_ name: String, _ y: Double, _ price: Double? = nil, tips: Bool? = nil) -> MessageData.Spot {
        .init(x: 100, y: y, w: 500, h: 40, text: "En rad", namn: name, pris: price, kr: price.map { $0 / 2800 }, tips: tips)
    }

    private func answer(_ spots: [MessageData.Spot], bild: String = "/api/files/a.jpg", order: String? = nil) -> Message {
        var data = MessageData()
        data.spots = spots
        data.bild = bild
        data.order = order.map { .init(text: $0, valuta: "₫") }
        return Message(id: UUID().uuidString, threadId: "allt", role: "ai", at: 1, text: "", data: data)
    }

    /// Han gissar en ruta. Telefonen har läst var orden står, och priset på samma lutande rad.
    func testRingSitsAroundTheTiltedRow() {
        func line(_ text: String, _ x: Double, _ y: Double, _ to: Double, _ end: Double) -> TextLine {
            TextLine(text: text, left: CGPoint(x: x, y: y), right: CGPoint(x: to, y: end), height: 0.02)
        }
        let lines = [
            line("Phở bò tái", 0.2, 0.20, 0.36, 0.19), line("65.000", 0.72, 0.167, 0.8, 0.162),
            line("Pho ga", 0.2, 0.24, 0.32, 0.2325), line("60.000", 0.72, 0.207, 0.8, 0.202),
            line("Bún chả", 0.2, 0.28, 0.34, 0.271), line("70.000", 0.72, 0.247, 0.8, 0.242),
        ]
        let guess = MessageData.Spot(x: 210, y: 195, w: 580, h: 45, text: "Mild", namn: "Phở gà", pris: 60_000, kr: 22)
        let place = Aim.at(guess, lines, shape: 1)
        XCTAssertEqual(place.middle.x, 0.5, accuracy: 0.01)
        XCTAssertEqual(place.middle.y, 0.221, accuracy: 0.004)
        XCTAssertEqual(place.angle, -0.063, accuracy: 0.01)
        XCTAssertLessThan(place.height, 0.03)
        // Det som inte går att känna igen ligger kvar där han pekade.
        let other = MessageData.Spot(x: 100, y: 700, w: 300, h: 200, text: "Knappen till vänster")
        let kept = Aim.at(other, lines, shape: 1)
        XCTAssertEqual(kept.middle.y, 0.8, accuracy: 0.001)
        XCTAssertEqual(kept.height, 0.2, accuracy: 0.001)
        XCTAssertEqual(kept.angle, 0)
        XCTAssertGreaterThan(Aim.likeness("Đậu hũ chiên sả", "Dau hu chien sa"), 0.99)
        XCTAssertLessThan(Aim.likeness("Phở gà", "60.000"), 0.3)
    }

    func testRingsFollowTheLatestAnswer() {
        let menu = answer([spot("Phở gà", 200, 60_000), spot("Phở bò", 100, 65_000), spot("Bún chả", 300, 70_000), spot("Trà đá", 400, 5_000)], order: "Cho tôi xin {}. Cảm ơn!")
        // Samma rad, mätt lite annorlunda och utan pris.
        let mild = answer([.init(x: 104, y: 203, w: 490, h: 38, text: "Mild", namn: nil, tips: true)], order: "Cho tôi xin {}, không cay.")
        let all = Pointing([menu, mild], in: ["/api/files/a.jpg"])
        XCTAssertEqual(all.spots.map(\.namn), ["Phở bò", "Phở gà", "Bún chả", "Trà đá"])
        XCTAssertEqual(all.spots[1].pris, 60_000)
        XCTAssertEqual(all.spots.filter(all.ringed).map(\.namn), ["Phở gà"])
        XCTAssertEqual(all.order?.text, "Cho tôi xin {}, không cay.")
        XCTAssertTrue(Pointing([menu], in: ["/api/files/en-annan.jpg"]).spots.isEmpty)
        // Ett helt kort utan utpekade rader ska inte ringa in allt.
        XCTAssertTrue(Pointing([menu], in: nil).rings.isEmpty)
        XCTAssertEqual(Pointing([answer([spot("Sedeln", 10)])], in: nil).rings.count, 1)
    }

    func testOrderIsWrittenAndSummed() {
        var basket = Basket()
        let soup = spot("Phở bò tái", 100, 65_000), beer = spot("Bia Hà Nội", 700, 25_000)
        basket.change(soup, by: 1)
        basket.change(beer, by: 1)
        basket.change(beer, by: 1)
        XCTAssertEqual(basket.sentence(.init(text: "Cho tôi xin {}. Cảm ơn!", valuta: "₫")), "Cho tôi xin 1 phở bò tái, 2 bia Hà Nội. Cảm ơn!")
        XCTAssertEqual(basket.sum("₫"), "115\u{202F}000 ₫, cirka 41 kr")
        basket.change(soup, by: -1)
        XCTAssertEqual(basket.items.map(\.spot.namn), ["Bia Hà Nội"])
        // Han rättar priset. Det gäller även den som redan är vald, men inte en likadan rad längre ner.
        basket.change(spot("Bia Hà Nội", 500, 30_000), by: 1)
        basket.follow([spot("Bia Hà Nội", 702, 20_000)])
        XCTAssertEqual(basket.items.map(\.spot.pris), [20_000, 30_000])
        XCTAssertEqual(Set(basket.items.map(\.id)).count, 2)
        basket.change(spot("Utan pris", 900), by: 1)
        XCTAssertNil(basket.sum("₫"))
    }

    func testPictureMovesToWhatMatters() {
        let area = CGSize(width: 400, height: 300)
        let picture = CGSize(width: 1200, height: 1600)
        let low = PointedPicture.place(picture, in: area, focus: CGRect(x: 0.1, y: 0.7, width: 0.8, height: 0.1))
        XCTAssertLessThanOrEqual(low.minX, 0.01)
        XCTAssertGreaterThanOrEqual(low.maxX, 399.9)
        // Raden ska synas.
        let middle: CGFloat = low.minY + low.height * 0.75
        XCTAssertTrue((0...300).contains(middle))
        let whole = PointedPicture.place(picture, in: area, focus: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(whole.height, 300, accuracy: 0.5)
    }
}

final class PullTests: XCTestCase {
    func testSentencesArePulledOneAtATime() {
        let text = "Lokalen är bokad från kl. 16. Talet tar en minut! Tåget går 17:40."
        let stops = Pull.stops(text)
        XCTAssertEqual(stops.last, text.count)
        XCTAssertTrue((2...4).contains(stops.count), "\(stops)")
        XCTAssertEqual(stops, stops.sorted())
        XCTAssertEqual(Pull.stops("utan punkt"), [10])
        XCTAssertEqual(Pull.stops(""), [])
    }

    @MainActor func testLastWordOfThePulledSentenceIsThere() {
        let text = "Lokalen är bokad. Talet tar en minut. Tåget går sent."
        let stops = Pull.stops(text)
        XCTAssertEqual(Pull(stops[0]).shown(of: text), "Lokalen är bokad.")
        XCTAssertEqual(Pull(stops[1]).shown(of: text), "Lokalen är bokad. Talet tar en minut.")
        XCTAssertEqual(Pull(0).shown(of: text), "")
    }

    func testAmbiguousStrike() {
        let text = AttributedString("Vi ses klockan sju, och middagen är klockan åtta.")
        XCTAssertTrue(Strikes.several("klockan", in: text))
        XCTAssertFalse(Strikes.several("klockan åtta", in: text))
        XCTAssertFalse(Strikes.several("middagen", in: text))
    }

    @MainActor func testWaitingIsMeasuredWithoutWords() {
        _ = Pace.take()
        let start = Date()
        Pace.add(.svar, since: start, now: start.addingTimeInterval(0.812))
        Pace.add(.bild, since: start, now: start.addingTimeInterval(500))
        XCTAssertEqual(Pace.take(), [.init(vad: "svar", ms: 812)])
        XCTAssertTrue(Pace.rows.isEmpty)
    }

    func testStrikeFindsTheWords() {
        let box = WordBox()
        box.keep([.init(index: 0, box: CGRect(x: 0, y: 0, width: 50, height: 20), base: 16), .init(index: 1, box: CGRect(x: 55, y: 0, width: 60, height: 20), base: 16),
                  .init(index: 2, box: CGRect(x: 0, y: 24, width: 80, height: 20), base: 40)])
        XCTAssertEqual(box.under(.init(from: CGPoint(x: 52, y: 12), to: CGPoint(x: 118, y: 20))).map(\.index), [1])
        XCTAssertEqual(box.under(.init(from: CGPoint(x: 90, y: 36), to: CGPoint(x: -4, y: 30))).map(\.index), [2])
        XCTAssertTrue(box.under(.init(from: CGPoint(x: 0, y: 120), to: CGPoint(x: 80, y: 120))).isEmpty)
        let text = AttributedString("Kalaset är på torsdag, klockan 18.")
        XCTAssertEqual(Strikes.words(text).count, 6)
        XCTAssertEqual(Strikes.phrase(text, [2, 3]), "på torsdag")
        XCTAssertEqual(String(Strikes.mark(text, [.init(text: "torsdag", ratt: "fredag")]).characters), "Kalaset är på torsdag fredag, klockan 18.")
        XCTAssertEqual(Strikes.mark(text, [.init(text: "söndag", ratt: nil)]), text)
    }

    @MainActor func testStrikeGoesWithTheMessage() throws {
        var draft = Draft()
        draft.reply = Message(id: "m1", threadId: "allt", role: "ai", at: 1, text: "Kalaset är på torsdag.")
        draft.strike = "torsdag"
        XCTAssertFalse(draft.empty)
        let item = Outgoing(id: "c1", thread: "allt", at: 2, draft: draft)
        XCTAssertEqual(item.about["stryk"] as? String, "torsdag")
        XCTAssertEqual(item.about["replyTo"] as? String, "m1")
        XCTAssertEqual(item.message.data.stryk, "torsdag")
        draft.reply = nil
        XCTAssertNil(draft.strike)
        XCTAssertTrue(draft.empty)
    }

    @MainActor func testOwnPictureIsShownWithoutBeingCopied() {
        let blob = Blob(Data([1, 2, 3]))
        let item = Outgoing(id: "c2", thread: "allt", at: 2, draft: Draft(photos: [blob], camera: true))
        let path = item.message.data.images?.first ?? ""
        XCTAssertTrue(path.hasPrefix(OwnPictures.mark))
        XCTAssertEqual(OwnPictures.data(path), blob.data)
        XCTAssertNil(item.about["images"])
        XCTAssertEqual((item.body["images"] as? [String])?.count, 1)
        OwnPictures.forget(path)
        XCTAssertNil(OwnPictures.data(path))
    }
}

final class SpeedTests: XCTestCase {
    /// Hur länge det är tyst innan han svarar.
    private func wait(_ words: String, level: Double = 0) -> Double {
        var silence = TurnSilence()
        var time = 0.0
        _ = silence.ready(words, level: 0.9, at: 0)
        while time < 6 {
            time += 0.04
            if silence.ready(words, level: level, at: time) { return time }
        }
        return time
    }

    func testAnswersFasterWhenYouSoundDone() {
        XCTAssertLessThan(wait("Vad blir det för väder i morgon?"), 0.6)
        XCTAssertLessThan(wait("Boka bordet på fredag."), 0.7)
        XCTAssertLessThan(wait("Boka bordet på fredag"), 0.95)
        // En mening som tydligt fortsätter får mer tid på sig.
        XCTAssertGreaterThan(wait("Boka bordet på fredag och"), 1.25)
        // Telefonen gissar ibland ett frågetecken mitt i.
        XCTAssertGreaterThan(wait("Jag vill ha en?"), 1.25)
        XCTAssertLessThan(wait("Vad tittar du på?"), 0.6)
        XCTAssertGreaterThan(wait("Boka bordet", level: 0.8), 3.4)
    }

    func testNewPunctuationIsNotNewWords() {
        var silence = TurnSilence()
        _ = silence.ready("boka bordet", level: 0.9, at: 0)
        _ = silence.ready("boka bordet", level: 0, at: 0.4)
        XCTAssertTrue(silence.ready("Boka bordet.", level: 0, at: 0.7))
        _ = silence.ready("Boka bordet nu", level: 0, at: 0.8)
        XCTAssertFalse(silence.ready("Boka bordet nu", level: 0, at: 1.1))
    }

    func testShortLastWordsEndASentence() {
        XCTAssertEqual(Mouth.sentences("Den är klar nu. Vill du", all: false).spoken, "Den är klar nu.")
        XCTAssertEqual(Mouth.sentences("Jag fixar det. ", all: false).spoken, "Jag fixar det.")
        XCTAssertEqual(Mouth.sentences("Ta med t.ex. en jacka", all: false).count, 0)
        XCTAssertEqual(Mouth.sentences("Den 25. december", all: false).count, 0)
        XCTAssertEqual(CallMouth.pieces("Det är klart nu. " + String(repeating: "Ord ", count: 90)).first, "Det är klart nu.")
    }

    /// Det servern faktiskt skickar för en tom tråd, så att appen märker om formatet glider isär.
    func testPackedHelloIsRead() throws {
        let packed = """
        1VNBbhsxDPyKyrOQem1v7OhSBGiBttcCvQQ50CuurKxWMiRq0zTY3zRfyAf8sUJe2wlyKdCeehM5EjlDjh4hMTKBegTeRkKdQN08gtWgAJ1jkMCWHYGC6yns0XpQHDNJ2OT0AKpFl0geCuUEymfnJG\
        RfqoGaS/BEpezxWt5pZNLXDKpaXa1nq2pxOV8t5xIcJgYF31GLwTondBbILO7QiA6dwyi0NR9Awj16PjYabyX01If4AOrmVkIiZutNKoI89oU3SNhES21JBX/mwfaAzlZqMYNRArVtiKW/C/cgwVuz\
        5dOTonaU0A3o3Juc9ZYtsh1AwYDeWQMSfpYL8CnHsKP33zg03Ta4vnTJCQ2dZhQzW09xYt44zPoMWe+CMd56g/FMuUNHXtNLYoOxOwetNTmCAg49k8sDggSNHOKpQ2ubDv3LWYcu9+R5ygwUky28X2\
        +lHiUkq/HFH+X0/7ijmCOVkb+2tV7Wi2qpa315eVU1s/Ws2dB6qYuYg8Qvr+TFcFCHFiR01heE6UdB8A3FSk6Igs909058RSP2v6L4mIkvDlGHXqT9c4dit38S97TZkJfC7J8jip1DT1GEZitSF+2A\
        InOHicX+iYuui2mXZQ+jPH3Zo4kIGz4sbooTR8LeenOc6SiPuptmVteLRV2tV/OqxnrdXuF6SfSPuudn3X9ezd9KuJWgQ5Mmo/Yh0gkYfwM=
        """
        let read = try XCTUnwrap(ServerEvent.Packed(packed))
        XCTAssertEqual(read.state.threads.first?.id, "allt")
        XCTAssertEqual(read.state.figur, "tomteluva")
        XCTAssertEqual(read.sida.messages.count, 2)
        XCTAssertNil(ServerEvent.Packed("inte packat"))
    }

    func testEveryGarmentIsDrawn() {
        XCTAssertEqual(Garment.all.count, 18)
        for (id, garment) in Garment.all {
            XCTAssertFalse(garment.parts.isEmpty, id)
            for part in garment.parts { XCTAssertFalse(part.path.isEmpty, id) }
            let whole = garment.parts.reduce(CGRect.null) { $0.union($1.path.boundingRect) }
            XCTAssertLessThan(whole.width, 520, id)
        }
        let path = Garment.path("M 0 0 L 10 0 Q 20 0 20 10 C 20 20 10 20 0 20 Z M 5 5 L 6 6")
        XCTAssertEqual(path.boundingRect.maxX, 20, accuracy: 0.5)
    }

    func testSketchLeavesMostOfThePaperEmpty() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600), format: format).image { context in
            UIColor(white: 0.85, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            UIColor(white: 0.1, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 320, y: 170, width: 260, height: 260))
        }
        let start = Date()
        let ink = try XCTUnwrap(photo.cgImage.flatMap { Sketch.draw($0) })
        print("FELSÖK tuschteckningen tog", Date().timeIntervalSince(start))
        XCTAssertEqual(ink.width, 780)
        var pixels = [UInt8](repeating: 0, count: ink.width * ink.height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: ink.width, height: ink.height, bitsPerComponent: 8, bytesPerRow: ink.width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(ink, in: CGRect(x: 0, y: 0, width: ink.width, height: ink.height))
        let drawn = stride(from: 3, to: pixels.count, by: 4).filter { pixels[$0] > 90 }.count
        let share = Double(drawn) / Double(ink.width * ink.height)
        XCTAssertGreaterThan(share, 0.01)
        XCTAssertLessThan(share, 0.3)
        // Hörnet är tomt papper.
        XCTAssertEqual(pixels[3], 0)
    }
}
