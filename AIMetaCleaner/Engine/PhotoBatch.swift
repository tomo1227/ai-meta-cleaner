import Foundation
import Observation

/// The photos that are open, and what happens to them.
@MainActor @Observable
final class PhotoBatch {
  struct SaveResult {
    var savedCount = 0
    var failedNames: [String] = []
    var isAccessDenied = false
  }

  private(set) var photos: [Photo] = []
  /// The photo to show on its own.
  var selectedID: Photo.ID?
  /// Whether a photo of the list is shown on its own.
  var isShowingDetail = false
  /// The photos of the list to clean together.
  var checkedIDs: Set<Photo.ID> = []
  /// Whether metadata that has nothing to do with AI is removed, too.
  var removesAll = false
  /// Whether some of the chosen files could not be opened.
  var hasRejectedFiles = false
  private(set) var isLoading = false
  private var openedFileCount = 0
  private(set) var isSaving = false
  private var loading: Task<Void, Never>?
  /// Folders with saved photos, which the sandbox keeps open until other photos are opened.
  private var accessedFolders: [URL] = []

  var selected: Photo? { photos.first { $0.id == selectedID } ?? photos.first }

  private var scope: CleaningScope { removesAll ? .allMetadata : .aiMetadata }

  /// Whether there are several photos, or will be when all are loaded.
  var isList: Bool { (isLoading ? openedFileCount : photos.count) > 1 }

  /// The selected photos that saving would change.
  var photosToClean: [Photo] {
    photos.filter { checkedIDs.contains($0.id) && canClean($0) }
  }

  func showDetail(of photo: Photo) {
    selectedID = photo.id
    isShowingDetail = true
  }

  /// Whether saving would change the photo.
  func canClean(_ photo: Photo) -> Bool {
    photo.aiFindings.map { removesAll || !$0.isEmpty } ?? false
  }

  func open(_ files: [URL]) {
    open(files.map { file in { file } })
  }

  /// Replaces the open photos. They show up one by one.
  /// - Parameter files: Provide the files, which may have to be downloaded first.
  func open(_ files: [@MainActor () async throws -> URL]) {
    guard !isSaving, !files.isEmpty else { return }
    loading?.cancel()
    for photo in photos { TemporaryCopy.discard(photo.url) }
    for folder in accessedFolders { folder.stopAccessingSecurityScopedResource() }
    accessedFolders = []
    photos = []
    selectedID = nil
    isShowingDetail = false
    checkedIDs = []
    openedFileCount = files.count
    isLoading = true
    loading = Task {
      var hasRejected = false
      for file in files {
        do {
          let photo = try await load(file)
          // Another choice of photos took over.
          guard let photo else { return }
          photos.append(photo)
        } catch {
          if Task.isCancelled { return }
          hasRejected = true
        }
      }
      isLoading = false
      hasRejectedFiles = hasRejected
    }
  }

  /// - Returns: `nil` when loading was cancelled.
  private func load(_ file: @MainActor () async throws -> URL) async throws -> Photo? {
    let url = try await file()
    do {
      let photo = try await PhotoLoader.load(fileAt: url)
      if !Task.isCancelled { return photo }
    } catch {
      TemporaryCopy.discard(url)
      throw error
    }
    TemporaryCopy.discard(url)
    return nil
  }

  var canRemovePhotos: Bool { !isSaving && !isLoading }

  /// Takes photos out of the list. The original files are not deleted.
  func remove(_ ids: Set<Photo.ID>) {
    guard canRemovePhotos else { return }
    if let selected, ids.contains(selected.id),
      let index = photos.firstIndex(where: { $0.id == selected.id })
    {
      // Goes on with the next photo, or the one before at the end.
      let next =
        photos[index...].first { !ids.contains($0.id) }
        ?? photos[..<index].last { !ids.contains($0.id) }
      selectedID = next?.id
    }
    for photo in photos where ids.contains(photo.id) { TemporaryCopy.discard(photo.url) }
    photos.removeAll { ids.contains($0.id) }
    checkedIDs.subtract(ids)
    if !isList { isShowingDetail = false }
  }

  #if os(iOS)
    func saveToPhotos(_ photo: Photo) async throws {
      isSaving = true
      defer { isSaving = false }
      try await PhotoLibrary.save(cleanedData(of: photo), name: photo.cleanedName)
    }

    func saveCheckedToPhotos() async -> SaveResult {
      await saveChecked { photo, data in
        try await PhotoLibrary.save(data, name: photo.cleanedName)
      }
    }

  #endif

  /// The saved files take the place of the photos, which shows what is left in them.
  func saveChecked(toFolder folder: URL) async -> SaveResult {
    // The saved files are read again later, for example to show a preview.
    if folder.startAccessingSecurityScopedResource() { accessedFolders.append(folder) }
    return await saveChecked { photo, data in
      let file = try await Self.write(data, named: photo.cleanedName, to: folder)
      await replace(photo, withFileAt: file)
    }
  }

  /// Photos that could not be saved stay selected.
  private func saveChecked(with save: (Photo, Data) async throws -> Void) async -> SaveResult {
    isSaving = true
    defer { isSaving = false }
    var result = SaveResult()
    for photo in photosToClean {
      do {
        try await save(photo, cleanedData(of: photo))
        result.savedCount += 1
        checkedIDs.remove(photo.id)
      } catch is PhotoLibrary.AccessDenied {
        result.isAccessDenied = true
        break
      } catch {
        result.failedNames.append(photo.name)
      }
    }
    return result
  }

  func cleanedData(of photo: Photo) async throws -> Data {
    try await PhotoLoader.cleanedData(ofFileAt: photo.url, removing: scope)
  }

  /// Shows another file in the place of an open photo.
  func replace(_ photo: Photo, withFileAt url: URL) async {
    guard let newPhoto = try? await PhotoLoader.load(fileAt: url) else {
      hasRejectedFiles = true
      return
    }
    // Other photos may have been opened in the meantime.
    guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { return }
    let isSelected = selected?.id == photo.id
    photos[index] = newPhoto
    if isSelected { selectedID = newPhoto.id }
  }

  /// Never replaces a file, but counts up the name instead.
  @concurrent
  private static func write(_ data: Data, named name: String, to folder: URL) async throws -> URL {
    let base = (name as NSString).deletingPathExtension
    let fileExtension = (name as NSString).pathExtension
    var file = folder.appending(component: name)
    var number = 2
    while true {
      do {
        try data.write(to: file, options: .withoutOverwriting)
        return file
      } catch CocoaError.fileWriteFileExists {
        file = folder.appending(component: "\(base) \(number).\(fileExtension)")
        number += 1
      }
    }
  }
}
