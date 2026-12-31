import Foundation

enum PNGCleaner {
  static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  private struct Chunk {
    let type: String
    let data: ArraySlice<UInt8>
    /// With size, type and checksum.
    let raw: ArraySlice<UInt8>
  }

  private struct TextChunk {
    let keyword: String
    let bytes: [UInt8]

    var text: String {
      String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }
  }

  /// Optional chunks that change how the image looks. Required ones have a capital first letter.
  private static let displayChunks: Set<String> = [
    "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "cICP", "mDCV", "mDCv", "cLLI", "cLLi", "sBIT", "bKGD",
    "pHYs", "hIST", "sPLT", "acTL", "fcTL", "fdAT",
  ]
  private static let xmpKeyword = "XML:com.adobe.xmp"
  private static let novelAIKeywords: Set<String> = [
    "Title", "Description", "Software", "Source", "Comment", "Generation time",
  ]

  static func clean(_ bytes: [UInt8], removing scope: CleaningScope) -> CleaningResult? {
    guard let (chunks, end) = parse(bytes) else { return nil }
    let isNovelAI = chunks.contains {
      guard let text = text(in: $0) else { return false }
      return text.keyword == "Software" && text.text == "NovelAI"
    }
    var findings: [AIFinding] = []
    var output = signature
    output.reserveCapacity(bytes.count)
    for chunk in chunks {
      // Apple's index of the image data. It is optional, and wrong once chunks are gone.
      if chunk.type == "iDOT" { continue }
      if chunk.type == "eXIf" {
        let block = ExifCleaner.clean(Array(chunk.data), removing: scope)
        findings += block.findings
        if let data = block.bytes { output += make("eXIf", data) }
      } else if scope == .allMetadata {
        if isNeededForDisplay(chunk) { output += chunk.raw }
      } else {
        let block = clean(chunk, isNovelAI: isNovelAI)
        findings += block.findings
        output += block.bytes ?? []
      }
    }
    if scope == .aiMetadata { output += bytes[end...] }
    return CleaningResult(data: Data(output), findings: findings)
  }

  private static func parse(_ bytes: [UInt8]) -> (chunks: [Chunk], end: Int)? {
    var chunks: [Chunk] = []
    var position = signature.count
    while let size = bytes.integer(at: position, size: 4), position + 12 + size <= bytes.count {
      let type = String(bytes: bytes[position + 4..<position + 8], encoding: .isoLatin1) ?? ""
      let end = position + 12 + size
      chunks.append(
        Chunk(type: type, data: bytes[position + 8..<end - 4], raw: bytes[position..<end]))
      position = end
      if type == "IEND" { return (chunks, end) }
    }
    return nil
  }

  private static func isNeededForDisplay(_ chunk: Chunk) -> Bool {
    chunk.type.first?.isUppercase == true || displayChunks.contains(chunk.type)
  }

  /// - Returns: The whole chunk, not only its data.
  private static func clean(_ chunk: Chunk, isNovelAI: Bool) -> CleanedBlock {
    let raw = Array(chunk.raw)
    if chunk.type == "caBX" { return .c2pa(raw) }
    guard let text = text(in: chunk) else { return CleanedBlock(bytes: raw) }
    if text.keyword == xmpKeyword {
      var block = XMPCleaner.clean(text.bytes, removing: .aiMetadata)
      // Not compressed, no language, no translated keyword.
      block.bytes =
        block.findings.isEmpty
        ? raw : block.bytes.map { make("iTXt", Array(xmpKeyword.utf8) + [0, 0, 0, 0, 0] + $0) }
      return block
    }
    let isAI =
      (isNovelAI && novelAIKeywords.contains(text.keyword))
      || AIMarkers.matches(field: text.keyword, text: text.text)
      || (text.keyword.hasPrefix("Raw profile type")
        && AIMarkers.matches(block: profile(from: text.text)))
    return .whole(raw, finding: isAI ? AIFinding(field: text.keyword, value: text.text) : nil)
  }

  private static func text(in chunk: Chunk) -> TextChunk? {
    guard ["tEXt", "zTXt", "iTXt"].contains(chunk.type),
      let keywordEnd = chunk.data.firstIndex(of: 0)
    else { return nil }
    let keyword = String(bytes: chunk.data[..<keywordEnd], encoding: .isoLatin1) ?? ""
    let rest = chunk.data[(keywordEnd + 1)...]
    let bytes: [UInt8]
    switch chunk.type {
    case "zTXt": bytes = inflate(rest.dropFirst())
    case "iTXt":
      // Whether it is compressed, the method, the language, the translated keyword.
      let parts = rest.dropFirst(2).split(
        separator: 0, maxSplits: 2, omittingEmptySubsequences: false)
      guard parts.count == 3 else { return nil }
      bytes = rest.first == 1 ? inflate(parts[2]) : Array(parts[2])
    default: bytes = Array(rest)
    }
    return TextChunk(keyword: keyword, bytes: bytes)
  }

  private static func inflate(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
    // Foundation expects the data without the zlib header.
    let data = Data(bytes.dropFirst(2)) as NSData
    return (try? data.decompressed(using: .zlib)).map { [UInt8]($0 as Data) } ?? []
  }

  /// ImageMagick stores Exif, IPTC and XMP as a name, a size and hex digits.
  private static func profile(from text: String) -> [UInt8] {
    let digits = text.split(separator: "\n").dropFirst(2).joined().utf8
      .compactMap { Character(UnicodeScalar($0)).hexDigitValue }
    return stride(from: 0, to: digits.count - 1, by: 2).map {
      UInt8(digits[$0] << 4 | digits[$0 + 1])
    }
  }

  private static func make(_ type: String, _ data: [UInt8]) -> [UInt8] {
    let body = Array(type.utf8) + data
    return [UInt8](integer: data.count, size: 4) + body + [UInt8](integer: checksum(body), size: 4)
  }

  /// CRC-32.
  private static func checksum(_ bytes: [UInt8]) -> Int {
    var crc: UInt32 = .max
    for byte in bytes {
      crc ^= UInt32(byte)
      for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
    }
    return Int(~crc)
  }
}
