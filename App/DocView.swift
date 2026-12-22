import SwiftUI

// MARK: - Publik dokumentvy

struct DocBody: View {
    let text: String
    let live: Bool
    let onToggle: ((Int) -> Void)?

    @State private var toggleBox: DocToggleBox = DocToggleBox()

    init(text: String, live: Bool = false, onToggle: ((Int) -> Void)? = nil) {
        self.text = text
        self.live = live
        self.onToggle = onToggle
    }

    var body: some View {
        let blocks: [DocBlock] = DocText.parse(text)
        let lastID: Int? = blocks.last?.id
        let rows: [IndexedDocBlock] = prepareRows(from: blocks)

        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                let isLast: Bool = (row.block.id == lastID)
                let isActive: Bool = live && isLast

                DocBlockRow(
                    block: row.block,
                    isActive: isActive,
                    isLast: isLast,
                    topSpacing: row.topSpacing,
                    canToggle: onToggle != nil,
                    toggleBox: toggleBox
                )
                .equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(Look.accentText)
    }

    private func prepareRows(from blocks: [DocBlock]) -> [IndexedDocBlock] {
        toggleBox.handler = onToggle
        var result: [IndexedDocBlock] = []
        result.reserveCapacity(blocks.count)
        for index in 0..<blocks.count {
            let previousKind: DocBlock.Kind? = index > 0 ? blocks[index - 1].kind : nil
            let spacing: CGFloat = DocSpacing.between(
                previous: previousKind,
                current: blocks[index].kind
            )
            result.append(IndexedDocBlock(block: blocks[index], topSpacing: spacing))
        }
        return result
    }
}

private struct IndexedDocBlock: Identifiable {
    let block: DocBlock
    let topSpacing: CGFloat
    var id: Int { block.id }
}

// MARK: - Publik förhandsvisning för kort i chatten

struct DocPreview: View {
    let text: String

    init(text: String) {
        self.text = text
    }

    var body: some View {
        let blocks: [DocBlock] = DocText.parse(text)
        let plan: DocPreviewPlan = DocPreviewPlan.make(from: blocks)
        let voiceOverSummary: String = DocText.plain(text, limit: 220)

        DocPreviewContent(plan: plan)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(maxHeight: 150, alignment: .topLeading)
            .clipped()
            .modifier(DocBottomFadeModifier(enabled: plan.shouldFade))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(voiceOverSummary.isEmpty ? "Tomt dokument" : voiceOverSummary)
    }
}

// MARK: - Interna hjälptyper

@MainActor private final class DocToggleBox {
    var handler: ((Int) -> Void)?
}

private enum DocSpacing {
    static func between(previous: DocBlock.Kind?, current: DocBlock.Kind) -> CGFloat {
        guard let previous = previous else {
            return 0
        }
        if case .heading = previous {
            switch current {
            case .paragraph, .bullets, .numbers:
                return 8
            default:
                break
            }
        }
        return Swift.max(bottomMargin(for: previous), topMargin(for: current))
    }

    private static func topMargin(for kind: DocBlock.Kind) -> CGFloat {
        switch kind {
        case .heading:
            return 22
        case .paragraph, .bullets, .numbers:
            return 10
        case .checks:
            return 12
        case .quote, .code, .table:
            return 14
        case .stats, .bars, .timeline:
            return 16
        case .rule:
            return 20
        }
    }

    private static func bottomMargin(for kind: DocBlock.Kind) -> CGFloat {
        switch kind {
        case .heading:
            return 8
        case .paragraph, .bullets, .numbers:
            return 10
        case .checks:
            return 12
        case .quote, .code, .table:
            return 14
        case .stats, .bars, .timeline:
            return 16
        case .rule:
            return 20
        }
    }
}

private struct DocTextStyle: Equatable {
    enum Family: Equatable {
        case sans
        case serif
        case mono
    }

    let family: Family
    let size: CGFloat
    let weight: Font.Weight
    let textStyle: Font.TextStyle

    func font(bold: Bool, italic: Bool) -> Font {
        var resolved: Font
        switch family {
        case .sans:
            let w: Font.Weight = bold ? strongWeight(from: weight) : weight
            resolved = Look.sans(size, w, relativeTo: textStyle)
        case .serif:
            let w: Font.Weight = bold ? strongWeight(from: weight) : weight
            resolved = Look.serif(size, w, relativeTo: textStyle)
        case .mono:
            let w: Font.Weight = bold ? .semibold : weight
            resolved = Font.system(size: size, weight: w, design: .monospaced)
        }
        if italic {
            resolved = resolved.italic()
        }
        return resolved
    }

    var inlineCodeFont: Font {
        Font.system(size: Swift.max(11, size * 0.88), weight: .regular, design: .monospaced)
    }

    private func strongWeight(from base: Font.Weight) -> Font.Weight {
        switch base {
        case .medium, .semibold, .bold, .heavy, .black:
            return .bold
        default:
            return .semibold
        }
    }

    static let body: DocTextStyle = DocTextStyle(family: .sans, size: 16, weight: .regular, textStyle: .body)
    static let quote: DocTextStyle = DocTextStyle(family: .serif, size: 16, weight: .regular, textStyle: .body)
    static let code: DocTextStyle = DocTextStyle(family: .mono, size: 13.5, weight: .regular, textStyle: .callout)
    static let tableHeader: DocTextStyle = DocTextStyle(family: .sans, size: 13.5, weight: .medium, textStyle: .footnote)
    static let tableCell: DocTextStyle = DocTextStyle(family: .sans, size: 14.5, weight: .regular, textStyle: .subheadline)
    static let blockTitle: DocTextStyle = DocTextStyle(family: .serif, size: 17, weight: .medium, textStyle: .headline)
    static let statLabel: DocTextStyle = DocTextStyle(family: .sans, size: 13, weight: .regular, textStyle: .footnote)
    static let statValue: DocTextStyle = DocTextStyle(family: .serif, size: 28, weight: .medium, textStyle: .title)
    static let statNote: DocTextStyle = DocTextStyle(family: .sans, size: 12, weight: .regular, textStyle: .caption)
    static let barText: DocTextStyle = DocTextStyle(family: .sans, size: 14, weight: .regular, textStyle: .subheadline)
    static let timelineTime: DocTextStyle = DocTextStyle(family: .sans, size: 14, weight: .regular, textStyle: .subheadline)
    static let timelineTitle: DocTextStyle = DocTextStyle(family: .sans, size: 15.5, weight: .medium, textStyle: .body)
    static let timelineNote: DocTextStyle = DocTextStyle(family: .sans, size: 13.5, weight: .regular, textStyle: .footnote)

    static func heading(_ level: Int) -> DocTextStyle {
        switch level {
        case 1:
            return DocTextStyle(family: .serif, size: 26, weight: .medium, textStyle: .title)
        case 2:
            return DocTextStyle(family: .serif, size: 21, weight: .medium, textStyle: .title2)
        default:
            return DocTextStyle(family: .serif, size: 18, weight: .medium, textStyle: .title3)
        }
    }
}

