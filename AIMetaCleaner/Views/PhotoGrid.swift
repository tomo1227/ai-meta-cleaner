import SwiftUI

/// All open photos. Dragging across them selects several to clean at once.
struct PhotoGrid: View {
  let batch: PhotoBatch
  @State private var width: CGFloat = 0
  @State private var drag: DragSelection?

  private var layout: SquareGridLayout { SquareGridLayout(width: width) }

  var body: some View {
    ScrollView {
      LazyVGrid(columns: layout.columns, spacing: SquareGridLayout.spacing) {
        ForEach(batch.photos) { photo in
          PhotoCell(photo: photo, isChecked: batch.checkedIDs.contains(photo.id)) {
            batch.showDetail(of: photo)
          } toggle: {
            batch.checkedIDs.formSymmetricDifference([photo.id])
          }
          .contextMenu { RemoveButton(photo: photo, batch: batch) }
        }
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        width = $0
      }
      .contentShape(.rect)
      #if os(iOS)
        .gesture(HorizontalPan(onChange: select, onEnd: { drag = nil }))
      #else
        // Has to win over the buttons in the grid. A click still reaches them.
        .highPriorityGesture(
          DragGesture(minimumDistance: 6)
            .onChanged { select(from: $0.startLocation, to: $0.location) }
            .onEnded { _ in drag = nil })
      #endif
      .padding()
      if batch.isLoading { ProgressView().padding(.bottom) }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { BatchCleaningBar(batch: batch) }
    .toolbar {
      ToolbarItem {
        let isAllChecked = batch.checkedIDs.count == batch.photos.count
        Button(isAllChecked ? "Deselect all" : "Select all") {
          batch.checkedIDs = isAllChecked ? [] : Set(batch.photos.map(\.id))
        }
        .disabled(batch.photos.isEmpty)
      }
    }
  }

  private func select(from start: CGPoint, to location: CGPoint) {
    let ids = batch.photos.map(\.id)
    guard !ids.isEmpty else { return }
    let current =
      drag
      ?? DragSelection(
        start: layout.index(at: start, count: ids.count), in: ids, checked: batch.checkedIDs)
    drag = current
    batch.checkedIDs = current.checked(
      through: layout.index(at: location, count: ids.count), in: ids)
  }
}

/// Selects everything between the first and the current photo, as in Photos.
/// Starting on a selected photo deselects instead.
private struct DragSelection {
  private let start: Int
  private let original: Set<Photo.ID>
  private let isAdding: Bool

  init(start: Int, in ids: [Photo.ID], checked: Set<Photo.ID>) {
    self.start = start
    original = checked
    isAdding = !checked.contains(ids[start])
  }

  func checked(through end: Int, in ids: [Photo.ID]) -> Set<Photo.ID> {
    guard ids.indices.contains(start) else { return original }
    let range = ids[min(start, end)...max(start, end)]
    return isAdding ? original.union(range) : original.subtracting(range)
  }
}

/// Knows where each photo is, also those that are not on the screen.
private struct SquareGridLayout {
  static let spacing: CGFloat = 8
  private static let minimumSide: CGFloat = 104
  let width: CGFloat

  private var columnCount: Int {
    max(1, Int((width + Self.spacing) / (Self.minimumSide + Self.spacing)))
  }

  var columns: [GridItem] {
    Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columnCount)
  }

  /// The nearest photo.
  func index(at point: CGPoint, count: Int) -> Int {
    let distance = max(1, (width + Self.spacing) / CGFloat(columnCount))
    let column = min(max(0, Int(point.x / distance)), columnCount - 1)
    let row = max(0, Int(point.y / distance))
    return min(row * columnCount + column, count - 1)
  }
}

private struct PhotoCell: View {
  let photo: Photo
  let isChecked: Bool
  let open: () -> Void
  let toggle: () -> Void

  private var hasAIMetadata: Bool { photo.aiFindings?.isEmpty == false }

  var body: some View {
    Button(action: open) {
      Color.clear
        .aspectRatio(1, contentMode: .fit)
        .overlay { Image(decorative: photo.thumbnail, scale: 1).resizable().scaledToFill() }
        .overlay { Color.accentColor.opacity(isChecked ? 0.25 : 0) }
        .overlay(alignment: .bottomTrailing) { if hasAIMetadata { AIBadge() } }
        .clipShape(.rect(cornerRadius: 8))
        .overlay {
          RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.accentColor, lineWidth: isChecked ? 3 : 0)
        }
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: photo.name))
    .accessibilityValue(hasAIMetadata ? Text("Contains AI metadata") : Text(verbatim: ""))
    .overlay(alignment: .topTrailing) {
      Button(action: toggle) {
        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
          .font(.title2)
          .foregroundStyle(.white, isChecked ? Color.accentColor : .white)
          .shadow(radius: 2)
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text("Select \(photo.name)"))
      .accessibilityAddTraits(isChecked ? .isSelected : [])
    }
  }
}

#if os(iOS)
  /// Starts only when the finger moves sideways, so that the grid still scrolls.
  private struct HorizontalPan: UIGestureRecognizerRepresentable {
    let onChange: (_ start: CGPoint, _ location: CGPoint) -> Void
    let onEnd: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
      let recognizer = UIPanGestureRecognizer()
      recognizer.maximumNumberOfTouches = 1
      recognizer.delegate = context.coordinator
      return recognizer
    }

    func handleUIGestureRecognizerAction(
      _ recognizer: UIPanGestureRecognizer, context: Context
    ) {
      switch recognizer.state {
      case .began, .changed:
        let location = context.converter.localLocation
        let translation = context.converter.localTranslation ?? .zero
        onChange(
          CGPoint(x: location.x - translation.x, y: location.y - translation.y), location)
      case .ended, .cancelled, .failed: onEnd()
      default: break
      }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
      func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: pan.view)
        return abs(velocity.x) > abs(velocity.y)
      }

      /// Scrolling waits until it is clear that the finger moves up or down.
      func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
      ) -> Bool {
        other is UIPanGestureRecognizer && other.view is UIScrollView
      }
    }
  }
#endif
