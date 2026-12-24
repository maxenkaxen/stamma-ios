import Foundation

/// Kurserna i telefonen: hur mycket av varje valuta man får för en svensk krona.
struct Rates: Codable, Equatable {
    var at: Double
    var rates: [String: Double]
}

/// Räknar i skrivfältet medan man skriver, utan nät: "450k" i Hanoi blir kronor och "340*3/4" blir 255.
/// Hela raden måste vara ett belopp eller en uträkning. Samma regler som i webbversionen.
struct QuickSum: Equatable {
    /// "≈ 180 kr" eller "= 255".
    let text: String
    let spoken: String
    /// Hela raden, som läggs i utkastet när man trycker.
    let full: String

    // MARK: Ord och tecken

    private enum Token {
        case number(String, spaced: Bool)
        case factor(String)
        case currency(String)
        case sign(Character, tight: Bool)
        case word(String)
    }

    private struct Sign {
        let op: Character
        let tight: Bool
    }

    /// Kod, tecken, namn när det läses upp och andra ord för samma sak.
    private static let known: [(code: String, sign: String, name: String, more: [String])] = [
        ("SEK", "kr", "kronor", ["krona", "spänn", "svenska"]), ("VND", "₫", "dong", ["đ", "đồng"]), ("EUR", "€", "euro", []), ("USD", "$", "dollar", ["dollars"]),
        ("GBP", "£", "pund", []), ("THB", "฿", "baht", ["bath"]), ("JPY", "¥", "yen", []), ("KRW", "₩", "won", []),
        ("CNY", "CNY", "yuan", ["rmb"]), ("SGD", "SGD", "Singaporedollar", []), ("MYR", "MYR", "ringgit", []), ("IDR", "IDR", "rupiah", ["rp"]),
        ("KHR", "KHR", "riel", []), ("LAK", "LAK", "kip", []), ("HKD", "HKD", "Hongkongdollar", []), ("TWD", "TWD", "Taiwandollar", []),
        ("NOK", "NOK", "norska kronor", []), ("DKK", "DKK", "danska kronor", []), ("CHF", "CHF", "franc", []), ("AUD", "AUD", "australiska dollar", []),
    ]
    private static let codes: [String: String] = {
        var list: [String: String] = [:]
        for one in known {
            for word in [one.code, one.sign, one.name] + one.more { list[word.lowercased()] = one.code }
        }
        return list
    }()
    private static func sign(_ code: String) -> String { known.first { $0.code == code }?.sign ?? code }
    private static func name(_ code: String) -> String { known.first { $0.code == code }?.name ?? code }

    private static let factors: [String: Double] = [
        "k": 1_000, "tusen": 1_000, "nghìn": 1_000, "ngàn": 1_000, "nghin": 1_000, "ngan": 1_000,
        "milj": 1_000_000, "miljon": 1_000_000, "miljoner": 1_000_000, "mn": 1_000_000, "tr": 1_000_000, "triệu": 1_000_000, "trieu": 1_000_000,
    ]
    /// Betyder något annat på svenska, som två trappor upp.
    private static let vietnamese: Set<String> = ["tr", "triệu", "trieu", "nghìn", "ngàn", "nghin", "ngan"]
    private static let lead: Set<String> = ["vad", "är", "blir", "hur", "mycket", "kostar", "räkna", "ut", "ungefär", "ca", "cirka"]
    private static let spokenSigns: [String: Character] = ["plus": "+", "minus": "-", "gånger": "*", "x": "*", "av": "a", "på": "a"]
    private static let signs: [Character: Character] = [
        "+": "+", "-": "-", "−": "-", "–": "-", "*": "*", "×": "*", "·": "*", "/": "/", "÷": "/", ":": "/", "^": "^", "(": "(", ")": ")", "%": "%",
    ]
    private static let euros: Set<String> = ["Rome", "Paris", "Berlin", "Madrid", "Helsinki", "Amsterdam", "Athens", "Lisbon", "Vienna", "Brussels", "Dublin", "Tallinn"]
    private static let zones: [String: String] = [
        "Asia/Ho_Chi_Minh": "VND", "Asia/Saigon": "VND", "Asia/Hanoi": "VND", "Asia/Bangkok": "THB", "Asia/Phnom_Penh": "KHR", "Asia/Vientiane": "LAK",
        "Asia/Singapore": "SGD", "Asia/Kuala_Lumpur": "MYR", "Asia/Jakarta": "IDR", "Asia/Makassar": "IDR", "Asia/Tokyo": "JPY", "Asia/Seoul": "KRW",
        "Asia/Shanghai": "CNY", "Asia/Hong_Kong": "HKD", "Asia/Taipei": "TWD", "Europe/London": "GBP", "Europe/Oslo": "NOK", "Europe/Copenhagen": "DKK",
        "Europe/Zurich": "CHF", "Australia/Sydney": "AUD", "America/New_York": "USD", "America/Los_Angeles": "USD", "America/Chicago": "USD",
    ]

