import XCTest
@testable import Stamma

/// Samma exempel som webbversionens tester.
final class QuickSumTests: XCTestCase {
    private let rates = Rates(at: 0, rates: ["VND": 2500, "EUR": 0.09, "USD": 0.1, "THB": 3.4, "JPY": 16, "GBP": 0.08, "NOK": 1.05, "KRW": 150])

    private func plain(_ text: String?) -> String? {
        text?.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{A0}", with: " ")
    }

    private static let hanoi: [(String, String)] = [
        ("450000", "≈ 180 kr"),
        ("450k", "≈ 180 kr"),
        ("450 000", "≈ 180 kr"),
        ("450.000", "≈ 180 kr"),
        ("450,000", "≈ 180 kr"),
        ("450000 dong", "≈ 180 kr"),
        ("₫450.000", "≈ 180 kr"),
        ("45k", "≈ 18 kr"),
        ("18 000", "≈ 7,2 kr"),
        ("1,5 miljoner dong", "≈ 600 kr"),
        ("2 tr", "≈ 800 kr"),
        ("1,2 tr", "≈ 480 kr"),
        ("80 nghìn", "≈ 32 kr"),
        ("80 ngàn", "≈ 32 kr"),
        ("2 triệu", "≈ 800 kr"),
        ("vad är 450k i kronor", "≈ 180 kr"),
        ("450k i kr", "≈ 180 kr"),
        ("450k i kr?", "≈ 180 kr"),
        ("hur mycket är 450k", "≈ 180 kr"),
        ("Vad kostar 450k?", "≈ 180 kr"),
        ("$20", "≈ 200 kr"),
        ("20 usd", "≈ 200 kr"),
        ("hur mycket är 20 dollar", "≈ 200 kr"),
        ("35 euro", "≈ 389 kr"),
        ("12,50 €", "≈ 139 kr"),
        ("500 kr", "≈ 1 250 000 ₫"),
        ("500 kr i dong", "≈ 1 250 000 ₫"),
        ("500 kr till dong", "≈ 1 250 000 ₫"),
        ("500 kr.", "≈ 1 250 000 ₫"),
        ("100 i dong", "≈ 250 000 ₫"),
        ("7 kr", "≈ 17 500 ₫"),
        ("20 usd i dong", "≈ 500 000 ₫"),
        ("3 * 45k dong", "= 135 000 ₫ ≈ 54 kr"),
        ("(450k + 120k) / 2", "= 285 000 ₫ ≈ 114 kr"),
        ("1 250 000 / 4", "= 312 500 ₫ ≈ 125 kr"),
        ("450k + 10%", "= 495 000 ₫ ≈ 198 kr"),
        ("450k + ", "≈ 180 kr"),
        ("340*3/4", "= 255"),
        ("340*3/", "= 1 020"),
        ("15% av 340", "= 51"),
        ("200 kr / 4", "= 50 kr"),
    ]
    private static let home: [(String, String)] = [
        ("340*3/4", "= 255"),
        ("340 + 15%", "= 391"),
        ("15% av 340", "= 51"),
        ("15 % på 340", "= 51"),
        ("2^10", "= 1 024"),
        ("(3+4)*2,5", "= 17,5"),
        ("10/3 + 0", "= 3,3333"),
        ("120/4", "= 30"),
        ("12 - 14", "= −2"),
        ("3 x 85", "= 255"),
        ("3 × 85", "= 255"),
        ("3x85", "= 255"),
        ("1,125*8", "= 9"),
        ("340 gånger 3", "= 1 020"),
        ("100 delat med 8", "= 12,5"),
        ("1 200 + 350 =", "= 1 550"),
        ("7 : 2", "= 3,5"),
        ("200-50", "= 150"),
        ("450k dong", "≈ 180 kr"),
        ("20 usd", "≈ 200 kr"),
        ("1.500 usd", "≈ 15 000 kr"),
        ("1,500 usd", "≈ 15 000 kr"),
        ("19,90 €", "≈ 221 kr"),
        ("1 euro", "≈ 11,1 kr"),
        ("100 norska kronor", "≈ 95 kr"),
        ("1.234.567,50 dong", "≈ 494 kr"),
        ("200 kr + 15%", "= 230 kr"),
        ("99,90 kr * 3", "= 299,7 kr"),
        ("500 kr i euro", "≈ 45 €"),
        ("50 kr i pund", "≈ 4 £"),
        ("100 i euro", "≈ 9 €"),
        ("2 miljoner dong", "≈ 800 kr"),
    ]
    private static let words: [String] = [
        "jag kom 2024", "ring 0701234567", "0701234567", "070-123 45 67", "klockan 18.30", "18.30", "14:30", "rum 402", "3 öl", "2026-12-25", "2026", // påhittat nummer, hemlighetskoll:ok
        "2000", "12-14", "3/4", "24/7", "2-3", "25/12", "24/12", "31/1", "24-26", "2024-25", "kl 9-17", "10/0", "15%", "5 min", "3 st", "100 m",
        "5 km", "2 av 3", "v 52", "säng 12", "A4", "4G", "1 2 3", "köp 2 mjölk", "vi ses 19", "plats 14B", "7,5 kg", "12 grader", "3 personer kl 19",
        "1.", "1) mjölk", "+46 70 123 45 67", "(", "=", "", "1000000000000000*10", "5 usd + 3 euro", "v.52", "10.000 steg", "2 tr upp", // påhittat nummer, hemlighetskoll:ok
        "https://a.se/1", "1+", "37,5", "500 kr",
    ]
    private static let words2: [String] = [
        "2026", "2000", "402", "5", "0912345678", "14:30", "24/12", "900", "12.30", "3 öl", "rum 450", "10.5",
    ]

