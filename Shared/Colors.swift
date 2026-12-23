import SwiftUI
import UIKit

/// Färger, typsnitt och rörelser på ett ställe. Varje färg har en ljus och en mörk variant.
enum Look {
    private static func pair(_ light: UInt32, _ dark: UInt32, _ lightAlpha: CGFloat = 1) -> Color {
        func color(_ hex: UInt32, _ alpha: CGFloat) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
        }
        let day = color(light, lightAlpha)
        let night = color(dark, 1)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? night : day })
    }

    static let page = pair(0xF9F9F7, 0x141413)
    static let menu = pair(0xEFEEEA, 0x1C1C1A)
    static let bubble = pair(0xEDEDEB, 0x2A2A28)
    /// Bubblornas hörn. En ensam rad blir helt rund.
    static let round: CGFloat = 24
    static let mine = pair(0xEFCBBC, 0x6B3A29)
    /// Skrivfältet är lika mörkt i ljust och mörkt läge.
    static let field = pair(0x3A1A10, 0x3A1A10)
    static let fieldEdge = pair(0x240E07, 0x5E2D1C)
    static let fieldText = pair(0xE8B49B, 0xE8B49B)
    static let panel = pair(0xF3F3F1, 0x1F1F1D)
    static let card = pair(0xFFFFFF, 0x232321)
    static let line = pair(0xE6E5E0, 0x363633)
    static let ink = pair(0x0F0F0E, 0xF5F4EF)
    /// Text och symboler ovanpå en yta i `ink`.
    static let onInk = pair(0xFFFFFF, 0x141413)
    static let muted = pair(0x5E5D59, 0xB8B6AC)
    static let faint = pair(0x75746F, 0x98968D)
    static let accent = Color(red: 0.855, green: 0.467, blue: 0.337)
    static let accentText = pair(0xA84A2A, 0xEB9A80)
    static let blue = pair(0x2F5DB3, 0x93B4F0)
    static let green = pair(0x2F6F2A, 0x8FC282)
    static let amber = pair(0x87590D, 0xE0B263)
    static let red = pair(0xA8321C, 0xF28E7A)
    /// Bakom symbolen på korten.
    static let tint = pair(0xF8E6DE, 0x45281D)
    /// Kanten på vanliga knappar.
    static let edge = pair(0xD9D8D2, 0x474743)
    /// Den valda tråden i menyn.
    static let selected = pair(0xFFFFFF, 0x2D2D2A, 0.8)
    /// Skuggor är mörka även på mörk botten, annars lyser korten.
    static let shade = Color(red: 0.059, green: 0.059, blue: 0.055)

    /// Följer textstorleken som är vald i telefonen, men bara så långt att korten håller ihop.
    private static func scaled(_ size: CGFloat, _ style: Font.TextStyle) -> CGFloat {
        let ui: UIFont.TextStyle
        switch style {
        case .largeTitle: ui = .largeTitle
        case .title: ui = .title1
        case .title2: ui = .title2
        case .title3: ui = .title3
        case .headline: ui = .headline
        case .subheadline: ui = .subheadline
        case .callout: ui = .callout
        case .footnote: ui = .footnote
        case .caption: ui = .caption1
        case .caption2: ui = .caption2
        default: ui = .body
        }
        return min(size * 1.6, UIFontMetrics(forTextStyle: ui).scaledValue(for: size))
    }

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .system(size: scaled(size, style), weight: weight)
    }

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .system(size: scaled(size, style), weight: weight, design: .serif)
    }

    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.78)
    static let glide = Animation.spring(response: 0.46, dampingFraction: 0.92)
}
