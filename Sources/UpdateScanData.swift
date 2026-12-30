import Foundation

enum UpdateScanData {
  static func targets(_ apps: [(URL, String)]) -> [(URL, String)] {
    apps.map { ($0.0, "Updates Available") }
  }

  static func available(for url: URL, releases: [String: Release], userApplications: URL) -> Release? {
    releases[url.path] ?? (url.deletingLastPathComponent().path == userApplications.path
      ? releases["/Applications/" + url.lastPathComponent] : nil)
  }

  static func candidates(originals: [String: Release], catalog: [String: Release],
                         selected: Set<String>) -> [String: Release] {
    originals.merging(catalog) { _, fresh in fresh }.filter { selected.contains($0.key) }
  }

  // Keep only successful refreshes. A missing page must not replace an earlier result.
  static func refreshed(catalog: [String: Release], pages: [String: Release]) -> [String: Release] {
    catalog.merging(pages) { _, page in page }
  }
}
