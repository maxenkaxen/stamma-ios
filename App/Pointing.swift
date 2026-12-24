import SwiftUI

typealias Spot = MessageData.Spot

extension MessageData.Spot {
    /// Delar av bilden, 0 till 1.
    var box: CGRect { CGRect(x: x / 1000, y: y / 1000, width: w / 1000, height: h / 1000) }
    var name: String { namn ?? text }
    /// Allt om den, för den som trycker och för VoiceOver.
    var story: String {
        var parts = [namn.map { text.isEmpty ? $0 : $0 + ": " + text } ?? text]
        if let kr, pris != nil { parts.append("Cirka \(Money.text(kr)) kr") }
        return parts.joined(separator: ". ")
    }

    /// Samma rad i bilden, även om han har mätt den två gånger.
    func same(as other: Self) -> Bool {
        let both = box.intersection(other.box)
        guard !both.isNull else { return false }
        let least: CGFloat = min(box.width * box.height, other.box.width * other.box.height)
        return both.width * both.height > least * 0.55
    }

    func filled(from old: Self) -> Self {
        Self(x: old.x, y: old.y, w: old.w, h: old.h, text: text.isEmpty ? old.text : text, namn: namn ?? old.namn, pris: pris ?? old.pris, kr: kr ?? old.kr, tips: tips)
    }
}

enum Money {
    static func text(_ amount: Double) -> String {
        let whole = Int(exactly: amount.rounded()) ?? 0
        var out = ""
        for (index, digit) in String(abs(whole)).reversed().enumerated() {
            if index > 0, index % 3 == 0 { out.append("\u{202F}") }
            out.append(digit)
        }
        return (whole < 0 ? "−" : "") + String(out.reversed())
    }
}

/// Allt Duet har pekat på i en bild. Senaste svaret bestämmer var öglan ritar.
struct Pointing: Equatable {
    private(set) var spots: [Spot] = []
    private(set) var rings: [Spot] = []
    private(set) var order: MessageData.Order?

    init() {}

    init(_ messages: [Message], in pictures: [String]?) {
        for message in messages {
            guard let new = message.data.spots, !new.isEmpty else { continue }
            if let bild = message.data.bild, let pictures, !pictures.contains(bild) { continue }
            for spot in new {
                if let index = spots.firstIndex(where: { $0.same(as: spot) }) { spots[index] = spot.filled(from: spots[index]) } else { spots.append(spot) }
            }
            let tips = new.filter { $0.tips == true }
            // Pekar han bara på något enstaka är det det han menar.
            rings = tips.isEmpty && new.count <= 3 ? new : tips
            if let order = message.data.order { self.order = order }
        }
        spots.sort { abs($0.y - $1.y) > 8 ? $0.y < $1.y : $0.x < $1.x }
    }

    func ringed(_ spot: Spot) -> Bool { rings.contains { $0.same(as: spot) } }

    /// Den del av bilden som ska synas.
    var focus: CGRect? { spots.dropFirst().reduce(spots.first?.box) { $0?.union($1.box) } }
}

/// Det man har valt i bilden, i den ordning man tryckte.
struct Basket: Equatable {
    struct Item: Equatable, Identifiable {
        var spot: Spot
        var count: Int
        // Två rätter kan heta likadant.
        var id: [Double] { [spot.x, spot.y, spot.w, spot.h] }
    }
    private(set) var items: [Item] = []

    func count(_ spot: Spot) -> Int { items.first { $0.spot.same(as: spot) }?.count ?? 0 }

    mutating func change(_ spot: Spot, by step: Int) {
        guard let index = items.firstIndex(where: { $0.spot.same(as: spot) }) else {
            if step > 0 { items.append(Item(spot: spot, count: 1)) }
            return
        }
        items[index].count = min(20, items[index].count + step)
        if items[index].count <= 0 { items.remove(at: index) }
    }

    /// Rättar han ett pris ska det gälla även det som redan är valt.
    mutating func follow(_ spots: [Spot]) {
        for index in items.indices {
            if let new = spots.first(where: { $0.same(as: items[index].spot) }) { items[index].spot = new }
        }
    }

