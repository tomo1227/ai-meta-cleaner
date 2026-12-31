import SwiftUI

#if os(iOS)
  import PhotosUI
#endif

/// Opens photos and shows them with their metadata.
struct ContentView: View {
  @State private var batch = PhotoBatch()
  @State private var isDropTargeted = false
  #if os(iOS)
    @State private var pickedPhotos: [PhotosPickerItem] = []
  #else
    @State private var isFileImporterPresented = false
  #endif

  var body: some View {
    NavigationStack {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(title)
        #if os(iOS)
          .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
          if !batch.isList, let photo = batch.selected {
            ToolbarItem { RemoveButton(photo: photo, batch: batch) }
          }
          ToolbarItem(placement: .primaryAction) { openButton.disabled(batch.isSaving) }
        }
        .navigationDestination(isPresented: $batch.isShowingDetail) { detail }
    }
    .contentShape(.rect)
    #if os(macOS)
      .dropDestination(for: URL.self) { urls, _ in
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty, !batch.isSaving else { return false }
        batch.open(files)
        return true
      } isTargeted: {
        isDropTargeted = $0
      }
    #else
      .dropDestination(for: PhotoFile.self) { files, _ in
        guard !files.isEmpty, !batch.isSaving else { return false }
        batch.open(files.map { file in { file.url } })
        return true
      } isTargeted: {
        isDropTargeted = $0
      }
    #endif
    .overlay {
      Rectangle()
        .strokeBorder(Color.accentColor, lineWidth: isDropTargeted ? 4 : 0)
        .allowsHitTesting(false)
    }
    .alert("Some photos could not be opened.", isPresented: $batch.hasRejectedFiles) {}
    #if os(macOS)
      .fileImporter(
        isPresented: $isFileImporterPresented, allowedContentTypes: [.image],
        allowsMultipleSelection: true
      ) {
        guard case .success(let urls) = $0 else { return }
        batch.open(urls)
      }
    #endif
  }

  private var title: Text {
    if batch.isList { return Text("\(batch.photos.count) photos") }
    return Text(verbatim: batch.selected?.name ?? "AIMetaCleaner")
  }

  /// A photo of the list with the others at the top to switch to.
  @ViewBuilder private var detail: some View {
    if let photo = batch.selected {
      VStack(spacing: 0) {
        PhotoStrip(batch: batch)
        Divider()
        PhotoView(photo: photo, batch: batch)
      }
      .navigationTitle(Text(verbatim: photo.name))
      .toolbar { ToolbarItem { RemoveButton(photo: photo, batch: batch) } }
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
    }
  }

  @ViewBuilder private var content: some View {
    if batch.isList {
      PhotoGrid(batch: batch)
    } else if let photo = batch.selected {
      PhotoView(photo: photo, batch: batch)
    } else if batch.isLoading {
      ProgressView()
    } else {
      ContentUnavailableView(
        "No photo yet",
        systemImage: "photo.on.rectangle",
        description: Text("Choose photos or drop them here to get started.")
      )
    }
  }

  @ViewBuilder private var openButton: some View {
    #if os(macOS)
      Button("Choose photos", systemImage: "photo.on.rectangle") {
        isFileImporterPresented = true
      }
    #else
      // `.current` hands over the file as it is; converting it could change the metadata.
      PhotosPicker(
        selection: $pickedPhotos, matching: .images, preferredItemEncoding: .current
      ) {
        Label("Choose photos", systemImage: "photo.on.rectangle")
      }
      .onChange(of: pickedPhotos) { _, items in
        guard !items.isEmpty else { return }
        pickedPhotos = []
        batch.open(items.map { item in { try await PhotoFile(item).url } })
      }
    #endif
  }
}

/// Takes one photo out of the list.
struct RemoveButton: View {
  let photo: Photo
  let batch: PhotoBatch

  var body: some View {
    Button("Remove from list", systemImage: "trash", role: .destructive) {
      batch.remove([photo.id])
    }
    .disabled(!batch.canRemovePhotos)
  }
}

#if os(iOS)
  /// A picked or dropped photo, copied because the received file is only
  /// there during the import. The copy keeps the original filename.
  private struct PhotoFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
      FileRepresentation(importedContentType: .image) { received in
        PhotoFile(url: try TemporaryCopy.make(of: received.file))
      }
    }
  }

  extension PhotoFile {
    init(_ item: PhotosPickerItem) async throws {
      guard let file = try await item.loadTransferable(type: PhotoFile.self) else {
        throw CocoaError(.fileReadUnknown)
      }
      // The picker renames .jpg, which cameras use, to .jpeg.
      guard file.url.pathExtension == "jpeg" else {
        self = file
        return
      }
      url = file.url.deletingPathExtension().appendingPathExtension("jpg")
      try FileManager.default.moveItem(at: file.url, to: url)
    }
  }
#endif
