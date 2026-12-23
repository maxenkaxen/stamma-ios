import Foundation

/// En avbockning som servern inte har fått än. Raden hittas på sin text, för dokumentet kan ha ändrats under tiden.
struct Tick: Codable, Equatable {
    let doc: String
    let label: String
    /// Vilken i ordningen, när flera rader har samma text.
    let nth: Int
    let on: Bool
}

// MARK: - Block- och inline-modeller

struct DocBlock: Identifiable, Equatable, Sendable {
    let id: Int
    let kind: Kind
    let line: Int

    enum Kind: Equatable, Sendable {
        case heading(Int, String)
        case paragraph(String)
        case bullets([ListItem])
        case numbers([ListItem], start: Int)
        case checks([CheckItem])
        case table(header: [String], rows: [[String]], alignments: [ColumnAlignment])
        case quote(String)
        case rule
        case code(String, language: String?)
        case stats(title: String?, [Stat])
        case bars(title: String?, [Bar])
        case timeline(title: String?, [Stop])
    }

    enum ColumnAlignment: Equatable, Sendable {
        case leading
        case center
        case trailing
    }

    struct ListItem: Identifiable, Equatable, Sendable {
        let id: Int
        let text: String
        let line: Int
    }

    struct CheckItem: Identifiable, Equatable, Sendable {
        let id: Int
        let text: String
        let checked: Bool
        let line: Int
    }

    struct Stat: Identifiable, Equatable, Sendable {
        let id: Int
        let label: String
        let value: String
        let note: String?
        let line: Int
    }

    struct Bar: Identifiable, Equatable, Sendable {
        let id: Int
        let label: String
        let value: String
        let number: Double
        let line: Int
    }

    struct Stop: Identifiable, Equatable, Sendable {
        let id: Int
        let time: String
        let title: String
        let note: String?
        let line: Int
    }
}

enum DocInline: Equatable, Sendable {
    case text(String)
    case lineBreak
    case code(String)
    case strong([DocInline])
    case emphasis([DocInline])
    case link(URL, [DocInline])
}

// MARK: - Tolkning, inline-markdown, toggle och svenska tal

enum DocText {
    private static let customKinds: Set<String> = ["siffror", "staplar", "tid"]
    private static let posixLocale: Locale = Locale(identifier: "en_US_POSIX")

    struct FormattedNumber: Equatable, Sendable {
        let value: Double
        let isNegative: Bool
        let sign: String
        let prefix: String
        let suffix: String
        let groupSeparator: String
        let decimalSeparator: String
        let decimals: Int

        func formatted(_ current: Double) -> String {
            let absValue: Double = Swift.abs(current)
            let formattedRaw: String = String(
                format: "%.\(decimals)f",
                locale: DocText.posixLocale,
                absValue
            )
            let parts: [Substring] = formattedRaw.split(
                separator: ".",
                maxSplits: 1,
                omittingEmptySubsequences: false
            )
            let intPart: String = parts.isEmpty ? "0" : String(parts[0])
            let decPart: String = parts.count > 1 ? String(parts[1]) : ""

            let groupedInt: String
            if !groupSeparator.isEmpty && intPart.count > 3 {
                var result: String = ""
                let chars: [Character] = Array(intPart)
                for index in 0..<chars.count {
                    if index > 0 && (chars.count - index) % 3 == 0 {
                        result.append(groupSeparator)
                    }
                    result.append(chars[index])
                }
                groupedInt = result
            } else {
                groupedInt = intPart
            }

            let hasNonZeroDigit: Bool =
                intPart != "0" || decPart.contains(where: { $0 != "0" })
            let signText: String = (isNegative && hasNonZeroDigit) ? sign : ""
            let decText: String = decimals > 0 ? (decimalSeparator + decPart) : ""
            return prefix + signText + groupedInt + decText + suffix
        }
    }

    // MARK: - Blocktolkare

    static func parse(_ text: String) -> [DocBlock] {
        let lines: [String] = splitLines(text)
        var blocks: [DocBlock] = []
        var i: Int = 0

        while i < lines.count {
            let line: String = lines[i]
            let trimmed: String = trimSpacesAndTabs(line)
            if trimmed.isEmpty {
                i += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                let startLine: Int = i
                let rawLang: String = trimSpacesAndTabs(String(trimmed.dropFirst(3)))
                let language: String? = rawLang.isEmpty ? nil : rawLang
                var bodyLines: [String] = []
                i += 1
                while i < lines.count && !trimSpacesAndTabs(lines[i]).hasPrefix("```") {
                    bodyLines.append(lines[i])
                    i += 1
                }
                if i < lines.count {
                    i += 1
                }
                blocks.append(DocBlock(
                    id: startLine,
                    kind: .code(bodyLines.joined(separator: "\n"), language: language),
                    line: startLine
                ))
            } else if let custom = matchCustom(line) {
                let startLine: Int = i
                i += 1
                let blockKind: DocBlock.Kind = parseCustomBody(
                    kind: custom.kind,
                    title: custom.title,
                    lines: lines,
                    index: &i
                )
                blocks.append(DocBlock(id: startLine, kind: blockKind, line: startLine))
            } else if i == lines.count - 1 && isPartialCustomOpener(line) {
                i += 1
            } else if let heading = matchHeading(line) {
                blocks.append(DocBlock(
                    id: i,
                    kind: .heading(heading.level, heading.text),
                    line: i
                ))
                i += 1
            } else if isHorizontalRule(line) {
                blocks.append(DocBlock(id: i, kind: .rule, line: i))
                i += 1
            } else if let table = parseTable(lines: lines, index: &i) {
                blocks.append(table)
            } else if trimmed.hasPrefix(">") {
                let startLine: Int = i
                var quoteLines: [String] = []
                while i < lines.count {
                    let curTrimmed: String = trimSpacesAndTabs(lines[i])
                    guard curTrimmed.hasPrefix(">") else { break }
                    let afterArrow: Substring = curTrimmed.dropFirst()
                    if afterArrow.first == " " {
                        quoteLines.append(String(afterArrow.dropFirst()))
                    } else {
                        quoteLines.append(String(afterArrow))
                    }
                    i += 1
                }
                blocks.append(DocBlock(
                    id: startLine,
                    kind: .quote(quoteLines.joined(separator: "\n")),
                    line: startLine
                ))
            } else if matchCheck(line) != nil {
                let startLine: Int = i
                var items: [DocBlock.CheckItem] = []
                while i < lines.count, let check = matchCheck(lines[i]) {
                    items.append(DocBlock.CheckItem(
                        id: i,
                        text: check.text,
                        checked: check.checked,
                        line: i
                    ))
                    i += 1
                }
                blocks.append(DocBlock(id: startLine, kind: .checks(items), line: startLine))
            } else if let firstOrdered = matchOrdered(line) {
                let startLine: Int = i
                let startNumber: Int = firstOrdered.number
                var items: [DocBlock.ListItem] = []
                while i < lines.count, let ordered = matchOrdered(lines[i]) {
                    items.append(DocBlock.ListItem(id: i, text: ordered.text, line: i))
                    i += 1
                }
                blocks.append(DocBlock(
                    id: startLine,
                    kind: .numbers(items, start: startNumber),
                    line: startLine
                ))
            } else if matchBullet(line) != nil {
                let startLine: Int = i
                var items: [DocBlock.ListItem] = []
                while i < lines.count, let text = matchBullet(lines[i]) {
                    items.append(DocBlock.ListItem(id: i, text: text, line: i))
                    i += 1
                }
                blocks.append(DocBlock(id: startLine, kind: .bullets(items), line: startLine))
            } else {
                let startLine: Int = i
                var paragraphLines: [String] = [line]
                i += 1
                while i < lines.count && !isBlockStarter(lines: lines, index: i) {
                    paragraphLines.append(lines[i])
                    i += 1
                }
                blocks.append(DocBlock(
                    id: startLine,
                    kind: .paragraph(paragraphLines.joined(separator: "\n")),
                    line: startLine
                ))
            }
        }

        return blocks
    }

