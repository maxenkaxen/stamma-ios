import XCTest
@testable import Stamma

final class NearbyTests: XCTestCase {
    func testOffersThePlaceOnlyWhenItHelps() {
        for text in ["var kan ja äta nåt gott", "Finns de nån bankomat i närheten", "närmaste apotek", "var e ja", "Var är jag?", "hur kommer ja hem", "här", "ja e här", "Jag är här.",
                     "nån bra kaffe runt här", "var finns en toa", "Hur tar jag mig dit"] {
            XCTAssert(Nearby.asked(in: text), text)
        }
        for text in ["", "hej", "det här var kul", "hur går de", "va kostar 450k", "påminn mig om mamma", "här är biljetten", "hur kommer de sig", "ja e trött",
                     "var kan ja äta Jag är vid Via Garibaldi 12, Rom (41.88950, 12.46680).", "Jag är här: 41.88950, 12.46680."] {
            XCTAssertFalse(Nearby.asked(in: text), text)
        }
    }
}