    /// Valutan där telefonen är. Hemma i Sverige finns ingen att räkna om från.
    static func currency(in zone: String) -> String? {
        if zone.hasPrefix("Europe/"), euros.contains(String(zone.dropFirst(7))) { return "EUR" }
        return zones[zone]
    }

    // MARK: Raden

    static func read(_ draft: String, rates: Rates?, local: String?) -> QuickSum? {
        guard draft.utf8.count <= 240, draft.count <= 60, draft.contains(where: digit), !draft.contains("\n"), !draft.contains("≈"),
              var list = scan(bare(draft).precomposedStringWithCanonicalMapping.lowercased()) else { return nil }
        while let first = list.first, case .word(let word) = first, lead.contains(word) { list.removeFirst() }
        var target: String?
        if list.count > 2, case .currency(let code) = list[list.count - 1], case .word(let word) = list[list.count - 2], word == "i" || word == "till" {
            target = code
            list.removeLast(2)
        }
        // Man är mitt i: räkna på det som är färdigt.
        while let last = list.last, case .sign(let op, _) = last, op != "%", op != ")" { list.removeLast() }
        guard !list.isEmpty else { return nil }

        var named = target != nil
        for token in list {
            switch token {
            case .word: return nil
            case .factor, .currency: named = true
            default: break
            }
        }
        guard var sum = Sum(list, money: named, local: local) else { return nil }
        if !named, local == "VND", let guess = Sum(list, money: true, local: local), guess.price { sum = guess }
        guard sum.codes.count < 2, !sum.doubtful else { return nil }
        return answer(sum, written: bare(draft), target: target, rates: rates, local: local)
    }

    private static func answer(_ sum: Sum, written: String, target: String?, rates: Rates?, local: String?) -> QuickSum? {
        let counted = !sum.signs.isEmpty
        let dear = local != nil && (sum.factor || (local == "VND" && sum.price))
        let source: String? = sum.codes.first ?? (dear ? local : target != nil && target != "SEK" ? "SEK" : nil)
        guard let source else {
            guard counted else { return nil }
            let same = group(sum.value, 4)
            return QuickSum(text: "= " + same, spoken: "Lika med " + same, full: written + " = " + same)
        }
        let decimals: Int = source == "SEK" || source == "VND" ? (abs(sum.value) < 1000 ? 2 : 0) : 2
        let amount: String = group(sum.value, decimals) + "\u{A0}" + sign(source)
        let to: String? = target ?? (source == "SEK" ? (counted ? nil : local) : "SEK")
        guard let to, to != source else {
            return counted ? QuickSum(text: "= " + amount, spoken: "Lika med " + amount, full: written + " = " + amount) : nil
        }
        guard let from = rate(source, rates), let into = rate(to, rates), sum.value > 0 else { return nil }
        let other: String = near(sum.value / from * into, to)
        let shown: String = other + "\u{A0}" + sign(to)
        let said: String = other + " " + name(to)
        if counted {
            return QuickSum(text: "= " + amount + " ≈ " + shown, spoken: amount + ", ungefär " + said, full: written + " = " + amount + " ≈ " + shown)
        }
        return QuickSum(text: "≈ " + shown, spoken: "Ungefär " + said, full: amount + " ≈ " + shown)
    }