    /// Meningen på det andra språket, med antal och namn som de står på menyn.
    func sentence(_ order: MessageData.Order) -> String {
        let list = items.map { "\($0.count) " + $0.spot.name.prefix(1).lowercased() + $0.spot.name.dropFirst() }.joined(separator: ", ")
        return order.text.replacingOccurrences(of: "{}", with: list)
    }

    /// Saknas när något av det valda inte har något pris.
    func sum(_ currency: String) -> String? {
        guard !items.isEmpty, items.allSatisfy({ $0.spot.pris != nil }) else { return nil }
        let total = items.reduce(0) { $0 + ($1.spot.pris ?? 0) * Double($1.count) }
        var text = Money.text(total) + (currency.isEmpty ? "" : " " + currency)
        if items.allSatisfy({ $0.spot.kr != nil }) {
            text += ", cirka " + Money.text(items.reduce(0) { $0 + ($1.spot.kr ?? 0) * Double($1.count) }) + " kr"
        }
        return text
    }
}

/// Bilden med det han pekar på. Den flyttar sig dit det händer.
struct PointedPicture: View {
    let image: UIImage
    let pointing: Pointing
    let basket: Basket
    var lines: [TextLine] = []
    let tap: (Spot) -> Void

    var body: some View {
        let shape: CGFloat = image.size.width / max(1, image.size.height)
        let places: [Aimed] = pointing.spots.map { Aim.at($0, lines, shape: shape) }
        GeometryReader { area in
            let place: CGRect = Self.place(image.size, in: area.size, focus: pointing.focus)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: area.size.width, height: area.size.height)
                    .blur(radius: 24)
                    .overlay(Color.black.opacity(0.35))
                Image(uiImage: image)
                    .resizable()
                    .overlay { marks(places) }
                    .frame(width: place.width, height: place.height)
                    .offset(x: place.minX, y: place.minY)
            }
            .frame(width: area.size.width, height: area.size.height, alignment: .topLeading)
            .animation(Look.glide, value: pointing.focus)
            .animation(Look.glide, value: lines)
        }
    }

    private func marks(_ places: [Aimed]) -> some View {
        GeometryReader { area in
            ForEach(Array(zip(pointing.spots, places).enumerated()), id: \.offset) { _, pair in
                let spot: Spot = pair.0
                let place: Aimed = pair.1
                let size = CGSize(width: place.width * area.size.width, height: place.height * area.size.height)
                Button { tap(spot) } label: {
                    SpotMark(size: size, ringed: pointing.ringed(spot), count: basket.count(spot))
                        .frame(width: size.width + 20, height: max(size.height, 30))
                        .contentShape(.rect)
                }
                .buttonStyle(Press(scale: 0.97))
                .rotationEffect(.radians(place.angle))
                .position(x: place.middle.x * area.size.width, y: place.middle.y * area.size.height)
                .accessibilityLabel(spot.story)
                .accessibilityValue(basket.count(spot) > 0 ? "\(basket.count(spot)) valda" : "")
            }
        }
    }

    /// Så stor att allt han pekar på får plats, men aldrig mer än dubbelt så stor som rutan.
    static func place(_ image: CGSize, in area: CGSize, focus: CGRect?) -> CGRect {
        guard image.width > 0, image.height > 0, area.width > 0, area.height > 0 else { return CGRect(origin: .zero, size: area) }
        let fill: CGFloat = max(area.width / image.width, area.height / image.height)
        let fit: CGFloat = min(area.width / image.width, area.height / image.height)
        var scale: CGFloat = fill
        var middle = CGPoint(x: 0.5, y: 0.5)
        if let focus, focus.width > 0, focus.height > 0 {
            let wide: CGFloat = area.width * 0.86 / (focus.width * image.width)
            let tall: CGFloat = area.height * 0.84 / (focus.height * image.height)
            scale = min(max(min(wide, tall), fit), fill * 2)
            middle = CGPoint(x: focus.midX, y: focus.midY)
        }
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        func start(_ whole: CGFloat, _ part: CGFloat, _ center: CGFloat) -> CGFloat {
            whole <= part ? (part - whole) / 2 : min(0, max(part - whole, part / 2 - center * whole))
        }
        return CGRect(x: start(size.width, area.width, middle.x), y: start(size.height, area.height, middle.y), width: size.width, height: size.height)
    }
}

