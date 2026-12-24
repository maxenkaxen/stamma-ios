import SwiftUI
import WidgetKit

/// Duets ikon utan bakgrund. Den riktiga teckningen läggs in när appen installeras.
struct DuetIcon: View {
    static let paper = Color(red: 0.98, green: 0.976, blue: 0.961)
    private static let figure = Bundle.main.path(forResource: "duet-figur", ofType: "png").flatMap(UIImage.init(contentsOfFile:))

    var body: some View {
        if let figure = Self.figure {
            Image(uiImage: figure)
                .resizable()
                .widgetAccentedRenderingMode(.fullColor)
                .scaledToFit()
                .accessibilityLabel("Duet")
        }
    }
}
