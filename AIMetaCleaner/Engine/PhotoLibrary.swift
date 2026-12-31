#if os(iOS)
  import Photos
#endif

enum PhotoLibrary {
  struct AccessDenied: Error {}

  #if os(iOS)
    /// Adds a photo to the library. The file is stored as it is.
    @concurrent
    static func save(_ data: Data, name: String) async throws {
      guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
        throw AccessDenied()
      }
      // Photos writes new metadata into JPEG files that it gets as data, but
      // copies files unchanged.
      let folder = URL.temporaryDirectory.appending(component: UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let file = folder.appending(component: name)
      try data.write(to: file)
      try await PHPhotoLibrary.shared().performChanges {
        PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: nil)
      }
    }
  #endif
}
