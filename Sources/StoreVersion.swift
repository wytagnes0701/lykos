import Foundation

extension Release {
  // Product pages can have newer Mac metadata than the software lookup API.
  // Only accept Apple's matching product and current-version shelf. Never use
  // version history, related products, or page content as an installer URL.
  static func macPageUpdate(_ data: Data, bundle: String, country: String,
                            original: Release) -> Release? {
    typealias Object = [String: Any]
    guard let product = original.storeProductPage?.lastPathComponent,
      data.count <= 4_000_000, let html = String(data: data, encoding: .utf8),
      let start = html.range(of: #"id="serialized-server-data">"#)?.upperBound,
      let end = html[start...].range(of: "</script>")?.lowerBound,
      let json = try? JSONSerialization.jsonObject(with: Data(html[start..<end].utf8)) as? Object,
      let pages = json["data"] as? [Object], let page = pages.first,
      let intent = page["intent"] as? Object,
      intent["$kind"] as? String == "ProductPageIntent",
      intent["platform"] as? String == "mac", intent["storefront"] as? String == country,
      let id = intent["id"] as? String, product == "id" + id,
      let content = page["data"] as? Object,
      let app = content["lockup"] as? Object, app["adamId"] as? String == id,
      app["bundleId"] as? String == bundle,
      let mapping = content["shelfMapping"] as? Object,
      let current = mapping["mostRecentVersion"] as? Object,
      let items = current["items"] as? [Object], let first = items.first,
      let subtitle = first["primarySubtitle"] as? String, subtitle.hasPrefix("Version "),
      let previous = Item.versionNumber(original.version)
    else { return nil }
    let version = String(subtitle.dropFirst("Version ".count))
    guard version.range(of: #"^[0-9]{1,12}(?:\.[0-9]{1,12}){0,4}\z"#, options: .regularExpression) != nil,
      version.compare(previous, options: .numeric) == .orderedDescending else { return nil }
    return Release(version: version, homepage: original.homepage, minimumOS: original.minimumOS,
      notes: (first["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  static func checkMacPages(_ candidates: [String: Release]) async -> [String: Release] {
    guard !candidates.isEmpty else { return [:] }
    let country = (Locale.current.region?.identifier ?? "US").lowercased()
    guard country.range(of: #"^[a-z]{2}$"#, options: .regularExpression) != nil else { return [:] }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpMaximumConnectionsPerHost = 3
    configuration.timeoutIntervalForResource = 9
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    return await withTaskGroup(of: (String, Release)?.self) { tasks in
      for (bundle, record) in candidates {
        guard let product = record.storeProductPage?.lastPathComponent,
          let url = URL(string: "https://apps.apple.com/\(country)/app/\(product)?l=en-GB&platform=mac")
        else { continue }
        tasks.addTask {
          guard !Task.isCancelled,
            let (data, response) = try? await session.data(from: url),
            let http = response as? HTTPURLResponse, http.statusCode == 200,
            let final = http.url, final.scheme == "https", final.host == "apps.apple.com",
            final.lastPathComponent == product, !Task.isCancelled,
            let newer = macPageUpdate(data, bundle: bundle, country: country, original: record)
          else { return nil }
          return (bundle, newer)
        }
      }
      var updates = [String: Release]()
      for await change in tasks {
        if let (bundle, record) = change { updates[bundle] = record }
      }
      return updates
    }
  }
}