/// En rad i bilden: en liten punkt, en ring från öglan, eller överstruken med antalet när den är vald.
private struct SpotMark: View {
    let size: CGSize
    let ringed: Bool
    let count: Int
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Look.accent.opacity(0.3))
                .frame(width: size.width + 10, height: size.height + 2)
                .scaleEffect(x: count > 0 ? 1 : 0, anchor: .leading)
                .animation(.easeOut(duration: 0.26), value: count > 0)
            // Det man har valt är redan överstruket. Då skulle ringen bara skymma.
            if ringed, count == 0 {
                ZStack {
                    HandRing().trim(from: 0, to: drawn ? 1 : 0)
                        .stroke(Color(red: 1, green: 0.54, blue: 0.36).opacity(0.7), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                        .blur(radius: 5)
                    HandRing().trim(from: 0, to: drawn ? 1 : 0)
                        .stroke(Look.accent, style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
                }
                .frame(width: size.width + 20, height: size.height + 9)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .leading) {
            if !ringed, count == 0 {
                Circle().fill(Look.accent)
                    .overlay { Circle().strokeBorder(.white, lineWidth: 1.4) }
                    .frame(width: 9, height: 9)
                    .scaleEffect(drawn ? 1 : 0)
                    .offset(x: -3)
            }
        }
        .overlay(alignment: .trailing) {
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .frame(width: 24, height: 24)
                    .background(Look.accent, in: .circle)
                    .overlay { Circle().strokeBorder(.white, lineWidth: 1.6) }
                    // Bredvid priset, inte ovanpå.
                    .offset(x: 22)
                    .transition(.scale)
            }
        }
        .animation(Look.spring, value: count)
        .animation(.easeOut(duration: 0.3), value: ringed)
        .onAppear { draw() }
        .onChange(of: ringed) {
            guard ringed else { return }
            drawn = false
            Task { draw() }
        }
        .accessibilityHidden(true)
    }

    private func draw() {
        if calm { return drawn = true }
        withAnimation(ringed ? .easeInOut(duration: 0.62) : Look.spring) { drawn = true }
    }
}

/// En ring ritad för hand: den börjar upp till vänster och går om sig själv en bit.
struct HandRing: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let steps = 90
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let angle: Double = -2.45 + t * 2 * Double.pi * 1.13
            func corner(_ value: Double) -> Double { (value < 0 ? -1 : 1) * pow(abs(value), 0.72) }
            // Slutet hamnar lite utanför början.
            let out: Double = 0.96 + 0.09 * t + 0.012 * sin(t * 17)
            let x: Double = Double(rect.midX) + corner(cos(angle)) * Double(rect.width) / 2 * (0.985 + 0.02 * t)
            let y: Double = Double(rect.midY) + corner(sin(angle)) * Double(rect.height) / 2 * out
            let point = CGPoint(x: x, y: y)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// Beställningen man bygger genom att trycka på raderna i menyn.
struct OrderPanel: View {
    let order: MessageData.Order
    let basket: Basket
    let change: (Spot, Int) -> Void
    let show: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(basket.sentence(order))
                .font(Look.serif(22, .medium, relativeTo: .title2))
                .foregroundStyle(Look.ink)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.interpolate)
            ScrollView(.horizontal) {
                HStack(spacing: 8) { ForEach(basket.items) { chip($0) } }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            HStack(spacing: 10) {
                if let sum = basket.sum(order.valuta) {
                    Text(sum)
                        .font(Look.sans(15.5, relativeTo: .callout))
                        .foregroundStyle(Look.muted)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                Pill(title: "Visa upp", kind: .go, wide: false, action: show)
            }
        }
        .padding(18)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    private func chip(_ item: Basket.Item) -> some View {
        HStack(spacing: 0) {
            key("minus", "Ta bort en " + item.spot.name) { change(item.spot, -1) }
            Text("\(item.count) " + item.spot.name)
                .font(Look.sans(15, .medium, relativeTo: .callout))
                .monospacedDigit()
                .lineLimit(1)
            key("plus", "En till " + item.spot.name) { change(item.spot, 1) }
        }
        .foregroundStyle(Look.ink)
        .background(Look.ink.opacity(0.06), in: .capsule)
    }

    private func key(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 36, height: 38).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
