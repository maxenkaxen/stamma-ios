import Accelerate
import SwiftUI
import UIKit

/// Kvällssidan: dagens bilder som teckningar med några rader till, som en resedagbok som skriver sig själv.
struct EveningPage: View {
    let store: Store
    let message: Message
    @State private var out: Bool
    @State private var visible = false
    @Environment(\.scenePhase) private var phase
    private static let seenKey = "kvallssidan"
    @MainActor private static var seenDemo: String?

    private var ready: Bool {
        visible && phase == .active && !store.greeting && !store.menuOpen && !store.talking && !store.interpreting && !store.looking && store.sheet == nil && store.watching == nil
    }

    init(store: Store, message: Message) {
        self.store = store
        self.message = message
        let old = !Calendar.current.isDateInToday(Clock.date(message.at))
        let seen = store.isDemo ? Self.seenDemo : UserDefaults.standard.string(forKey: Self.seenKey)
        _out = State(initialValue: old || seen == message.id)
    }

    var body: some View {
        let pages: [MessageData.Page] = message.data.sidor ?? []
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Clock.long(message.at))
                    .font(Look.sans(14, relativeTo: .footnote))
                    .foregroundStyle(Look.muted)
                Text(message.data.title ?? "Dagen")
                    .font(Look.serif(31, .medium, relativeTo: .largeTitle))
                    .tracking(-0.4)
                    .foregroundStyle(Look.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            .modifier(Rise(out: out, step: 0))
            ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                entry(page, index)
            }
            Circle().fill(Look.accent).frame(width: 11, height: 11)
                .frame(maxWidth: .infinity)
                .padding(.top, 30)
                .modifier(Rise(out: out, step: pages.count + 1))
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 9)
        .padding(.bottom, 14)
        .onScrollVisibilityChange(threshold: 0.03) { visible = $0 }
        .onChange(of: ready, initial: true) {
            guard ready, !out else { return }
            out = true
            if store.isDemo { Self.seenDemo = message.id } else { UserDefaults.standard.set(message.id, forKey: Self.seenKey) }
        }
    }

    /// Teckningarna ligger omväxlande åt vänster och höger, som i en skissbok.
    private func entry(_ page: MessageData.Page, _ index: Int) -> some View {
        let right = index % 2 == 1
        return VStack(alignment: .leading, spacing: 10) {
            InkPicture(store: store, path: page.bild)
                .frame(maxWidth: 292)
                .frame(maxWidth: .infinity, alignment: right ? .trailing : .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(Clock.time(page.at))
                    .font(Look.sans(13.5, relativeTo: .footnote))
                    .monospacedDigit()
                    .foregroundStyle(Look.muted)
                Text(DocText.tight(page.text))
                    .font(Look.sans(17))
                    .lineSpacing(2)
                    .foregroundStyle(Look.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 292, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: right ? .trailing : .leading)
        }
        .padding(.top, index == 0 ? 20 : 34)
        .modifier(Rise(out: out, step: index + 1))
    }
}

