// Only local choices belong here. The caller owns persistence and imported rules.
enum ExclusionActions {
  static func toggling(_ path: String, in local: [String]) -> [String] {
    local.contains(path) ? local.filter { $0 != path } : local + [path]
  }

  static func setting(_ paths: Set<String>, excluded: Bool, in local: Set<String>) -> Set<String> {
    excluded ? local.union(paths) : local.subtracting(paths)
  }
}
