import Foundation

/// Cleans the Photoshop block of a JPEG, which holds the IPTC data.
enum IPTCCleaner {
  static let prefix = Array("Photoshop 3.0\0".utf8)
  private static let iptc = 0x0404
  /// A checksum of the IPTC data.
  private static let digest = 0x0425
  private static let fields = [
    65: "OriginatingProgram", 110: "Credit", 115: "Source", 120: "Caption",
  ]

  private struct Resource {
    let id: Int
    let header: [UInt8]
    let data: [UInt8]
  }

  static func clean(_ block: [UInt8]) -> CleanedBlock {
    guard let resources = resources(in: block) else { return CleanedBlock(bytes: block) }
    var findings: [AIFinding] = []
    var output = prefix
    for resource in resources where resource.id != digest {
      let data = resource.id == iptc ? clean(resource.data, &findings) : resource.data
      output += resource.header + [UInt8](integer: data.count, size: 4) + data
      if !data.count.isMultiple(of: 2) { output.append(0) }
    }
    if findings.isEmpty { return CleanedBlock(bytes: block) }
    return CleanedBlock(bytes: output, findings: findings)
  }

  private static func resources(in block: [UInt8]) -> [Resource]? {
    var resources: [Resource] = []
    var position = prefix.count
    while position + 12 <= block.count {
      guard block[position...].starts(with: Array("8BIM".utf8)),
        let id = block.integer(at: position + 4, size: 2)
      else { return nil }
      // The name has a length byte and is padded to an even size.
      let nameSize = (Int(block[position + 6]) + 2) & ~1
      let start = position + 6 + nameSize + 4
      guard let size = block.integer(at: start - 4, size: 4), start + size <= block.count else {
        return nil
      }
      resources.append(
        Resource(
          id: id, header: Array(block[position..<start - 4]),
          data: Array(block[start..<start + size])))
      position = start + (size + 1) & ~1
    }
    return resources
  }

  private static func clean(_ data: [UInt8], _ findings: inout [AIFinding]) -> [UInt8] {
    var output: [UInt8] = []
    var position = 0
    while position + 5 <= data.count, data[position] == 0x1C,
      let size = data.integer(at: position + 3, size: 2), size < 0x8000,
      position + 5 + size <= data.count
    {
      let end = position + 5 + size
      let text = String(bytes: data[position + 5..<end], encoding: .utf8) ?? ""
      if data[position + 1] == 2, let field = fields[Int(data[position + 2])],
        AIMarkers.matches(field: field, text: text)
      {
        findings.append(AIFinding(field: field, value: text))
      } else {
        output += data[position..<end]
      }
      position = end
    }
    return output + data[position...]
  }
}
