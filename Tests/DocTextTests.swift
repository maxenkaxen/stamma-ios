import XCTest
@testable import Stamma

final class DocTextTests: XCTestCase {

    // MARK: - Alla blocktyper

    func testParseHeadingsAndParagraphs() {
        let md: String = """
        # Rubrik 1
        ## Rubrik 2
        ### Rubrik 3
        #### Inte rubrik
        #Inget mellanslag

        Första raden
        andra raden
        """

        let blocks: [DocBlock] = DocText.parse(md)
        XCTAssertEqual(blocks.count, 5)
        XCTAssertEqual(blocks[0], DocBlock(id: 0, kind: .heading(1, "Rubrik 1"), line: 0))
        XCTAssertEqual(blocks[1], DocBlock(id: 1, kind: .heading(2, "Rubrik 2"), line: 1))
        XCTAssertEqual(blocks[2], DocBlock(id: 2, kind: .heading(3, "Rubrik 3"), line: 2))
        XCTAssertEqual(
            blocks[3],
            DocBlock(id: 3, kind: .paragraph("#### Inte rubrik\n#Inget mellanslag"), line: 3)
        )
        XCTAssertEqual(
            blocks[4],
            DocBlock(id: 6, kind: .paragraph("Första raden\nandra raden"), line: 6)
        )
    }

    func testParseBulletsNumbersAndChecks() {
        let md: String = """
        - Ett
        * Två

        3. Tredje
        4. Fjärde

        - [ ] Packa pass
        - [x] Boka tåg
        * [X] Kolla väder
        """

        let blocks: [DocBlock] = DocText.parse(md)
        XCTAssertEqual(blocks.count, 3)

        XCTAssertEqual(
            blocks[0],
            DocBlock(
                id: 0,
                kind: .bullets([
                    DocBlock.ListItem(id: 0, text: "Ett", line: 0),
                    DocBlock.ListItem(id: 1, text: "Två", line: 1)
                ]),
                line: 0
            )
        )

        XCTAssertEqual(
            blocks[1],
            DocBlock(
                id: 3,
                kind: .numbers(
                    [
                        DocBlock.ListItem(id: 3, text: "Tredje", line: 3),
                        DocBlock.ListItem(id: 4, text: "Fjärde", line: 4)
                    ],
                    start: 3
                ),
                line: 3
            )
        )

        XCTAssertEqual(
            blocks[2],
            DocBlock(
                id: 6,
                kind: .checks([
                    DocBlock.CheckItem(id: 6, text: "Packa pass", checked: false, line: 6),
                    DocBlock.CheckItem(id: 7, text: "Boka tåg", checked: true, line: 7),
                    DocBlock.CheckItem(id: 8, text: "Kolla väder", checked: true, line: 8)
                ]),
                line: 6
            )
        )
    }

    func testParseTableQuoteRuleAndCode() {
        let md: String = """
        | Dag | Aktivitet | Pris |
        |:---|:---:|---:|
        | Tors | Ankomst | 2 100 kr |
        | Fre | Museum |

        > Första citatraden
        > andra citatraden

        ---

        - - -

        ```swift
        let summa = 1 + 2
        // **inte markdown**
        ```
        """

        let blocks: [DocBlock] = DocText.parse(md)
        XCTAssertEqual(blocks.count, 5)

        XCTAssertEqual(
            blocks[0],
            DocBlock(
                id: 0,
                kind: .table(
                    header: ["Dag", "Aktivitet", "Pris"],
                    rows: [
                        ["Tors", "Ankomst", "2 100 kr"],
                        ["Fre", "Museum", ""]
                    ],
                    alignments: [.leading, .center, .trailing]
                ),
                line: 0
            )
        )

        XCTAssertEqual(
            blocks[1],
            DocBlock(id: 5, kind: .quote("Första citatraden\nandra citatraden"), line: 5)
        )
        XCTAssertEqual(blocks[2], DocBlock(id: 8, kind: .rule, line: 8))
        XCTAssertEqual(blocks[3], DocBlock(id: 10, kind: .rule, line: 10))
        XCTAssertEqual(
            blocks[4],
            DocBlock(
                id: 12,
                kind: .code("let summa = 1 + 2\n// **inte markdown**", language: "swift"),
                line: 12
            )
        )
    }

