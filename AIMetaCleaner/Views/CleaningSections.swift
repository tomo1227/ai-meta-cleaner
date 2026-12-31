import SwiftUI
import UniformTypeIdentifiers

/// The AI metadata of a photo, and the controls to remove it.
struct CleaningSections: View {
  let photo: Photo
  @Bindable var batch: PhotoBatch
  @State private var failedName = ""
  @State private var isAccessDenied = false
  @State private var isSaveFailed = false
  #if os(iOS)
    @State private var isSavedToPhotos = false
  #else
    /// Stays the same when another photo is selected during the export.
    @State private var export: (photo: Photo, file: ImageFile)?
    @State private var isExporterPresented = false
  #endif

  var body: some View {
    Section("AI metadata") { findings }
    if photo.aiFindings != nil {
      Section {
        Toggle("Also remove other metadata", isOn: $batch.removesAll)
          #if os(macOS)
            .toggleStyle(.checkbox)
          #endif
          .disabled(batch.isSaving)
        Group {
          #if os(iOS)
            photosButton
          #else
            fileButton
          #endif
        }
        .disabled(batch.isSaving || !batch.canClean(photo))
      } footer: {
        Text(
          "When checked, the date, location, camera and all other metadata are removed too. The color profile and orientation stay. HDR photos may become SDR."
        )
      }
      .alert("The photo could not be saved.", isPresented: $isSaveFailed) {
      } message: {
        if isAccessDenied {
          Text("Allow AIMetaCleaner to add photos in the privacy settings.")
        } else {
          Text(verbatim: failedName)
        }
      }
    }
  }

  @ViewBuilder private var findings: some View {
    if let findings = photo.aiFindings {
      if findings.isEmpty {
        Text("No AI metadata found.").foregroundStyle(.secondary)
      }
      ForEach(findings.indices, id: \.self) { index in
        LabeledContent {
          Text(verbatim: findings[index].value).lineLimit(6).textSelection(.enabled)
        } label: {
          Text(verbatim: findings[index].field)
        }
      }
    } else {
      Text(
        "Metadata cannot be removed from this file. JPEG, PNG, WebP, HEIC, HEIF and AVIF are supported."
      )
      .foregroundStyle(.secondary)
    }
  }

  #if os(iOS)
    // Photos is where people expect a saved photo on iPhone.
    private var photosButton: some View {
      Button("Remove and save", systemImage: "photo.badge.plus") {
        Task {
          do {
            try await batch.saveToPhotos(photo)
            isSavedToPhotos = true
          } catch {
            showFailure(error, of: photo)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .trailing) {
        if batch.isSaving { ProgressView().controlSize(.small) }
      }
      .alert("Saved to Photos.", isPresented: $isSavedToPhotos) {}
    }
  #endif

  private func showFailure(_ error: any Error, of photo: Photo) {
    failedName = photo.name
    isAccessDenied = error is PhotoLibrary.AccessDenied
    isSaveFailed = true
  }

  #if os(macOS)
    private var fileButton: some View {
      Button("Remove and save to a file…", systemImage: "folder", action: exportPhoto)
        .fileExporter(
          isPresented: $isExporterPresented, document: export?.file, contentType: fileType,
          defaultFilename: export?.photo.cleanedName
        ) { result in
          guard let photo = export?.photo else { return }
          switch result {
          // Shows what is left in the saved file.
          case .success(let url): Task { await batch.replace(photo, withFileAt: url) }
          case .failure(let error): showFailure(error, of: photo)
          }
        }
    }

    private func exportPhoto() {
      Task {
        do {
          export = (photo, ImageFile(data: try await batch.cleanedData(of: photo)))
          isExporterPresented = true
        } catch {
          showFailure(error, of: photo)
        }
      }
    }

    /// The type for the extension, so that saving does not add another one.
    private var fileType: UTType {
      let photo = export?.photo ?? photo
      let fileExtension = (photo.cleanedName as NSString).pathExtension
      return UTType(filenameExtension: fileExtension, conformingTo: .image) ?? photo.type
    }
  #endif
}

#if os(macOS)
  /// An image file that is written as it is.
  private struct ImageFile: FileDocument {
    static let readableContentTypes: [UTType] = [.image]
    static let writableContentTypes: [UTType] =
      [.jpeg, .png, .webP, .heic, .heif] + [UTType("public.avif")].compactMap(\.self)
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
      guard let data = configuration.file.regularFileContents else {
        throw CocoaError(.fileReadCorruptFile)
      }
      self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
      FileWrapper(regularFileWithContents: data)
    }
  }
#endif
