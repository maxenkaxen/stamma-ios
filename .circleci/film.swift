import AVFoundation
import AppKit
// swift film.swift film.mp4 mapp: tio bilder i sekunden av ön, överst på skärmen
let film = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let reader = AVAssetImageGenerator(asset: film)
reader.requestedTimeToleranceBefore = .zero
reader.requestedTimeToleranceAfter = .zero
let length = CMTimeGetSeconds(film.duration)
print("längd", length)
for i in 0..<Int(min(length, 6) * 12) {
    guard let image = try? reader.copyCGImage(at: CMTime(value: Int64(i), timescale: 12), actualTime: nil),
          let part = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: image.height / 14)) else { continue }
    try? NSBitmapImageRep(cgImage: part).representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: CommandLine.arguments[2] + String(format: "/film-%03d.png", i)))
}
