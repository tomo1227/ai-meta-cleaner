import Foundation

enum JPEGCleaner {
  private struct Segment {
    let marker: UInt8
    /// Keeps its indices in the file.
    let payload: ArraySlice<UInt8>
    /// The compressed image data after a start-of-scan segment.
    var scan: ArraySlice<UInt8> = []

    func hasPrefix(_ text: String) -> Bool { payload.starts(with: Array(text.utf8)) }
  }

  private static let xmpPrefix = "http://ns.adobe.com/xap/1.0/\0"
  private static let extendedXMPPrefix = "http://ns.adobe.com/xmp/extension/\0"
  private static let maximumPayload = 0xFFFF - 2

  static func clean(_ bytes: [UInt8], removing scope: CleaningScope) -> CleaningResult? {
    guard let (segments, tailStart) = parse(bytes) else { return nil }
    var findings: [AIFinding] = []
    let dropped = scope == .aiMetadata ? groupsToDrop(in: segments, &findings) : []
    var output: [UInt8] = [0xFF, 0xD8]
    output.reserveCapacity(bytes.count)
    /// Where the index of the images after the first one is, before and after.
    var index: (old: Int, new: Int)?
    for segment in segments where !dropped.contains(segment.payload.startIndex) {
      let block = clean(segment, removing: scope)
      findings += block.findings
      guard let payload = block.bytes, payload.count <= maximumPayload else { continue }
      output += [0xFF, segment.marker] + [UInt8](integer: payload.count + 2, size: 2)
      if isImageIndex(segment) { index = (segment.payload.startIndex + 4, output.count + 4) }
      output += payload
      output += segment.scan
    }
    guard tailStart <= bytes.count else {
      return CleaningResult(data: Data(output), findings: findings)
    }
    output += [0xFF, 0xD9]
    if scope == .aiMetadata {
      if let index {
        moveImages(
          in: &output, index: index.new, from: tailStart - index.old,
          removed: tailStart - output.count)
      }
      // Further images, such as the gain map of HDR photos.
      output += bytes[tailStart...]
    }
    return CleaningResult(data: Data(output), findings: findings)
  }

  /// - Returns: The segments and the position after the end marker, which is
  ///   past the end of the file when the marker is missing.
  private static func parse(_ bytes: [UInt8]) -> (segments: [Segment], tailStart: Int)? {
    var segments: [Segment] = []
    var position = 2
    while position + 1 < bytes.count {
      guard bytes[position] == 0xFF else { return nil }
      let marker = bytes[position + 1]
      if marker == 0xFF {
        position += 1
        continue
      }
      if marker == 0xD9 { return (segments, position + 2) }
      guard let size = bytes.integer(at: position + 2, size: 2), size >= 2,
        position + 2 + size <= bytes.count
      else { return nil }
      let end = position + 2 + size
      var segment = Segment(marker: marker, payload: bytes[position + 4..<end])
      position = end
      if marker == 0xDA {
        position = endOfScan(in: bytes, from: end)
        segment.scan = bytes[end..<position]
      }
      segments.append(segment)
    }
    return segments.contains { $0.marker == 0xDA } ? (segments, bytes.count + 1) : nil
  }