    private static func rate(_ code: String, _ rates: Rates?) -> Double? {
        if code == "SEK" { return 1 }
        guard let rate = rates?.rates[code], rate > 0 else { return nil }
        return rate
    }

    // MARK: Utgifter

    /// "450 000 ₫", som i svaren.
    static func shown(_ amount: Double, _ code: String) -> String { group(amount, amount < 1000 ? 2 : 0) + "\u{A0}" + sign(code) }

    /// Med ören, även när summan är stor.
    static func exact(_ amount: Double, _ code: String) -> String { group(amount, 2) + "\u{A0}" + sign(code) }

    /// Beloppet i början eller slutet av en rad, och orden bredvid: "450k middag", "taxi 120 kr" och "2 öl 90k".
    static func cost(_ line: String, local: String?) -> (amount: Double, code: String, words: String)? {
        guard line.utf8.count <= 400, line.contains(where: digit), !line.contains("\n") else { return nil }
        let words: [String] = bare(line).split(whereSeparator: space).map(String.init)
        guard (1...16).contains(words.count) else { return nil }
        var guess: (amount: Double, code: String, words: String)?
        for count in stride(from: words.count, through: 1, by: -1) {
            for start in count == words.count ? [0] : [0, words.count - count] {
                let end: Int = start + count
                guard let price = price(words[start..<end].joined(separator: " "), local) else { continue }
                let rest: String = (words[..<start] + words[end...]).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -–,:;"))
                if price.sure { return (price.amount, price.code, rest) }
                // Ett ensamt tal kan vara ett antal, så leta vidare efter något som ser ut som pengar.
                if guess == nil { guess = (price.amount, price.code, rest) }
            }
        }
        return guess
    }

    private static func price(_ text: String, _ local: String?) -> (amount: Double, code: String, sure: Bool)? {
        guard let list = scan(text.precomposedStringWithCanonicalMapping.lowercased()), !list.isEmpty else { return nil }
        for token in list { if case .word = token { return nil } }
        guard let sum = Sum(list, money: true, local: local), sum.codes.count < 2, sum.value > 0, sum.value < 1e12 else { return nil }
        if let code = sum.codes.first { return (sum.value, code, true) }
        let sure: Bool = sum.factor || sum.price
        guard let local else { return (sum.value, "SEK", sure) }
        // "50 kaffe" i Hanoi är femtio tusen dong.
        if local == "VND", !sure, sum.value < 1000 { return (sum.value * 1000, local, false) }
        return (sum.value, local, sure)
    }

    // MARK: Läsa

    private static func digit(_ c: Character) -> Bool { c >= "0" && c <= "9" }
    private static func space(_ c: Character) -> Bool { c == " " || c == "\u{A0}" || c == "\u{202F}" }

    private static func bare(_ draft: String) -> String {
        var text = draft.trimmingCharacters(in: .whitespaces)
        while let last = text.last, "?!=. ".contains(last) { text.removeLast() }
        return text
    }

