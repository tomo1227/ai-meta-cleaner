import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What is known about an opened photo. The image itself stays in the file, so
/// that many photos can be open at once.
struct Photo: Identifiable, Sendable {
  let id = UUID()
  let url: URL
  let thumbnail: CGImage
  let metadata: [MetadataGroup]
  let type: UTType
  /// `nil` when metadata cannot be removed from this format.
  let aiFindings: [AIFinding]?

  var name: String { url.lastPathComponent }

  /// The original name and extension with a suffix in between.
  var cleanedName: String {
    let fileExtension =
      url.pathExtension.isEmpty ? type.preferredFilenameExtension ?? "" : url.pathExtension
    return "\(url.deletingPathExtension().lastPathComponent)-cleaned.\(fileExtension)"
  }
}

/// One metadata dictionary of a file, such as Exif, TIFF, GPS or PNG.
struct MetadataGroup: Identifiable, Sendable {
  struct Entry: Identifiable, Sendable {
    let key: String
    let value: String
    var id: String { key }
  }

  /// `nil` for the values that belong to no dictionary, such as the size.
  let name: String?
  let entries: [Entry]
  var id: String { name ?? "" }
}

/// Loads every image format that ImageIO can read, such as JPEG, PNG and HEIC.
enum PhotoLoader {
  struct DecodingError: Error {}

  @concurrent
  static func load(fileAt url: URL) async throws -> Photo {
    let data = try read(url)
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let thumbnail = image(from: source, maximumSize: 256)
    else { throw DecodingError() }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
    return Photo(
      url: url,
      thumbnail: thumbnail,
      metadata: MetadataGroup.groups(from: properties ?? [:]),
      type: (CGImageSourceGetType(source) as String?).flatMap { UTType($0) } ?? .image,
      aiFindings: MetadataCleaner.clean(data, removing: .aiMetadata)?.findings)
  }

  /// The upright image, scaled down for the screen.
  @concurrent
  static func preview(ofFileAt url: URL) async -> CGImage? {
    guard let data = try? read(url),
      let source = CGImageSourceCreateWithData(data as CFData, nil)
    else { return nil }
    return image(from: source, maximumSize: 2048)
  }

  @concurrent
  static func cleanedData(
    ofFileAt url: URL, removing scope: CleaningScope
  ) async throws -> Data {
    guard let result = MetadataCleaner.clean(try read(url), removing: scope) else {
      throw DecodingError()
    }
    return result.data
  }

  private static func read(_ url: URL) throws -> Data {
    let isScoped = url.startAccessingSecurityScopedResource()
    defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
    return try Data(contentsOf: url)
  }

  private static func image(from source: CGImageSource, maximumSize: Int) -> CGImage? {
    CGImageSourceCreateThumbnailAtIndex(
      source, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maximumSize,
      ] as CFDictionary)
  }
}

extension MetadataGroup {
  /// The values without a dictionary come first, then the dictionaries by name.
  static func groups(from properties: [String: Any]) -> [MetadataGroup] {
    var general: [String: Any] = [:]
    var groups: [MetadataGroup] = []
    for (key, value) in properties {
      if let dictionary = value as? [String: Any] {
        // ImageIO names its dictionaries "{Exif}", "{TIFF}" and so on.
        let name = key.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
        groups.append(MetadataGroup(name: name, values: dictionary))
      } else {
        general[key] = value
      }
    }
    groups.sort { $0.id < $1.id }
    return ([MetadataGroup(name: nil, values: general)] + groups).filter { !$0.entries.isEmpty }
  }

  private init(name: String?, values: [String: Any]) {
    self.name = name
    entries = values.keys.sorted().map { Entry(key: $0, value: Self.text(values[$0])) }
  }

  private static func text(_ value: Any?) -> String {
    switch value {
    case let values as [Any]: values.map(text).joined(separator: ", ")
    case let values as [String: Any]:
      values.keys.sorted().map { "\($0): \(text(values[$0]))" }.joined(separator: "\n")
    case let value?: "\(value)"
    case nil: ""
    }
  }
}