    // MARK: - Toggle av kryssruta (bevarar exakt text och radslut)

    static func toggle(_ text: String, line targetLine: Int) -> String? {
        guard targetLine >= 0 else { return nil }
        let scalars: String.UnicodeScalarView = text.unicodeScalars
        var currentLine: Int = 0
        var lineStart: String.UnicodeScalarView.Index = scalars.startIndex
        var cursor: String.UnicodeScalarView.Index = scalars.startIndex

        while currentLine < targetLine && cursor < scalars.endIndex {
            let scalar: UnicodeScalar = scalars[cursor]
            if scalar == "\r" {
                let next: String.UnicodeScalarView.Index = scalars.index(after: cursor)
                if next < scalars.endIndex && scalars[next] == "\n" {
                    cursor = scalars.index(after: next)
                } else {
                    cursor = next
                }
                currentLine += 1
                lineStart = cursor
            } else if scalar == "\n" {
                cursor = scalars.index(after: cursor)
                currentLine += 1
                lineStart = cursor
            } else {
                cursor = scalars.index(after: cursor)
            }
        }

        guard currentLine == targetLine else { return nil }

        var lineEnd: String.UnicodeScalarView.Index = lineStart
        while lineEnd < scalars.endIndex {
            let scalar: UnicodeScalar = scalars[lineEnd]
            if scalar == "\r" || scalar == "\n" {
                break
            }
            lineEnd = scalars.index(after: lineEnd)
        }

        let lineText: String = String(scalars[lineStart..<lineEnd])
        guard let check = matchCheck(lineText) else { return nil }

        // matchCheck garanterar ASCII-prefixet "[-*] [x]" (5 skalärer) där tecken 3 är krysset.
        var markIndex: String.UnicodeScalarView.Index = lineStart
        for _ in 0..<3 {
            guard markIndex < lineEnd else { return nil }
            markIndex = scalars.index(after: markIndex)
        }
        guard markIndex < lineEnd else { return nil }
        let afterMark: String.UnicodeScalarView.Index = scalars.index(after: markIndex)

        let replacement: UnicodeScalar = check.checked ? " " : "x"
        var out: String.UnicodeScalarView = String.UnicodeScalarView()
        out.append(contentsOf: scalars[..<markIndex])
        out.append(replacement)
        out.append(contentsOf: scalars[afterMark...])
        return String(out)
    }

    // MARK: - Avbockningar som läggs ovanpå en annan version

