import Compression
import Foundation

// Provar vilka storlekar på blocken som Apples avkodare klarar.
let raw = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
for path in CommandLine.arguments.dropFirst(2) {
    let packed = try Data(contentsOf: URL(fileURLWithPath: path))
    var out = [UInt8](repeating: 0, count: raw.count + 16)
    let size = packed.withUnsafeBytes { bytes in
        compression_decode_buffer(&out, out.count, bytes.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_LZFSE)
    }
    print(path, "packad", packed.count, "uppackad", size, "av", raw.count, "samma:", Data(out[0..<size]) == raw)
}