    func testInHanoi() {
        for (draft, text) in Self.hanoi { XCTAssertEqual(plain(QuickSum.read(draft, rates: rates, local: "VND")?.text), text, draft) }
        for draft in Self.words2 { XCTAssertNil(QuickSum.read(draft, rates: rates, local: "VND"), draft) }
    }

    func testAtHome() {
        for (draft, text) in Self.home { XCTAssertEqual(plain(QuickSum.read(draft, rates: rates, local: nil)?.text), text, draft) }
    }

    func testOrdinaryWords() {
        for draft in Self.words { XCTAssertNil(QuickSum.read(draft, rates: rates, local: nil), draft) }
    }

    func testWholeLine() {
        let sum = QuickSum.read("450k", rates: rates, local: "VND")
        XCTAssertEqual(plain(sum?.full), "450 000 ₫ ≈ 180 kr")
        XCTAssertEqual(plain(sum?.spoken), "Ungefär 180 kronor")
        XCTAssertEqual(plain(QuickSum.read("340*3/4 =", rates: rates, local: nil)?.full), "340*3/4 = 255")
        XCTAssertNil(QuickSum.read(sum?.full ?? "", rates: rates, local: "VND"))
        XCTAssertNil(QuickSum.read("450k", rates: nil, local: "VND"))
        XCTAssertNil(QuickSum.read("450k dong", rates: Rates(at: 0, rates: [:]), local: nil))
        XCTAssertEqual(QuickSum.read("3*85", rates: nil, local: nil)?.text, "= 255")
        XCTAssertNil(QuickSum.read(String(repeating: "9", count: 61), rates: rates, local: nil))
        XCTAssertEqual(QuickSum.currency(in: "Asia/Saigon"), "VND")
        XCTAssertEqual(QuickSum.currency(in: "Europe/Rome"), "EUR")
        XCTAssertNil(QuickSum.currency(in: "Europe/Stockholm"))
    }

    /// Körs vid varje tangenttryck, så ett långt inklistrat stycke får inte kosta något.
    func testFast() {
        let long = String(repeating: "12 345 kronor och lite till. ", count: 20_000)
        let began = Date()
        for _ in 0..<200 { XCTAssertNil(QuickSum.read(long, rates: rates, local: "VND")) }
        for _ in 0..<200 { XCTAssertNotNil(QuickSum.read("hur mycket är (450k + 120k) / 2 i kronor", rates: rates, local: "VND")) }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
    }
}