    /// Orden, talen och tecknen i raden, eller nil när något inte hör hemma i en uträkning.
    private static func scan(_ line: String) -> [Token]? {
        let text = Array(line)
        var list: [Token] = []
        var i = 0
        func at(_ index: Int) -> Character { text.indices.contains(index) ? text[index] : " " }
        /// Nästa ord efter mellanslaget, och var det slutar.
        func next(_ index: Int) -> (word: String, end: Int) {
            var j = index
            while j < text.count, space(text[j]) { j += 1 }
            var word = ""
            while j < text.count, text[j].isLetter { word.append(text[j]); j += 1 }
            return (word, j)
        }
        while i < text.count {
            let c = text[i]
            if space(c) {
                i += 1
            } else if digit(c) {
                var raw = ""
                var groups = 0
                var marked = false
                while i < text.count {
                    if digit(text[i]) {
                        raw.append(text[i])
                    } else if text[i] == "." || text[i] == ",", digit(at(i + 1)) {
                        raw.append(text[i])
                        marked = true
                    } else if space(text[i]), digit(at(i + 1)), digit(at(i + 2)), digit(at(i + 3)), !digit(at(i + 4)), !marked, groups > 0 || raw.count <= 3 {
                        // Mellanslag är tusental bara när precis tre siffror följer och ingen grupp före är längre.
                        groups += 1
                    } else { break }
                    i += 1
                }
                // Telefonnummer börjar på noll.
                if raw.hasPrefix("0"), raw.count > 1, digit(raw[raw.index(after: raw.startIndex)]) { return nil }
                list.append(.number(raw, spaced: groups > 0))
            } else if c.isLetter {
                let (word, end) = next(i)
                i = end
                if at(i) == ".", ["kr", "milj", "tr", "ca"].contains(word) { i += 1 }
                let after = next(i)
                if let code = ["norska": "NOK", "danska": "DKK", "svenska": "SEK"][word], after.word == "kronor" || after.word == "krona" {
                    list.append(.currency(code))
                    i = after.end
                } else if word == "delat", after.word == "med" || after.word == "på" {
                    list.append(.sign("/", tight: false))
                    i = after.end
                } else if let code = codes[word] {
                    list.append(.currency(code))
                } else if factors[word] != nil {
                    list.append(.factor(word))
                } else if let op = spokenSigns[word] {
                    list.append(.sign(op, tight: false))
                } else {
                    list.append(.word(word))
                }
            } else if let code = codes[String(c)] {
                list.append(.currency(code))
                i += 1
            } else if let op = signs[c] {
                let tight = !space(at(i - 1)) && !space(at(i + 1))
                if c == ":", tight { return nil }
                list.append(.sign(op, tight: tight))
                i += 1
            } else { return nil }
        }
        return list
    }

    private static func parts(_ raw: String) -> [String] {
        let pieces: [Substring] = raw.split(whereSeparator: { (c: Character) -> Bool in c == "." || c == "," })
        return pieces.map(String.init)
    }

    /// money: tre siffror efter ett ensamt tecken är tusental. I vanlig räkning är de decimaler.
    private static func number(_ raw: String, money: Bool) -> Double? {
        let parts = Self.parts(raw)
        guard parts.count > 1 else { return Double(raw) }
        let marks = raw.filter { !digit($0) }
        func groups(_ list: [String]) -> Bool { list[0].count <= 3 && list.dropFirst().allSatisfy { $0.count == 3 } }
        if parts.count == 2 {
            let thousands = money && parts[1].count == 3 && parts[0].count <= 3 && parts[0] != "0"
            return Double(parts.joined(separator: thousands ? "" : "."))
        }
        if Set(marks).count == 1 { return groups(parts) ? Double(parts.joined()) : nil }
        let whole = Array(parts.dropLast())
        guard marks.filter({ $0 == marks.last }).count == 1, groups(whole) else { return nil }
        return Double(whole.joined() + "." + parts[parts.count - 1])
    }

    // MARK: Räkna

    /// Raden uträknad med vanlig prioritet.
    private struct Sum {
        private typealias Part = (value: Double, percent: Bool)
        private let list: [Token]
        private let money: Bool
        private let local: String?
        private var at = 0
        private var failed = false
        private(set) var value: Double = 0
        private(set) var codes: Set<String> = []
        private(set) var factor = false
        /// Ett tal som är skrivet som ett pris: 450 000 eller 450.000.
        private(set) var price = false
        private(set) var signs: [Sign] = []
        private var plain: [(value: Double, whole: Bool)] = []

        init?(_ list: [Token], money: Bool, local: String?) {
            self.list = list
            self.money = money
            self.local = local
            value = sum().value
            guard !failed, at == list.count, value.isFinite, abs(value) < 1e15 else { return nil }
        }

