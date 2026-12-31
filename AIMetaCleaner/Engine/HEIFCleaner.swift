import Foundation

/// Cleans HEIC and AVIF files.
///
/// These files refer to the image data by its position, so nothing may move.
/// Removed parts are overwritten and turned into free space of the same size.
struct HEIFCleaner {
  private struct Box {
    let type: String
    let start: Int
    let contents: Range<Int>
    var range: Range<Int> { start..<contents.upperBound }
  }

  /// Where the data of an item is.
  private struct Location {
    /// The entry in the location table.
    let entry: Range<Int>
    let extents: [Range<Int>]
    /// The position and size of the field with the offset of the only extent,
    /// if the offset counts from the start of the file.
    let offsetField: Range<Int>?
  }

  private struct Item {
    let id: Int
    let isExif: Bool
    let infoBox: Box
    let location: Location
  }

  private static let brands: Set<String> = [
    "heic", "heix", "heim", "heis", "hevc", "hevx", "mif1", "msf1", "avif", "avis",
  ]
  private static let displayBoxes: Set<String> = ["ftyp", "meta", "mdat", "moov", "free", "skip"]
  /// Image properties that hold a description or a date.
  private static let descriptiveProperties: Set<String> = ["udes", "crtt", "mdft"]
  private static let c2paID: [UInt8] = [
    0xD8, 0xFE, 0xC3, 0xD6, 0x1B, 0x0E, 0x48, 0x3C, 0x92, 0x97, 0x58, 0x28, 0x87, 0x7E, 0xC4, 0x81,
  ]

  private var bytes: [UInt8]
  private var findings: [AIFinding] = []

  static func isHEIF(_ bytes: [UInt8]) -> Bool {
    guard let size = bytes.integer(at: 0, size: 4), size >= 16, size <= bytes.count,
      bytes[4..<8].elementsEqual("ftyp".utf8)
    else { return false }
    return stride(from: 8, to: size - 3, by: 4).contains { position in
      position != 12 && brands.contains(string(in: bytes[position..<position + 4]))
    }
  }

  static func clean(_ bytes: [UInt8], removing scope: CleaningScope) -> CleaningResult? {
    var file = HEIFCleaner(bytes: bytes)
    guard let boxes = file.boxes(in: 0..<bytes.count),
      let meta = boxes.first(where: { $0.type == "meta" }),
      let children = file.children(of: meta), let items = file.metadataItems(in: children)
    else { return nil }
    var dropped: [Item] = []
    for item in items {
      if scope == .allMetadata, !item.isExif, file.describesAuxiliaryImage(item, in: children) {
        continue
      }
      let old = item.location.extents.flatMap { bytes[$0] }
      let block = clean(old, isExif: item.isExif, removing: scope)
      file.findings += block.findings
      if block.bytes == old { continue }
      if block.bytes.map({ file.replace(item, with: $0) }) != true {
        file.erase(item)
        dropped.append(item)
      }
    }
    for box in boxes { file.clean(box, removing: scope) }
    if scope == .allMetadata { file.eraseDescriptiveProperties(in: children) }
    if !dropped.isEmpty {
      guard file.remove(dropped, from: meta, children: children) else { return nil }
    }
    return CleaningResult(data: Data(file.bytes), findings: file.findings)
  }

  private static func clean(
    _ data: [UInt8], isExif: Bool, removing scope: CleaningScope
  ) -> CleanedBlock {
    guard isExif else { return XMPCleaner.clean(data, removing: scope) }
    // Exif data starts with the distance to the TIFF header.
    guard let distance = data.integer(at: 0, size: 4), 4 + distance <= data.count else {
      return CleanedBlock(bytes: scope == .allMetadata ? nil : data)
    }
    let header = data.prefix(4 + distance)
    var block = ExifCleaner.clean(Array(data.dropFirst(4 + distance)), removing: scope)
    block.bytes = block.bytes.map { header + $0 }
    return block
  }

  // MARK: - Reading

