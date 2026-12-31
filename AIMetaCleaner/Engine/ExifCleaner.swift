import Foundation

/// Cleans an Exif block, which is a small TIFF file.
///
/// Entries are taken out of their directory and their values overwritten with
/// zeros. Nothing moves, so all other offsets, also those in maker notes, stay valid.
struct ExifCleaner {
  private struct Entry {
    let tag: Int
    let position: Int
    let value: Range<Int>
  }

  static let prefix = Array("Exif\0\0".utf8)
  private static let exifPointer = 0x8769
  private static let valueSizes = [1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4]
  private static let textFields = [
    0x000B: "ProcessingSoftware", 0x010E: "ImageDescription", 0x010F: "Make", 0x0110: "Model",
    0x0131: "Software", 0x013B: "Artist", 0x013C: "HostComputer", 0x9286: "UserComment",
    0x9C9B: "XPTitle", 0x9C9C: "XPComment", 0x9C9D: "XPAuthor", 0x9C9E: "XPKeywords",
    0x9C9F: "XPSubject", 0xA436: "ImageTitle",
  ]

  private var bytes: [UInt8]
  private let littleEndian: Bool
  private var findings: [AIFinding] = []

  private init?(_ bytes: [UInt8]) {
    self.bytes = bytes
    if bytes.starts(with: [0x49, 0x49, 0x2A, 0]) {
      littleEndian = true
    } else if bytes.starts(with: [0x4D, 0x4D, 0, 0x2A]) {
      littleEndian = false
    } else {
      return nil
    }
  }

  /// - Parameter block: The TIFF data, with or without the "Exif" prefix.
  static func clean(_ block: [UInt8], removing scope: CleaningScope) -> CleanedBlock {
    let prefix = block.starts(with: Self.prefix) ? Self.prefix : []
    guard var exif = ExifCleaner(Array(block.dropFirst(prefix.count))) else {
      guard scope == .aiMetadata else { return CleanedBlock(bytes: nil) }
      let isAI = AIMarkers.matches(block: block)
      return .whole(block, finding: isAI ? AIFinding(field: "Exif", value: "") : nil)
    }
    if scope == .allMetadata {
      return CleanedBlock(bytes: exif.orientationOnly().map { prefix + $0 })
    }
    guard let main = exif.integer(at: 4, size: 4) else { return CleanedBlock(bytes: block) }
    if let pointer = exif.entries(of: main).first(where: { $0.tag == exifPointer }),
      let directory = exif.integer(at: pointer.position + 8, size: 4)
    {
      exif.removeAIEntries(of: directory)
      if !exif.findings.isEmpty, exif.entries(of: directory).isEmpty {
        exif.remove(pointer, from: main)
      }
    }
    exif.removeAIEntries(of: main)
    if exif.findings.isEmpty { return CleanedBlock(bytes: block) }
    let isEmpty = exif.entries(of: main).isEmpty
    return CleanedBlock(bytes: isEmpty ? nil : prefix + exif.bytes, findings: exif.findings)
  }

  /// A new block with nothing but the orientation, if the image needs one.
  private func orientationOnly() -> [UInt8]? {
    guard let main = integer(at: 4, size: 4),
      let entry = entries(of: main).first(where: { $0.tag == 0x0112 }),
      let orientation = integer(at: entry.position + 8, size: 2), (2...8).contains(orientation)
    else { return nil }
    return [0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8, 0, 1]
      + [0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, UInt8(orientation), 0, 0] + [0, 0, 0, 0]
  }

  private func integer(at offset: Int, size: Int) -> Int? {
    bytes.integer(at: offset, size: size, littleEndian: littleEndian)
  }

  private func entries(of directory: Int) -> [Entry] {
    guard let count = integer(at: directory, size: 2) else { return [] }
    return (0..<count).compactMap { index in
      let position = directory + 2 + index * 12
      guard let tag = integer(at: position, size: 2), let type = integer(at: position + 2, size: 2),
        let count = integer(at: position + 4, size: 4),
        let offset = integer(at: position + 8, size: 4)
      else { return nil }
      let size =
        count * (Self.valueSizes.indices.contains(type - 1) ? Self.valueSizes[type - 1] : 0)
      let start = size <= 4 ? position + 8 : offset
      let isInside = start + size <= bytes.count
      return Entry(tag: tag, position: position, value: isInside ? start..<start + size : 0..<0)
    }
  }

  private mutating func removeAIEntries(of directory: Int) {
    // From the end, because removing an entry moves the ones after it.
    for entry in entries(of: directory).reversed() {
      guard let field = Self.textFields[entry.tag],
        let text = texts(of: entry).first(where: { AIMarkers.matches(field: field, text: $0) })
      else { continue }
      findings.append(AIFinding(field: field, value: text))
      remove(entry, from: directory)
    }
  }

  private mutating func remove(_ entry: Entry, from directory: Int) {
    guard let count = integer(at: directory, size: 2) else { return }
    bytes.replaceSubrange(entry.value, with: repeatElement(0, count: entry.value.count))
    // The offset of the next directory follows the entries.
    let end = min(directory + 2 + count * 12 + 4, bytes.count)
    let rest = Array(bytes[entry.position + 12..<end])
    bytes.replaceSubrange(
      entry.position..<end, with: rest + [UInt8](repeating: 0, count: 12))
    bytes.setInteger(count - 1, at: directory, size: 2, littleEndian: littleEndian)
  }

  /// The ways to read a value. Tools disagree on the byte order of UTF-16.
  private func texts(of entry: Entry) -> [String] {
    var value = Array(bytes[entry.value])
    let isWide =
      (0x9C9B...0x9C9F).contains(entry.tag) || value.starts(with: Array("UNICODE\0".utf8))
    if entry.tag == 0x9286 { value.removeFirst(min(8, value.count)) }
    let encodings: [String.Encoding] =
      isWide ? [.utf16LittleEndian, .utf16BigEndian, .utf8] : [.utf8, .isoLatin1]
    return encodings.compactMap { String(bytes: value, encoding: $0) }
      .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\0")) }
  }
}