    func testParseCustomBlocksStatsBarsTimeline() {
        let md: String = """
        :::siffror Budget
        Totalt | 11 400 kr | 1 200 kr under budget
        Nätter | 4
        :::

        :::staplar Kostnad per dag
        Tors | 2 100 kr
        Fre | 3\u{00A0}400 kr
        Lör | 3,5 h
        :::

        :::tid
        09:10 | Tåg till Trastevere | Linje 8, 12 minuter
        12:30 | Lunch på Da Enzo
        :::
        """

        let blocks: [DocBlock] = DocText.parse(md)
        XCTAssertEqual(blocks.count, 3)

        XCTAssertEqual(
            blocks[0],
            DocBlock(
                id: 0,
                kind: .stats(
                    title: "Budget",
                    [
                        DocBlock.Stat(id: 1, label: "Totalt", value: "11 400 kr", note: "1 200 kr under budget", line: 1),
                        DocBlock.Stat(id: 2, label: "Nätter", value: "4", note: nil, line: 2)
                    ]
                ),
                line: 0
            )
        )

        if case .bars(let title, let bars) = blocks[1].kind {
            XCTAssertEqual(title, "Kostnad per dag")
            XCTAssertEqual(bars.count, 3)
            XCTAssertEqual(bars[0].label, "Tors")
            XCTAssertEqual(bars[0].number, 2100, accuracy: 0.0001)
            XCTAssertEqual(bars[1].label, "Fre")
            XCTAssertEqual(bars[1].number, 3400, accuracy: 0.0001)
            XCTAssertEqual(bars[2].label, "Lör")
            XCTAssertEqual(bars[2].number, 3.5, accuracy: 0.0001)
        } else {
            XCTFail("Förväntade staplar-block")
        }

        XCTAssertEqual(
            blocks[2],
            DocBlock(
                id: 11,
                kind: .timeline(
                    title: nil,
                    [
                        DocBlock.Stop(id: 12, time: "09:10", title: "Tåg till Trastevere", note: "Linje 8, 12 minuter", line: 12),
                        DocBlock.Stop(id: 13, time: "12:30", title: "Lunch på Da Enzo", note: nil, line: 13)
                    ]
                ),
                line: 11
            )
        )
    }

    // MARK: - Halvfärdiga block under liveskrivning

    func testHalfFinishedCodeBlock() {
        let openEmpty: [DocBlock] = DocText.parse("```")
        XCTAssertEqual(openEmpty, [DocBlock(id: 0, kind: .code("", language: nil), line: 0)])

        let openWithLines: [DocBlock] = DocText.parse("```python\nprint('hej')")
        XCTAssertEqual(
            openWithLines,
            [DocBlock(id: 0, kind: .code("print('hej')", language: "python"), line: 0)]
        )
    }

    func testHalfFinishedCustomBlocks() {
        // Påbörjad öppning döljs tills nyckelordet är klart
        XCTAssertEqual(DocText.parse(":::"), [])
        XCTAssertEqual(DocText.parse(":::s"), [])
        XCTAssertEqual(DocText.parse(":::sif"), [])
        XCTAssertEqual(DocText.parse(":::st"), [])
        XCTAssertEqual(DocText.parse(":::ti"), [])

        // Öppet :::siffror utan avslutande ::: och med halvfärdig rad
        let openStats: [DocBlock] = DocText.parse(":::siffror\nTotalt | 11 400 kr\nNätter")
        XCTAssertEqual(
            openStats,
            [
                DocBlock(
                    id: 0,
                    kind: .stats(
                        title: nil,
                        [
                            DocBlock.Stat(id: 1, label: "Totalt", value: "11 400 kr", note: nil, line: 1),
                            DocBlock.Stat(id: 2, label: "Nätter", value: "", note: nil, line: 2)
                        ]
                    ),
                    line: 0
                )
            ]
        )

        // Halvfärdigt avslut ":" och "::" ska inte bli en falsk rad
        let closingOne: [DocBlock] = DocText.parse(":::tid\n09:10 | Avgång\n:")
        let closingTwo: [DocBlock] = DocText.parse(":::tid\n09:10 | Avgång\n::")
        let expected: [DocBlock] = [
            DocBlock(
                id: 0,
                kind: .timeline(
                    title: nil,
                    [DocBlock.Stop(id: 1, time: "09:10", title: "Avgång", note: nil, line: 1)]
                ),
                line: 0
            )
        ]
        XCTAssertEqual(closingOne, expected)
        XCTAssertEqual(closingTwo, expected)
    }