  private static func endOfScan(in bytes: [UInt8], from start: Int) -> Int {
    bytes.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress else { return start }
      var position = start
      while position < buffer.count,
        let found = memchr(base + position, 0xFF, buffer.count - position)
      {
        position = base.distance(to: UnsafeRawPointer(found))
        guard position + 1 < buffer.count else { break }
        // Stuffed zeros and restart markers belong to the scan.
        let next = buffer[position + 1]
        if next != 0, !(0xD0...0xD7).contains(next) { return position }
        position += 2
      }
      return buffer.count
    }
  }

  private static func clean(_ segment: Segment, removing scope: CleaningScope) -> CleanedBlock {
    let payload = Array(segment.payload)
    switch segment.marker {
    case 0xE1 where payload.starts(with: ExifCleaner.prefix):
      return ExifCleaner.clean(payload, removing: scope)
    case 0xE0...0xEF where scope == .allMetadata, 0xFE where scope == .allMetadata:
      return CleanedBlock(bytes: isNeededForDisplay(segment) ? payload : nil)
    case 0xE1 where segment.hasPrefix(xmpPrefix):
      var block = XMPCleaner.clean(Array(payload.dropFirst(xmpPrefix.utf8.count)), removing: scope)
      block.bytes =
        block.findings.isEmpty ? payload : block.bytes.map { Array(xmpPrefix.utf8) + $0 }
      return block
    case 0xED where payload.starts(with: IPTCCleaner.prefix):
      return IPTCCleaner.clean(payload)
    case 0xFE:
      let text = String(bytes: payload, encoding: .utf8) ?? ""
      let isAI = AIMarkers.matches(field: "Comment", text: text)
      return .whole(payload, finding: isAI ? AIFinding(field: "Comment", value: text) : nil)
    default:
      return CleanedBlock(bytes: payload)
    }
  }

  private static func isNeededForDisplay(_ segment: Segment) -> Bool {
    switch segment.marker {
    case 0xE0: segment.hasPrefix("JFIF\0")
    case 0xE2: segment.hasPrefix("ICC_PROFILE\0")
    // Says how the colors are encoded.
    case 0xEE: segment.hasPrefix("Adobe")
    default: false
    }
  }

  /// Blocks too large for one segment are split, so they are judged together.
  /// - Returns: The positions of the segments to drop.
  private static func groupsToDrop(
    in segments: [Segment], _ findings: inout [AIFinding]
  ) -> Set<Int> {
    // "JP", a box number, a sequence number, then the header of the box.
    let boxes = segments.filter { $0.marker == 0xEB && $0.hasPrefix("JP") && $0.payload.count > 16 }
    let extended = segments.filter { $0.marker == 0xE1 && $0.hasPrefix(extendedXMPPrefix) }
    var dropped: Set<Int> = []
    for group in Dictionary(grouping: boxes, by: { Array($0.payload.dropFirst(2).prefix(2)) })
      .values
    {
      let contents = group.flatMap { $0.payload.dropFirst(16) }
      guard contents.firstRange(of: Array("c2pa".utf8)) != nil,
        CleanedBlock.c2pa(contents).bytes == nil
      else { continue }
      findings.append(.c2pa)
      dropped.formUnion(group.map(\.payload.startIndex))
    }
    // The prefix, a 32 character ID, the full size and the offset.
    let headerSize = extendedXMPPrefix.utf8.count + 40
    if AIMarkers.matches(block: extended.flatMap { $0.payload.dropFirst(headerSize) }) {
      findings.append(AIFinding(field: "XMP", value: "Extended XMP"))
      dropped.formUnion(extended.map(\.payload.startIndex))
    }
    return dropped
  }

  private static func isImageIndex(_ segment: Segment) -> Bool {
    segment.marker == 0xE2 && segment.hasPrefix("MPF\0")
  }

  /// Corrects the index of further images (MPF) after segments were removed.
  /// - Parameters:
  ///   - oldDistance: From the index to the end of the first image, before.
  ///   - removed: By how much the first image got smaller.
  private static func moveImages(
    in output: inout [UInt8], index: Int, from oldDistance: Int, removed: Int
  ) {
    let littleEndian = output[index] == 0x49
    func read(_ offset: Int, _ size: Int) -> Int? {
      output.integer(at: index + offset, size: size, littleEndian: littleEndian)
    }
    let moved = oldDistance - (output.count - index)
    guard let directory = read(4, 4), let count = read(directory, 2),
      let entry = (0..<count).map({ directory + 2 + $0 * 12 }).first(where: {
        read($0, 2) == 0xB002
      }),
      let size = read(entry + 4, 4), let list = read(entry + 8, 4)
    else { return }
    // 16 bytes per image: attributes, size, offset (0 for the first), dependencies.
    for image in stride(from: list, to: list + size, by: 16) {
      guard let imageSize = read(image + 4, 4), let offset = read(image + 8, 4) else { return }
      let isFirst = offset == 0
      output.setInteger(
        isFirst ? imageSize - removed : offset - moved, at: index + image + (isFirst ? 4 : 8),
        size: 4, littleEndian: littleEndian)
    }
  }
}
