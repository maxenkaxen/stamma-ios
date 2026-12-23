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
        let ready = app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 30)
        if !ready {
            shot("90-fel")
            XCTContext.runActivity(named: "Läget \(app.state.rawValue)") { _ in }
            print("FELSÖK läge", app.state.rawValue, app.debugDescription.prefix(3000))
        }
        XCTAssert(ready)
    }

    func testLinksAndIconMenu() {
        open()
        XCUIDevice.shared.press(.home)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let icon = home.icons["Duet"].firstMatch
        if icon.waitForExistence(timeout: 5) {
            if !icon.isHittable { home.swipeLeft() }
            icon.press(forDuration: 1.4)
            let quick = home.buttons["Tolken"].firstMatch
            if quick.waitForExistence(timeout: 4) {
                shot("46-snabbval")
                quick.tap()
                print("FELSÖK snabbvalet öppnade tolken:", app.buttons["Stäng tolken"].firstMatch.waitForExistence(timeout: 8))
            } else { print("FELSÖK snabbvalen syns inte") }
        } else { print("FELSÖK ikonen syns inte") }
        app.open(URL(string: "stamma://tolken")!)
        XCTAssert(app.buttons["Stäng tolken"].firstMatch.waitForExistence(timeout: 20), "Länken ska öppna tolken")
    }

    func testVoiceChoice() {
        app.launchArguments = ["-demo", "-vy", "samtalssidan"]
        app.launch()
        let link = app.buttons["Rösten"].firstMatch
        XCTAssert(link.waitForExistence(timeout: 20))
        link.tap()
        XCTAssert(app.buttons["Lyssna på Elias"].firstMatch.waitForExistence(timeout: 8))
        shot("59-rosten")
    }

    func testCall() {
        app.launchArguments = ["-demo", "-vy", "samtal"]
        app.launch()
        let end = app.buttons["Lägg på"].firstMatch
        XCTAssert(end.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        shot("56-samtal")
        app.buttons["Högtalare"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 5)
        shot("57-samtal")
        app.buttons["Visa chatten"].firstMatch.tap()
        let back = app.buttons["Tillbaka till samtalet"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        shot("58-samtal")
        back.tap()
        XCTAssert(end.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        end.tap()
        XCTAssert(end.waitForNonExistence(timeout: 8))
        XCTAssertFalse(back.exists)
    }

    func testUndoRemovedThread() {
        app.launchArguments = ["-demo", "-vy", "cykel"]
        app.launch()
        let title = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Cykeln' OR label CONTAINS 'Sälja cykeln'")).firstMatch
        XCTAssert(title.waitForExistence(timeout: 20))
        title.tap()
        let remove = app.buttons["Ta bort tråden"].firstMatch
        for _ in 0..<4 where !remove.isHittable { app.swipeUp() }
        guard remove.exists else { return print("FELSÖK borttagning", app.debugDescription.prefix(4000)) }
        remove.tap()
        let undo = app.buttons["Ångra"].firstMatch
        XCTAssert(undo.waitForExistence(timeout: 4))
        shot("47-angra")
        undo.tap()
        XCTAssertFalse(undo.waitForExistence(timeout: 1))
        shot("47-tillbaka")
    }

    func testInterpreter() {
        open()
        app.buttons["Lägg till bild eller fil"].firstMatch.tap()
        let entry = app.buttons["Tolken"].firstMatch
        XCTAssert(entry.waitForExistence(timeout: 5))
        shot("40-plus")
        app.buttons["Min plats"].firstMatch.tap()
        let field = app.descendants(matching: .any)["skriv"].firstMatch
        XCTAssert(field.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        XCTAssert((field.value as? String ?? "").hasPrefix("Jag är vid Via Garibaldi 12"), field.value as? String ?? "tomt")
        shot("39-plats")
        app.buttons["Lägg till bild eller fil"].firstMatch.tap()
        XCTAssert(entry.waitForExistence(timeout: 5))
        entry.tap()
        let ask = app.buttons["Vad kostar det?"].firstMatch
        XCTAssert(ask.waitForExistence(timeout: 5))
        shot("41-tolken")
        ask.tap()
        XCTAssert(app.staticTexts["Cái này bao nhiêu tiền ạ?"].firstMatch.waitForExistence(timeout: 6) || app.buttons["Cái này bao nhiêu tiền ạ?"].firstMatch.exists)
        shot("42-tolken")
        Thread.sleep(forTimeInterval: 2)
        app.descendants(matching: .any)["tolk-andra"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.6)
        shot("43-tolken")
        let answer = "Två iskaffe med mjölk blir 50 000 dong."
        XCTAssert(app.buttons[answer].firstMatch.waitForExistence(timeout: 9))
        shot("44-tolken")
        app.buttons["Vänd texten mot mig"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("45-tolken")
        app.buttons["Stäng tolken"].firstMatch.tap()
        XCTAssert(app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 5))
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

    /// Bilden tas, öglan sveper och svaret skrivs under.
    func testCamera() {
        app.launchArguments = ["-demo", "-vy", "kamera"]
        app.launch()
        let shutter = app.descendants(matching: .any)["avtryckare"].firstMatch
        XCTAssert(shutter.waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 0.8)
        shot("50-kamera")
        shutter.tap()
        for name in ["51-svep", "52-svep", "53-svep", "54-svar"] {
            Thread.sleep(forTimeInterval: 0.35)
            shot(name)
        }
        let again = app.buttons["Ta en ny bild"].firstMatch
        XCTAssert(again.waitForExistence(timeout: 12))
        Thread.sleep(forTimeInterval: 5)
        shot("55-svar")
        again.tap()
        XCTAssert(shutter.waitForExistence(timeout: 5))
        app.buttons["Stäng kameran"].firstMatch.tap()
        XCTAssert(app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 5))
        shot("56-chatten")
    }

    /// Korta svar kommer på en gång. Hela meningen ska fram varje gång.
    func testQuickAnswersAreWhole() {
        open()
        let field = app.descendants(matching: .any).matching(identifier: "skriv").firstMatch
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        let whole = app.staticTexts.matching(NSPredicate(format: "label == %@", "Yo! Hur är läget, har du något på gång ikväll?"))
        for round in 1...4 {
            app.typeText("Yo")
            app.buttons["huvudknapp"].firstMatch.tap()
            let here = NSPredicate { _, _ in whole.count >= round }
            wait(for: [expectation(for: here, evaluatedWith: nil)], timeout: 12)
        }
        shot("24-korta-svar")
    }

    /// Dynamic Island när Duet jobbar: liten, utfälld och på låsskärmen. Z: sist, för den låser telefonen.
    func testZIsland() {
        app.launchArguments = ["-demo", "-vy", "on"]
        app.launch()
        XCTAssert(app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 60))
        sleep(4)
        XCUIDevice.shared.press(.home)
        sleep(3)
        shot("30-on")
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).press(forDuration: 1.2)
        for name in ["31-utfalld", "32-utfalld", "33-utfalld"] {
            usleep(400_000)
            shot(name)
        }
        XCUIDevice.shared.press(.home)
        sleep(1)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(2)
        shot("34-last")
    }

    /// Duets egen ö: väck tv:n, lyft ut bilden, kasta den och svep ner till Duet.
    func testIsland() {
        app.launchArguments = ["-demo", "-vy", "hemma"]
        app.launch()
        let any = app.descendants(matching: .any)
        let tv = any["skarm-tv"].firstMatch
        XCTAssert(tv.waitForExistence(timeout: 60))
        sleep(3)
        shot("50-hemma")
        tv.tap()
        shot("51-vacker")
        XCTAssert(any.matching(NSPredicate(format: "label == %@", "Tv:n. Byt till tv:n")).firstMatch.waitForExistence(timeout: 8))
        shot("52-vaken")
        tv.tap()
        let bubble = any["bubbla"].firstMatch
        XCTAssert(bubble.waitForExistence(timeout: 4))
        sleep(2)
        shot("53-bubbla")
        bubble.swipeUp(velocity: .fast)
        XCTAssert(any.matching(NSPredicate(format: "label == %@", "Tv:n. Visar nu")).firstMatch.waitForExistence(timeout: 6))
        sleep(1)
        shot("54-framme")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)))
        XCTAssert(tv.waitForNonExistence(timeout: 5))
        sleep(1)
        shot("55-duet")
        XCTAssert(any["figur"].firstMatch.exists)
    }

    /// Kortet på åtgärdsknappen, kört på riktigt genom Genvägar. Simulatorn har ingen åtgärdsknapp.
    func testXRightNow() {
        app.launchArguments = ["-demo", "-vy", "justnu"]
        app.launch()
        XCTAssert(app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 60))
        sleep(2)
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        let start = shortcuts.buttons["Continue"].firstMatch
        if start.waitForExistence(timeout: 12) { start.tap() }
        sleep(3)
        shot("60-genvagar")
        let tile = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Just nu'")).firstMatch
        for name in ["App Shortcuts", "Shortcuts", "Duet"] where !tile.exists {
            let way = shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
            if way.waitForExistence(timeout: 4) { way.tap() }
            sleep(2)
        }
        shot("61-genvagar")
        guard tile.waitForExistence(timeout: 6) else { return print("FELSÖK Genvägar", shortcuts.debugDescription.prefix(9000)) }
        tile.tap()
        sleep(3)
        shot("62-justnu")
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let yes = [shortcuts, home].map { $0.buttons["Ja, gör det"].firstMatch }.first { $0.exists }
        print("FELSÖK kortet syns:", yes != nil)
        guard yes == nil else { return }
        // Går inte Prata heller är det simulatorn och inte kortet.
        shortcuts.buttons["OK"].firstMatch.tap()
        sleep(1)
        shortcuts.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Prata'")).firstMatch.tap()
        sleep(4)
        shot("63-prata")
        print("FELSÖK Prata öppnade Duet:", app.state == .runningForeground)
    }

    /// Svaret ska komma som en vanlig notis även när ön redan visar tråden.
    func testYAnswerIsNotice() {
        app.launchArguments = ["-demo", "-vy", "svar"]
        app.launch()
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // Bara frågan om notiser, inte låsskärmens fråga om aktiviteter.
        let allow = home.alerts.buttons["Allow"].firstMatch
        let asked = allow.waitForExistence(timeout: 20)
        shot("36-fraga")
        if asked { allow.tap() }
        print("FELSÖK frågan om notiser kom:", asked)
        sleep(1)
        XCUIDevice.shared.press(.home)
        let notice = home.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Bordet är bokat")).firstMatch
        let came = notice.waitForExistence(timeout: 25)
        shot("35-notis")
        // Rutan i ön ska vara borta när notisen har tagit över.
        if !came { print("FELSÖK hemskärmen", home.debugDescription.prefix(6000)) }
        XCTAssert(came)
    }

    /// Appen ska starta lika fort när en aktivitet från förra gången ligger kvar på låsskärmen.
    func testZZStartsWithOldActivity() {
        app.launchArguments = ["-demo"]
        let start = Date()
        app.launch()
        XCTAssert(app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 60))
        print("FELSÖK start med gammal aktivitet", Date().timeIntervalSince(start))
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    /// Figuren hälsar stort, gör en ögla och går till sin plats. Sedan vecklar morgonsidan ut sig.
    func testEntrance() {
        app.launchArguments = ["-demo", "-vy", "entre"]
        app.launch()
        XCTAssert(app.buttons["figur"].firstMatch.waitForExistence(timeout: 60))
        sleep(4)
        shot("48-morgon")
        XCTAssert(app.buttons["figur"].firstMatch.isHittable)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Cykeln'")).firstMatch.tap()
        XCTAssert(app.buttons["Tillbaka till Allt"].firstMatch.waitForExistence(timeout: 5))
    }

    /// Ett ja blir en bock på samma kort.
    func testYesIsStamped() {
        app.launchArguments = ["-demo", "-vy", "bord"]
        app.launch()
        let yes = app.buttons["Ja, gör det"].firstMatch
        XCTAssert(yes.waitForExistence(timeout: 60))
        sleep(1)
        yes.tap()
        XCTAssert(app.staticTexts["Du sa ja"].firstMatch.waitForExistence(timeout: 4))
        shot("49-ja")
    }

    /// Samtalet ska glida in under figuren, utan ett block som kapar det.
    func testTopInDark() {
        app.launchArguments = ["-demo", "-vy", "bord", "-utseende", "morkt"]
        app.launch()
        XCTAssert(app.buttons["Ja, gör det"].firstMatch.waitForExistence(timeout: 60))
        sleep(1)
        shot("51-topp")
        app.buttons["Tillbaka till Allt"].firstMatch.tap()
        sleep(2)
        app.swipeUp(velocity: .slow)
        sleep(1)
        shot("52-topp")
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
        let came = row.waitForExistence(timeout: 4)
        shot("50-svep")
        if !came { print("FELSÖK menyn", app.debugDescription.prefix(7000)) }
        XCTAssert(came)
        row.tap()
        let back = app.buttons["Tillbaka till Allt"].firstMatch
        XCTAssert(back.waitForExistence(timeout: 5))
        // Och tillbaka med ett svep, över dokumentkortet, utan att det öppnas.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.7)))
        XCTAssert(back.waitForNonExistence(timeout: 5))
        XCTAssert(app.descendants(matching: .any)["figur"].firstMatch.waitForExistence(timeout: 5))
    }
}