  private static func string(in bytes: ArraySlice<UInt8>) -> String {
    String(bytes: bytes, encoding: .isoLatin1) ?? ""
  }

  /// `nil` when the boxes do not fill the range exactly.
  private func boxes(in range: Range<Int>) -> [Box]? {
    var boxes: [Box] = []
    var position = range.lowerBound
    while position < range.upperBound {
      guard position + 8 <= range.upperBound, var size = bytes.integer(at: position, size: 4)
      else { return nil }
      var header = 8
      if size == 1 {
        guard let high = bytes.integer(at: position + 8, size: 4), high < 1 << 16,
          let low = bytes.integer(at: position + 12, size: 4)
        else { return nil }
        size = high << 32 | low
        header = 16
      } else if size == 0 {
        size = range.upperBound - position
      }
      guard size >= header, position + size <= range.upperBound else { return nil }
      boxes.append(
        Box(
          type: Self.string(in: bytes[position + 4..<position + 8]), start: position,
          contents: position + header..<position + size))
      position += size
    }
    return boxes
  }

  /// The boxes after a version, flags and maybe a count.
  private func children(of box: Box, headerSize: Int = 4) -> [Box]? {
    let start = box.contents.lowerBound + headerSize
    return start <= box.contents.upperBound ? boxes(in: start..<box.contents.upperBound) : nil
  }

  private func version(of box: Box) -> Int {
    box.contents.isEmpty ? 0 : Int(bytes[box.contents.lowerBound])
  }

  /// The Exif and XMP items, or `nil` when one of them cannot be read.
  private func metadataItems(in children: [Box]) -> [Item]? {
    guard let info = children.first(where: { $0.type == "iinf" }),
      let entries = self.children(of: info, headerSize: version(of: info) == 0 ? 6 : 8),
      let locations = locations(in: children)
    else { return nil }
    var items: [Item] = []
    for entry in entries where entry.type == "infe" {
      let idSize = version(of: entry) == 2 ? 2 : 4
      let start = entry.contents.lowerBound + 4
      guard version(of: entry) >= 2, let id = bytes.integer(at: start, size: idSize),
        start + idSize + 6 <= entry.contents.upperBound
      else { return nil }
      let rest = bytes[start + idSize + 2..<entry.contents.upperBound]
      let type = Self.string(in: rest.prefix(4))
      // The name, the content type and the compression.
      let names = rest.dropFirst(4).split(separator: 0, omittingEmptySubsequences: false)
      let isXMP =
        type == "mime" && names.count > 1
        && Self.string(in: names[1]) == "application/rdf+xml"
      guard type == "Exif" || isXMP else { continue }
      if isXMP, names.count > 2, !names[2].isEmpty { return nil }
      guard let location = locations[id] else { return nil }
      items.append(Item(id: id, isExif: type == "Exif", infoBox: entry, location: location))
    }
    return items
  }

  private func locations(in children: [Box]) -> [Int: Location]? {
    guard let table = children.first(where: { $0.type == "iloc" }) else { return nil }
    let version = version(of: table)
    var reader = Reader(bytes: bytes, position: table.contents.lowerBound + 4)
    guard version <= 2, let sizes = reader.next(2),
      let count = reader.next(version == 2 ? 4 : 2)
    else { return nil }
    let (offsetSize, lengthSize) = (sizes >> 12, sizes >> 8 & 0xF)
    let (baseSize, indexSize) = (sizes >> 4 & 0xF, version == 0 ? 0 : sizes & 0xF)
    let itemData = children.first { $0.type == "idat" }?.contents.lowerBound
    var locations: [Int: Location] = [:]
    for _ in 0..<count {
      let start = reader.position
      guard let id = reader.next(version == 2 ? 4 : 2),
        let method = version == 0 ? 0 : reader.next(2), reader.next(2) != nil,
        let base = reader.next(baseSize), let extentCount = reader.next(2)
      else { return nil }
      var extents: [Range<Int>?] = []
      var offsetField = 0..<0
      for _ in 0..<extentCount {
        guard reader.next(indexSize) != nil else { return nil }
        offsetField = reader.position..<reader.position + offsetSize
        guard let offset = reader.next(offsetSize), let length = reader.next(lengthSize) else {
          return nil
        }
        extents.append(extent(method, base, offset, length, itemData: itemData))
      }
      // Items that are stored in another way only matter if they are metadata.
      guard extents.allSatisfy({ $0 != nil }) else { continue }
      let isSimple = method & 0xF == 0 && base == 0 && extentCount == 1 && offsetSize == 4
      locations[id] = Location(
        entry: start..<reader.position, extents: extents.compactMap(\.self),
        offsetField: isSimple ? offsetField : nil)
    }
    return reader.position <= table.contents.upperBound ? locations : nil
  }

