import AppIntents
import SwiftUI
import UIKit
import WidgetKit

/// Horisonterna är ritade i kod, inte foton. Alla delar samma båge, med solen på samma plats.
enum Horizon: String, AppEnum, CaseIterable {
    case shifting, glod, skal, lov, agat, tang, frost

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Horisont"
    static let caseDisplayRepresentations: [Horizon: DisplayRepresentation] = [
        .shifting: "Ny varje dag", .glod: "Glöd", .skal: "Skal", .lov: "Löv", .agat: "Agat", .tang: "Tång", .frost: "Is"
    ]
    static let materials: [Horizon] = [.glod, .lov, .skal, .frost, .tang, .agat]

    /// Det material som visas den dagen.
    func material(on date: Date) -> Horizon {
        guard self == .shifting else { return self }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: date) ?? 0
        return Self.materials[day % Self.materials.count]
    }
}

/// Valet när man håller på widgeten och trycker på Redigera.
struct HorizonChoice: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Horisont"
    static let description = IntentDescription("Välj material, eller låt det bytas varje dag.")

    @Parameter(title: "Material", default: .shifting)
    var horizon: Horizon
}

enum HorizonSize { case small, medium, large }

/// Bilden, beskuren så att horisonten hamnar rätt i varje storlek.
struct HorizonPicture: View {
    let material: Horizon
    let size: HorizonSize
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { area in
            if let image = Self.cut(material, size, to: area.size, scale: scale) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
            }
        }
        .background(Color(red: 0.03, green: 0.035, blue: 0.04))
        .accessibilityHidden(true)
    }

    /// iOS vägrar visa en widget med för stora bilder, så bara det som syns ritas ut.
    static func cut(_ material: Horizon, _ size: HorizonSize, to area: CGSize, scale: CGFloat) -> UIImage? {
        guard area.width > 1, area.height > 1,
              let path = Bundle.main.path(forResource: "horisont-" + material.rawValue, ofType: "jpg"),
              let whole = UIImage(contentsOfFile: path) else { return nil }
        // Horisonten ligger 58 % ner i bilden och solen 70 % in från vänster.
        let line: CGFloat = size == .large ? 0.6 : size == .medium ? 0.68 : 0.74
        let width: CGFloat = area.width * (size == .small ? 1.54 : 1)
        let height: CGFloat = width * whole.size.height / whole.size.width
        let left: CGFloat = size == .small ? 0.7 * (area.width - width) : 0
        let top: CGFloat = area.height * line - height * 0.58
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = min(max(1, scale), (700_000 / (area.width * area.height)).squareRoot())
        return UIGraphicsImageRenderer(size: area, format: format).image { _ in
            whole.draw(in: CGRect(x: left, y: top, width: width, height: height))
        }
    }
}

/// Dagen och det som väntar, i himlen ovanför horisonten.
struct HorizonText: View {
    let board: Board
    let date: Date
    let size: HorizonSize

    private var card: RightNow.Card { board.now.kort }
    private var next: RightNow.Row? { card.sort == "lugnt" ? board.now.sedan.first : nil }

    private var headline: String {
        if let next { return next.titel }
        return card.rubrik.isEmpty ? card.text : card.rubrik
    }
    private var under: String {
        if let next { return next.under }
        return card.rubrik.isEmpty ? card.namn : card.text.replacingOccurrences(of: "\n", with: ", ")
    }

    private var day: String {
        let words = date.formatted(Date.FormatStyle(locale: Locale(identifier: "sv_SE")).weekday(size == .small ? .abbreviated : .wide).day().month(size == .small ? .abbreviated : .wide))
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(day)
                .font(Look.sans(13, .medium))
                .foregroundStyle(.white.opacity(0.74))
                .lineLimit(1)
            Text(headline)
                .font(Look.serif(size == .large ? 25 : size == .medium ? 18 : 16, .semibold))
                .lineLimit(size == .large ? 3 : 2)
                .minimumScaleFactor(0.85)
                .padding(.top, 3)
                .privacySensitive()
            if size != .small, !under.isEmpty {
                Text(under)
                    .font(Look.sans(size == .large ? 15 : 13.5))
                    .foregroundStyle(.white.opacity(0.74))
                    .lineLimit(size == .large ? 2 : 1)
                    .padding(.top, 4)
                    .privacySensitive()
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 5)
        // Bredvid solen, inte framför den.
        .frame(maxWidth: size == .medium ? 172 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .combine)
    }
}
