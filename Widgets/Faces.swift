import AppIntents
import SwiftUI
import WidgetKit

/// Figuren stilla: skivan med vågen, eller med öglan när Duet jobbar.
struct Mark: View {
    @Environment(\.widgetRenderingMode) private var mode
    var size: CGFloat = 44
    var working = false
    var ink: Color = Look.ink

    var body: some View {
        // En färgad eller genomskinlig hemskärm ritar allt i en enda färg. Då får skivan bli svagare än linjen.
        let flat = mode != .fullColor
        ZStack {
            Circle().fill(flat ? Color.white.opacity(0.28) : Look.accent).frame(width: size * 0.66, height: size * 0.66)
            CurlLine(turn: working ? 0.42 : nil)
                .stroke(flat ? Color.white : ink, style: StrokeStyle(lineWidth: size * 0.082, lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .widgetAccentable()
        .accessibilityHidden(true)
    }
}

/// Det viktigaste just nu, på hemskärmen.
struct NowFace: View {
    let board: Board
    var wide = false

    private var card: RightNow.Card { board.now.kort }
    private var calm: Bool { card.sort == "lugnt" }
    private var rows: [RightNow.Row] { Array(board.now.sedan.prefix(2)) }

    var body: some View {
        Group {
            if wide { broad } else { narrow }
        }
        .foregroundStyle(Look.ink)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .environment(\.locale, Locale(identifier: "sv_SE"))
    }

    private var narrow: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Mark(size: calm ? 58 : 40, working: board.now.working).padding(.leading, calm ? -9 : -6).padding(.top, calm ? -7 : -5)
                Spacer(minLength: 4)
                if !calm, board.now.fler + board.now.sedan.count > 0 { more }
            }
            Spacer(minLength: 4)
            if calm, let next = rows.first {
                Text(next.titel).font(Look.serif(17, .semibold)).lineLimit(2)
                Text(next.under).font(Look.sans(13)).foregroundStyle(Look.muted).lineLimit(1).padding(.top, 2)
            } else {
                Text(headline).font(Look.serif(card.rubrik.isEmpty ? 15 : 17, card.rubrik.isEmpty ? .regular : .semibold)).lineLimit(4).minimumScaleFactor(0.88)
                if !under.isEmpty { Text(under).font(Look.sans(13)).foregroundStyle(Look.muted).lineLimit(1).padding(.top, 2) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .privacySensitive()
    }

    private var broad: some View {
        HStack(alignment: .top, spacing: 12) {
            Mark(size: calm ? 74 : 48, working: board.now.working).padding(.top, calm ? 0 : -5).frame(maxHeight: .infinity, alignment: calm ? .center : .top)
            VStack(alignment: .leading, spacing: 0) {
                if !calm { Text(card.namn).font(Look.sans(13, .medium)).foregroundStyle(Look.muted).lineLimit(1).padding(.bottom, 3) }
                Text(headline).font(Look.serif(card.rubrik.isEmpty ? 16 : 18, card.rubrik.isEmpty ? .regular : .semibold)).lineLimit(buttons.isEmpty ? 4 : card.rubrik.isEmpty ? 3 : 2).minimumScaleFactor(0.9)
                if !under.isEmpty { Text(under).font(Look.sans(14)).foregroundStyle(Look.muted).lineLimit(buttons.isEmpty ? 2 : 1).padding(.top, 3) }
                if !calm { Spacer(minLength: 6) }
                if !buttons.isEmpty {
                    HStack(spacing: 8) { ForEach(buttons, id: \.titel) { button($0) } }
                } else {
                    ForEach(rows) { row in
                        HStack(spacing: 8) {
                            Image(systemName: row.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Look.accentText).frame(width: 16)
                            Text(row.titel).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(row.under).foregroundStyle(Look.muted).lineLimit(1).layoutPriority(1)
                        }
                        .font(Look.sans(13))
                        .padding(.top, calm ? 8 : 5)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: calm ? .leading : .topLeading)
        }
        .privacySensitive()
    }

    private var headline: String { card.rubrik.isEmpty ? card.text : card.rubrik }
    private var under: String { card.rubrik.isEmpty ? "" : card.text.replacingOccurrences(of: "\n", with: ", ") }

    /// Bara korta svar som går att ge härifrån. Allt annat öppnar tråden när man trycker på widgeten.
    private var buttons: [RightNow.Reply] {
        let replies = card.val.filter { $0.gor != "oppna" }
        return replies.count <= 2 && replies.allSatisfy { $0.titel.count <= 15 } ? replies : []
    }

    @ViewBuilder private func button(_ reply: RightNow.Reply) -> some View {
        if reply.gor == "svara", let message = reply.meddelande, let state = reply.state {
            Button(intent: ReplyIntent(message: message, state: state, thread: card.trad)) { label(reply) }.buttonStyle(.plain)
        } else if reply.gor == "last" {
            Button(intent: ReadIntent(thread: card.trad)) { label(reply) }.buttonStyle(.plain)
        }
    }

    private func label(_ reply: RightNow.Reply) -> some View {
        let strong = reply.stark == true
        return Text(reply.titel)
            .font(Look.sans(14, .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(strong ? Look.onInk : Look.ink)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(strong ? Look.ink : Look.bubble, in: .capsule)
    }

    private var more: some View {
        Text("+\(board.now.fler + board.now.sedan.count)")
            .font(Look.sans(13, .medium))
            .foregroundStyle(Look.muted)
            .accessibilityLabel("\(board.now.fler + board.now.sedan.count) till")
    }
}

/// Den fästa listan. Man bockar av utan att öppna appen.
struct ListFace: View {
    let list: ListCard?
    var most = 3

    var body: some View {
        Group {
            if let list, !list.rows.isEmpty { filled(list) } else { empty }
        }
        .foregroundStyle(Look.ink)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func filled(_ list: ListCard) -> some View {
        let rows = list.sorted
        let left = rows.filter { !$0.done }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(list.title).font(Look.serif(16, .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Text(left == 0 ? "Klart" : "\(left) kvar").font(Look.sans(12)).foregroundStyle(Look.muted).fixedSize()
                    .contentTransition(.numericText())
            }
            .padding(.bottom, 5)
            ForEach(rows.prefix(most)) { row in
                Button(intent: TickIntent(row.tick)) {
                    HStack(spacing: 8) {
                        Image(systemName: row.done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18, weight: .regular))
                            .foregroundStyle(row.done ? Look.accent : Look.faint)
                            .widgetAccentable()
                        Text(row.label).font(Look.sans(13.5)).strikethrough(row.done).foregroundStyle(row.done ? Look.faint : Look.ink).lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.label)
                .accessibilityValue(row.done ? "klar" : "inte klar")
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 0) {
            Mark(size: 40).padding(.leading, -6).padding(.top, -5)
            Spacer(minLength: 4)
            Text("Fäst en lista i Duet, så kan du bocka av den här.").font(Look.serif(15)).lineLimit(4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
