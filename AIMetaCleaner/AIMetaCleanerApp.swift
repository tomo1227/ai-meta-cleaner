import SwiftUI

@main
struct AIMetaCleanerApp: App {
  var body: some Scene {
    WindowGroup {
      ContentView()
        #if os(macOS)
          .frame(minWidth: 480, minHeight: 480)
        #else
          .suggestsLatestVersion()
        #endif
    }
    #if os(macOS)
      .defaultSize(width: 1000, height: 700)
    #endif
  }
}
