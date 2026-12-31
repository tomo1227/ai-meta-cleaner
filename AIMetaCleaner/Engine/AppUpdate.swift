#if os(iOS)
  import Foundation

  /// A version on the App Store that is newer than the running app.
  struct AppUpdate: Equatable {
    let storeURL: URL

    /// Asks the App Store for the published version. Returns nil when the app is
    /// up to date, and also when that is unknown, so the app stays usable offline.
    static func find() async -> AppUpdate? {
      guard let bundleID = Bundle.main.bundleIdentifier,
        let current = Bundle.main.object(
          forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        let url = lookupURL(bundleID: bundleID)
      else { return nil }

      // A cached answer could hide a new version.
      let request = URLRequest(
        url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
      guard let (data, _) = try? await URLSession.shared.data(for: request),
        let release = try? JSONDecoder().decode(Lookup.self, from: data).results.first
      else { return nil }

      // Do not suggest a version that the device cannot install.
      let system = ProcessInfo.processInfo.operatingSystemVersion
      let systemVersion = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
      guard isVersion(current, olderThan: release.version),
        !isVersion(systemVersion, olderThan: release.minimumOsVersion)
      else { return nil }
      return AppUpdate(storeURL: release.trackViewUrl)
    }

    /// Compares by number, so that 1.9 is older than 1.10 and 1.0 equals 1.0.0.
    static func isVersion(_ version: String, olderThan other: String) -> Bool {
      var left = version.split(separator: ".").map { Int($0) ?? 0 }
      var right = other.split(separator: ".").map { Int($0) ?? 0 }
      let count = max(left.count, right.count)
      left += Array(repeating: 0, count: count - left.count)
      right += Array(repeating: 0, count: count - right.count)
      return left.lexicographicallyPrecedes(right)
    }

    private static func lookupURL(bundleID: String) -> URL? {
      var components = URLComponents(string: "https://itunes.apple.com/lookup")
      components?.queryItems = [
        URLQueryItem(name: "bundleId", value: bundleID),
        URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US"),
      ]
      return components?.url
    }

    private struct Lookup: Decodable {
      let results: [Release]
    }

    private struct Release: Decodable {
      let version: String
      let minimumOsVersion: String
      let trackViewUrl: URL
    }
  }
#endif
