import UIKit

// Läser ikonen i en färdig app med Apples egen kod och sparar den ljusa och den mörka som bilder.
let bundle = Bundle(path: CommandLine.arguments[1])!
for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", UIUserInterfaceStyle.dark)] {
    let traits = UITraitCollection { new in
        new.userInterfaceStyle = style
        new.userInterfaceIdiom = .phone
        new.displayScale = 3
    }
    guard let image = UIImage(named: "AppIcon", in: bundle, compatibleWith: traits) else {
        print(name, "saknas")
        continue
    }
    print(name, image.size, image.scale)
    let side = CGRect(x: 0, y: 0, width: 512, height: 512)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let png = UIGraphicsImageRenderer(size: side.size, format: format).pngData { _ in image.draw(in: side) }
    try png.write(to: URL(fileURLWithPath: CommandLine.arguments[2] + "/ikon-core-" + name + ".png"))
}
