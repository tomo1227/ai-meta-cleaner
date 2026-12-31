import Foundation

enum WebPCleaner {
  private static let displayChunks: Set<String> = [
    "VP8 ", "VP8L", "VP8X", "ALPH", "ANIM", "ANMF", "ICCP",
  ]
  /// Bits in the header that say which metadata there is.
  private static let flags: [String: UInt8] = ["EXIF": 0x08, "XMP ": 0x04]

  static func clean(_ bytes: [UInt8], removing scope: CleaningScope) -> CleaningResult? {
    guard let size = bytes.integer(at: 4, size: 4, littleEndian: true), size + 8 <= bytes.count
    else { return nil }
    let end = size + 8
    var findings: [AIFinding] = []
    var output = Array(bytes[..<12])
    var removedFlags: UInt8 = 0
    var position = 12
    while position + 8 <= end {
      let type = String(bytes: bytes[position..<position + 4], encoding: .isoLatin1) ?? ""
      guard let size = bytes.integer(at: position + 4, size: 4, littleEndian: true),
        position + 8 + size <= end
      else { return nil }
      let data = Array(bytes[position + 8..<position + 8 + size])
      let block = clean(type, data, removing: scope)
      findings += block.findings
      if let data = block.bytes {
        output += bytes[position..<position + 4]
        output += [UInt8](integer: data.count, size: 4, littleEndian: true) + data
        if !data.count.isMultiple(of: 2) { output.append(0) }
      } else {
        removedFlags |= flags[type] ?? 0
      }
      position += 8 + (size + 1) & ~1
    }
    if output.count > 20, output[12..<16].elementsEqual("VP8X".utf8) { output[20] &= ~removedFlags }
    output.setInteger(output.count - 8, at: 4, size: 4, littleEndian: true)
    return CleaningResult(data: Data(output), findings: findings)
  }

  private static func clean(
    _ type: String, _ data: [UInt8], removing scope: CleaningScope
  ) -> CleanedBlock {
    if type == "EXIF" { return ExifCleaner.clean(data, removing: scope) }
    if scope == .allMetadata {
      return CleanedBlock(bytes: displayChunks.contains(type) ? data : nil)
    }
    switch type {
    case "XMP ": return XMPCleaner.clean(data, removing: scope)
    case "C2PA": return .c2pa(data)
    default: return CleanedBlock(bytes: data)
    }
  }
}