    func testHalfFinishedTable() {
        // Bara rubrikrad med avslutande |
        let step1: [DocBlock] = DocText.parse("| Namn | Pris |")
        XCTAssertEqual(
            step1,
            [DocBlock(id: 0, kind: .table(header: ["Namn", "Pris"], rows: [], alignments: [.leading, .leading]), line: 0)]
        )

        // Påbörjad separatorrad
        let step2: [DocBlock] = DocText.parse("| Namn | Pris |\n|---")
        XCTAssertEqual(
            step2,
            [DocBlock(id: 0, kind: .table(header: ["Namn", "Pris"], rows: [], alignments: [.leading, .leading]), line: 0)]
        )

        // Påbörjad datarad
        let step3: [DocBlock] = DocText.parse("| Namn | Pris |\n|---|---|\n| Kaffe")
        XCTAssertEqual(
            step3,
            [
                DocBlock(
                    id: 0,
                    kind: .table(
                        header: ["Namn", "Pris"],
                        rows: [["Kaffe", ""]],
                        alignments: [.leading, .leading]
                    ),
                    line: 0
                )
            ]
        )
    }

    // MARK: - Toggle av kryssrutor

    func testTogglePreservesContentAndLineEndings() {
        let crlf: String = "# Lista\r\n- [ ] Pass\r\n- [x] Biljett  \r\n* [X] Karta\r\n- [ ]"

        let t1: String? = DocText.toggle(crlf, line: 1)
        XCTAssertEqual(t1, "# Lista\r\n- [x] Pass\r\n- [x] Biljett  \r\n* [X] Karta\r\n- [ ]")

        let t2: String? = DocText.toggle(crlf, line: 2)
        XCTAssertEqual(t2, "# Lista\r\n- [ ] Pass\r\n- [ ] Biljett  \r\n* [X] Karta\r\n- [ ]")

        let t3: String? = DocText.toggle(crlf, line: 3)
        XCTAssertEqual(t3, "# Lista\r\n- [ ] Pass\r\n- [x] Biljett  \r\n* [ ] Karta\r\n- [ ]")

        let t4: String? = DocText.toggle(crlf, line: 4)
        XCTAssertEqual(t4, "# Lista\r\n- [ ] Pass\r\n- [x] Biljett  \r\n* [X] Karta\r\n- [x]")

        // Ogiltiga rader ger nil
        XCTAssertNil(DocText.toggle(crlf, line: 0))
        XCTAssertNil(DocText.toggle(crlf, line: 5))
        XCTAssertNil(DocText.toggle(crlf, line: -1))
        XCTAssertNil(DocText.toggle("- [ ]utanspace", line: 0))
        XCTAssertNil(DocText.toggle("", line: 0))
    }

