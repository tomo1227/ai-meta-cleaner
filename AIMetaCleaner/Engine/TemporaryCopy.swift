import Foundation

/// Copies of picked photos, which exist as long as the photos are open.
enum TemporaryCopy {
  private static let folder = URL.temporaryDirectory.appending(component: "Photos")

  /// Copies a file into a folder of its own, so that it keeps its name.
  static func make(of file: URL) throws -> URL {
    let parent = folder.appending(component: UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let destination = parent.appending(component: file.lastPathComponent)
    try FileManager.default.copyItem(at: file, to: destination)
    return destination
  }

  /// Deletes a copy. Other files belong to the user, so they are left alone.
  static func discard(_ file: URL) {
    let parent = file.deletingLastPathComponent()
    guard
      parent.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
    else { return }
    try? FileManager.default.removeItem(at: parent)
  }
}