        /// Datum, spann och telefonnummer ser ut som uträkningar: 25/12, 12-14, 2026-12-25.
        var doubtful: Bool {
            guard let first = signs.first, codes.isEmpty, !factor, signs.allSatisfy({ $0.tight && ($0.op == "-" || $0.op == "/") }) else { return false }
            if signs.count > 1 { return true }
            guard plain.count == 2, plain[0].whole, plain[1].whole else { return false }
            let a: Double = plain[0].value, b: Double = plain[1].value
            if first.op == "/" { return a < 20 || a.truncatingRemainder(dividingBy: b) != 0 || (b <= 12 && a <= 31) }
            return a < 100 || a <= b || (a >= 1900 && a <= 2100)
        }

        private mutating func fail() -> Part {
            failed = true
            return (0, false)
        }

        private mutating func take(_ wanted: Character...) -> Sign? {
            guard at < list.count, case .sign(let op, let tight) = list[at], wanted.contains(op) else { return nil }
            at += 1
            return Sign(op: op, tight: tight)
        }

        private mutating func takeCurrency() {
            guard at < list.count, case .currency(let code) = list[at] else { return }
            codes.insert(code)
            at += 1
        }

        private mutating func atom() -> Part {
            guard at < list.count, !failed else { return fail() }
            if take("-") != nil {
                let part = atom()
                return (-part.value, part.percent)
            }
            var value: Double
            if take("(") != nil {
                value = sum().value
                guard take(")") != nil else { return fail() }
            } else {
                takeCurrency()
                guard at < list.count, case .number(let raw, let spaced) = list[at], let read = QuickSum.number(raw, money: money) else { return fail() }
                at += 1
                let grouped = spaced || QuickSum.parts(raw).dropFirst().contains { $0.count == 3 }
                if read >= 1000, grouped || (read >= 10_000 && read.truncatingRemainder(dividingBy: 1000) == 0) { price = true }
                plain.append((read, raw.allSatisfy(QuickSum.digit)))
                value = read
            }
            while at < list.count, case .factor(let word) = list[at] {
                if QuickSum.vietnamese.contains(word), local != "VND", !dong { return fail() }
                factor = true
                value *= QuickSum.factors[word] ?? 1
                at += 1
            }
            takeCurrency()
            if take("%") != nil { return (value / 100, true) }
            return (value, false)
        }

        private var dong: Bool {
            list.contains { token in
                if case .currency(let code) = token { return code == "VND" }
                return false
            }
        }

        private mutating func power() -> Part {
            let part = atom()
            guard let sign = take("^") else { return part }
            signs.append(sign)
            return (pow(part.value, power().value), false)
        }

        private mutating func product() -> Part {
            var part = power()
            while !failed, let sign = (part.percent ? take("a") : nil) ?? take("*", "/") {
                signs.append(sign)
                let other = power()
                if sign.op == "/", other.value == 0 { return fail() }
                part = (sign.op == "/" ? part.value / other.value : part.value * other.value, false)
            }
            return part
        }

        private mutating func sum() -> Part {
            var part = product()
            while !failed, let sign = take("+", "-") {
                signs.append(sign)
                let other = product()
                let by: Double = other.percent && !part.percent ? part.value * other.value : other.value
                part = (sign.op == "+" ? part.value + by : part.value - by, part.percent && other.percent)
            }
            return part
        }
    }

    // MARK: Skriva

    private static func group(_ value: Double, _ most: Int) -> String {
        let decimals: Int = abs(value) < 1e12 ? most : 0
        let scale: Int = [1, 10, 100, 1000, 10_000][decimals]
        let all = Int((abs(value) * Double(scale)).rounded())
        var text = Money.text(Double(all / scale))
        if all % scale > 0 {
            var rest = String(String(scale + all % scale).dropFirst())
            while rest.hasSuffix("0") { rest.removeLast() }
            text += "," + rest
        }
        return (value < 0 && all > 0 ? "−" : "") + text
    }

    /// Som en människa säger det: tre siffror räcker för dong, och ören bara när det är billigt.
    private static func near(_ value: Double, _ code: String) -> String {
        if ["VND", "IDR", "LAK", "KHR"].contains(code) {
            let step: Double = pow(10, max(0, floor(log10(max(1, value))) - 2))
            return group((value / step).rounded() * step, 0)
        }
        return group(value, value >= 20 ? 0 : code == "SEK" ? 1 : 2)
    }
}