    func testToggleMatchesParsedLineNumbers() {
        let doc: String = "Inledning\n\n- [ ] Första\n- [x] Andra\n"
        let blocks: [DocBlock] = DocText.parse(doc)
        guard case .checks(let items) = blocks.last?.kind else {
            return XCTFail("Förväntade checklista")
        }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].line, 2)
        XCTAssertEqual(items[1].line, 3)

        let toggled: String? = DocText.toggle(doc, line: items[0].line)
        XCTAssertEqual(toggled, "Inledning\n\n- [x] Första\n- [x] Andra\n")
    }

    // MARK: - Ren text (plain)

    func testPlainStripsMarkdownAndTruncatesCleanly() {
        let md: String = """
        # **Rom** i *februari*

        Läs [guiden](https://example.com) och ta med `pass`.

        :::siffror
        Totalt | 11 400 kr
        :::
        """

        let full: String = DocText.plain(md, limit: 200)
        XCTAssertEqual(full, "Rom i februari Läs guiden och ta med pass. Totalt 11 400 kr")

        let clipped: String = DocText.plain(md, limit: 20)
        XCTAssertEqual(clipped, "Rom i februari Läs…")
        XCTAssertLessThanOrEqual(clipped.count, 20)

        XCTAssertEqual(DocText.plain("Hej världen", limit: 0), "")
        XCTAssertEqual(DocText.plain("Hej världen", limit: 1), "…")
        XCTAssertEqual(DocText.plain("Långtsammansattord", limit: 6), "Långt…")
        XCTAssertEqual(DocText.plain("Kort", limit: 10), "Kort")
    }

    // MARK: - Inline-markdown, halvfärdiga stjärnor och länksäkerhet

    func testInlineFormattingAndUnclosedStreaming() {
        let attr: AttributedString = DocText.inline("Vanlig **fet** *kursiv* `kod` **fet *båda***")
        XCTAssertEqual(String(attr.characters), "Vanlig fet kursiv kod fet båda")

        let runs: [(text: String, intent: InlinePresentationIntent?)] = attr.runs.map { run in
            let sub: String = String(attr[run.range].characters)
            let intent: InlinePresentationIntent? =
                run.attributes[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self]
            return (sub, intent)
        }

        XCTAssertTrue(runs.contains(where: { $0.text == "fet" && $0.intent == .stronglyEmphasized }))
        XCTAssertTrue(runs.contains(where: { $0.text == "kursiv" && $0.intent == .emphasized }))
        XCTAssertTrue(runs.contains(where: { $0.text == "kod" && $0.intent == .code }))
        XCTAssertTrue(runs.contains(where: {
            $0.text == "båda" && $0.intent == [.stronglyEmphasized, .emphasized]
        }))

        // Oavslutad ** under liveskrivning visas som fet utan stjärnor
        let openBold: AttributedString = DocText.inline("Hej **halvfärdig")
        XCTAssertEqual(String(openBold.characters), "Hej halvfärdig")
        let lastBoldRun: AttributedString.Runs.Run? = openBold.runs.last
        XCTAssertEqual(
            lastBoldRun?.attributes[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self],
            .stronglyEmphasized
        )

        // Oavslutad * i början av ord och oavslutad `kod
        let openEm: AttributedString = DocText.inline("En *kursiv")
        XCTAssertEqual(String(openEm.characters), "En kursiv")
        XCTAssertEqual(
            openEm.runs.last?.attributes[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self],
            .emphasized
        )

        let openCode: AttributedString = DocText.inline("Kör `swift test")
        XCTAssertEqual(String(openCode.characters), "Kör swift test")
        XCTAssertEqual(
            openCode.runs.last?.attributes[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self],
            .code
        )

        // Matte och asterisk mitt i ord blir vanlig text
        let math: AttributedString = DocText.inline("2 * 3 och foo*bar")
        XCTAssertEqual(String(math.characters), "2 * 3 och foo*bar")
        for run in math.runs {
            XCTAssertNil(
                run.attributes[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self]
            )
        }
    }

    func testLinkSecurityAndNoHTML() {
        // Tillåtna protokoll: https, http, mailto (även versaler och parenteser i URL)
        let safe: AttributedString = DocText.inline(
            "[Sida](https://example.com/stig) [HTTP](http://example.com) [Mejl](mailto:info@exempel.se) [Wiki](https://sv.wikipedia.org/wiki/Rom_(stad))"
        )
        let links: [URL] = safe.runs.compactMap {
            $0.attributes[AttributeScopes.FoundationAttributes.LinkAttribute.self]
        }
        XCTAssertEqual(links.count, 4)
        XCTAssertEqual(links[0].absoluteString, "https://example.com/stig")
        XCTAssertEqual(links[1].absoluteString, "http://example.com")
        XCTAssertEqual(links[2].absoluteString, "mailto:info@exempel.se")
        XCTAssertEqual(links[3].absoluteString, "https://sv.wikipedia.org/wiki/Rom_(stad)")

        // Blockerade osäkra länkar
        let unsafeInputs: [String] = [
            "[JS](javascript:alert(1))",
            "[JS2](JAVASCRIPT:alert(1))",
            "[Data](data:text/html,<script>alert(1)</script>)",
            "[Fil](file:///etc/passwd)",
            "[FTP](ftp://example.com)",
            "[Tel](tel:12345)",
            "[TomHost](https://)",
            "[TomMejl](mailto:)",
            "[Kontroll](https://example.com/\u{0007}hej)"
        ]
        for input in unsafeInputs {
            let rendered: AttributedString = DocText.inline(input)
            let foundLinks: [URL] = rendered.runs.compactMap {
                $0.attributes[AttributeScopes.FoundationAttributes.LinkAttribute.self]
            }
            XCTAssertTrue(foundLinks.isEmpty, "Osäker länk ska inte godtas: \(input)")
        }

        // HTML ska aldrig tolkas
        let html: String = "<script>alert(1)</script> <b>fet</b> <a href=\"https://example.com\">länk</a>"
        let htmlAttr: AttributedString = DocText.inline(html)
        XCTAssertEqual(String(htmlAttr.characters), html)
        for run in htmlAttr.runs {
            XCTAssertNil(run.attributes[AttributeScopes.FoundationAttributes.LinkAttribute.self])
            XCTAssertNil(
                run.attributes[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self]
            )
        }
    }

    // MARK: - Svenska tal

    func testSwedishAndFormattedNumbers() {
        let sek: DocText.FormattedNumber? = DocText.parseNumber("2 100 kr")
        XCTAssertNotNil(sek)
        XCTAssertEqual(sek?.value ?? 0, 2100, accuracy: 0.0001)
        XCTAssertEqual(sek?.formatted(2100), "2 100 kr")
        XCTAssertEqual(sek?.formatted(0), "0 kr")

        let nbsp: DocText.FormattedNumber? = DocText.parseNumber("2\u{00A0}100 kr")
        XCTAssertEqual(nbsp?.value ?? 0, 2100, accuracy: 0.0001)
        XCTAssertEqual(nbsp?.formatted(2100), "2\u{00A0}100 kr")

        let narrowNbsp: DocText.FormattedNumber? = DocText.parseNumber("11\u{202F}400 kr")
        XCTAssertEqual(narrowNbsp?.value ?? 0, 11400, accuracy: 0.0001)
        XCTAssertEqual(narrowNbsp?.formatted(11400), "11\u{202F}400 kr")

        let hours: DocText.FormattedNumber? = DocText.parseNumber("3,5 h")
        XCTAssertEqual(hours?.value ?? 0, 3.5, accuracy: 0.0001)
        XCTAssertEqual(hours?.decimals, 1)
        XCTAssertEqual(hours?.formatted(3.5), "3,5 h")

        let large: DocText.FormattedNumber? = DocText.parseNumber("1 234 567,89 kr")
        XCTAssertEqual(large?.value ?? 0, 1_234_567.89, accuracy: 0.0001)
        XCTAssertEqual(large?.formatted(1_234_567.89), "1 234 567,89 kr")

        let unicodeMinus: DocText.FormattedNumber? = DocText.parseNumber("−1 200,5 %")
        XCTAssertEqual(unicodeMinus?.value ?? 0, -1200.5, accuracy: 0.0001)
        XCTAssertEqual(unicodeMinus?.formatted(-1200.5), "−1 200,5 %")
        XCTAssertEqual(unicodeMinus?.formatted(0), "0,0 %")

        let dotThousandsKr: DocText.FormattedNumber? = DocText.parseNumber("1.200 kr")
        XCTAssertEqual(dotThousandsKr?.value ?? 0, 1200, accuracy: 0.0001)

        let prefixAndSuffix: DocText.FormattedNumber? = DocText.parseNumber("ca 1 500 kr")
        XCTAssertEqual(prefixAndSuffix?.value ?? 0, 1500, accuracy: 0.0001)
        XCTAssertEqual(prefixAndSuffix?.prefix, "ca ")
        XCTAssertEqual(prefixAndSuffix?.suffix, " kr")

        let euroMixed: DocText.FormattedNumber? = DocText.parseNumber("1.234,50 €")
        XCTAssertEqual(euroMixed?.value ?? 0, 1234.5, accuracy: 0.0001)

        let dollarThousands: DocText.FormattedNumber? = DocText.parseNumber("$1,200")
        XCTAssertEqual(dollarThousands?.value ?? 0, 1200, accuracy: 0.0001)

        XCTAssertNil(DocText.parseNumber("Inga siffror"))
    }

    // MARK: - Stabila id:n när text växer tecken för tecken

    func testStableBlockIDsWhileGrowingCharacterByCharacter() {
        let fullDoc: String = """
        # Rom i februari

        Vi åker **torsdag morgon** och bor nära Trastevere.

        - Pass och biljetter
        - Laddare

        1. Checka in
        2. Äta lunch

        - [ ] Boka bord
        - [x] Köpa tågbiljett

        | Dag | Plan | Kostnad |
        |---|---|---:|
        | Tors | Ankomst | 2 100 kr |
        | Fre | Vandring | 3 400 kr |

        > Boka alltid fönsterplats på tåget.

        ---

        ```text
        Tåg 9421 avgår 09:10
        ```

        :::siffror
        Totalt | 11 400 kr | 1 200 kr under budget
        Nätter | 4
        :::

        :::staplar Kostnad per dag
        Tors | 2 100 kr
        Fre | 3 400 kr
        :::

        :::tid
        09:10 | Tåg till Trastevere | Linje 8, 12 minuter
        12:30 | Lunch på Da Enzo
        :::
        """

        let chars: [Character] = Array(fullDoc)
        var previousBlocks: [DocBlock] = []
        var current: String = ""

        for ch in chars {
            current.append(ch)
            let blocks: [DocBlock] = DocText.parse(current)

            // Alla id:n är unika och strikt växande (= radnummer)
            var seen: Set<Int> = Set<Int>()
            var lastID: Int = -1
            for block in blocks {
                XCTAssertTrue(seen.insert(block.id).inserted, "Dubblett-id \(block.id)")
                XCTAssertGreaterThan(block.id, lastID)
                XCTAssertEqual(block.id, block.line)
                lastID = block.id
            }

            // En påbörjad rad kan fortfarande höra till samma lista eller tabell.
            if let gap = current.range(of: "\n\n", options: .backwards) {
                let line = current[..<gap.lowerBound].filter { $0 == "\n" }.count
                let settledCount = previousBlocks.prefix { $0.line <= line }.count
                XCTAssertGreaterThanOrEqual(blocks.count, settledCount)
                for idx in 0..<min(blocks.count, settledCount) {
                    XCTAssertEqual(
                        blocks[idx].id,
                        previousBlocks[idx].id,
                        "Tidigare block \(idx) bytte id vid tecken '\(ch)'"
                    )
                    XCTAssertEqual(
                        blocks[idx],
                        previousBlocks[idx],
                        "Tidigare block \(idx) ändrades när ny text lades till i slutet"
                    )
                }
            }

            previousBlocks = blocks
        }

        XCTAssertEqual(previousBlocks.count, 12)
    }

    func testDiffWordsPreservesEarlierTimestamps() {
        let first: [String] = ["Hej", "på"]
        let born1: [TimeInterval] = DocText.diffWords(old: [], new: first, oldBorn: nil, now: 100.0)
        XCTAssertEqual(born1, [100.0, 100.0])

        let second: [String] = ["Hej", "på", "dig"]
        let born2: [TimeInterval] = DocText.diffWords(old: first, new: second, oldBorn: born1, now: 100.4)
        XCTAssertEqual(born2, [100.0, 100.0, 100.4])
    }
}