/// En bild som tuschteckning. Den ritas fram när man ser den, och ett tryck visar fotot under.
private struct InkPicture: View {
    let store: Store
    let path: String
    @State private var ink: UIImage?
    @State private var photo: UIImage?
    @State private var ratio: CGFloat = 4.0 / 3.0
    @State private var bare = false
    @State private var drawn = false
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        Button {
            Haptics.tap()
            withAnimation(.easeInOut(duration: 0.4)) { bare.toggle() }
        } label: {
            Color.clear
                .aspectRatio(ratio, contentMode: .fit)
                .frame(maxHeight: 330)
                .overlay {
                    if let ink {
                        Image(uiImage: ink).renderingMode(.template).resizable().scaledToFit()
                            .foregroundStyle(Look.ink)
                            .mask { Scribble().trim(from: 0, to: drawn ? 1 : 0).stroke(style: StrokeStyle(lineWidth: 46, lineCap: .round, lineJoin: .round)) }
                            .opacity(bare ? 0 : 1)
                    }
                }
                .overlay {
                    if bare, let photo {
                        Image(uiImage: photo).resizable().scaledToFit().clipShape(.rect(cornerRadius: 18)).transition(.opacity)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(Press(scale: 0.98))
        .accessibilityLabel(bare ? "Fotot" : "Teckningen")
        .accessibilityHint("Visar fotot")
        .onScrollVisibilityChange(threshold: 0.35) { visible = $0 }
        .onChange(of: visible && ink != nil, initial: true) {
            guard visible, ink != nil, !drawn else { return }
            withAnimation(calm ? nil : .easeInOut(duration: 1.5)) { drawn = true }
        }
        .task(id: path) {
            guard ink == nil, let data = await store.fetch(path), let small = await Self.shrink(data), !Task.isCancelled else { return }
            photo = small
            ratio = max(0.5, small.size.width / max(1, small.size.height))
            ink = await Sketch.of(small, name: store.isDemo ? nil : path)
        }
    }

    private static func shrink(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { FilePick.thumbnail(data, size: 900) }.value
    }
}

/// Handen som fyller i teckningen fram och tillbaka, på snedden uppifrån och ner.
private struct Scribble: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step: CGFloat = 30
        let span: CGFloat = rect.width + rect.height
        path.move(to: CGPoint(x: rect.minX - 20, y: rect.minY - 20))
        var gone: CGFloat = 0
        var up = false
        while gone < span + step {
            let low = CGPoint(x: rect.minX - 20, y: rect.minY + gone)
            let high = CGPoint(x: rect.minX + gone, y: rect.minY - 20)
            path.addLine(to: up ? high : low)
            gone += step
            path.addLine(to: up ? CGPoint(x: rect.minX + gone, y: rect.minY - 20) : CGPoint(x: rect.minX - 20, y: rect.minY + gone))
            up.toggle()
        }
        return path
    }
}

/// Gör en teckning av ett foto: konturer där det är mörkare än strax intill, och skraffering bara i det mörkaste.
/// Allt räknas ut i telefonen.
enum Sketch {
    private static let folder = URL.cachesDirectory.appendingPathComponent("tusch", isDirectory: true)