  /// - Parameter method: 0 counts from the start of the file, 1 from the item data box.
  private func extent(
    _ method: Int, _ base: Int, _ offset: Int, _ length: Int, itemData: Int?
  ) -> Range<Int>? {
    guard let origin = method & 0xF == 0 ? 0 : method & 0xF == 1 ? itemData : nil,
      base <= bytes.count, offset <= bytes.count, length > 0, length <= bytes.count
    else { return nil }
    let start = origin + base + offset
    return start + length <= bytes.count ? start..<start + length : nil
  }

  /// Gain maps and depth maps carry XMP that is needed to apply them.
  private func describesAuxiliaryImage(_ item: Item, in children: [Box]) -> Bool {
    guard let primaryBox = children.first(where: { $0.type == "pitm" }),
      let primary = bytes.integer(
        at: primaryBox.contents.lowerBound + 4, size: version(of: primaryBox) == 0 ? 2 : 4),
      let references = children.first(where: { $0.type == "iref" }),
      let boxes = self.children(of: references)
    else { return false }
    let idSize = version(of: references) == 0 ? 2 : 4
    let targets = boxes.filter { $0.type == "cdsc" }.flatMap { box -> [Int] in
      var reader = Reader(bytes: bytes, position: box.contents.lowerBound)
      guard reader.next(idSize) == item.id, let count = reader.next(2) else { return [] }
      return (0..<count).compactMap { _ in reader.next(idSize) }
    }
    return !targets.isEmpty && !targets.contains(primary)
  }

  // MARK: - Changing

  private mutating func fill(_ range: Range<Int>, with byte: UInt8 = 0) {
    bytes.replaceSubrange(range, with: repeatElement(byte, count: range.count))
  }

  private mutating func erase(_ item: Item) {
    for extent in item.location.extents { fill(extent) }
  }

  /// Turns a box into free space.
  private mutating func erase(_ box: Box) {
    bytes.replaceSubrange(box.start + 4..<box.start + 8, with: "free".utf8)
    fill(box.contents)
  }

  /// - Returns: Whether the new data could be stored.
  private mutating func replace(_ item: Item, with data: [UInt8]) -> Bool {
    let location = item.location
    let size = location.extents.reduce(0) { $0 + $1.count }
    if data.count <= size {
      // Spaces are allowed after XML, and zeros after Exif data.
      var rest = data + [UInt8](repeating: item.isExif ? 0 : 0x20, count: size - data.count)
      for extent in location.extents {
        bytes.replaceSubrange(extent, with: rest.prefix(extent.count))
        rest.removeFirst(extent.count)
      }
      return true
    }
    // Writing XMP again can make it longer. Then it goes to the end of the
    // file, and what does not fit into the table entry is dropped.
    guard let field = location.offsetField, field.count == 4, let extent = location.extents.first,
      bytes.integer(at: field.upperBound, size: 4) == extent.count, lastBoxHasSize
    else { return false }
    fill(extent)
    bytes += [UInt8](integer: data.count + 8, size: 4) + Array("mdat".utf8)
    bytes.setInteger(bytes.count, at: field.lowerBound, size: 4)
    bytes.setInteger(data.count, at: field.upperBound, size: 4)
    bytes += data
    return true
  }

