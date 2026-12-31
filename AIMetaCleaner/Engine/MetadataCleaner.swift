import Foundation

/// What to take out of a file.
enum CleaningScope: Sendable {
  case aiMetadata
  /// Everything that is not needed to show the image as before. The color
  /// profile and the orientation stay.
  case allMetadata
}

struct CleaningResult: Sendable {
  let data: Data
  let findings: [AIFinding]
}

/// Removes metadata from the file itself. The image data is copied as it is,
/// so there is no loss of quality.
enum MetadataCleaner {
  /// `nil` when the format is not supported or the file is damaged.
  ///
  /// Detection is the same as cleaning: what is found is what gets removed.
  static func clean(_ data: Data, removing scope: CleaningScope) -> CleaningResult? {
    let bytes = [UInt8](data)
    if bytes.starts(with: [0xFF, 0xD8]) { return JPEGCleaner.clean(bytes, removing: scope) }
    if bytes.starts(with: PNGCleaner.signature) {
      return PNGCleaner.clean(bytes, removing: scope)
    }
    if bytes.starts(with: Array("RIFF".utf8)), bytes.dropFirst(8).starts(with: Array("WEBP".utf8)) {
      return WebPCleaner.clean(bytes, removing: scope)
    }
    if HEIFCleaner.isHEIF(bytes) { return HEIFCleaner.clean(bytes, removing: scope) }
    return nil
  }
}

/// A metadata block after cleaning.
struct CleanedBlock {
  /// `nil` when nothing of the block is left.
  var bytes: [UInt8]?
  var findings: [AIFinding] = []

  /// Keeps a block, or drops it as a whole.
  static func whole(_ bytes: [UInt8], finding: AIFinding?) -> CleanedBlock {
    finding.map { CleanedBlock(bytes: nil, findings: [$0]) } ?? CleanedBlock(bytes: bytes)
  }

  static func c2pa(_ bytes: [UInt8]) -> CleanedBlock {
    // Cameras sign real photos with C2PA too, so the contents decide.
    whole(bytes, finding: AIMarkers.matches(block: bytes) ? .c2pa : nil)
  }
}

extension AIFinding {
  static let c2pa = AIFinding(field: "C2PA", value: "Content Credentials")
}

/// Bounds-checked access to numbers in a file.
extension Array where Element == UInt8 {
  func integer(at offset: Int, size: Int, littleEndian: Bool = false) -> Int? {
    guard offset >= 0, offset + size <= count else { return nil }
    let part = self[offset..<offset + size]
    return littleEndian
      ? part.reversed().reduce(0) { $0 << 8 | Int($1) } : part.reduce(0) { $0 << 8 | Int($1) }
  }

  mutating func setInteger(_ value: Int, at offset: Int, size: Int, littleEndian: Bool = false) {
    let part = Self(integer: value, size: size, littleEndian: littleEndian)
    replaceSubrange(offset..<offset + size, with: part)
  }

  init(integer value: Int, size: Int, littleEndian: Bool = false) {
    let part = (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    self = littleEndian ? part : part.reversed()
  }
}
