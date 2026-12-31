import SwiftUI

/// A photo and its metadata, side by side where there is room.
struct PhotoView: View {
  let photo: Photo
  let batch: PhotoBatch
  @State private var loadedPreview: (id: Photo.ID, image: CGImage)?

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 0) {
        preview.frame(minWidth: 320, idealWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        MetadataList(photo: photo, batch: batch).frame(width: 380)
      }
      VStack(spacing: 0) {
        preview.frame(maxWidth: .infinity, maxHeight: 280)
        MetadataList(photo: photo, batch: batch)
      }
    }
    .task(id: photo.id) {
      guard let image = await PhotoLoader.preview(ofFileAt: photo.url), !Task.isCancelled
      else { return }
      loadedPreview = (photo.id, image)
    }
  }

  private var preview: some View {
    let image = loadedPreview?.id == photo.id ? loadedPreview?.image : nil
    return Image(decorative: image ?? photo.thumbnail, scale: 1)
      .resizable()
      .scaledToFit()
      .padding()
  }
}

private struct MetadataList: View {
  let photo: Photo
  let batch: PhotoBatch

  var body: some View {
    Form {
      CleaningSections(photo: photo, batch: batch)
      ForEach(photo.metadata) { group in
        Section {
          ForEach(group.entries) { entry in
            LabeledContent {
              Text(verbatim: entry.value).textSelection(.enabled)
            } label: {
              Text(verbatim: entry.key)
            }
          }
        } header: {
          if let name = group.name { Text(verbatim: name) } else { Text("Photo") }
        }
      }
    }
    .formStyle(.grouped)
  }
}