  /// A last box without a size would swallow what is appended.
  private var lastBoxHasSize: Bool {
    guard let last = boxes(in: 0..<bytes.count)?.last else { return false }
    return bytes.integer(at: last.start, size: 4) != 0
  }

  /// Cleans a box at the top level of the file.
  private mutating func clean(_ box: Box, removing scope: CleaningScope) {
    if scope == .allMetadata {
      if !Self.displayBoxes.contains(box.type) { erase(box) }
    } else if box.type == "uuid", bytes[box.contents].starts(with: Self.c2paID),
      CleanedBlock.c2pa(Array(bytes[box.contents])).bytes == nil
    {
      findings.append(.c2pa)
      erase(box)
    }
  }

  private mutating func eraseDescriptiveProperties(in children: [Box]) {
    guard let properties = children.first(where: { $0.type == "iprp" }),
      let container = boxes(in: properties.contents)?.first(where: { $0.type == "ipco" })
    else { return }
    for box in boxes(in: container.contents) ?? []
    where Self.descriptiveProperties.contains(box.type) {
      // Stays in the list, because properties are referred to by their number.
      erase(box)
    }
  }

  /// Takes items out of the tables and fills the gap at the end of the meta box.
  private mutating func remove(_ items: [Item], from meta: Box, children: [Box]) -> Bool {
    let ids = Set(items.map(\.id))
    var output: [UInt8] = []
    for box in children {
      switch box.type {
      case "iinf":
        output += table(
          box, without: items.map(\.infoBox.range), countAt: 4,
          countSize: version(of: box) == 0 ? 2 : 4)
      case "iloc":
        output += table(
          box, without: items.map(\.location.entry), countAt: 6,
          countSize: version(of: box) == 2 ? 4 : 2)
      case "iref":
        let idSize = version(of: box) == 0 ? 2 : 4
        guard let references = self.children(of: box) else { return false }
        let unused = references.filter { reference in
          bytes.integer(at: reference.contents.lowerBound, size: idSize).map(ids.contains) == true
        }
        // The list may not be empty, so then the box goes as well.
        if unused.count < references.count { output += table(box, without: unused.map(\.range)) }
      default: output += bytes[box.range]
      }
    }
    let range = meta.contents.lowerBound + 4..<meta.contents.upperBound
    let gap = range.count - output.count
    guard gap >= 8 else { return false }
    output += [UInt8](integer: gap, size: 4) + Array("free".utf8)
    output += [UInt8](repeating: 0, count: gap - 8)
    bytes.replaceSubrange(range, with: output)
    return true
  }

  /// A copy of a box without some of its entries.
  /// - Parameter countAt: The position of the number of entries in the contents.
  private func table(
    _ box: Box, without entries: [Range<Int>], countAt: Int = 0, countSize: Int = 0
  ) -> [UInt8] {
    var output = Array(bytes[box.range])
    for entry in entries.sorted(by: { $0.lowerBound > $1.lowerBound }) {
      output.removeSubrange(entry.lowerBound - box.start..<entry.upperBound - box.start)
    }
    let count = box.contents.lowerBound - box.start + countAt
    if countSize > 0, let old = output.integer(at: count, size: countSize) {
      output.setInteger(old - entries.count, at: count, size: countSize)
    }
    // Large boxes have their size in another place; tables never need that.
    output.setInteger(output.count, at: 0, size: 4)
    return output
  }
}

/// Reads one number after the other.
private struct Reader {
  let bytes: [UInt8]
  var position: Int

  /// Numbers of size 0 are left out in the file and count as 0.
  mutating func next(_ size: Int) -> Int? {
    // Only offsets of files over 4 GB need the upper half.
    guard size <= 8, position + size <= bytes.count else { return nil }
    if size == 8, bytes[position] != 0 { return nil }
    defer { position += size }
    return bytes.integer(at: position, size: size)
  }
}