    private static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    }

    /// Avbockningen på en rad, som den blir när man trycker på den.
    static func tick(_ text: String, line target: Int, doc: String) -> Tick? {
        let all = lines(text)
        guard all.indices.contains(target), let check = matchCheck(all[target]) else { return nil }
        let nth = all[..<target].filter { matchCheck($0)?.text == check.text }.count
        return Tick(doc: doc, label: check.text, nth: nth, on: !check.checked)
    }

    /// Alla rader som går att bocka av, var och en som den blir när man trycker på den.
    static func ticks(_ text: String, doc: String) -> [(line: Int, tick: Tick)] {
        var seen: [String: Int] = [:]
        return lines(text).enumerated().compactMap { line, words in
            guard let check = matchCheck(words) else { return nil }
            defer { seen[check.text, default: 0] += 1 }
            return (line, Tick(doc: doc, label: check.text, nth: seen[check.text, default: 0], on: !check.checked))
        }
    }

    /// Rader som inte finns kvar hoppas över.
    static func apply(_ ticks: [Tick], to text: String) -> String {
        var text = text
        for tick in ticks {
            let found = lines(text).enumerated().compactMap { index, line -> (index: Int, checked: Bool)? in
                guard let check = matchCheck(line), check.text == tick.label else { return nil }
                return (index, check.checked)
            }
            guard found.indices.contains(tick.nth), found[tick.nth].checked != tick.on else { continue }
            text = toggle(text, line: found[tick.nth].index) ?? text
        }
        return text
    }

    // MARK: - Ren text utan markdown

    static func plain(_ text: String, limit: Int = Int.max) -> String {
        let blocks: [DocBlock] = parse(text)
        var lines: [String] = []
        for block in blocks {
            lines.append(contentsOf: blockPlainLines(block))
        }
        let clean: String = collapseWhitespace(lines.joined(separator: " "))
        if limit <= 0 {
            return ""
        }
        if clean.count <= limit {
            return clean
        }
        if limit == 1 {
            return "…"
        }

        let keepCount: Int = limit - 1
        let cutIndex: String.Index = clean.index(clean.startIndex, offsetBy: keepCount)
        if clean[cutIndex] == " " {
            let trimmed: String = trimTrailingSpaces(String(clean[..<cutIndex]))
            return trimmed + "…"
        }

        let prefix: Substring = clean[..<cutIndex]
        if let lastSpace = prefix.lastIndex(of: " "), lastSpace > prefix.startIndex {
            let trimmed: String = trimTrailingSpaces(String(prefix[..<lastSpace]))
            return trimmed + "…"
        }

        return String(prefix) + "…"
    }

    static func stripInline(_ text: String) -> String {
        inlinePlainText(parseInline(text))
    }

    static func blockPlainLines(_ block: DocBlock) -> [String] {
        switch block.kind {
        case .heading(_, let text), .paragraph(let text), .quote(let text):
            return splitLines(text)
                .map { trimSpacesAndTabs(stripInline($0)) }
                .filter { !$0.isEmpty }
        case .bullets(let items), .numbers(let items, start: _):
            return items
                .map { trimSpacesAndTabs(stripInline($0.text)) }
                .filter { !$0.isEmpty }
        case .checks(let items):
            return items
                .map { trimSpacesAndTabs(stripInline($0.text)) }
                .filter { !$0.isEmpty }
        case .code(let text, language: _):
            return splitLines(text)
                .map { trimSpacesAndTabs($0) }
                .filter { !$0.isEmpty }
        case .table(let header, let rows, alignments: _):
            var allRows: [[String]] = [header]
            allRows.append(contentsOf: rows)
            return allRows
                .map { row in
                    trimSpacesAndTabs(row.map { stripInline($0) }.joined(separator: " "))
                }
                .filter { !$0.isEmpty }
        case .stats(let title, let items):
            var out: [String] = []
            if let title = title {
                let cleanTitle: String = trimSpacesAndTabs(stripInline(title))
                if !cleanTitle.isEmpty { out.append(cleanTitle) }
            }
            for item in items {
                let parts: [String] = [item.label, item.value, item.note ?? ""]
                    .map { trimSpacesAndTabs(stripInline($0)) }
                    .filter { !$0.isEmpty }
                if !parts.isEmpty {
                    out.append(parts.joined(separator: " "))
                }
            }
            return out
        case .bars(let title, let items):
            var out: [String] = []
            if let title = title {
                let cleanTitle: String = trimSpacesAndTabs(stripInline(title))
                if !cleanTitle.isEmpty { out.append(cleanTitle) }
            }
            for item in items {
                let parts: [String] = [item.label, item.value]
                    .map { trimSpacesAndTabs(stripInline($0)) }
                    .filter { !$0.isEmpty }
                if !parts.isEmpty {
                    out.append(parts.joined(separator: " "))
                }
            }
            return out
        case .timeline(let title, let items):
            var out: [String] = []
            if let title = title {
                let cleanTitle: String = trimSpacesAndTabs(stripInline(title))
                if !cleanTitle.isEmpty { out.append(cleanTitle) }
            }
            for item in items {
                let parts: [String] = [item.time, item.title, item.note ?? ""]
                    .map { trimSpacesAndTabs(stripInline($0)) }
                    .filter { !$0.isEmpty }
                if !parts.isEmpty {
                    out.append(parts.joined(separator: " "))
                }
            }
            return out
        case .rule:
            return []
        }
    }

    // MARK: - Inline-markdown (strikt O(n), tål halvfärdig text, noll HTML)

    /// Tal hålls ihop med sina tusental och enheter, så att "1 200 kr" aldrig delas på två rader.
    static func tight(_ text: String) -> String {
        text.replacingOccurrences(of: "(?<=[0-9]) (?=[0-9]{3}(?![0-9])|(?:kr|km|mil|min|kg|st|%)(?![a-zåäö]))",
                                  with: "\u{00A0}", options: .regularExpression)
    }

    static func inline(_ text: String) -> AttributedString {
        let nodes: [DocInline] = parseInline(text)
        var result: AttributedString = AttributedString()
        appendAttributed(
            nodes: nodes,
            intent: InlinePresentationIntent(),
            link: nil,
            into: &result
        )
        return result
    }

    static func parseInline(_ text: String) -> [DocInline] {
        let normalized: String = normalizeLineEndings(text)
        let chars: [Character] = Array(normalized)
        var scanner: InlineScanner = InlineScanner(chars: chars)
        return scanner.scan(from: 0, to: chars.count, mask: 0)
    }

    static let signIn = "stamma://inloggning"

    static func safeURL(_ raw: String) -> URL? {
        let trimmed: String = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Den enda sidan i appen som ett meddelande får länka till.
        if trimmed == signIn { return URL(string: trimmed) }
        let lower: String = trimmed.lowercased()
        let allowedPrefix: Bool =
            lower.hasPrefix("https://")
            || lower.hasPrefix("http://")
            || lower.hasPrefix("mailto:")
        guard allowedPrefix else { return nil }

        for scalar in trimmed.unicodeScalars {
            if scalar.value <= 0x1F || scalar.value == 0x7F {
                return nil
            }
        }

        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            return nil
        }

        if scheme == "mailto" {
            return trimmed.count > 7 ? url : nil
        }

        if scheme == "http" || scheme == "https" {
            guard let components = URLComponents(string: trimmed),
                  let host = components.host,
                  !host.isEmpty,
                  !host.contains(where: { $0.isWhitespace }) else {
                return nil
            }
            return url
        }

        return nil
    }

    // MARK: - Svensk och allmän taltolkning

    static func parseNumber(_ text: String) -> FormattedNumber? {
        let chars: [Character] = Array(text)
        var start: Int = -1
        for i in 0..<chars.count {
            if isASCIIDigit(chars[i]) {
                start = i
                break
            }
        }
        guard start != -1 else { return nil }

        let isNegative: Bool =
            start > 0 && (chars[start - 1] == "-" || chars[start - 1] == "\u{2212}")
        let sign: String = isNegative ? String(chars[start - 1]) : ""

        var end: Int = start
        while end < chars.count {
            let c: Character = chars[end]
            if isASCIIDigit(c) {
                end += 1
            } else if isGroupSpace(c)
                && end + 3 < chars.count
                && isASCIIDigit(chars[end + 1])
                && isASCIIDigit(chars[end + 2])
                && isASCIIDigit(chars[end + 3])
                && (end + 4 >= chars.count || !isASCIIDigit(chars[end + 4])) {
                end += 4
            } else if (c == "," || c == ".")
                && end + 1 < chars.count
                && isASCIIDigit(chars[end + 1]) {
                end += 1
            } else {
                break
            }
        }

        let prefixEnd: Int = isNegative ? (start - 1) : start
        let prefix: String = String(chars[0..<prefixEnd])
        let rawChars: [Character] = Array(chars[start..<end])
        let raw: String = String(rawChars)
        let suffix: String = String(chars[end..<chars.count])

        var groupSep: String = ""
        if raw.contains("\u{00A0}") {
            groupSep = "\u{00A0}"
        } else if raw.contains("\u{202F}") {
            groupSep = "\u{202F}"
        } else if raw.contains(" ") {
            groupSep = " "
        }

        var decSep: String = ""
        var commaIndices: [Int] = []
        var dotIndices: [Int] = []
        for idx in 0..<rawChars.count {
            if rawChars[idx] == "," {
                commaIndices.append(idx)
            } else if rawChars[idx] == "." {
                dotIndices.append(idx)
            }
        }

        if !commaIndices.isEmpty && !dotIndices.isEmpty {
            let commaIsLast: Bool = commaIndices[commaIndices.count - 1] > dotIndices[dotIndices.count - 1]
            decSep = commaIsLast ? "," : "."
            if groupSep.isEmpty {
                groupSep = commaIsLast ? "." : ","
            }
        } else if commaIndices.count > 1 {
            groupSep = ","
        } else if dotIndices.count > 1 {
            groupSep = "."
        } else if commaIndices.count == 1 {
            let trailingDigits: Int = rawChars.count - commaIndices[0] - 1
            let hasAngloCurrency: Bool =
                prefix.contains("$") || prefix.contains("£") || prefix.contains("¥")
            if groupSep.isEmpty && trailingDigits == 3 && hasAngloCurrency {
                groupSep = ","
            } else {
                decSep = ","
            }
        } else if dotIndices.count == 1 {
            let trailingDigits: Int = rawChars.count - dotIndices[0] - 1
            let lowerSuffix: String = suffix.lowercased()
            let hasEuroOrKr: Bool = suffix.contains("€") || lowerSuffix.contains("kr")
            if groupSep.isEmpty && trailingDigits == 3 && hasEuroOrKr {
                groupSep = "."
            } else {
                decSep = "."
            }
        }

        var clean: String = raw
        if !groupSep.isEmpty {
            if groupSep == " " || groupSep == "\u{00A0}" || groupSep == "\u{202F}" {
                clean = clean
                    .replacingOccurrences(of: "\u{00A0}", with: "")
                    .replacingOccurrences(of: "\u{202F}", with: "")
                    .replacingOccurrences(of: " ", with: "")
            } else {
                clean = clean.replacingOccurrences(of: groupSep, with: "")
            }
        }

        var decimals: Int = 0
        if !decSep.isEmpty {
            let parts: [Substring] = clean.split(
                separator: Character(decSep),
                maxSplits: 1,
                omittingEmptySubsequences: false
            )
            decimals = parts.count > 1 ? parts[1].count : 0
            clean = parts.map { String($0) }.joined(separator: ".")
        }

        guard let magnitude = Double(clean), magnitude.isFinite else {
            return nil
        }

        return FormattedNumber(
            value: isNegative ? -magnitude : magnitude,
            isNegative: isNegative,
            sign: sign,
            prefix: prefix,
            suffix: suffix,
            groupSeparator: groupSep,
            decimalSeparator: decSep,
            decimals: decimals
        )
    }

    // MARK: - Orddiff för levande lerfärgstoning

    struct TextToken: Equatable, Sendable {
        let text: String
        let isWhitespace: Bool
    }

    static func tokenize(_ text: String) -> [TextToken] {
        guard !text.isEmpty else { return [] }
        var tokens: [TextToken] = []
        let chars: [Character] = Array(text)
        var i: Int = 0
        while i < chars.count {
            let ws: Bool = isInlineSpace(chars[i])
            let start: Int = i
            i += 1
            while i < chars.count && isInlineSpace(chars[i]) == ws {
                i += 1
            }
            tokens.append(TextToken(text: String(chars[start..<i]), isWhitespace: ws))
        }
        return tokens
    }

    static func collectWords(_ nodes: [DocInline]) -> [String] {
        var words: [String] = []
        collectWordsRecursive(nodes, into: &words)
        return words
    }

    static func diffWords(
        old oldWords: [String],
        new newWords: [String],
        oldBorn: [TimeInterval]?,
        now: TimeInterval
    ) -> [TimeInterval] {
        let oLen: Int = oldWords.count
        let nLen: Int = newWords.count
        var born: [TimeInterval] = Array(repeating: now, count: nLen)

        var pre: Int = 0
        var oEnd: Int = oLen - 1
        var nEnd: Int = nLen - 1

        while pre < oLen && pre < nLen && oldWords[pre] == newWords[pre] {
            born[pre] = oldBorn?[pre] ?? 0
            pre += 1
        }
        while oEnd >= pre && nEnd >= pre && oldWords[oEnd] == newWords[nEnd] {
            born[nEnd] = oldBorn?[oEnd] ?? 0
            oEnd -= 1
            nEnd -= 1
        }

        let m: Int = oEnd - pre + 1
        let n: Int = nEnd - pre + 1
        if m > 0 && n > 0 && m * n <= 40_000 {
            let rowWidth: Int = n + 1
            var dp: [Int] = Array(repeating: 0, count: (m + 1) * rowWidth)
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if oldWords[pre + i] == newWords[pre + j] {
                        dp[i * rowWidth + j] = dp[(i + 1) * rowWidth + (j + 1)] + 1
                    } else {
                        dp[i * rowWidth + j] = Swift.max(
                            dp[(i + 1) * rowWidth + j],
                            dp[i * rowWidth + (j + 1)]
                        )
                    }
                }
            }

            var i: Int = 0
            var j: Int = 0
            while i < m && j < n {
                if oldWords[pre + i] == newWords[pre + j] {
                    born[pre + j] = oldBorn?[pre + i] ?? 0
                    i += 1
                    j += 1
                } else if dp[(i + 1) * rowWidth + j] >= dp[i * rowWidth + (j + 1)] {
                    i += 1
                } else {
                    j += 1
                }
            }
        }

        return born
    }

    // MARK: - Interna hjälpfunktioner för block

    private static func parseCustomBody(
        kind: String,
        title: String?,
        lines: [String],
        index i: inout Int
    ) -> DocBlock.Kind {
        var stats: [DocBlock.Stat] = []
        var bars: [DocBlock.Bar] = []
        var stops: [DocBlock.Stop] = []

        while i < lines.count {
            let cur: String = trimSpacesAndTabs(lines[i])
            if cur == ":::" || (i == lines.count - 1 && (cur == ":" || cur == "::")) {
                i += 1
                break
            }
            if cur.isEmpty {
                i += 1
                continue
            }

            let parts: [String] = splitByPipe(cur)
            let itemLine: Int = i
            if kind == "siffror" {
                let label: String = parts.count > 0 ? parts[0] : ""
                let value: String = parts.count > 1 ? parts[1] : ""
                let rawNote: String = parts.count > 2 ? parts[2] : ""
                let note: String? = rawNote.isEmpty ? nil : rawNote
                stats.append(DocBlock.Stat(
                    id: itemLine,
                    label: label,
                    value: value,
                    note: note,
                    line: itemLine
                ))
            } else if kind == "staplar" {
                let label: String = parts.count > 0 ? parts[0] : ""
                let value: String = parts.count > 1 ? parts[1] : ""
                let number: Double = parseNumber(value)?.value ?? 0
                bars.append(DocBlock.Bar(
                    id: itemLine,
                    label: label,
                    value: value,
                    number: number,
                    line: itemLine
                ))
            } else {
                let time: String = parts.count > 0 ? parts[0] : ""
                let itemTitle: String = parts.count > 1 ? parts[1] : ""
                let rawNote: String = parts.count > 2 ? parts[2] : ""
                let note: String? = rawNote.isEmpty ? nil : rawNote
                stops.append(DocBlock.Stop(
                    id: itemLine,
                    time: time,
                    title: itemTitle,
                    note: note,
                    line: itemLine
                ))
            }
            i += 1
        }

        if kind == "siffror" {
            return .stats(title: title, stats)
        } else if kind == "staplar" {
            return .bars(title: title, bars)
        } else {
            return .timeline(title: title, stops)
        }
    }

    private static func parseTable(lines: [String], index i: inout Int) -> DocBlock? {
        let line: String = lines[i]
        guard line.contains("|") else { return nil }
        let trimmed: String = trimSpacesAndTabs(line)
        let header: [String] = splitTableRow(line)

        let sepAlignments: [DocBlock.ColumnAlignment]?
        if i + 1 < lines.count {
            sepAlignments = parseTableSeparator(
                lines[i + 1],
                partial: i + 1 == lines.count - 1,
                columnCount: header.count
            )
        } else {
            sepAlignments = nil
        }

        let isPartialHeaderOnly: Bool =
            sepAlignments == nil
            && i == lines.count - 1
            && trimmed.hasPrefix("|")
            && trimmed.dropFirst().contains("|")

        guard sepAlignments != nil || isPartialHeaderOnly else {
            return nil
        }

        let startLine: Int = i
        var alignments: [DocBlock.ColumnAlignment] =
            sepAlignments ?? Array(repeating: .leading, count: header.count)
        while alignments.count < header.count {
            alignments.append(.leading)
        }
        if alignments.count > header.count {
            alignments = Array(alignments.prefix(header.count))
        }

        i += (sepAlignments != nil ? 2 : 1)
        var rows: [[String]] = []
        while i < lines.count {
            let rowLine: String = lines[i]
            let rowTrimmed: String = trimSpacesAndTabs(rowLine)
            guard !rowTrimmed.isEmpty && rowLine.contains("|") else { break }
            var cells: [String] = splitTableRow(rowLine)
            while cells.count < header.count {
                cells.append("")
            }
            rows.append(cells)
            i += 1
        }

        return DocBlock(
            id: startLine,
            kind: .table(header: header, rows: rows, alignments: alignments),
            line: startLine
        )
    }

    private static func splitByPipe(_ line: String) -> [String] {
        line.split(separator: "|", omittingEmptySubsequences: false)
            .map { trimSpacesAndTabs(String($0)) }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s: Substring = Substring(trimSpacesAndTabs(line))
        if s.first == "|" {
            s = s.dropFirst()
        }
        if s.last == "|" {
            s = s.dropLast()
        }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { trimSpacesAndTabs(String($0)) }
    }

    private static func parseTableSeparator(
        _ line: String,
        partial: Bool,
        columnCount: Int
    ) -> [DocBlock.ColumnAlignment]? {
        let t: String = trimSpacesAndTabs(line)
        guard !t.isEmpty else { return nil }
        if !t.contains("-") && !(partial && t.contains("|")) {
            return nil
        }
        if columnCount > 1 && !t.contains("|") {
            return nil
        }
        for c in t {
            if c != "|" && c != "-" && c != ":" && c != " " && c != "\t" {
                return nil
            }
        }

        var alignments: [DocBlock.ColumnAlignment] = []
        var hasDash: Bool = false
        for cell in splitTableRow(t) {
            if cell.isEmpty {
                if partial {
                    alignments.append(.leading)
                    continue
                }
                return nil
            }
            let leftColon: Bool = cell.hasPrefix(":")
            let rightColon: Bool = cell.hasSuffix(":")
            var mid: Substring = Substring(cell)
            if leftColon {
                mid = mid.dropFirst()
            }
            if rightColon && !mid.isEmpty {
                mid = mid.dropLast()
            }
            for c in mid {
                if c != "-" {
                    return nil
                }
            }
            if mid.count < (partial ? 1 : 2) {
                return nil
            }
            hasDash = true
            if leftColon && rightColon {
                alignments.append(.center)
            } else if rightColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }

        if hasDash || (partial && t.contains("|")) {
            return alignments
        }
        return nil
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let t: String = trimSpacesAndTabs(line)
        guard t.count >= 3, let first = t.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        var count: Int = 0
        for c in t {
            if c == first {
                count += 1
            } else if c != " " && c != "\t" {
                return false
            }
        }
        return count >= 3
    }

    private static func matchCheck(_ line: String) -> (checked: Bool, text: String)? {
        let chars: [Character] = Array(line)
        guard chars.count >= 5 else { return nil }
        guard chars[0] == "-" || chars[0] == "*" else { return nil }
        guard chars[1] == " " && chars[2] == "[" && chars[4] == "]" else { return nil }
        let mark: Character = chars[3]
        guard mark == " " || mark == "x" || mark == "X" else { return nil }

        if chars.count == 5 {
            return (checked: mark != " ", text: "")
        }
        guard chars[5] == " " || chars[5] == "\t" else { return nil }
        let rest: String = trimSpacesAndTabs(String(chars[5..<chars.count]))
        return (checked: mark != " ", text: rest)
    }

    private static func matchBullet(_ line: String) -> String? {
        if matchCheck(line) != nil {
            return nil
        }
        let chars: [Character] = Array(line)
        guard chars.count >= 2 else { return nil }
        guard chars[0] == "-" || chars[0] == "*" else { return nil }
        guard chars[1] == " " || chars[1] == "\t" else { return nil }
        return trimSpacesAndTabs(String(chars[2..<chars.count]))
    }

    private static func matchOrdered(_ line: String) -> (number: Int, text: String)? {
        let chars: [Character] = Array(line)
        var i: Int = 0
        while i < chars.count && isASCIIDigit(chars[i]) {
            i += 1
        }
        guard i > 0 && i + 1 < chars.count else { return nil }
        guard chars[i] == "." && (chars[i + 1] == " " || chars[i + 1] == "\t") else {
            return nil
        }
        let numStr: String = String(chars[0..<i])
        let number: Int = Int(numStr) ?? 1
        let rest: String = trimSpacesAndTabs(String(chars[(i + 2)..<chars.count]))
        return (number: number, text: rest)
    }

    private static func matchHeading(_ line: String) -> (level: Int, text: String)? {
        let chars: [Character] = Array(line)
        var level: Int = 0
        while level < chars.count && chars[level] == "#" {
            level += 1
        }
        guard level >= 1 && level <= 3 else { return nil }
        if level == chars.count {
            return (level: level, text: "")
        }
        guard chars[level] == " " || chars[level] == "\t" else { return nil }
        let rest: String = trimSpacesAndTabs(String(chars[level..<chars.count]))
        return (level: level, text: rest)
    }

    private static func matchCustom(_ line: String) -> (kind: String, title: String?)? {
        let t: String = trimSpacesAndTabs(line)
        guard t.hasPrefix(":::") else { return nil }
        let rest: String = trimSpacesAndTabs(String(t.dropFirst(3)))
        guard !rest.isEmpty else { return nil }

        let kindRaw: String
        let titleRaw: String
        if let spaceIdx = rest.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            kindRaw = String(rest[..<spaceIdx]).lowercased()
            titleRaw = trimSpacesAndTabs(String(rest[spaceIdx...]))
        } else {
            kindRaw = rest.lowercased()
            titleRaw = ""
        }

        guard customKinds.contains(kindRaw) else { return nil }
        return (kind: kindRaw, title: titleRaw.isEmpty ? nil : titleRaw)
    }

    private static func isPartialCustomOpener(_ line: String) -> Bool {
        let t: String = trimSpacesAndTabs(line)
        guard t.hasPrefix(":::") else { return false }
        let rest: String = trimSpacesAndTabs(String(t.dropFirst(3))).lowercased()
        if rest.isEmpty {
            return true
        }
        return customKinds.contains(where: { $0.hasPrefix(rest) })
    }

    private static func isBlockStarter(lines: [String], index i: Int) -> Bool {
        let line: String = lines[i]
        let t: String = trimSpacesAndTabs(line)
        if t.isEmpty || t.hasPrefix("```") || t.hasPrefix(">") || isHorizontalRule(line) {
            return true
        }
        if matchCustom(line) != nil
            || matchHeading(line) != nil
            || matchCheck(line) != nil
            || matchBullet(line) != nil
            || matchOrdered(line) != nil {
            return true
        }
        if i == lines.count - 1 && isPartialCustomOpener(line) {
            return true
        }
        if line.contains("|") && i + 1 < lines.count {
            let cols: Int = splitTableRow(line).count
            if parseTableSeparator(
                lines[i + 1],
                partial: i + 1 == lines.count - 1,
                columnCount: cols
            ) != nil {
                return true
            }
        }
        return false
    }

    // MARK: - Interna hjälpfunktioner för inline och strängar

    private static func appendAttributed(
        nodes: [DocInline],
        intent: InlinePresentationIntent,
        link: URL?,
        into output: inout AttributedString
    ) {
        for node in nodes {
            switch node {
            case .text(let str):
                var container: AttributeContainer = AttributeContainer()
                if !intent.isEmpty {
                    container[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self] = intent
                }
                if let link = link {
                    container[AttributeScopes.FoundationAttributes.LinkAttribute.self] = link
                }
                output.append(AttributedString(tight(str), attributes: container))
            case .lineBreak:
                output.append(AttributedString("\n"))
            case .code(let str):
                var codeIntent: InlinePresentationIntent = intent
                codeIntent.insert(.code)
                var container: AttributeContainer = AttributeContainer()
                container[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self] = codeIntent
                if let link = link {
                    container[AttributeScopes.FoundationAttributes.LinkAttribute.self] = link
                }
                output.append(AttributedString(str, attributes: container))
            case .strong(let children):
                appendAttributed(
                    nodes: children,
                    intent: intent.union(.stronglyEmphasized),
                    link: link,
                    into: &output
                )
            case .emphasis(let children):
                appendAttributed(
                    nodes: children,
                    intent: intent.union(.emphasized),
                    link: link,
                    into: &output
                )
            case .link(let url, let children):
                appendAttributed(
                    nodes: children,
                    intent: intent,
                    link: url,
                    into: &output
                )
            }
        }
    }

    private static func inlinePlainText(_ nodes: [DocInline]) -> String {
        var result: String = ""
        for node in nodes {
            switch node {
            case .text(let str):
                result.append(str)
            case .lineBreak:
                result.append(" ")
            case .code(let str):
                result.append(str)
            case .strong(let children), .emphasis(let children), .link(_, let children):
                result.append(inlinePlainText(children))
            }
        }
        return result
    }

    private static func collectWordsRecursive(_ nodes: [DocInline], into out: inout [String]) {
        for node in nodes {
            switch node {
            case .text(let str):
                for token in tokenize(str) where !token.isWhitespace {
                    out.append(token.text)
                }
            case .code(let str):
                out.append(str)
            case .lineBreak:
                break
            case .strong(let children), .emphasis(let children), .link(_, let children):
                collectWordsRecursive(children, into: &out)
            }
        }
    }

    private static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current: String.UnicodeScalarView = String.UnicodeScalarView()
        var pendingCR: Bool = false

        for scalar in text.unicodeScalars {
            if pendingCR {
                if scalar == "\n" {
                    lines.append(String(current))
                    current = String.UnicodeScalarView()
                    pendingCR = false
                    continue
                } else {
                    lines.append(String(current))
                    current = String.UnicodeScalarView()
                    pendingCR = false
                }
            }
            if scalar == "\r" {
                pendingCR = true
            } else if scalar == "\n" {
                lines.append(String(current))
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }

        if pendingCR {
            lines.append(String(current))
            current = String.UnicodeScalarView()
        }
        lines.append(String(current))
        return lines
    }

    private static func normalizeLineEndings(_ text: String) -> String {
        guard text.unicodeScalars.contains("\r") else { return text }
        var out: String.UnicodeScalarView = String.UnicodeScalarView()
        var pendingCR: Bool = false
        for scalar in text.unicodeScalars {
            if pendingCR {
                if scalar == "\n" {
                    out.append("\n")
                    pendingCR = false
                    continue
                } else {
                    out.append("\n")
                    pendingCR = false
                }
            }
            if scalar == "\r" {
                pendingCR = true
            } else {
                out.append(scalar)
            }
        }
        if pendingCR {
            out.append("\n")
        }
        return String(out)
    }

    private static func trimSpacesAndTabs(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimTrailingSpaces(_ text: String) -> String {
        var end: String.Index = text.endIndex
        while end > text.startIndex {
            let prev: String.Index = text.index(before: end)
            if text[prev] == " " || text[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return String(text[..<end])
    }

    private static func collapseWhitespace(_ text: String) -> String {
        var out: String = ""
        var inSpace: Bool = true
        for ch in text {
            if ch.isWhitespace {
                if !inSpace {
                    out.append(" ")
                    inSpace = true
                }
            } else {
                out.append(ch)
                inSpace = false
            }
        }
        if out.last == " " {
            out.removeLast()
        }
        return out
    }

    private static func isASCIIDigit(_ c: Character) -> Bool {
        c >= "0" && c <= "9"
    }

    private static func isGroupSpace(_ c: Character) -> Bool {
        c == " " || c == "\u{00A0}" || c == "\u{202F}"
    }

    private static func isInlineSpace(_ c: Character) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\r"
    }

    // MARK: - Framåtcachad O(n) inline-skanner (exakt paritet med referens/doc.js)

    private struct InlineScanner {
        enum CacheSlot {
            case tick
            case star
            case lb
            case rb
            case lp
            case rp
            case nl
        }

        let chars: [Character]
        var tick: Int = -2
        var star2: Int = -2
        var star: Int = -2
        var lb: Int = -2
        var rb: Int = -2
        var lp: Int = -2
        var rp: Int = -2
        var nl: Int = -2

        private func cachedValue(for slot: CacheSlot) -> Int {
            switch slot {
            case .tick: return tick
            case .star: return star
            case .lb: return lb
            case .rb: return rb
            case .lp: return lp
            case .rp: return rp
            case .nl: return nl
            }
        }

        private mutating func setCachedValue(_ value: Int, for slot: CacheSlot) {
            switch slot {
            case .tick: tick = value
            case .star: star = value
            case .lb: lb = value
            case .rb: rb = value
            case .lp: lp = value
            case .rp: rp = value
            case .nl: nl = value
            }
        }

        mutating func findChar(_ slot: CacheSlot, _ target: Character, from pos: Int) -> Int {
            let cached: Int = cachedValue(for: slot)
            if cached != -1 && cached < pos {
                var idx: Int = pos
                while idx < chars.count {
                    if chars[idx] == target {
                        setCachedValue(idx, for: slot)
                        return idx
                    }
                    idx += 1
                }
                setCachedValue(-1, for: slot)
                return -1
            }
            return cached
        }

        mutating func findDoubleStar(from pos: Int) -> Int {
            if star2 != -1 && star2 < pos {
                var idx: Int = pos
                while idx + 1 < chars.count {
                    if chars[idx] == "*" && chars[idx + 1] == "*" {
                        star2 = idx
                        return idx
                    }
                    idx += 1
                }
                star2 = -1
                return -1
            }
            return star2
        }

        mutating func lineEnd(from pos: Int, limit to: Int) -> Int {
            let nextNL: Int = findChar(.nl, "\n", from: pos)
            return (nextNL != -1 && nextNL < to) ? nextNL : to
        }

        private func isWordStart(at index: Int) -> Bool {
            if index == 0 {
                return true
            }
            let prev: Character = chars[index - 1]
            return prev == " "
                || prev == "\t"
                || prev == "\n"
                || prev == "\r"
                || prev == "("
                || prev == "["
                || prev == "{"
                || prev == "\""
                || prev == "'"
                || prev == "–"
                || prev == "—"
        }

        mutating func scan(from: Int, to: Int, mask: Int) -> [DocInline] {
            var out: [DocInline] = []
            var i: Int = from
            var buf: Int = from

            while i < to {
                let ch: Character = chars[i]
                if ch == "\n" {
                    if i > buf {
                        out.append(.text(String(chars[buf..<i])))
                    }
                    out.append(.lineBreak)
                    i += 1
                    buf = i
                    continue
                }

                if ch == "`" {
                    let end: Int = findChar(.tick, "`", from: i + 1)
                    let le: Int = lineEnd(from: i + 1, limit: to)
                    if end != -1 && end < le {
                        if i > buf {
                            out.append(.text(String(chars[buf..<i])))
                        }
                        out.append(.code(String(chars[(i + 1)..<end])))
                        i = end + 1
                        buf = i
                        continue
                    }
                    if end == -1 && i + 1 < le {
                        if i > buf {
                            out.append(.text(String(chars[buf..<i])))
                        }
                        out.append(.code(String(chars[(i + 1)..<le])))
                        i = le
                        buf = i
                        continue
                    }
                } else if ch == "*" && i + 1 < to && chars[i + 1] == "*" && (mask & 1) == 0 {
                    if i + 2 < to && !DocText.isInlineSpace(chars[i + 2]) && chars[i + 2] != "*" {
                        var end: Int = findDoubleStar(from: i + 2)
                        let le: Int = lineEnd(from: i + 2, limit: to)
                        if end != -1 && end < le {
                            if end + 2 < le && chars[end + 2] == "*" {
                                end += 1
                            }
                            if i > buf {
                                out.append(.text(String(chars[buf..<i])))
                            }
                            let children: [DocInline] = scan(from: i + 2, to: end, mask: mask | 1)
                            out.append(.strong(children))
                            i = end + 2
                            buf = i
                            continue
                        }
                        if end == -1 {
                            if i > buf {
                                out.append(.text(String(chars[buf..<i])))
                            }
                            let children: [DocInline] = scan(from: i + 2, to: le, mask: mask | 1)
                            out.append(.strong(children))
                            i = le
                            buf = i
                            continue
                        }
                    }
                    i += 2
                    continue
                } else if ch == "*" && (mask & 2) == 0 {
                    if i + 1 < to && !DocText.isInlineSpace(chars[i + 1]) && chars[i + 1] != "*" {
                        let le: Int = lineEnd(from: i + 1, limit: to)
                        var end: Int = findChar(.star, "*", from: i + 1)
                        while end != -1 && end < le {
                            let isDouble: Bool = end + 1 < le && chars[end + 1] == "*"
                            let isTriple: Bool = isDouble && end + 2 < le && chars[end + 2] == "*"
                            if isDouble && !isTriple {
                                end = findChar(.star, "*", from: end + 2)
                                continue
                            }
                            if !DocText.isInlineSpace(chars[end - 1]) {
                                break
                            }
                            end = findChar(.star, "*", from: end + 1)
                        }
                        if end != -1 && end < le {
                            if i > buf {
                                out.append(.text(String(chars[buf..<i])))
                            }
                            let children: [DocInline] = scan(from: i + 1, to: end, mask: mask | 2)
                            out.append(.emphasis(children))
                            i = end + 1
                            buf = i
                            continue
                        }
                        if end == -1 && isWordStart(at: i) {
                            if i > buf {
                                out.append(.text(String(chars[buf..<i])))
                            }
                            let children: [DocInline] = scan(from: i + 1, to: le, mask: mask | 2)
                            out.append(.emphasis(children))
                            i = le
                            buf = i
                            continue
                        }
                    }
                } else if ch == "[" && (mask & 4) == 0 {
                    let rightBracket: Int = findChar(.rb, "]", from: i + 1)
                    let le: Int = lineEnd(from: i + 1, limit: to)
                    if rightBracket != -1 && rightBracket + 1 < le && chars[rightBracket + 1] == "(" {
                        let nestedLeft: Int = findChar(.lb, "[", from: i + 1)
                        if nestedLeft == -1 || nestedLeft > rightBracket {
                            var rightParen: Int = findChar(.rp, ")", from: rightBracket + 2)
                            if rightParen != -1 && rightParen < le {
                                let nestedOpenParen: Int = findChar(.lp, "(", from: rightBracket + 2)
                                if nestedOpenParen != -1 && nestedOpenParen < rightParen {
                                    let nextRightParen: Int = findChar(.rp, ")", from: rightParen + 1)
                                    if nextRightParen != -1 && nextRightParen < le {
                                        rightParen = nextRightParen
                                    }
                                }
                                let rawHref: String = String(chars[(rightBracket + 2)..<rightParen])
                                if let url = DocText.safeURL(rawHref) {
                                    if i > buf {
                                        out.append(.text(String(chars[buf..<i])))
                                    }
                                    let children: [DocInline] = scan(from: i + 1, to: rightBracket, mask: mask | 4)
                                    out.append(.link(url, children))
                                    i = rightParen + 1
                                    buf = i
                                    continue
                                }
                            }
                        }
                    }
                }

                i += 1
            }

            if to > buf {
                out.append(.text(String(chars[buf..<to])))
            }
            return out
        }
    }
}