private struct DocHairline: View {
    @Environment(\.displayScale) private var displayScale: CGFloat

    var body: some View {
        Rectangle()
            .fill(Look.line)
            .frame(height: 1.0 / Swift.max(displayScale, 1.0))
    }
}

// MARK: - Blockrad med Equatable (hindrar omritning av klara block)

private struct DocBlockRow: View, Equatable {
    let block: DocBlock
    let isActive: Bool
    let isLast: Bool
    let topSpacing: CGFloat
    let canToggle: Bool
    let toggleBox: DocToggleBox

    nonisolated static func == (lhs: DocBlockRow, rhs: DocBlockRow) -> Bool {
        lhs.block == rhs.block
            && lhs.isActive == rhs.isActive
            && lhs.isLast == rhs.isLast
            && lhs.topSpacing == rhs.topSpacing
            && lhs.canToggle == rhs.canToggle
            && lhs.toggleBox === rhs.toggleBox
    }

    var body: some View {
        blockContent
            .padding(.top, topSpacing)
    }

    @ViewBuilder
    private var blockContent: some View {
        switch block.kind {
        case .heading(let level, let text):
            DocHeadingBlock(level: level, text: text, isActive: isActive, isLast: isLast)
        case .paragraph(let text):
            DocParagraphBlock(text: text, isActive: isActive, isLast: isLast)
        case .bullets(let items):
            DocListBlock(items: items, startNumber: nil, isActive: isActive, isLast: isLast)
        case .numbers(let items, let start):
            DocListBlock(items: items, startNumber: start, isActive: isActive, isLast: isLast)
        case .checks(let items):
            DocChecklistBlock(
                items: items,
                isActive: isActive,
                isLast: isLast,
                canToggle: canToggle,
                toggleBox: toggleBox
            )
        case .table(let header, let rows, let alignments):
            DocTableBlock(
                header: header,
                rows: rows,
                alignments: alignments,
                isActive: isActive,
                isLast: isLast
            )
        case .quote(let text):
            DocQuoteBlock(text: text, isActive: isActive, isLast: isLast)
        case .rule:
            DocHairline()
                .accessibilityHidden(true)
        case .code(let text, let language):
            DocCodeBlock(text: text, language: language, isActive: isActive, isLast: isLast)
        case .stats(let title, let items):
            DocStatsBlock(title: title, items: items, isActive: isActive, isLast: isLast)
        case .bars(let title, let items):
            DocBarsBlock(title: title, items: items, isActive: isActive, isLast: isLast)
        case .timeline(let title, let items):
            DocTimelineBlock(title: title, items: items, isActive: isActive, isLast: isLast)
        }
    }
}

// MARK: - Inline-ritare och levande lerfärgstoning

private enum DocInlineRenderer {
    static let fadeDuration: TimeInterval = 1.0

    static func renderStatic(
        nodes: [DocInline],
        style: DocTextStyle,
        baseColor: Color,
        strikethrough: Bool
    ) -> AttributedString {
        var output: AttributedString = AttributedString()
        appendStatic(
            nodes: nodes,
            style: style,
            baseColor: baseColor,
            strikethrough: strikethrough,
            bold: false,
            italic: false,
            link: nil,
            into: &output
        )
        return output
    }

    static func renderLive(
        nodes: [DocInline],
        style: DocTextStyle,
        baseColor: Color,
        strikethrough: Bool,
        knownWords: [String],
        born: [TimeInterval],
        now: TimeInterval,
        freshByDefault: Bool
    ) -> AttributedString {
        var output: AttributedString = AttributedString()
        var wordCursor: Int = 0
        appendLive(
            nodes: nodes,
            style: style,
            baseColor: baseColor,
            strikethrough: strikethrough,
            bold: false,
            italic: false,
            link: nil,
            knownWords: knownWords,
            born: born,
            now: now,
            freshByDefault: freshByDefault,
            wordCursor: &wordCursor,
            into: &output
        )
        return output
    }

    private static func wordColor(
        token: String,
        index: Int,
        knownWords: [String],
        born: [TimeInterval],
        now: TimeInterval,
        baseColor: Color,
        freshByDefault: Bool
    ) -> Color {
        let birthTime: TimeInterval
        if index < knownWords.count && index < born.count && knownWords[index] == token {
            birthTime = born[index]
        } else if freshByDefault {
            birthTime = now
        } else {
            birthTime = 0
        }

        if birthTime <= 0 {
            return baseColor
        }
        let age: TimeInterval = Swift.max(0, now - birthTime)
        if age >= fadeDuration {
            return baseColor
        }
        let progress: Double = age / fadeDuration
        let eased: Double = 1.0 - (1.0 - progress) * (1.0 - progress)
        return Look.accent.mix(with: baseColor, by: eased, in: .perceptual)
    }