    static func of(_ image: UIImage, name: String?) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            let file = name.map { folder.appendingPathComponent(URL(fileURLWithPath: $0).lastPathComponent + ".png") }
            if let file, let kept = UIImage(contentsOfFile: file.path) { return kept }
            guard let picture = image.cgImage, let ink = draw(picture) else { return nil }
            let made = UIImage(cgImage: ink)
            if let file, let data = made.pngData() {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            return made
        }.value
    }

    static func clear() { try? FileManager.default.removeItem(at: folder) }

    /// Bara genomskinligheten bär teckningen, så att den kan få appens färg i ljust och mörkt.
    static func draw(_ picture: CGImage, longest: Double = 780) -> CGImage? {
        let shrink: Double = min(1, longest / Double(max(picture.width, picture.height, 1)))
        let w = max(24, Int(Double(picture.width) * shrink)), h = max(24, Int(Double(picture.height) * shrink))
        let count = w * h
        var gray = [UInt8](repeating: 255, count: count)
        let made = gray.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard made else { return nil }

        // Ljuset spänns ut, så att även en grå dag får svarta linjer.
        var bins = [Int](repeating: 0, count: 256)
        for value in gray { bins[Int(value)] += 1 }
        func level(_ part: Double, of bins: [Int]) -> Float {
            var left = Int(part * Double(count))
            for (value, many) in bins.enumerated() {
                left -= many
                if left < 0 { return Float(value) / 255 }
            }
            return 1
        }
        let low: Float = level(0.02, of: bins)
        let span: Float = max(0.12, level(0.98, of: bins) - low)
        let light = gray.map { min(1, max(0, (Float($0) / 255 - low) / span)) }

        // Måtten är inställda för 520 punkter på längsta sidan.
        let k: Float = Float(max(w, h)) / 520
        let near = blur(light, w, h, 1.15 * k), far = blur(light, w, h, 1.9 * k)
        var line = [Float](repeating: 0, count: count)
        for i in 0..<count { line[i] = min(1, max(0, tanh(58 * (far[i] - near[i] - 0.011)))) }
        let around = blur(line, w, h, 2 * k)
        for i in 0..<count { line[i] *= min(1, max(0, (around[i] - 0.09) / 0.14)) }

        let tone = blur(light, w, h, 4.6 * k)
        var shades = [Int](repeating: 0, count: 256)
        for value in tone { shades[min(255, max(0, Int(value * 255)))] += 1 }
        let one: Float = min(0.42, level(0.21, of: shades))
        let two: Float = min(0.2, level(0.07, of: shades))

        /// Varje streck slutar lite för sig.
        func hatch(_ v: Float, _ limit: Float, _ tone: Float, _ seed: Float) -> Float {
            if tone > limit + 0.04 { return 0 }
            let row: Float = (v / 6.4).rounded(.down)
            let t: Float = v / 6.4 - row
            let noise: Double = abs(sin(Double(row) * 12.9898 + Double(seed)) * 43758.5453)
            let r = Float(noise - noise.rounded(.down))
            let pen: Float = min(1, max(0, 1.3 - abs(t - 0.5) * 7.4))
            return pen * min(1, max(0, (limit + (r - 0.5) * 0.07 - tone) / 0.035))
        }
        let size = Float(max(w, h)) / k
        var pixels = [UInt8](repeating: 0, count: count * 4)
        for row in 0..<h {
            let y: Float = Float(row) / k
            let high: Float = Float(h) / k
            for column in 0..<w {
                let i = row * w + column
                let x: Float = Float(column) / k
                var ink: Float = line[i]
                if tone[i] < one + 0.04 {
                    let sway: Float = 1.3 * sin(y / 21 + x / 43) + 0.7 * sin(x / 11 - y / 29)
                    let first: Float = hatch((x + y) * 0.7071 + sway, one, tone[i], 1)
                    let second: Float = hatch((x - y) * 0.7071 + sway, two, tone[i], 7)
                    ink = max(ink, 0.82 * max(first, second))
                }
                if ink <= 0.004 { continue }
                // Pennan når inte ut till pappersrutans kant.
                let edge: Float = min(min(x, Float(w) / k - x), min(y, high - y)) / size
                if edge < 0.09 {
                    let ragged: Float = 0.022 * sin(x / 31 + 1.3) * sin(y / 27) + 0.014 * sin((x + y) / 9) + 0.012 * sin((x - y) / 13 + 2)
                    ink *= min(1, max(0, (edge - 0.034 + ragged) / 0.03))
                }
                pixels[i * 4 + 3] = UInt8(min(255, max(0, ink * 255)))
            }
        }
        return pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }

    private static func blur(_ values: [Float], _ w: Int, _ h: Int, _ sigma: Float) -> [Float] {
        let reach = max(1, Int((sigma * 2.6).rounded(.up)))
        var kernel = (-reach...reach).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let sum = kernel.reduce(0, +)
        kernel = kernel.map { $0 / sum }
        var source = values
        var out = [Float](repeating: 0, count: values.count)
        source.withUnsafeMutableBytes { from in
            out.withUnsafeMutableBytes { to in
                var a = vImage_Buffer(data: from.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                var b = vImage_Buffer(data: to.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                _ = vImageSepConvolve_PlanarF(&a, &b, nil, 0, 0, kernel, UInt32(kernel.count), kernel, UInt32(kernel.count), 0, 0, vImage_Flags(kvImageEdgeExtend))
            }
        }
        return out
    }
}
