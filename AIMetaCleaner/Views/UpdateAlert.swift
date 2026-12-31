#if os(iOS)
  import SwiftUI

  extension View {
    /// Suggests an update when a newer version is on the App Store.
    func suggestsLatestVersion() -> some View {
      modifier(UpdateAlert())
    }
  }

  private struct UpdateAlert: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    /// Kept after closing, so the alert appears once per launch.
    @State private var update: AppUpdate?
    @State private var isPresented = false

    func body(content: Content) -> some View {
      content
        .alert("Update available", isPresented: $isPresented, presenting: update) { update in
          Button("Update") { openURL(update.storeURL) }
            .keyboardShortcut(.defaultAction)
          Button("Close", role: .cancel) {}
        } message: { _ in
          Text("A new version of AIMetaCleaner is available on the App Store.")
        }
        // Runs at launch and each time the app comes back to the front.
        .task(id: scenePhase) {
          guard scenePhase == .active, update == nil else { return }
          update = await AppUpdate.find()
          isPresented = update != nil
        }
    }
  }
#endif
