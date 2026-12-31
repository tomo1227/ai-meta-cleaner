import SwiftUI

/// Thumbnails of the open photos to switch between them.
struct PhotoStrip: View {
  let batch: PhotoBatch

  var body: some View {
    ScrollView(.horizontal) {
      LazyHStack(spacing: 8) {
        ForEach(batch.photos) { photo in
          PhotoThumbnail(photo: photo, isSelected: photo.id == batch.selected?.id) {
            batch.selectedID = photo.id
          }
        }
        if batch.isLoading { ProgressView().frame(width: 64, height: 64) }
      }
      .padding(.horizontal)
      .padding(.vertical, 8)
    }
    .frame(height: 80)
  }
}

private struct PhotoThumbnail: View {
  let photo: Photo
  let isSelected: Bool
  let select: () -> Void

  private var hasAIMetadata: Bool { photo.aiFindings?.isEmpty == false }

  var body: some View {
    Button(action: select) {
      Image(decorative: photo.thumbnail, scale: 1)
        .resizable()
        .scaledToFill()
        .frame(width: 64, height: 64)
        .clipShape(.rect(cornerRadius: 8))
        .overlay(alignment: .bottomTrailing) {
          if hasAIMetadata { AIBadge() }
        }
        .overlay {
          RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.accentColor, lineWidth: isSelected ? 3 : 0)
        }
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: photo.name))
    .accessibilityValue(hasAIMetadata ? Text("Contains AI metadata") : Text(verbatim: ""))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

/// Marks a thumbnail of a photo with AI metadata.
struct AIBadge: View {
  var body: some View {
    Image(systemName: "sparkles")
      .font(.caption2)
      .foregroundStyle(.white)
      .padding(4)
      .background(.black.opacity(0.6), in: .circle)
      .padding(3)
  }
}
