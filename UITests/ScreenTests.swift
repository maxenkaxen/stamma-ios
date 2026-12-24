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

    /// Nätet försvinner. Telefonen svarar så länge, med ritad kontur.
    func testWithoutNetwork() {
        app.launchArguments = ["-demo", "-vy", "utannat"]
        app.launch()
        let field = app.descendants(matching: .any)["skriv"].firstMatch
        XCTAssert(field.waitForExistence(timeout: 30))
        XCTAssert(app.staticTexts["Inget nät. Jag svarar från telefonen så länge."].firstMatch.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("Var ligger hotellet?")
        app.buttons["Skicka"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.6)
        shot("80-utannat")
        Thread.sleep(forTimeInterval: 2.0)
        shot("81-utannat")
        XCTAssert(app.staticTexts["Från telefonen"].firstMatch.waitForExistence(timeout: 12))
        Thread.sleep(forTimeInterval: 3.5)
        shot("82-utannat")
        field.tap()
        field.typeText("Hon säger 450k, vad kostar det?")
        app.buttons["Skicka"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 6)
        shot("83-utannat")
    }

    /// Sidan går igenom allt själv och stämplar det som är klart.
    func testBeforeTheTrip() {
        app.launchArguments = ["-demo", "-vy", "resan"]
        app.launch()
        XCTAssert(app.staticTexts["Inför resan"].firstMatch.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 0.9)
        shot("84-resan")
        XCTAssert(app.staticTexts["En sak kvar att fixa"].firstMatch.waitForExistence(timeout: 15))
        shot("85-resan")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 0.8)
        shot("86-resan")
        app.swipeDown()
        app.buttons["Logga in igen"].firstMatch.tap()
        XCTAssert(app.navigationBars["Inloggningen i Claude"].firstMatch.waitForExistence(timeout: 8))
    }

    /// Figuren flyger längs bågen, biljetten går att öppna och hela resan syns.
    func testFlight() {
        app.launchArguments = ["-demo", "-vy", "flyget"]
        app.launch()
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Landar om'")).firstMatch.waitForExistence(timeout: 30))
        for name in ["90-flyget", "91-flyget", "92-flyget"] {
            shot(name)
            Thread.sleep(forTimeInterval: 0.6)
        }
        Thread.sleep(forTimeInterval: 1.6)
        shot("93-flyget")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 0.8)
        shot("94-resan")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bangkok till Hanoi'")).firstMatch.tap()
        app.swipeDown()
        Thread.sleep(forTimeInterval: 1.6)
        shot("95-nasta")
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Lyfter om'")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["Visa biljetten"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 6)
        shot("96-biljetten")
        XCTAssertFalse(app.buttons["Visa biljetten"].firstMatch.isHittable, "Biljetten ska ligga överst")
    }

    /// Sidorna till resan i mörkt läge.
    func testTripInDark() {
        for (index, view) in ["flyget", "resan", "kortsidan", "hem", "fornyelse", "papper", "widgetar", "utannat"].enumerated() {
            app.launchArguments = ["-demo", "-utseende", "morkt", "-vy", view]
            app.launch()
            XCTAssert(app.wait(for: .runningForeground, timeout: 20))
            Thread.sleep(forTimeInterval: 4.5)
            shot("11\(index)-mork-\(view)")
        }
    }

    /// Flygningarna i samtalet ritas när de kommer. Ett tryck öppnar sidan.
    func testFlightRow() {
        app.launchArguments = ["-demo", "-vy", "biljetten"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'ARN'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 30))
        shot("97-rad")
        Thread.sleep(forTimeInterval: 0.6)
        shot("98-rad")
        Thread.sleep(forTimeInterval: 1.6)
        shot("99-rad")
        row.tap()
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Lyfter om'")).firstMatch.waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1.4)
        shot("100-fore")
    }

    /// Raden skrivs ut som ett kvitto, och summan rullar upp.
    func testPurse() {
        app.launchArguments = ["-demo", "-vy", "kassan"]
        app.launch()
        let field = app.textFields["utgift"].firstMatch
        XCTAssert(field.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1.6)
        shot("120-kassan")
        field.tap()
        field.typeText("450k middag vid sjön")
        Thread.sleep(forTimeInterval: 0.6)
        shot("121-kassan")
        app.buttons["lagg-till"].firstMatch.tap()
        shot("122-kassan")
        Thread.sleep(forTimeInterval: 0.9)
        shot("123-kassan")
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Middag vid sjön'")).firstMatch.exists)
        app.launchArguments = ["-demo", "-vy", "kassan", "nyresa"]
        app.launch()
        XCTAssert(app.staticTexts["Vad kostade det?"].firstMatch.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1)
        shot("124-tom")
    }

    func testSlip() {
        app.launchArguments = ["-demo", "-vy", "kvittot"]
        app.launch()
        let slip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Phở vid stationen'")).firstMatch
        XCTAssert(slip.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1.5)
        shot("125-kvitto")
        slip.tap()
        XCTAssert(app.navigationBars["Reskassan"].firstMatch.waitForExistence(timeout: 6))
    }

    /// Stämpeln faller, och sidan under den går att använda.
    func testArrival() {
        app.launchArguments = ["-demo", "-vy", "framme"]
        app.launch()
        XCTAssert(app.buttons["Visa hotellet för chauffören"].firstMatch.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1.5)
        shot("126-framme")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 0.9)
        shot("127-framme")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 0.9)
        shot("128-framme")
        XCTAssert(app.buttons["Ring polis, 113"].firstMatch.exists)
        app.swipeDown()
        app.swipeDown()
        app.buttons["Visa hotellet för chauffören"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("129-kortet")
    }

    private func row(_ start: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    /// Hela resan ligger på en sida, och den ändrar sig före, i luften och på plats.
    func testJourney() {
        open()
        app.buttons["Lägg till bild eller fil"].firstMatch.tap()
        let entry = app.buttons["Resan"].firstMatch
        XCTAssert(entry.waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 0.8)
        shot("130-meny")
        entry.tap()
        XCTAssert(row("Flyget").waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1)
        shot("131-fore")
        row("Flyget").tap()
        XCTAssert(app.buttons["Visa biljetten"].firstMatch.waitForExistence(timeout: 6))
        for (name, view) in [("136-ingen", "ingenresa"), ("132-luften", "iluften"), ("133-plats", "paplats")] {
            app.launchArguments = ["-demo", "-vy", view]
            app.launch()
            XCTAssert(row("Kassan").waitForExistence(timeout: 30))
            Thread.sleep(forTimeInterval: 1.2)
            shot(name)
        }
        XCTAssert(app.staticTexts["Hanoi"].firstMatch.exists)
        row("Kassan").tap()
        XCTAssert(app.navigationBars["Reskassan"].firstMatch.waitForExistence(timeout: 6))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(row("Räck över").waitForExistence(timeout: 6))
        row("Räck över").tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("134-kort")
        XCTAssertFalse(row("Kassan").exists, "Sidan ska stängas när korten visas")
        app.launchArguments = ["-demo", "-utseende", "morkt", "-vy", "paplats"]
        app.launch()
        XCTAssert(row("Kassan").waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1.2)
        shot("135-mork")
    }

    /// Allt ryms på en sida, och varje rad leder rätt.
    func testSettings() {
        app.launchArguments = ["-demo", "-vy", "installningar"]
        app.launch()
        XCTAssert(row("Morgon och kväll").waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 0.8)
        shot("140-installningar")
        for (index, name) in ["Morgon och kväll", "Egna initiativ", "Minnet", "Notiser", "Samtal", "Fler enheter", "Claude och servern"].enumerated() {
            let line = row(name)
            if !line.isHittable { app.swipeUp() }
            line.tap()
            XCTAssert(app.navigationBars[name].firstMatch.waitForExistence(timeout: 6), name)
            Thread.sleep(forTimeInterval: 0.7)
            shot("14\(index + 1)-installning")
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssert(app.navigationBars["Inställningar"].firstMatch.waitForExistence(timeout: 6))
        }
        app.launchArguments = ["-demo", "-utseende", "morkt", "-vy", "installningar"]
        app.launch()
        XCTAssert(row("Morgon och kväll").waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 0.8)
        shot("148-mork")
    }

    func testPapers() {
        app.launchArguments = ["-demo", "-vy", "papper"]
        app.launch()
        // Samma fil ligger i samtalet bakom sidan, men där står inte trådens namn.
        let paper = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Flygbiljett Rom.pdf' AND label CONTAINS 'Rom i februari'")).firstMatch
        XCTAssert(paper.waitForExistence(timeout: 30))
        shot("101-papper")
        paper.tap()
        Thread.sleep(forTimeInterval: 6)
        shot("102-papper")
        XCTAssertFalse(paper.isHittable, "Filen ska ligga överst")
    }

    /// Flyget i Dynamic Island och på låsskärmen. Z: sist, för den låser telefonen.
    func testZFlightIsland() {
        app.launchArguments = ["-demo", "-vy", "flyget"]
        app.launch()
        let show = app.buttons["På låsskärmen"].firstMatch
        XCTAssert(show.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 2.5)
        if !show.isHittable { app.swipeUp() }
        show.tap()
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'På låsskärmen'")).firstMatch.waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        sleep(3)
        shot("103-on")
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).press(forDuration: 1.2)
        usleep(900_000)
        shot("104-utfalld")
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        sleep(4)
        shot("104-igen")
        XCUIDevice.shared.press(.home)
        sleep(1)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(2)
        shot("105-last")
    }

    func testRenewalPage() {
        app.launchArguments = ["-demo", "-vy", "fornyelse"]
        app.launch()
        let renew = app.buttons["Förnya nu"].firstMatch
        XCTAssert(renew.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 1)
        shot("87-fornyelse")
        renew.tap()
        Thread.sleep(forTimeInterval: 1.6)
        shot("88-fornyelse")
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '7 dagar kvar'")).firstMatch.waitForExistence(timeout: 14))
        shot("89-fornyelse")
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

    /// Frågar man efter något i närheten erbjuder fältet platsen, och den skickas inte av sig själv.
    func testPlaceWhenAsked() {
        open()
        let field = app.descendants(matching: .any)["skriv"].firstMatch
        field.tap()
        field.typeText("Var kan jag äta")
        let offer = app.buttons["Lägg till var du är"].firstMatch
        XCTAssert(offer.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        shot("39-plats")
        offer.tap()
        XCTAssert(offer.waitForNonExistence(timeout: 5))
        let words = field.value as? String ?? "tomt"
        XCTAssert(words.hasPrefix("Var kan jag äta\nJag är vid Via Garibaldi 12"), words)
        shot("38-plats")
    }

    func testInterpreter() {
        open()
        app.buttons["Lägg till bild eller fil"].firstMatch.tap()
        let entry = app.buttons["Tolken"].firstMatch
        XCTAssert(entry.waitForExistence(timeout: 5))
        shot("40-plus")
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

    /// Han pekar i menyn, man frågar i bilden, trycker på två rader och visar upp beställningen.
    func testPointing() {
        app.launchArguments = ["-demo", "-vy", "peka"]
        app.launch()
        let shutter = app.descendants(matching: .any)["avtryckare"].firstMatch
        XCTAssert(shutter.waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 0.6)
        shutter.tap()
        let soup = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Phở gà'")).firstMatch
        let came = soup.waitForExistence(timeout: 14)
        Thread.sleep(forTimeInterval: 1.6)
        shot("60-meny")
        if !came { print("FELSÖK menyn", app.debugDescription.prefix(6000)) }
        XCTAssert(came)
        let ask = app.descendants(matching: .any)["fraga"].firstMatch
        XCTAssert(ask.waitForExistence(timeout: 4))
        ask.tap()
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 6)
        app.typeText("Vad är inte starkt?")
        shot("61-fraga")
        app.buttons["skicka-fraga"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 4)
        shot("62-ringar")
        soup.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bún chả'")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.8)
        shot("63-bestallning")
        app.buttons["Visa upp"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.2)
        shot("64-visa-upp")
    }

    /// Man drar i punkten och resten kommer. Sedan drar man ett streck över det som är fel.
    func testPullAndStrike() {
        app.launchArguments = ["-demo", "-vy", "punkten"]
        app.launch()
        let short = app.staticTexts["Kalaset är på torsdag klockan 18, och jag påminner dig dagen innan."].firstMatch
        let came = short.waitForExistence(timeout: 60)
        Thread.sleep(forTimeInterval: 1.5)
        shot("65-punkten")
        if !came { print("FELSÖK punkten", app.debugDescription.prefix(6000)) }
        XCTAssert(came)
        let box = short.frame
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        }
        // Strecket: över ”på torsdag” på första raden.
        at(box.minX + 84, box.minY + 11).press(forDuration: 0.03, thenDragTo: at(box.minX + 186, box.minY + 13), withVelocity: 160, thenHoldForDuration: 0.5)
        Thread.sleep(forTimeInterval: 1)
        shot("66-streck")
        app.typeText("fredag")
        app.buttons["huvudknapp"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 4)
        shot("67-struket")
    }

    func testDotOpensTheRest() {
        app.launchArguments = ["-demo", "-vy", "punkten"]
        app.launch()
        let short = app.staticTexts["Kalaset är på torsdag klockan 18, och jag påminner dig dagen innan."].firstMatch
        XCTAssert(short.waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 1)
        let box = short.frame
        let dot = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: box.maxX - 8, dy: box.maxY - 8))
        // Hela sista raden provas, för var punkten hamnar beror på hur orden bryts.
        let line = app.coordinate(withNormalizedOffset: .zero)
        let more = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Festlokalen'")).firstMatch
        dot.press(forDuration: 0.05, thenDragTo: dot.withOffset(CGVector(dx: 60, dy: 60)), withVelocity: 200, thenHoldForDuration: 0.6)
        var x: CGFloat = box.minX + 20
        while !more.exists, x < box.maxX {
            line.withOffset(CGVector(dx: x, dy: box.maxY - 10)).tap()
            Thread.sleep(forTimeInterval: 0.3)
            x += 22
        }
        Thread.sleep(forTimeInterval: 1.4)
        shot("68-framdraget")
        XCTAssert(more.exists)
    }

    /// Dagens bilder som teckningar. Ett tryck visar fotot.
    func testHandover() {
        app.launchArguments = ["-demo", "-vy", "kort"]
        app.launch()
        let pile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '3 kort'")).firstMatch
        XCTAssert(pile.waitForExistence(timeout: 60))
        shot("74-bunt")
        Thread.sleep(forTimeInterval: 1.5)
        shot("75-bunt")
        pile.tap()
        let turn = app.buttons["Vänd mot den som sitter mittemot"].firstMatch
        XCTAssert(turn.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        shot("76-kort")
        let card = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        card.press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        Thread.sleep(forTimeInterval: 0.9)
        shot("77-vant")
        // Neråt vänder tillbaka kortet, men stänger inte sidan.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
        Thread.sleep(forTimeInterval: 0.9)
        shot("78-tillbaka")
        XCTAssert(turn.isHittable, "sidan stängdes av ett drag neråt")
        app.buttons["Läs upp kortet"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.5)
        shot("79-talar")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        Thread.sleep(forTimeInterval: 0.8)
        shot("80-nasta")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Jordnötter'")).firstMatch.exists)
        app.buttons["Stäng"].firstMatch.tap()
        XCTAssert(app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertFalse(turn.exists)
    }

    func testNoCards() {
        app.launchArguments = ["-demo", "-vy", "utankort"]
        app.launch()
        let make = app.buttons["Be Duet göra kort till resan"].firstMatch
        XCTAssert(make.waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 0.8)
        shot("81-utankort")
        make.tap()
        XCTAssert(app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 5))
    }

    func testHomeward() {
        app.launchArguments = ["-demo", "-vy", "hem"]
        app.launch()
        let go = app.buttons["Gå dit"].firstMatch
        XCTAssert(go.waitForExistence(timeout: 60))
        shot("82-hem")
        Thread.sleep(forTimeInterval: 1.5)
        shot("83-hem")
        // Från vägen hem direkt till kortet för chauffören.
        app.buttons["Visa för en taxi"].firstMatch.tap()
        XCTAssert(app.buttons["Läs upp kortet"].firstMatch.waitForExistence(timeout: 6))
        app.buttons["Stäng"].firstMatch.tap()
        XCTAssert(app.descendants(matching: .any)["skriv"].firstMatch.waitForExistence(timeout: 5))
    }

    func testQuickSum() {
        open()
        let field = app.descendants(matching: .any)["skriv"].firstMatch
        field.tap()
        field.typeText("450k")
        let answer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ungefär'")).firstMatch
        XCTAssert(answer.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.5)
        shot("84-rakna")
        answer.tap()
        XCTAssert((field.value as? String ?? "").contains("₫ ≈"), field.value as? String ?? "tomt")
        app.buttons["huvudknapp"].firstMatch.tap()
        field.tap()
        field.typeText("vad är (450k + 120k) / 2 i kr")
        Thread.sleep(forTimeInterval: 0.6)
        shot("85-rakna")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label CONTAINS 'ungefär'")).firstMatch.exists)
    }

    func testEvening() {
        app.launchArguments = ["-demo", "-vy", "kvall"]
        app.launch()
        let first = app.buttons["Teckningen"].firstMatch
        let came = first.waitForExistence(timeout: 60)
        Thread.sleep(forTimeInterval: 1)
        shot("70-kvall")
        Thread.sleep(forTimeInterval: 2.5)
        shot("71-kvall")
        if !came { print("FELSÖK kvällen", app.debugDescription.prefix(6000)) }
        XCTAssert(came)
        app.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 2.5)
        shot("72-kvall")
        app.buttons["Teckningen"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.8)
        shot("73-foto")
    }

    /// Något på huvudet, och en putt så att det glider ner.
    func testHat() {
        app.launchArguments = ["-demo", "-vy", "entre", "-figur", "konhatt"]
        app.launch()
        XCTAssert(app.buttons["figur"].firstMatch.waitForExistence(timeout: 60))
        Thread.sleep(forTimeInterval: 2.5)
        shot("74-hatt")
        let face = app.buttons["figur"].firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: face.midX, dy: face.minY + 8)).tap()
        shot("75-putt")
        Thread.sleep(forTimeInterval: 1.6)
        shot("76-hatt")
        XCTAssert(app.buttons["figur"].firstMatch.exists)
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
        let field = app.descendants(matching: .any).matching(identifier: "skriv").firstMatch
        let resting = field.frame.width
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        sleep(1)
        // Fältet vet att man skriver och tar hela bredden.
        XCTAssertGreaterThan(field.frame.width, resting + 20)
        shot("20-tangentbord")
        // Marginalen längst ut till höger, bredvid bubblorna.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.985, dy: 0.35)).tap()
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        sleep(1)
        XCTAssertLessThan(field.frame.width, resting + 5)
        // Och en gång till, så att den inte fastnar.
        field.tap()
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 6))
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
