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
import ZIPFoundation

nonisolated enum XLSXWorksheetReader {
  enum ReadError: LocalizedError {
    case requiresOneWorksheet
    case invalidWorkbook
    case invalidCell(String)

    var errorDescription: String? {
      switch self {
      case .requiresOneWorksheet:
        String(
          localized: "Bulk Entry requires an XLSX file with exactly one worksheet.",
          table: "Import")

      case .invalidWorkbook:
        String(localized: "Could not open file. Choose a valid CSV or XLSX file.", table: "Import")

      case .invalidCell(let reference):
        String(localized: "Cell \(reference) has no usable saved value.", table: "Import")
      }
    }
  }

  private static let maxColumn = 16_384
  private static let maxRow = 1_048_576

  static func read(_ data: Data) throws -> CSVDocument {
    try Task.checkCancellation()
    let archive = try Archive(data: data, accessMode: .read)
    let workbooks = try readRelationships(in: "_rels/.rels", archive: archive)
      .filter { $0.kind == .officeDocument }
    guard workbooks.count == 1, let workbook = workbooks.first else {
      throw ReadError.invalidWorkbook
    }
    let workbookPath = try workbook.path(relativeTo: "")
    let directory = workbookPath.split(separator: "/").dropLast().joined(separator: "/")
    let filename = workbookPath.split(separator: "/").last ?? ""
    let relationshipsPath = ([directory, "_rels", "\(filename).rels"].filter { !$0.isEmpty })
      .joined(separator: "/")
    let relationships = try readRelationships(in: relationshipsPath, archive: archive)
    let worksheet = try worksheetRelationship(
      in: workbookPath, relationships: relationships, archive: archive)
    let sharedStringParts = relationships.filter { $0.kind == .sharedStrings }
    guard sharedStringParts.count <= 1 else { throw ReadError.invalidWorkbook }
    let strings: [String]
    if let part = sharedStringParts.first {
      strings = try readSharedStrings(at: part.path(relativeTo: directory), archive: archive)
    } else {
      strings = []
    }
    let styleParts = relationships.filter { $0.kind == .styles }
    guard styleParts.count <= 1 else { throw ReadError.invalidWorkbook }
    let dateStyles: XLSXDateStyles
    if let styles = styleParts.first {
      let xml = try part(at: styles.path(relativeTo: directory), archive: archive)
      dateStyles = try XLSXDateStyles.read(xml)
    } else {
      dateStyles = XLSXDateStyles()
    }
    return try readWorksheet(
      at: worksheet.path(relativeTo: directory), archive: archive,
      sharedStrings: strings, dateStyles: dateStyles)
  }

  private struct Relationship {
    enum Kind: String {
      case officeDocument, worksheet, sharedStrings, styles
    }

    let id: String
    let kind: Kind
    let target: String
    let isExternal: Bool

    func path(relativeTo directory: String) throws -> String {
      guard !isExternal, !target.isEmpty, !target.contains(where: { ":?#".contains($0) }) else {
        throw ReadError.invalidWorkbook
      }

      var parts = target.hasPrefix("/") ? [] : directory.split(separator: "/").map(String.init)
      for segment in target.split(separator: "/") {
        guard let part = segment.removingPercentEncoding,
          !part.contains(where: { "/\\\u{0}".contains($0) })
        else { throw ReadError.invalidWorkbook }
        switch part {
        case ".": continue

        case "..":
          guard parts.popLast() != nil else { throw ReadError.invalidWorkbook }

        default: parts.append(part)
        }
      }
      guard !parts.isEmpty else { throw ReadError.invalidWorkbook }
      return parts.joined(separator: "/")
    }
  }

  private static func readRelationships(in path: String, archive: Archive)
    throws -> [Relationship]
  {
    var relationships: [Relationship] = []
    var ids = Set<String>()
    let xml = try part(at: path, archive: archive)
    try XLSXXMLReader.parse(
      xml, root: "Relationships",
      start: { path, attributes in
        guard path == ["Relationships", "Relationship"] else { return }
        guard let id = attributes["Id"], !id.isEmpty, ids.insert(id).inserted,
          let type = attributes["Type"], let target = attributes["Target"]
        else { throw ReadError.invalidWorkbook }
        let supportedPrefixes = [
          "http://schemas.openxmlformats.org/officeDocument/2006/relationships/",
          "http://purl.oclc.org/ooxml/officeDocument/relationships/",
        ]
        guard let prefix = supportedPrefixes.first(where: { type.hasPrefix($0) }),
          let kind = Relationship.Kind(rawValue: String(type.dropFirst(prefix.count)))
        else { return }
        relationships.append(
          Relationship(
            id: id, kind: kind, target: target, isExternal: attributes["TargetMode"] == "External"))
      })
    return relationships
  }

  private static func worksheetRelationship(
    in path: String, relationships: [Relationship], archive: Archive
  ) throws -> Relationship {
    var sheetIDs = Set<String>()
    let xml = try part(at: path, archive: archive)
    try XLSXXMLReader.parse(
      xml, root: "workbook",
      start: { path, attributes in
        guard path == ["workbook", "sheets", "sheet"] else { return }
        guard let id = attributes.first(where: { $0.key.hasSuffix(":id") })?.value,
          sheetIDs.insert(id).inserted
        else { throw ReadError.invalidWorkbook }
      })
    let sheets = relationships.filter { $0.kind == .worksheet && sheetIDs.contains($0.id) }
    guard sheets.count == 1, let sheet = sheets.first else { throw ReadError.requiresOneWorksheet }
    return sheet
  }

  private static func part(at path: String, archive: Archive) throws -> Data {
    try Task.checkCancellation()
    guard let entry = archive[path], entry.type == .file else { throw ReadError.invalidWorkbook }
    var data = Data()
    let checksum = try archive.extract(entry) { chunk in
      try Task.checkCancellation()
      guard UInt64(chunk.count) <= entry.uncompressedSize - UInt64(data.count) else {
        throw ReadError.invalidWorkbook
      }
      data.append(chunk)
    }
    guard UInt64(data.count) == entry.uncompressedSize, checksum == entry.checksum else {
      throw ReadError.invalidWorkbook
    }
    return data
  }

  private static func readSharedStrings(at path: String, archive: Archive) throws -> [String] {
    var strings: [String] = []
    var item = ""
    let xml = try part(at: path, archive: archive)
    try XLSXXMLReader.parse(
      xml, root: "sst",
      end: { path, text in
        switch path {
        case ["sst", "si", "t"], ["sst", "si", "r", "t"]:
          item += XLSXXMLReader.decodeSpreadsheetText(text)

        case ["sst", "si"]:
          strings.append(item)
          item = ""

        default: break
        }
      })
    return strings
  }

  private struct Cell {
    let reference: String
    let column: Int
    let type: String
    let style: Int
    var cachedValue: String?
    var inlineString = ""
    var hasFormula = false

    func text(sharedStrings: [String]) throws -> String {
      let value = cachedValue ?? ""
      if hasFormula, cachedValue == nil || (value.isEmpty && type != "str") {
        throw ReadError.invalidCell(reference)
      }
      switch type {
      case "s":
        guard !value.isEmpty else { return "" }
        guard let index = Int(value), sharedStrings.indices.contains(index) else {
          throw ReadError.invalidCell(reference)
        }
        return sharedStrings[index]

      case "inlineStr": return inlineString

      case "b":
        switch value {
        case "1", "true": return "TRUE"
        case "0", "false": return "FALSE"
        default: throw ReadError.invalidCell(reference)
        }

      case "str": return XLSXXMLReader.decodeSpreadsheetText(value)
      case "n", "d": return value
      default: throw ReadError.invalidCell(reference)
      }
    }
  }

  private struct WorksheetRows {
    private typealias Field = (column: Int, value: String, isDate: Bool)

    let dateStyles: XLSXDateStyles
    private var rowNumber = 0
    private var lastColumn = 0
    private var fields: [Field] = []
    private var cell: Cell?
    private var headerRow = 1
    private var headers: [Field] = []
    private var records: [(row: Int, fields: [Field])] = []
    private var columns = Set<Int>()

    init(dateStyles: XLSXDateStyles) {
      self.dateStyles = dateStyles
    }

    mutating func start(_ path: [String], attributes: [String: String]) throws {
      switch path {
      case ["worksheet", "sheetData", "row"]:
        let number = attributes["r"].map { Int($0) ?? 0 } ?? (rowNumber + 1)
        guard number > rowNumber, number <= maxRow else { throw ReadError.invalidWorkbook }
        rowNumber = number
        lastColumn = 0
        fields = []

      case ["worksheet", "sheetData", "row", "c"]:
        let reference = attributes["r"]
        let column = try reference.map { try columnIndex($0, inRow: rowNumber) } ?? (lastColumn + 1)
        let label = reference ?? "R\(rowNumber)C\(column)"
        guard column > lastColumn, column <= maxColumn else { throw ReadError.invalidCell(label) }
        lastColumn = column
        let type = attributes["t"] ?? "n"
        let style = attributes["s"].flatMap(Int.init) ?? 0
        cell = Cell(reference: label, column: column, type: type, style: style)

      default: break
      }
    }

    mutating func end(_ path: [String], text: String, sharedStrings: [String]) throws {
      switch path {
      case ["worksheet", "sheetData", "row", "c", "f"]:
        cell?.hasFormula = true

      case ["worksheet", "sheetData", "row", "c", "v"]:
        cell?.cachedValue = text

      case ["worksheet", "sheetData", "row", "c", "is", "t"],
        ["worksheet", "sheetData", "row", "c", "is", "r", "t"]:
        cell?.inlineString += XLSXXMLReader.decodeSpreadsheetText(text)

      case ["worksheet", "sheetData", "row", "c"]:
        guard let completed = cell else { throw ReadError.invalidWorkbook }
        cell = nil
        let value = try completed.text(sharedStrings: sharedStrings)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let isDate =
          completed.type == "d"
          || (completed.type == "n" && dateStyles.isDate(style: completed.style, value: value))
        fields.append((completed.column, value, isDate))
        columns.insert(completed.column)

      case ["worksheet", "sheetData", "row"]:
        guard !fields.isEmpty else { return }
        if headers.isEmpty {
          headers = fields
          headerRow = rowNumber
        } else {
          records.append((rowNumber, fields))
        }

      default: break
      }
    }

    func document() throws -> CSVDocument {
      let worksheetColumns = columns.sorted()
      let positions = Dictionary(
        uniqueKeysWithValues: worksheetColumns.enumerated().map { ($1, $0) })
      let headerValues = Dictionary(uniqueKeysWithValues: headers.map { ($0.column, $0.value) })
      let compactHeaders = worksheetColumns.map { headerValues[$0] ?? "" }
      let compactRecords = try records.map { row, cells in
        try Task.checkCancellation()
        var values: [Int: String] = [:]
        values.reserveCapacity(cells.count)
        var dates = Set<Int>()
        for field in cells {
          guard let index = positions[field.column] else { throw ReadError.invalidWorkbook }
          values[index] = field.value
          if field.isDate { dates.insert(index) }
        }
        return CSVRecord(row: row, fields: .sparse(values), dateColumns: dates)
      }
      return CSVDocument(
        headers: compactHeaders, records: compactRecords, headerRow: headerRow,
        worksheetColumns: worksheetColumns)
    }
  }

  private static func readWorksheet(
    at path: String, archive: Archive, sharedStrings: [String], dateStyles: XLSXDateStyles
  ) throws -> CSVDocument {
    let xml = try part(at: path, archive: archive)
    var rows = WorksheetRows(dateStyles: dateStyles)
    try XLSXXMLReader.parse(
      xml, root: "worksheet",
      start: { try rows.start($0, attributes: $1) },
      end: { try rows.end($0, text: $1, sharedStrings: sharedStrings) })
    return try rows.document()
  }

  private static func columnIndex(_ reference: String, inRow row: Int) throws -> Int {
    // Excel's column range ends at XFD, so at most three letters enter the calculation.
    let letters = reference.utf8.prefix(4).prefix { (65...90).contains($0) }
    let digits = reference.utf8.dropFirst(letters.count)
    guard (1...3).contains(letters.count), (1...7).contains(digits.prefix(8).count),
      digits.allSatisfy({ (48...57).contains($0) }),
      Int(String(decoding: digits, as: UTF8.self)) == row
    else { throw ReadError.invalidCell(reference) }
    let column = letters.reduce(0) { $0 * 26 + Int($1) - 64 }
    guard column <= maxColumn else { throw ReadError.invalidCell(reference) }
    return column
  }
}
