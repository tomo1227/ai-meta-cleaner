import SwiftUI

/// Removes the metadata from all selected photos.
struct BatchCleaningBar: View {
  @Bindable var batch: PhotoBatch
  @State private var isRemovalConfirmationPresented = false
  @State private var failedNames: [String] = []
  @State private var isAccessDenied = false
  @State private var isSaveFailed = false
  #if os(iOS)
    @State private var savedCount = 0
    @State private var isSavedToPhotos = false
  #else
    @State private var isFolderPickerPresented = false
  #endif

  private var count: Int { batch.photosToClean.count }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Toggle("Also remove other metadata", isOn: $batch.removesAll)
        #if os(macOS)
          .toggleStyle(.checkbox)
        #endif
        .disabled(batch.isSaving)
      hint.font(.footnote).foregroundStyle(.secondary)
      HStack {
        Group {
          #if os(iOS)
            photosButton
          #else
            folderButton
          #endif
        }
        .disabled(batch.isSaving || count == 0)
        if batch.isSaving { ProgressView().controlSize(.small) }
        #if os(macOS)
          Spacer()
        #endif
        removeButton
      }
    }
    .padding()
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
    .overlay(alignment: .top) { Divider() }
    .alert("Some photos could not be saved.", isPresented: $isSaveFailed) {
    } message: {
      if isAccessDenied {
        Text("Allow AIMetaCleaner to add photos in the privacy settings.")
      } else {
        Text(failedNames, format: .list(type: .and))
      }
    }
  }

  private var removeButton: some View {
    Button("Remove from list", systemImage: "trash", role: .destructive) {
      isRemovalConfirmationPresented = true
    }
    #if os(iOS)
      .labelStyle(.iconOnly)
      .controlSize(.large)
    #endif
    .buttonStyle(.bordered)
    .disabled(!batch.canRemovePhotos || batch.checkedIDs.isEmpty)
    .confirmationDialog(
      "Remove \(batch.checkedIDs.count) photos from the list?",
      isPresented: $isRemovalConfirmationPresented, titleVisibility: .visible
    ) {
      Button("Remove from list", role: .destructive) { batch.remove(batch.checkedIDs) }
    } message: {
      Text("The original photos are not deleted.")
    }
  }

  private var hint: Text {
    if batch.checkedIDs.isEmpty { return Text("Drag across the photos to select them.") }
    if count == batch.checkedIDs.count { return Text("\(count) photos selected") }
    return batch.removesAll
      ? Text("Photos in an unsupported format are skipped.")
      : Text("Photos without AI metadata are skipped.")
  }

  #if os(iOS)
    // Photos is where people expect a saved photo on iPhone.
    private var photosButton: some View {
      Button {
        Task {
          let result = await batch.saveCheckedToPhotos()
          savedCount = result.savedCount
          if !showFailure(of: result) { isSavedToPhotos = true }
        }
      } label: {
        Label("Remove from \(count) photos and save", systemImage: "photo.badge.plus")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .alert("Saved to Photos: \(savedCount)", isPresented: $isSavedToPhotos) {}
    }
  #endif

  /// - Returns: Whether there was a failure.
  private func showFailure(of result: PhotoBatch.SaveResult) -> Bool {
    failedNames = result.failedNames
    isAccessDenied = result.isAccessDenied
    isSaveFailed = isAccessDenied || !failedNames.isEmpty
    return isSaveFailed
  }

  #if os(macOS)
    private var folderButton: some View {
      Button("Remove from \(count) photos and save to a folder…", systemImage: "folder") {
        isFolderPickerPresented = true
      }
      .buttonStyle(.borderedProminent)
      .fileImporter(isPresented: $isFolderPickerPresented, allowedContentTypes: [.folder]) {
        guard case .success(let folder) = $0 else { return }
        Task { _ = showFailure(of: await batch.saveChecked(toFolder: folder)) }
      }
    }
  #endif
}
