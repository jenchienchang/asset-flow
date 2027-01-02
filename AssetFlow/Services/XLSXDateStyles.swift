//  AssetFlow — snapshot-based portfolio management for macOS.
//  Copyright (C) 2026 Jen-Chien Chang
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program.  If not, see <https://www.gnu.org/licenses/>.

import Foundation

/// Identifies styles whose numeric values represent Excel dates or times.
nonisolated struct XLSXDateStyles {
  private let formats: [Int: NumberFormat]

  init() {
    formats = [:]
  }

  private init(formats: [Int: NumberFormat]) {
    self.formats = formats
  }

  func isDate(style: Int, value: String) -> Bool {
    formats[style]?.isDate(value) == true
  }

  private struct Format {
    let id: Int?
    let parent: Int?
    let overridesParent: Bool

    init(_ attributes: [String: String]) {
      id = attributes["numFmtId"].flatMap(Int.init)
      parent = attributes["xfId"].flatMap(Int.init)
      overridesParent =
        attributes["applyNumberFormat"] != "0"
        && attributes["applyNumberFormat"] != "false"
    }
  }

  static func read(_ data: Data) throws -> XLSXDateStyles {
    var customFormats: [Int: [Section]] = [:]
    var baseFormats: [Format] = []
    var cellFormats: [Format] = []
    try XLSXXMLReader.parse(
      data, root: "styleSheet",
      start: { path, attributes in
        switch path {
        case ["styleSheet", "numFmts", "numFmt"]:
          let extended = attributes.first { $0.key.hasSuffix(":formatCode16") }?.value
          guard let id = attributes["numFmtId"].flatMap(Int.init),
            let code = extended ?? attributes["formatCode"]
          else { throw XLSXWorksheetReader.ReadError.invalidWorkbook }
          customFormats[id] = numericSections(in: code)

        case ["styleSheet", "cellStyleXfs", "xf"]:
          baseFormats.append(Format(attributes))

        case ["styleSheet", "cellXfs", "xf"]:
          cellFormats.append(Format(attributes))

        default: break
        }
      })

    var formats: [Int: NumberFormat] = [:]
    for (index, format) in cellFormats.enumerated() {
      let inherited = format.parent.flatMap { parent in
        baseFormats.indices.contains(parent) ? baseFormats[parent].id : nil
      }
      let id = format.overridesParent ? (format.id ?? inherited) : (inherited ?? format.id)
      guard let id else { continue }
      if let sections = customFormats[id] {
        if sections.contains(where: \.isDate) {
          formats[index] = .custom(sections)
        }
      } else if (14...22).contains(id) || (27...36).contains(id)
        || (45...47).contains(id) || (50...58).contains(id) || (71...81).contains(id)
      {
        formats[index] = .date
      }
    }
    return XLSXDateStyles(formats: formats)
  }

  private enum NumberFormat {
    case date
    case custom([Section])

    func isDate(_ rawValue: String) -> Bool {
      switch self {
      case .date:
        return true

      case .custom(let sections):
        guard let first = sections.first else { return false }
        if sections.count == 1, first.condition == nil { return first.isDate }

        // Invalid numeric worksheet values cannot select a section safely.
        let numericText = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Decimal.parseStrict(numericText) else { return true }
        if sections.count == 1 {
          return first.isDate && first.matches(value, fallback: true)
        }

        let firstDefault = sections.count == 2 ? value >= 0 : value > 0
        if first.matches(value, fallback: firstDefault) {
          return first.isDate
        }

        let second = sections[1]
        // With two numeric sections, a lone leading condition makes the second the fallback.
        let secondDefault = value < 0 || (sections.count == 2 && first.condition != nil)
        if second.matches(value, fallback: secondDefault) {
          return second.isDate
        }
        return sections.count == 3 && sections[2].isDate
      }
    }
  }

  private struct Section {
    var isDate = false
    var hasTextPlaceholder = false
    var condition: Condition?

    func matches(_ value: Decimal, fallback: Bool) -> Bool {
      condition?.matches(value) ?? fallback
    }
  }

  private struct Condition {
    enum Comparison: String {
      case less = "<"
      case lessOrEqual = "<="
      case greater = ">"
      case greaterOrEqual = ">="
      case equal = "="
      case notEqual = "<>"
    }

    let comparison: Comparison
    let threshold: Decimal

    init?(_ modifier: String) {
      let prefix = modifier.prefix { "<=>".contains($0) }
      guard let comparison = Comparison(rawValue: String(prefix)),
        let threshold = Decimal.parseStrict(
          modifier.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces))
      else { return nil }
      self.comparison = comparison
      self.threshold = threshold
    }

    func matches(_ value: Decimal) -> Bool {
      switch comparison {
      case .less: value < threshold
      case .lessOrEqual: value <= threshold
      case .greater: value > threshold
      case .greaterOrEqual: value >= threshold
      case .equal: value == threshold
      case .notEqual: value != threshold
      }
    }
  }

  private static func numericSections(in code: String) -> [Section] {
    var sections: [Section] = []
    var section = Section()
    var hasDigitPlaceholder = false
    var characters = code.lowercased()[...]
    while let character = characters.popFirst() {
      switch character {
      case "\\", "_", "*":
        _ = characters.popFirst()

      case "\"":
        while let next = characters.popFirst(), next != "\"" {}

      case "[":
        var modifier = ""
        while let next = characters.popFirst(), next != "]" {
          modifier.append(next)
        }
        let name = modifier.prefix { $0 != "," }
        if dateModifiers.contains(String(name)) {
          section.isDate = true
        } else if let condition = Condition(modifier) {
          section.condition = condition
        }

      case ";":
        sections.append(section)
        section = Section()
        hasDigitPlaceholder = false

      case "@":
        section.hasTextPlaceholder = true

      case "0", "#", "?":
        hasDigitPlaceholder = true

      case "g" where characters.hasPrefix("eneral"):
        characters.removeFirst("eneral".count)

      case "e":
        // E starts a scientific exponent when it follows a mantissa and precedes a signed digit.
        let sign = characters.first
        let exponentDigit = characters.dropFirst().first
        let isExponent =
          hasDigitPlaceholder && (sign == "+" || sign == "-")
          && exponentDigit.map { "0#?".contains($0) } == true
        section.isDate = section.isDate || !isExponent

      case "y", "m", "d", "h", "s", "g":
        section.isDate = true

      default: break
      }
    }
    sections.append(section)
    if sections.count == 4 || sections.last?.hasTextPlaceholder == true {
      sections.removeLast()
    }
    return Array(sections.prefix(3))
  }

  private static let dateModifiers: Set<String> = [
    "h", "hh", "m", "mm", "s", "ss", "$-f800", "$-f400", "$-x-sysdate", "$-x-systime",
  ]
}
