import Foundation
import ImageIO

/// Cleans an XMP packet, which is XML.
enum XMPCleaner {
  static func clean(_ packet: [UInt8], removing scope: CleaningScope) -> CleanedBlock {
    if scope == .allMetadata { return CleanedBlock(bytes: nil) }
    guard
      let metadata = CGImageMetadataCreateFromXMPData(Data(packet) as CFData)
        ?? CGImageMetadataCreateFromXMPData(Data(doubleQuoted(packet)) as CFData),
      let cleaned = CGImageMetadataCreateMutableCopy(metadata)
    else {
      let isAI = AIMarkers.matches(block: packet)
      return .whole(packet, finding: isAI ? AIFinding(field: "XMP", value: "") : nil)
    }
    let tags = CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag] ?? []
    var findings: [AIFinding] = []
    for tag in tags {
      guard let name = CGImageMetadataTagCopyName(tag) as String?,
        let prefix = CGImageMetadataTagCopyPrefix(tag) as String?
      else { continue }
      let text = text(of: tag)
      guard AIMarkers.matches(field: name, text: text) else { continue }
      findings.append(AIFinding(field: "\(prefix):\(name)", value: text))
      CGImageMetadataRemoveTagWithPath(cleaned, nil, "\(prefix):\(name)" as CFString)
    }
    if findings.isEmpty { return CleanedBlock(bytes: packet) }
    let isEmpty = tags.count == findings.count
    let data = isEmpty ? nil : CGImageMetadataCreateXMPData(cleaned, nil) as Data?
    return CleanedBlock(bytes: data.map { [UInt8]($0) }, findings: findings)
  }

  /// ImageIO cannot read attributes in single quotes, which ExifTool writes.
  private static func doubleQuoted(_ xml: [UInt8]) -> [UInt8] {
    let (single, double) = (UInt8(ascii: "'"), UInt8(ascii: "\""))
    var output: [UInt8] = []
    output.reserveCapacity(xml.count)
    var isInTag = false
    /// The quote that ends the current attribute.
    var quote: UInt8?
    for byte in xml {
      if quote == nil, byte == UInt8(ascii: "<") { isInTag = true }
      if quote == nil, byte == UInt8(ascii: ">") { isInTag = false }
      guard isInTag, byte == single || byte == double else {
        output.append(byte)
        continue
      }
      if quote == nil || quote == byte {
        quote = quote == nil ? byte : nil
        output.append(double)
      } else {
        // The other kind of quote inside of an attribute.
        output += byte == double ? Array("&quot;".utf8) : [byte]
      }
    }
    return output
  }

  /// The text of a value with everything nested in it.
  private static func text(of value: Any?) -> String {
    guard let value else { return "" }
    let object = value as CFTypeRef
    if CFGetTypeID(object) == CGImageMetadataTagGetTypeID() {
      return text(
        of: CGImageMetadataTagCopyValue(unsafeDowncast(object, to: CGImageMetadataTag.self)))
    }
    switch value {
    case let values as [Any]: return values.map { text(of: $0) }.joined(separator: "\n")
    case let values as [String: Any]:
      return values.keys.sorted().map { "\($0): \(text(of: values[$0]))" }.joined(separator: "\n")
    default: return "\(value)"
    }
  }
}
