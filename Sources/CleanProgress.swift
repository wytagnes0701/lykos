import Foundation

// Each scan owns a single reporter. The lock orders snapshots across all child
// tasks. The publisher only enqueues UI updates and never waits on the UI.
final class CleanProgress: @unchecked Sendable {
  private let lock = NSLock()
  private var completed = Set<CleanLane>()
  private var counted = Set<String>()
  private var bytes: Int64 = 0
  private var detail = localized("Looking for caches")
  private var last: UInt64 = 0
  private let publish: (String, Int64) -> Void

  init(publish: @escaping (String, Int64) -> Void) {
    self.publish = publish
  }

  private func emit() {
    let total = CleanLane.allCases.count
    let current = min(completed.count + 1, total)
    publish("\(detail) · \(current) / \(total)", bytes)
  }

  func finished(_ lane: CleanLane) {
    lock.withLock {
      guard !Task.isCancelled, completed.insert(lane).inserted else { return }
      emit()
    }
  }

  func measured(_ item: Item) {
    guard item.includedInCleanTotal else { return }
    lock.withLock {
      if counted.insert(item.id).inserted { bytes += item.cleanInventoryBytes }
    }
  }

  func visit(_ url: URL) {
    lock.withLock {
      let now = DispatchTime.now().uptimeNanoseconds
      guard now - last >= 100_000_000, !Task.isCancelled else { return }
      last = now
      detail = (url.path as NSString).abbreviatingWithTildeInPath
      emit()
    }
  }

  func measure(_ url: URL, partial: inout Int32) -> Int64 {
    visit(url)
    return withExtendedLifetime(self) {
      cleanFootprint(
        url.path, &partial, { Task.isCancelled ? 1 : 0 },
        Unmanaged.passUnretained(self).toOpaque()
      ) { context, path in
        guard let context, let path else { return }
        Unmanaged<CleanProgress>.fromOpaque(context).takeUnretainedValue()
          .visit(URL(fileURLWithPath: String(cString: path), isDirectory: false))
      }
    }
  }
}
