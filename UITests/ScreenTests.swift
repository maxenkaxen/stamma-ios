import XCTest

/// Skriver, skickar och byter tråd med påhittat innehåll. Bilder av varje vy tas i bygg.yml. Bilderna hamnar på grenen bygglogg.
@MainActor final class ScreenTests: XCTestCase {
    private let app = XCUIApplication()

    private func shot(_ name: String) {
        let image = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private func open() {
        app.launchArguments = ["-demo"]
        app.launch()
        XCTAssert(app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 30))
    }

    func testWritingAndSending() {
        open()
        let field = app.descendants(matching: .any).matching(identifier: "skriv").firstMatch
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        sleep(1)
        shot("20-tangentbord")
        app.typeText("Planera julmaten")
        sleep(1)
        shot("23-skicka")
        app.buttons["huvudknapp"].firstMatch.tap()
        XCTAssert(app.staticTexts["Planera julmaten"].firstMatch.waitForExistence(timeout: 4))
        sleep(4)
        shot("21-skriver")
        sleep(12)
        shot("22-klar")
    }

    func testTapAboveHidesKeyboard() {
        open()
        app.descendants(matching: .any).matching(identifier: "skriv").firstMatch.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        sleep(1)
        // Marginalen längst ut till höger, bredvid bubblorna.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.985, dy: 0.35)).tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    }

    func testMenuOpensAndSwitchesThread() {
        open()
        // Menyn har ingen knapp, man sveper från vänsterkanten.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        sleep(1)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Rom i februari'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 4))
        row.tap()
        XCTAssert(app.buttons["Tillbaka till Allt"].firstMatch.waitForExistence(timeout: 5))
    }
}
