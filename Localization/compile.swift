import Foundation

let input = try String(contentsOfFile: "Localization/labels.txt", encoding: .utf8)
// Preserve the audited source rows. Rebrand keys and values together in every shipped catalog.
let branded = input.replacingOccurrences(of: "Burrow Next", with: "Lykos")
  .replacingOccurrences(of: "Burrow", with: "Lykos")
let rows = branded.split(whereSeparator: \.isNewline).map { $0.components(separatedBy: "|") }
let langs = rows[0]
var result = langs.map { _ in [String: String]() }
for row in rows.dropFirst() {
  precondition(row.count == langs.count && !row.contains("") && result[0][row[0]] == nil, row[0])
  for i in langs.indices {
    for field in ["{value}", "{date}"] {
      precondition(
        row[i].components(separatedBy: field).count
          == row[0].components(separatedBy: field).count, row[0])
    }
    result[i][row[0].replacingOccurrences(of: "\\n", with: "\n")] = row[i].replacingOccurrences(
      of: "\\n", with: "\n")
  }
}
for i in langs.indices {
  let folder = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(
    langs[i] + ".lproj")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try PropertyListSerialization.data(fromPropertyList: result[i], format: .binary, options: 0)
    .write(to: folder.appendingPathComponent("Localizable.strings"), options: .atomic)
}
print("Validated \(rows.count-1) labels across \(langs.count) languages")