    private static func makeTextContainer(
        style: DocTextStyle,
        color: Color,
        strikethrough: Bool,
        bold: Bool,
        italic: Bool,
        link: URL?
    ) -> AttributeContainer {
        var container: AttributeContainer = AttributeContainer()
        container[AttributeScopes.SwiftUIAttributes.FontAttribute.self] = style.font(bold: bold, italic: italic)
        container[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = color

        var intent: InlinePresentationIntent = InlinePresentationIntent()
        if bold {
            intent.insert(.stronglyEmphasized)
        }
        if italic {
            intent.insert(.emphasized)
        }
        if !intent.isEmpty {
            container[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self] = intent
        }
        if let link = link {
            container[AttributeScopes.FoundationAttributes.LinkAttribute.self] = link
            container[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] =
                Text.LineStyle(pattern: .solid, color: Look.accent)
        }
        if strikethrough {
            container[AttributeScopes.SwiftUIAttributes.StrikethroughStyleAttribute.self] =
                Text.LineStyle(pattern: .solid, color: color)
        }
        return container
    }

    private static func makeCodeContainer(
        style: DocTextStyle,
        color: Color,
        strikethrough: Bool,
        link: URL?
    ) -> AttributeContainer {
        var container: AttributeContainer = AttributeContainer()
        container[AttributeScopes.SwiftUIAttributes.FontAttribute.self] = style.inlineCodeFont
        container[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = color
        container[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = Look.panel
        container[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self] =
            InlinePresentationIntent.code
        if let link = link {
            container[AttributeScopes.FoundationAttributes.LinkAttribute.self] = link
            container[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] =
                Text.LineStyle(pattern: .solid, color: Look.accent)
        }
        if strikethrough {
            container[AttributeScopes.SwiftUIAttributes.StrikethroughStyleAttribute.self] =
                Text.LineStyle(pattern: .solid, color: color)
        }
        return container
    }

    private static func appendStatic(
        nodes: [DocInline],
        style: DocTextStyle,
        baseColor: Color,
        strikethrough: Bool,
        bold: Bool,
        italic: Bool,
        link: URL?,
        into output: inout AttributedString
    ) {
        for node in nodes {
            switch node {
            case .text(let str):
                let attrs: AttributeContainer = makeTextContainer(
                    style: style,
                    color: baseColor,
                    strikethrough: strikethrough,
                    bold: bold,
                    italic: italic,
                    link: link
                )
                output.append(AttributedString(str, attributes: attrs))
            case .lineBreak:
                output.append(AttributedString("\n"))
            case .code(let str):
                let attrs: AttributeContainer = makeCodeContainer(
                    style: style,
                    color: baseColor,
                    strikethrough: strikethrough,
                    link: link
                )
                output.append(AttributedString(str, attributes: attrs))
            case .strong(let children):
                appendStatic(
                    nodes: children,
                    style: style,
                    baseColor: baseColor,
                    strikethrough: strikethrough,
                    bold: true,
                    italic: italic,
                    link: link,
                    into: &output
                )
            case .emphasis(let children):
                appendStatic(
                    nodes: children,
                    style: style,
                    baseColor: baseColor,
                    strikethrough: strikethrough,
                    bold: bold,
                    italic: true,
                    link: link,
                    into: &output
                )
            case .link(let url, let children):
                appendStatic(
                    nodes: children,
                    style: style,
                    baseColor: baseColor,
                    strikethrough: strikethrough,
                    bold: bold,
                    italic: italic,
                    link: url,
                    into: &output
                )
            }
        }
    }

    private static func appendLive(
        nodes: [DocInline],
        style: DocTextStyle,
        baseColor: Color,
        strikethrough: Bool,
        bold: Bool,
        italic: Bool,
        link: URL?,
        knownWords: [String],
        born: [TimeInterval],
        now: TimeInterval,
        freshByDefault: Bool,
        wordCursor: inout Int,
        into output: inout AttributedString
    ) {
        for node in nodes {
            switch node {
            case .text(let str):
                let tokens: [DocText.TextToken] = DocText.tokenize(str)
                for token in tokens {
                    let color: Color
                    if token.isWhitespace {
                        color = baseColor
                    } else {
                        color = wordColor(
                            token: token.text,
                            index: wordCursor,
                            knownWords: knownWords,
                            born: born,
                            now: now,
                            baseColor: baseColor,
                            freshByDefault: freshByDefault
                        )
                        wordCursor += 1
                    }
                    let attrs: AttributeContainer = makeTextContainer(
                        style: style,
                        color: color,
                        strikethrough: strikethrough,
                        bold: bold,
                        italic: italic,
                        link: link
                    )
                    output.append(AttributedString(token.text, attributes: attrs))
                }
            case .lineBreak:
                output.append(AttributedString("\n"))
            case .code(let str):
                let color: Color = wordColor(
                    token: str,
                    index: wordCursor,
                    knownWords: knownWords,
                    born: born,
                    now: now,
                    baseColor: baseColor,
                    freshByDefault: freshByDefault
                )
                wordCursor += 1
                let attrs: AttributeContainer = makeCodeContainer(
                    style: style,
                    color: color,
                    strikethrough: strikethrough,
                    link: link
                )
                output.append(AttributedString(str, attributes: attrs))
            case .strong(let children):
                appendLive(
                    nodes: children,
                    style: style,
                    baseColor: baseColor,
                    strikethrough: strikethrough,
                    bold: true,
                    italic: italic,
                    link: link,
                    knownWords: knownWords,
                    born: born,
                    now: now,
                    freshByDefault: freshByDefault,
                    wordCursor: &wordCursor,
                    into: &output
                )
            case .emphasis(let children):
                appendLive(
                    nodes: children,
                    style: style,
                    baseColor: baseColor,
                    strikethrough: strikethrough,
                    bold: bold,
                    italic: true,
                    link: link,
                    knownWords: knownWords,
                    born: born,
                    now: now,
                    freshByDefault: freshByDefault,
                    wordCursor: &wordCursor,
                    into: &output
                )
            case .link(let url, let children):
                appendLive(
                    nodes: children,
                    style: style,
                    baseColor: baseColor,
                    strikethrough: strikethrough,
                    bold: bold,
                    italic: italic,
                    link: url,
                    knownWords: knownWords,
                    born: born,
                    now: now,
                    freshByDefault: freshByDefault,
                    wordCursor: &wordCursor,
                    into: &output
                )
            }
        }
    }
}

private struct DocLiveText: View {
    let text: String
    let style: DocTextStyle
    let baseColor: Color
    let isRawCode: Bool
    let strikethrough: Bool
    let isActive: Bool
    let isLast: Bool
    let lineSpacing: CGFloat
    let tracking: CGFloat
    let monospacedDigits: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool
    @State private var words: [String] = []
    @State private var born: [TimeInterval] = []
    @State private var animatingUntil: TimeInterval = 0
    @State private var initialized: Bool = false

    init(
        text: String,
        style: DocTextStyle,
        baseColor: Color = Look.ink,
        isRawCode: Bool = false,
        strikethrough: Bool = false,
        isActive: Bool,
        isLast: Bool,
        lineSpacing: CGFloat = 4,
        tracking: CGFloat = 0,
        monospacedDigits: Bool = false
    ) {
        self.text = text
        self.style = style
        self.baseColor = baseColor
        self.isRawCode = isRawCode
        self.strikethrough = strikethrough
        self.isActive = isActive
        self.isLast = isLast
        self.lineSpacing = lineSpacing
        self.tracking = tracking
        self.monospacedDigits = monospacedDigits
    }

    var body: some View {
        let nodes: [DocInline] = parsedNodes(for: text)

        if !isLast || reduceMotion {
            let rendered: AttributedString = DocInlineRenderer.renderStatic(
                nodes: nodes,
                style: style,
                baseColor: baseColor,
                strikethrough: strikethrough
            )
            styledText(rendered)
        } else {
            let isPaused: Bool = animatingUntil <= 0
            TimelineView(.animation(minimumInterval: nil, paused: isPaused)) { context in
                let now: TimeInterval = context.date.timeIntervalSinceReferenceDate
                let showFresh: Bool = animatingUntil > 0 || (!initialized && isActive)
                let rendered: AttributedString = showFresh
                    ? DocInlineRenderer.renderLive(
                        nodes: nodes,
                        style: style,
                        baseColor: baseColor,
                        strikethrough: strikethrough,
                        knownWords: words,
                        born: born,
                        now: now,
                        freshByDefault: isActive
                    )
                    : DocInlineRenderer.renderStatic(
                        nodes: nodes,
                        style: style,
                        baseColor: baseColor,
                        strikethrough: strikethrough
                    )
                styledText(rendered)
            }
            .onAppear {
                handleAppear()
            }
            .onChange(of: text) { _, newText in
                handleTextChange(newText)
            }
            .onChange(of: isLast) { _, nowLast in
                if !nowLast {
                    born = Array(repeating: 0, count: words.count)
                    animatingUntil = 0
                }
            }
            .task(id: animatingUntil) {
                await waitUntilSettled()
            }
        }
    }

    @ViewBuilder
    private func styledText(_ attributed: AttributedString) -> some View {
        if monospacedDigits {
            Text(attributed)
                .font(style.font(bold: false, italic: false))
                .tracking(tracking)
                .monospacedDigit()
                .lineSpacing(lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(attributed)
                .font(style.font(bold: false, italic: false))
                .tracking(tracking)
                .lineSpacing(lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func parsedNodes(for source: String) -> [DocInline] {
        isRawCode ? [.text(source)] : DocText.parseInline(source)
    }

    private func handleAppear() {
        let currentWords: [String] = DocText.collectWords(parsedNodes(for: text))
        words = currentWords
        if isActive && !reduceMotion && !currentWords.isEmpty {
            let now: TimeInterval = Date().timeIntervalSinceReferenceDate
            born = Array(repeating: now, count: currentWords.count)
            animatingUntil = now + DocInlineRenderer.fadeDuration + 0.05
        } else {
            born = Array(repeating: 0, count: currentWords.count)
            animatingUntil = 0
        }
        initialized = true
    }

    private func handleTextChange(_ newText: String) {
        let newWords: [String] = DocText.collectWords(parsedNodes(for: newText))
        if isActive && !reduceMotion {
            let now: TimeInterval = Date().timeIntervalSinceReferenceDate
            let nextBorn: [TimeInterval] = DocText.diffWords(
                old: words,
                new: newWords,
                oldBorn: born,
                now: now
            )
            words = newWords
            born = nextBorn
            let hasFresh: Bool = nextBorn.contains { ts in
                ts > 0 && (now - ts) < DocInlineRenderer.fadeDuration
            }
            if hasFresh {
                animatingUntil = Swift.max(animatingUntil, now + DocInlineRenderer.fadeDuration + 0.05)
            }
        } else {
            words = newWords
            born = Array(repeating: 0, count: newWords.count)
            animatingUntil = 0
        }
    }

    private func waitUntilSettled() async {
        guard animatingUntil > 0 else { return }
        let remaining: TimeInterval = animatingUntil - Date().timeIntervalSinceReferenceDate
        let clamped: TimeInterval = Swift.min(Swift.max(remaining, 0), 5.0)
        if clamped > 0 {
            let nanos: UInt64 = UInt64(clamped * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
        }
        if !Task.isCancelled {
            animatingUntil = 0
        }
    }
}

// MARK: - Rubrik, stycke, listor, citat och kod

private struct DocHeadingBlock: View {
    let level: Int
    let text: String
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        DocLiveText(
            text: text,
            style: DocTextStyle.heading(level),
            baseColor: Look.ink,
            isActive: isActive,
            isLast: isLast,
            lineSpacing: 3,
            tracking: -0.2
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct DocParagraphBlock: View {
    let text: String
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        DocLiveText(
            text: text,
            style: .body,
            baseColor: Look.ink,
            isActive: isActive,
            isLast: isLast,
            lineSpacing: 5
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DocListBlock: View {
    let items: [DocBlock.ListItem]
    let startNumber: Int?
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        let indexed: [IndexedListItem] = makeIndexed()
        VStack(alignment: .leading, spacing: 6) {
            ForEach(indexed) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let start = startNumber {
                        Text("\(start + entry.index).")
                            .font(Look.sans(15, .regular, relativeTo: .body))
                            .monospacedDigit()
                            .foregroundStyle(Look.muted)
                            .frame(minWidth: 22, alignment: .trailing)
                    } else {
                        Text("•")
                            .font(Look.sans(16, .regular, relativeTo: .body))
                            .foregroundStyle(Look.muted)
                            .frame(width: 14, alignment: .center)
                            .accessibilityHidden(true)
                    }

                    DocLiveText(
                        text: entry.item.text,
                        style: .body,
                        baseColor: Look.ink,
                        isActive: isActive,
                        isLast: isLast,
                        lineSpacing: 5
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func makeIndexed() -> [IndexedListItem] {
        var out: [IndexedListItem] = []
        out.reserveCapacity(items.count)
        for i in 0..<items.count {
            out.append(IndexedListItem(index: i, item: items[i]))
        }
        return out
    }
}

private struct IndexedListItem: Identifiable {
    let index: Int
    let item: DocBlock.ListItem
    var id: Int { item.id }
}

private struct DocQuoteBlock: View {
    let text: String
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        DocLiveText(
            text: text,
            style: .quote,
            baseColor: Look.muted,
            isActive: isActive,
            isLast: isLast,
            lineSpacing: 5
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .padding(.leading, 14)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Look.accent)
                .frame(width: 2)
        }
    }
}

private struct DocCodeBlock: View {
    let text: String
    let language: String?
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lang = language, !lang.isEmpty {
                Text(lang)
                    .font(Look.sans(11.5, .medium, relativeTo: .caption2))
                    .foregroundStyle(Look.faint)
                    .accessibilityLabel("Kodblock, \(lang)")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                DocLiveText(
                    text: text,
                    style: .code,
                    baseColor: Look.ink,
                    isRawCode: true,
                    isActive: isActive,
                    isLast: isLast,
                    lineSpacing: 4
                )
                .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Checklista

private struct DocChecklistBlock: View {
    let items: [DocBlock.CheckItem]
    let isActive: Bool
    let isLast: Bool
    let canToggle: Bool
    let toggleBox: DocToggleBox

    var body: some View {
        let lastID: Int? = items.last?.id
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                DocChecklistRow(
                    item: item,
                    isActive: isActive,
                    isLast: isLast,
                    canToggle: canToggle,
                    toggleBox: toggleBox
                )
                if item.id != lastID {
                    DocHairline()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DocChecklistRow: View {
    let item: DocBlock.CheckItem
    let isActive: Bool
    let isLast: Bool
    let canToggle: Bool
    let toggleBox: DocToggleBox

    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool
    @State private var toggleCount: Int = 0

    var body: some View {
        let plainLabel: String = DocText.stripInline(item.text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let voiceLabel: String = plainLabel.isEmpty ? "Rad \(item.line + 1)" : plainLabel

        Button {
            toggleCount += 1
            toggleBox.handler?(item.line)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                checkboxCircle
                DocLiveText(
                    text: item.text,
                    style: .body,
                    baseColor: item.checked ? Look.faint : Look.ink,
                    strikethrough: item.checked,
                    isActive: isActive,
                    isLast: isLast,
                    lineSpacing: 4
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canToggle)
        .sensoryFeedback(.selection, trigger: toggleCount)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(canToggle ? .isButton : [])
        .accessibilityLabel(voiceLabel)
        .accessibilityValue(item.checked ? "Avbockad" : "Ej avbockad")
        .accessibilityHint(
            canToggle ? (item.checked ? "Tryck för att avmarkera" : "Tryck för att bocka av") : ""
        )
    }

    private var checkboxCircle: some View {
        ZStack {
            if item.checked {
                Circle()
                    .fill(Look.accent)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white)
            } else {
                Circle()
                    .strokeBorder(Look.faint, lineWidth: 1.5)
            }
        }
        .frame(width: 22, height: 22)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: item.checked)
        .accessibilityHidden(true)
    }
}

// MARK: - Tabell (delar bredd upp till 3 kolumner, rullar i sidled vid > 3)

private struct DocTableBlock: View {
    let header: [String]
    let rows: [[String]]
    let alignments: [DocBlock.ColumnAlignment]
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        let colCount: Int = Swift.max(header.count, rows.map { $0.count }.max() ?? 0)
        if colCount > 3 {
            let widths: [CGFloat] = computeColumnWidths(colCount: colCount)
            ScrollView(.horizontal, showsIndicators: true) {
                tableStack(colCount: colCount, fixedWidths: widths)
            }
        } else if colCount > 0 {
            tableStack(colCount: colCount, fixedWidths: nil)
        }
    }

    private func tableStack(colCount: Int, fixedWidths: [CGFloat]?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            tableRow(
                cells: header,
                colCount: colCount,
                fixedWidths: fixedWidths,
                isHeader: true
            )
            .background(Look.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            ForEach(0..<rows.count, id: \.self) { rowIndex in
                tableRow(
                    cells: rows[rowIndex],
                    colCount: colCount,
                    fixedWidths: fixedWidths,
                    isHeader: false
                )
                if rowIndex < rows.count - 1 {
                    DocHairline()
                }
            }
        }
    }

    private func tableRow(
        cells: [String],
        colCount: Int,
        fixedWidths: [CGFloat]?,
        isHeader: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<colCount, id: \.self) { col in
                let raw: String = col < cells.count ? cells[col] : ""
                let align: Alignment = frameAlignment(for: col)
                let textAlign: TextAlignment = multilineAlignment(for: col)
                let headerTitle: String = col < header.count ? DocText.stripInline(header[col]) : ""

                DocTableCell(
                    text: raw,
                    headerTitle: isHeader ? nil : headerTitle,
                    isHeader: isHeader,
                    frameAlignment: align,
                    textAlignment: textAlign,
                    fixedWidth: fixedWidths?[col],
                    isActive: isActive,
                    isLast: isLast
                )
            }
        }
    }

    private func computeColumnWidths(colCount: Int) -> [CGFloat] {
        var widths: [CGFloat] = []
        for col in 0..<colCount {
            var maxChars: Int = col < header.count ? DocText.stripInline(header[col]).count : 0
            for row in rows {
                if col < row.count {
                    maxChars = Swift.max(maxChars, DocText.stripInline(row[col]).count)
                }
            }
            let estimated: CGFloat = CGFloat(maxChars) * 8.5 + 24
            widths.append(Swift.min(180, Swift.max(88, estimated)))
        }
        return widths
    }

    private func alignment(for col: Int) -> DocBlock.ColumnAlignment {
        col < alignments.count ? alignments[col] : .leading
    }

    private func frameAlignment(for col: Int) -> Alignment {
        switch alignment(for: col) {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }

    private func multilineAlignment(for col: Int) -> TextAlignment {
        switch alignment(for: col) {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

private struct DocTableCell: View {
    let text: String
    let headerTitle: String?
    let isHeader: Bool
    let frameAlignment: Alignment
    let textAlignment: TextAlignment
    let fixedWidth: CGFloat?
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        let plainText: String = DocText.stripInline(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        Group {
            if let width = fixedWidth {
                cellText
                    .frame(width: width, alignment: frameAlignment)
            } else {
                cellText
                    .frame(maxWidth: .infinity, alignment: frameAlignment)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(cellVoiceOverLabel(plainText: plainText))
        .accessibilityAddTraits(isHeader ? .isHeader : [])
    }

    private var cellText: some View {
        DocLiveText(
            text: text,
            style: isHeader ? .tableHeader : .tableCell,
            baseColor: isHeader ? Look.muted : Look.ink,
            isActive: isActive,
            isLast: isLast,
            lineSpacing: 3
        )
        .multilineTextAlignment(textAlignment)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    private func cellVoiceOverLabel(plainText: String) -> String {
        if let header = headerTitle, !header.isEmpty, !plainText.isEmpty {
            return "\(header): \(plainText)"
        }
        return plainText
    }
}

// MARK: - :::siffror

private struct DocBlockTitle: View {
    let title: String
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        DocLiveText(
            text: title,
            style: .blockTitle,
            baseColor: Look.ink,
            isActive: isActive,
            isLast: isLast,
            lineSpacing: 3
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct DocStatsBlock: View {
    let title: String?
    let items: [DocBlock.Stat]
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        let rowCount: Int = (items.count + 1) / 2

        VStack(alignment: .leading, spacing: 10) {
            if let title = title, !title.isEmpty {
                DocBlockTitle(title: title, isActive: isActive, isLast: isLast)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<rowCount, id: \.self) { row in
                    let leftIndex: Int = row * 2
                    let rightIndex: Int = leftIndex + 1
                    HStack(alignment: .top, spacing: 10) {
                        DocStatCard(
                            stat: items[leftIndex],
                            isActive: isActive,
                            isLast: isLast
                        )
                        if rightIndex < items.count {
                            DocStatCard(
                                stat: items[rightIndex],
                                isActive: isActive,
                                isLast: isLast
                            )
                        } else {
                            Color.clear
                                .frame(maxWidth: .infinity, maxHeight: 1)
                                .accessibilityHidden(true)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DocStatCard: View {
    let stat: DocBlock.Stat
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !stat.label.isEmpty {
                DocLiveText(
                    text: stat.label,
                    style: .statLabel,
                    baseColor: Look.muted,
                    isActive: isActive,
                    isLast: isLast,
                    lineSpacing: 2
                )
                .padding(.bottom, 4)
            }

            DocCountUpValue(
                value: stat.value,
                isActive: isActive,
                isLast: isLast
            )

            if let note = stat.note, !note.isEmpty {
                DocLiveText(
                    text: note,
                    style: .statNote,
                    baseColor: Look.muted,
                    isActive: isActive,
                    isLast: isLast,
                    lineSpacing: 2
                )
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Look.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(voiceOverLabel)
    }

    private var voiceOverLabel: String {
        let parts: [String] = [stat.label, stat.value, stat.note ?? ""]
            .map { DocText.stripInline($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: ", ")
    }
}

private struct DocCountUpValue: View {
    let value: String
    let isActive: Bool
    let isLast: Bool

    private static let countDuration: TimeInterval = 0.9

    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool
    @State private var fromValue: Double = 0
    @State private var toValue: Double = 0
    @State private var startTime: TimeInterval = 0
    @State private var animEnd: TimeInterval = 0
    @State private var initialized: Bool = false

    var body: some View {
        let plainValue: String = DocText.stripInline(value)
        let parsed: DocText.FormattedNumber? = DocText.parseNumber(plainValue)

        if let spec = parsed {
            if !isLast || reduceMotion {
                valueText(plainValue, color: Look.ink)
            } else {
                let isPaused: Bool = animEnd <= 0
                TimelineView(.animation(minimumInterval: nil, paused: isPaused)) { context in
                    let now: TimeInterval = context.date.timeIntervalSinceReferenceDate
                    let frame: (String, Color) = renderedFrame(
                        spec: spec,
                        targetText: plainValue,
                        now: now
                    )
                    valueText(frame.0, color: frame.1)
                }
                .onAppear {
                    handleAppear(spec: spec)
                }
                .onChange(of: value) { _, newValue in
                    handleValueChange(newValue)
                }
                .onChange(of: isLast) { _, nowLast in
                    if !nowLast {
                        animEnd = 0
                    }
                }
                .task(id: animEnd) {
                    await waitUntilDone()
                }
            }
        } else {
            DocLiveText(
                text: value,
                style: .statValue,
                baseColor: Look.ink,
                isActive: isActive,
                isLast: isLast,
                lineSpacing: 2,
                monospacedDigits: true
            )
        }
    }

    private func valueText(_ display: String, color: Color) -> some View {
        Text(display)
            .font(Look.serif(28, .medium, relativeTo: .title))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func renderedFrame(
        spec: DocText.FormattedNumber,
        targetText: String,
        now: TimeInterval
    ) -> (String, Color) {
        if !initialized && isActive && spec.value != 0 {
            return (spec.formatted(0), Look.accent)
        }
        guard animEnd > 0 else {
            return (targetText, Look.ink)
        }
        let elapsed: TimeInterval = Swift.max(0, now - startTime)
        let t: Double = Swift.min(1.0, elapsed / Self.countDuration)
        if t >= 1.0 {
            return (targetText, Look.ink)
        }
        let inv: Double = 1.0 - t
        let eased: Double = 1.0 - inv * inv * inv
        let current: Double = fromValue + (toValue - fromValue) * eased
        let color: Color = Look.accent.mix(with: Look.ink, by: eased, in: .perceptual)
        return (spec.formatted(current), color)
    }

    private func handleAppear(spec: DocText.FormattedNumber) {
        if isActive && !reduceMotion && spec.value != 0 {
            let now: TimeInterval = Date().timeIntervalSinceReferenceDate
            fromValue = 0
            toValue = spec.value
            startTime = now
            animEnd = now + Self.countDuration + 0.05
        } else {
            fromValue = spec.value
            toValue = spec.value
            startTime = 0
            animEnd = 0
        }
        initialized = true
    }

    private func handleValueChange(_ newValue: String) {
        let plainNew: String = DocText.stripInline(newValue)
        guard let spec = DocText.parseNumber(plainNew) else {
            animEnd = 0
            return
        }
        if isActive && !reduceMotion {
            let now: TimeInterval = Date().timeIntervalSinceReferenceDate
            let currentDisplayed: Double
            if animEnd > 0 {
                let elapsed: TimeInterval = Swift.max(0, now - startTime)
                let t: Double = Swift.min(1.0, elapsed / Self.countDuration)
                let inv: Double = 1.0 - t
                let eased: Double = 1.0 - inv * inv * inv
                currentDisplayed = fromValue + (toValue - fromValue) * eased
            } else {
                currentDisplayed = toValue
            }
            fromValue = currentDisplayed
            toValue = spec.value
            startTime = now
            animEnd = now + Self.countDuration + 0.05
        } else {
            fromValue = spec.value
            toValue = spec.value
            startTime = 0
            animEnd = 0
        }
    }

    private func waitUntilDone() async {
        guard animEnd > 0 else { return }
        let remaining: TimeInterval = animEnd - Date().timeIntervalSinceReferenceDate
        let clamped: TimeInterval = Swift.min(Swift.max(remaining, 0), 5.0)
        if clamped > 0 {
            let nanos: UInt64 = UInt64(clamped * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
        }
        if !Task.isCancelled {
            animEnd = 0
        }
    }
}

// MARK: - :::staplar

private struct DocBarsBlock: View {
    let title: String?
    let items: [DocBlock.Bar]
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        let maxValue: Double = items.reduce(0.0) { partial, bar in
            Swift.max(partial, bar.number)
        }
        let maxLabelChars: Int = items.reduce(0) { partial, bar in
            Swift.max(partial, DocText.stripInline(bar.label).count)
        }
        let maxValueChars: Int = items.reduce(0) { partial, bar in
            Swift.max(partial, DocText.stripInline(bar.value).count)
        }
        let labelWidth: CGFloat = Swift.min(112, Swift.max(50, CGFloat(maxLabelChars) * 8.0 + 6))
        let valueWidth: CGFloat = Swift.min(104, Swift.max(36, CGFloat(maxValueChars) * 8.5 + 4))

        VStack(alignment: .leading, spacing: 10) {
            if let title = title, !title.isEmpty {
                DocBlockTitle(title: title, isActive: isActive, isLast: isLast)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(items) { bar in
                    let fraction: CGFloat = maxValue > 0
                        ? CGFloat(Swift.min(1.0, Swift.max(0.0, bar.number / maxValue)))
                        : 0
                    let plainLabel: String = DocText.stripInline(bar.label)
                    let plainVal: String = DocText.stripInline(bar.value)
                    let voiceLabel: String = [plainLabel, plainVal]
                        .filter { !$0.isEmpty }
                        .joined(separator: ", ")

                    HStack(alignment: .center, spacing: 10) {
                        DocLiveText(
                            text: bar.label,
                            style: .barText,
                            baseColor: Look.ink,
                            isActive: isActive,
                            isLast: isLast,
                            lineSpacing: 2
                        )
                        .frame(width: labelWidth, alignment: .leading)

                        DocBarTrack(fraction: fraction, isActive: isActive)
                            .frame(maxWidth: .infinity)

                        DocLiveText(
                            text: bar.value,
                            style: .barText,
                            baseColor: Look.ink,
                            isActive: isActive,
                            isLast: isLast,
                            lineSpacing: 2,
                            monospacedDigits: true
                        )
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: valueWidth, alignment: .trailing)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(voiceLabel)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DocBarTrack: View {
    let fraction: CGFloat
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion: Bool
    @State private var displayedFraction: CGFloat

    init(fraction: CGFloat, isActive: Bool) {
        self.fraction = fraction
        self.isActive = isActive
        self._displayedFraction = State(initialValue: isActive ? 0 : fraction)
    }

    var body: some View {
        let shown: CGFloat = reduceMotion ? fraction : displayedFraction

        GeometryReader { geo in
            let fillWidth: CGFloat = Swift.max(0, geo.size.width * shown)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Look.panel)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Look.accent)
                    .frame(width: fillWidth)
            }
        }
        .frame(height: 8)
        .onAppear {
            if isActive && !reduceMotion {
                withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.75)) {
                    displayedFraction = fraction
                }
            } else {
                displayedFraction = fraction
            }
        }
        .onChange(of: fraction) { _, newFraction in
            if isActive && !reduceMotion {
                withAnimation(.easeOut(duration: 0.3)) {
                    displayedFraction = newFraction
                }
            } else {
                displayedFraction = newFraction
            }
        }
        .onChange(of: isActive) { _, nowActive in
            if !nowActive {
                displayedFraction = fraction
            }
        }
    }
}

// MARK: - :::tid

private struct DocTimelineBlock: View {
    let title: String?
    let items: [DocBlock.Stop]
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        let firstID: Int? = items.first?.id
        VStack(alignment: .leading, spacing: 0) {
            if let title = title, !title.isEmpty {
                DocBlockTitle(title: title, isActive: isActive, isLast: isLast)
                    .padding(.bottom, 10)
            }

            ForEach(items) { stop in
                let isFirst: Bool = (stop.id == firstID)
                if !isFirst {
                    DocHairline()
                }
                DocTimelineRow(
                    stop: stop,
                    isFirst: isFirst,
                    isActive: isActive,
                    isLast: isLast
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DocTimelineRow: View {
    let stop: DocBlock.Stop
    let isFirst: Bool
    let isActive: Bool
    let isLast: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            DocLiveText(
                text: stop.time,
                style: .timelineTime,
                baseColor: Look.muted,
                isActive: isActive,
                isLast: isLast,
                lineSpacing: 2,
                monospacedDigits: true
            )
            .frame(width: 58, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                DocLiveText(
                    text: stop.title,
                    style: .timelineTitle,
                    baseColor: Look.ink,
                    isActive: isActive,
                    isLast: isLast,
                    lineSpacing: 3
                )
                if let note = stop.note, !note.isEmpty {
                    DocLiveText(
                        text: note,
                        style: .timelineNote,
                        baseColor: Look.muted,
                        isActive: isActive,
                        isLast: isLast,
                        lineSpacing: 3
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, isFirst ? 2 : 10)
        .padding(.bottom, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(voiceOverLabel)
    }

    private var voiceOverLabel: String {
        let parts: [String] = [stop.time, stop.title, stop.note ?? ""]
            .map { DocText.stripInline($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Förhandsvisning (DocPreview)

private struct DocPreviewPlan {
    enum Mode {
        case stats([DocBlock.Stat])
        case bars(title: String?, [DocBlock.Bar])
        case timeline([DocBlock.Stop])
        case checks(heading: String?, [DocBlock.CheckItem])
        case list(heading: String?, items: [DocBlock.ListItem], startNumber: Int?)
        case lines([(text: String, isHeading: Bool)])
    }

    let mode: Mode
    let shouldFade: Bool

    static func make(from blocks: [DocBlock]) -> DocPreviewPlan {
        let allStats: [DocBlock.Stat] = blocks.flatMap { block -> [DocBlock.Stat] in
            if case .stats(_, let items) = block.kind {
                return items
            }
            return []
        }
        if !allStats.isEmpty {
            let shown: [DocBlock.Stat] = Array(allStats.prefix(4))
            let fade: Bool = allStats.count > 2 || blocks.count > 1
            return DocPreviewPlan(mode: .stats(shown), shouldFade: fade)
        }

        for block in blocks {
            if case .bars(let title, let items) = block.kind, !items.isEmpty {
                let shown: [DocBlock.Bar] = Array(items.prefix(4))
                let fade: Bool = items.count >= 4 || blocks.count > 1
                return DocPreviewPlan(mode: .bars(title: title, shown), shouldFade: fade)
            }
        }

        for block in blocks {
            if case .timeline(_, let stops) = block.kind, !stops.isEmpty {
                let shown: [DocBlock.Stop] = Array(stops.prefix(4))
                let fade: Bool = stops.count >= 3 || blocks.count > 1
                return DocPreviewPlan(mode: .timeline(shown), shouldFade: fade)
            }
        }

        var firstHeading: String? = nil
        for block in blocks {
            switch block.kind {
            case .heading(_, let text) where firstHeading == nil:
                let clean: String = DocText.stripInline(text)
                if !clean.isEmpty { firstHeading = clean }
            case .checks(let items) where !items.isEmpty:
                let shown: [DocBlock.CheckItem] = Array(items.prefix(4))
                let fade: Bool = items.count >= 4 || blocks.count > (firstHeading == nil ? 1 : 2)
                return DocPreviewPlan(mode: .checks(heading: firstHeading, shown), shouldFade: fade)
            case .bullets(let items) where !items.isEmpty:
                let shown: [DocBlock.ListItem] = Array(items.prefix(4))
                let fade: Bool = items.count >= 4 || blocks.count > (firstHeading == nil ? 1 : 2)
                return DocPreviewPlan(
                    mode: .list(heading: firstHeading, items: shown, startNumber: nil),
                    shouldFade: fade
                )
            case .numbers(let items, let start) where !items.isEmpty:
                let shown: [DocBlock.ListItem] = Array(items.prefix(4))
                let fade: Bool = items.count >= 4 || blocks.count > (firstHeading == nil ? 1 : 2)
                return DocPreviewPlan(
                    mode: .list(heading: firstHeading, items: shown, startNumber: start),
                    shouldFade: fade
                )
            default:
                break
            }
        }

        var previewLines: [(text: String, isHeading: Bool)] = []
        var totalLines: Int = 0
        for block in blocks {
            let isHeading: Bool
            if case .heading = block.kind {
                isHeading = true
            } else {
                isHeading = false
            }
            for line in DocText.blockPlainLines(block) {
                totalLines += 1
                if previewLines.count < 5 {
                    previewLines.append((text: line, isHeading: isHeading))
                }
            }
        }
        let totalChars: Int = previewLines.reduce(0) { $0 + $1.text.count }
        let fade: Bool = totalLines > 3 || totalChars > 110
        return DocPreviewPlan(mode: .lines(previewLines), shouldFade: fade)
    }
}

private struct DocPreviewContent: View {
    let plan: DocPreviewPlan

    var body: some View {
        switch plan.mode {
        case .stats(let stats):
            DocPreviewStats(stats: stats)
        case .bars(let title, let bars):
            DocPreviewBars(title: title, bars: bars)
        case .timeline(let stops):
            DocPreviewTimeline(stops: stops)
        case .checks(let heading, let items):
            DocPreviewChecks(heading: heading, items: items)
        case .list(let heading, let items, let startNumber):
            DocPreviewList(heading: heading, items: items, startNumber: startNumber)
        case .lines(let lines):
            DocPreviewLines(lines: lines)
        }
    }
}

private struct DocPreviewStats: View {
    let stats: [DocBlock.Stat]

    var body: some View {
        let rowCount: Int = (stats.count + 1) / 2
        VStack(alignment: .leading, spacing: 8) {
            ForEach(0..<rowCount, id: \.self) { row in
                let leftIndex: Int = row * 2
                let rightIndex: Int = leftIndex + 1
                HStack(alignment: .top, spacing: 8) {
                    previewStatCard(stats[leftIndex])
                    if rightIndex < stats.count {
                        previewStatCard(stats[rightIndex])
                    } else {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func previewStatCard(_ stat: DocBlock.Stat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !stat.label.isEmpty {
                Text(DocText.stripInline(stat.label))
                    .font(Look.sans(12, .regular, relativeTo: .caption))
                    .foregroundStyle(Look.muted)
                    .lineLimit(1)
            }
            Text(DocText.stripInline(stat.value))
                .font(Look.serif(22, .medium, relativeTo: .title2))
                .monospacedDigit()
                .foregroundStyle(Look.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let note = stat.note, !note.isEmpty {
                Text(DocText.stripInline(note))
                    .font(Look.sans(11.5, .regular, relativeTo: .caption2))
                    .foregroundStyle(Look.muted)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Look.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct DocPreviewBars: View {
    let title: String?
    let bars: [DocBlock.Bar]

    var body: some View {
        let maxValue: Double = bars.reduce(0.0) { Swift.max($0, $1.number) }
        let maxChars: Int = bars.reduce(0) { Swift.max($0, DocText.stripInline($1.label).count) }
        let maxValChars: Int = bars.reduce(0) { Swift.max($0, DocText.stripInline($1.value).count) }
        let labelWidth: CGFloat = Swift.min(92, Swift.max(44, CGFloat(maxChars) * 7.5 + 4))
        let valueWidth: CGFloat = Swift.min(92, Swift.max(32, CGFloat(maxValChars) * 8.0 + 4))

        VStack(alignment: .leading, spacing: 7) {
            if let title = title, !title.isEmpty {
                Text(DocText.stripInline(title))
                    .font(Look.serif(15, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Look.ink)
                    .lineLimit(1)
            }

            VStack(alignment: .leading, spacing: 7) {
                ForEach(bars) { bar in
                    let fraction: CGFloat = maxValue > 0
                        ? CGFloat(Swift.min(1.0, Swift.max(0.0, bar.number / maxValue)))
                        : 0
                    HStack(alignment: .center, spacing: 8) {
                        Text(DocText.stripInline(bar.label))
                            .font(Look.sans(13, .regular, relativeTo: .footnote))
                            .foregroundStyle(Look.ink)
                            .lineLimit(1)
                            .frame(width: labelWidth, alignment: .leading)

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Look.panel)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Look.accent)
                                    .frame(width: Swift.max(0, geo.size.width * fraction))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 6)

                        Text(DocText.stripInline(bar.value))
                            .font(Look.sans(13, .regular, relativeTo: .footnote))
                            .monospacedDigit()
                            .foregroundStyle(Look.ink)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: valueWidth, alignment: .trailing)
                    }
                }
            }
        }
    }
}

private struct DocPreviewTimeline: View {
    let stops: [DocBlock.Stop]

    var body: some View {
        let firstID: Int? = stops.first?.id
        VStack(alignment: .leading, spacing: 0) {
            ForEach(stops) { stop in
                if stop.id != firstID {
                    DocHairline()
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(DocText.stripInline(stop.time))
                        .font(Look.sans(13, .regular, relativeTo: .footnote))
                        .monospacedDigit()
                        .foregroundStyle(Look.muted)
                        .lineLimit(1)
                        .frame(width: 50, alignment: .leading)

                    Text(DocText.stripInline(stop.title))
                        .font(Look.sans(13.5, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Look.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 6)
            }
        }
    }
}

private struct DocPreviewChecks: View {
    let heading: String?
    let items: [DocBlock.CheckItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let heading = heading {
                Text(heading)
                    .font(Look.sans(14, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Look.ink)
                    .lineLimit(1)
            }

            ForEach(items) { item in
                HStack(alignment: .center, spacing: 8) {
                    ZStack {
                        if item.checked {
                            Circle().fill(Look.accent)
                            Image(systemName: "checkmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color.white)
                        } else {
                            Circle().strokeBorder(Look.faint, lineWidth: 1.25)
                        }
                    }
                    .frame(width: 16, height: 16)

                    Text(DocText.stripInline(item.text))
                        .font(Look.sans(14, .regular, relativeTo: .subheadline))
                        .foregroundStyle(item.checked ? Look.faint : Look.ink)
                        .strikethrough(item.checked, color: Look.faint)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

private struct DocPreviewList: View {
    let heading: String?
    let items: [DocBlock.ListItem]
    let startNumber: Int?

    var body: some View {
        let indexed: [IndexedListItem] = makeIndexed()
        VStack(alignment: .leading, spacing: 5) {
            if let heading = heading {
                Text(heading)
                    .font(Look.sans(14, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Look.ink)
                    .lineLimit(1)
                    .padding(.bottom, 1)
            }

            ForEach(indexed) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let start = startNumber {
                        Text("\(start + entry.index).")
                            .font(Look.sans(13.5, .regular, relativeTo: .subheadline))
                            .monospacedDigit()
                            .foregroundStyle(Look.muted)
                    } else {
                        Text("•")
                            .font(Look.sans(14, .regular, relativeTo: .subheadline))
                            .foregroundStyle(Look.muted)
                    }
                    Text(DocText.stripInline(entry.item.text))
                        .font(Look.sans(14, .regular, relativeTo: .subheadline))
                        .foregroundStyle(Look.muted)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func makeIndexed() -> [IndexedListItem] {
        var out: [IndexedListItem] = []
        out.reserveCapacity(items.count)
        for i in 0..<items.count {
            out.append(IndexedListItem(index: i, item: items[i]))
        }
        return out
    }
}

private struct DocPreviewLines: View {
    let lines: [(text: String, isHeading: Bool)]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<lines.count, id: \.self) { index in
                let entry: (text: String, isHeading: Bool) = lines[index]
                Text(entry.text)
                    .font(Look.sans(14, entry.isHeading ? .medium : .regular, relativeTo: .subheadline))
                    .foregroundStyle(entry.isHeading ? Look.ink : Look.muted)
                    .lineLimit(entry.isHeading ? 1 : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct DocBottomFadeModifier: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.mask(
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        colors: [Color.black, Color.black.opacity(0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 28)
                }
            )
        } else {
            content
        }
    }
}
