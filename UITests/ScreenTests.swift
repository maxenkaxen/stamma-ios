import XCTest

/// Går igenom appen med påhittat innehåll och tar en bild av varje vy. Bilderna hamnar på grenen bygglogg.
@MainActor final class ScreenTests: XCTestCase {
    private let app = XCUIApplication()

    private func shot(_ name: String) {
        let image = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private func open(_ view: String? = nil) {
        app.terminate()
        app.launchArguments = ["-demo"] + (view.map { ["-vy", $0] } ?? [])
        app.launch()
        let target: XCUIElement
        switch view {
        case "meny": target = app.buttons["Ny tråd"]
        case "plan": target = app.buttons["penna"]
        case "dator": target = app.descendants(matching: .any)["sidan"]
        case "prata": target = app.buttons["Avsluta"]
        case "installningar": target = app.navigationBars["Inställningar"]
        case "rom", "bord", "cykel": target = app.buttons["Tillbaka till Allt"]
        default: target = app.descendants(matching: .any)["skriv"]
        }
        XCTAssert(target.firstMatch.waitForExistence(timeout: 30))
    }

    func testScreens() {
        continueAfterFailure = true
        open()
        sleep(2)
        shot("01-allt")
        for (number, view) in ["meny", "rom", "bord", "cykel", "plan", "dator", "prata", "installningar"].enumerated() {
            open(view)
            sleep(view == "prata" ? 4 : 3)
            shot(String(format: "%02d-", number + 2) + view)
        }
    }

    func testWritingAndSending() {
        open()
        let field = app.descendants(matching: .any).matching(identifier: "skriv").firstMatch
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        sleep(1)
        shot("20-tangentbord")
        app.typeText("Planera julmaten")
        app.buttons["huvudknapp"].firstMatch.tap()
        XCTAssert(app.staticTexts["Planera julmaten"].firstMatch.waitForExistence(timeout: 4))
        sleep(4)
        shot("21-skriver")
        sleep(12)
        shot("22-klar")
    }

    func testMenuOpensAndSwitchesThread() {
        open()
        app.buttons["meny"].firstMatch.tap()
        sleep(1)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Rom i februari'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 4))
        row.tap()
        XCTAssert(app.buttons["Tillbaka till Allt"].firstMatch.waitForExistence(timeout: 5))
    }
}
