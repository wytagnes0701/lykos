import Foundation

struct ResultsFilter {
  let mode: String
  let filter: String
  let words: [String]
  let showMole: Bool
  let preferences: UpdateReminders
  let sort: String
  let reverse: Bool

  func apply(to items: [Item]) -> [Item] {
    let inventory = mode == "Updates" ? Item.updateInventory(items) : items
    let candidates = inventory.filter {
      $0.group != InstalledTools.group && $0.group != "Related data"
        && (showMole || !$0.referenceApp)
    }.filter { item in
      if mode == "Updates" {
        if filter == "Ignored" { return preferences.hides(item) }
        if preferences.hides(item) { return false }
      }
      switch filter {
      case "Enabled": return item.matchesEnabledFilter
      case "Manageable": return item.startupEditable
      case "Running": return item.service?.running == true
      case "Error": return item.service?.issue == true
      case "Settings": return !item.startupEditable && item.service?.vendorManaged != true
      case "Disabled":
        return item.startupPermission == false
      case "Outdated", "Up to Date", "Unknown": return item.updateFilter == filter
      case "Requires newer macOS": return item.blockedOS != nil
      case "Homebrew": return item.managedCask
      case "External": return item.externalUpdate
      case "Other matches": return item.suggestion != nil
      case "App Store": return item.storefrontIdentified
      case "Direct": return !item.fromStore
      default: return true
      }
    }
    let rows = AppOrder.search(candidates, terms: words, startup: mode == "Startup")
    if mode == "Startup" {
      return rows.sorted { a, b in
        if a.app != b.app { return a.app }
        if let left = a.service, let right = b.service {
          return left.precedes(right)
        }
        if a.startupEditable != b.startupEditable {
          return a.startupEditable
        }
        return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
      }
    }
    let ordered = rows.sorted { a, b in
      switch sort {
      case "App Size": if a.updateSize != b.updateSize { return a.updateSize < b.updateSize }
      case "Last Used":
        if let before = AppOrder.lastUsedBefore(a, b) { return before }
      case "Installed": if a.installed != b.installed { return a.installed < b.installed }
      default: break
      }
      let comparison = a.displayName.localizedStandardCompare(b.displayName)
      return comparison == .orderedSame ? a.id < b.id : comparison == .orderedAscending
    }
    return reverse ? Array(ordered.reversed()) : ordered
  }
}
