// Minimal PNG-based ICNS writer for hosts where iconutil rejects a valid iconset.
import Foundation

func chunk(_ name: String, _ payload: Data) -> Data {
    var count = UInt32(payload.count + 8).bigEndian
    var buffer = Data(name.utf8)
    withUnsafeBytes(of: &count) { buffer.append(contentsOf: $0) }
    buffer.append(payload)
    return buffer
}

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
var icons = Data()
for (type, size, retina) in [("icp4",16,false), ("icp5",32,false), ("ic07",128,false),
                             ("ic08",256,false), ("ic09",512,false), ("ic11",16,true),
                             ("ic12",32,true), ("ic13",128,true), ("ic14",256,true), ("ic10",512,true)] {
    let file = "icon_\(size)x\(size)" + (retina ? "@2x" : "") + ".png"
    let bytes = try Data(contentsOf: input.appendingPathComponent(file))
    guard bytes.starts(with: [137,80,78,71,13,10,26,10]) else { exit(1) }
    icons.append(chunk(type, bytes))
}
try chunk("icns", icons).write(to: output, options: .atomic)
