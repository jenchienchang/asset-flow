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
//

import Foundation
import TabularData

nonisolated enum SpreadsheetFields: Sendable, Equatable {
  case dense([String])
  case sparse([Int: String])

  var denseValues: [String]? {
    guard case .dense(let values) = self else { return nil }
    return values
  }

  subscript(index: Int) -> String {
    switch self {
    case .dense(let values): values.indices.contains(index) ? values[index] : ""
    case .sparse(let values): values[index] ?? ""
    }
  }

  var isBlank: Bool {
    switch self {
    case .dense(let values):
      values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }

    case .sparse(let values):
      values.isEmpty
    }
  }

  func forEachStoredValue(_ visit: (Int, String) -> Void) {
    switch self {
    case .dense(let values):
      for (index, value) in values.enumerated() { visit(index, value) }

    case .sparse(let values):
      for (index, value) in values { visit(index, value) }
    }
  }
}

struct CSVRecord: Sendable {
  let row: Int
  let fields: SpreadsheetFields
  let dateColumns: Set<Int>

  nonisolated init(row: Int, fields: SpreadsheetFields, dateColumns: Set<Int> = []) {
    self.row = row
    self.fields = fields
    self.dateColumns = dateColumns
  }
}

struct CSVDocument: Sendable {
  let headers: [String]
  let records: [CSVRecord]
  let headerRow: Int
  /// Original one-based column numbers for the compact worksheet positions.
  let worksheetColumns: [Int]?

  nonisolated init(
    headers: [String], records: [CSVRecord], headerRow: Int = 1, worksheetColumns: [Int]? = nil
  ) {
    self.headers = headers
    self.records = records
    self.headerRow = headerRow
    self.worksheetColumns = worksheetColumns
  }
}

enum CSVRecordReaderError: Error, Sendable {
  enum Reason: Sendable {
    case badEncoding
    case unsupportedEncoding
    case misplacedQuote
    case wrongNumberOfColumns(expected: Int, actual: Int)
    case failedToParse
    case missingColumn
    case outOfBounds
    case unknown
  }

  case invalidCSV(row: Int, column: Int?, reason: Reason)

  var row: Int {
    switch self {
    case .invalidCSV(let row, _, _): row
    }
  }

  var column: Int? {
    switch self {
    case .invalidCSV(_, let column, _): column
    }
  }

  var reason: Reason {
    switch self {
    case .invalidCSV(_, _, let reason): reason
    }
  }

}

/// Reads CSV records using Apple's built-in TabularData parser.
///
/// The first pass discovers the header names and validates CSV structure. The
/// second pass forces every column to `String` so callers retain exact field
/// text and can apply AssetFlow-specific Decimal and validation rules.
nonisolated enum CSVRecordReader {

  nonisolated static func read(
    _ data: Data, preservingRawHeaders: Bool = false
  ) throws -> CSVDocument {
    try read(data, preservingRawHeaders: preservingRawHeaders, checkCancellation: {})
  }

  /// Reads CSV records with cooperative cancellation checks between the
  /// synchronous TabularData passes and while materializing records.
  nonisolated static func readCancellable(
    _ data: Data, preservingRawHeaders: Bool = false
  ) async throws -> CSVDocument {
    try read(data, preservingRawHeaders: preservingRawHeaders) {
      try Task.checkCancellation()
    }
  }

  private nonisolated static func read(
    _ data: Data, preservingRawHeaders: Bool, checkCancellation: () throws -> Void
  ) throws -> CSVDocument {
    try checkCancellation()
    let data = stripUTF8BOM(from: data)
    guard !data.isEmpty else {
      return CSVDocument(headers: [], records: [])
    }

    // Generated column names allow duplicate and blank header cells to be read as data.
    let discovered = try readDataFrame(data, hasHeaderRow: !preservingRawHeaders)
    try checkCancellation()
    let columnNames = discovered.columns.map(\.name)
    let stringTypes = Dictionary(
      uniqueKeysWithValues: columnNames.map { ($0, CSVType.string) })
    let frame = try readDataFrame(
      data, types: stringTypes, hasHeaderRow: !preservingRawHeaders)
    try checkCancellation()

    let headerRowCount = preservingRawHeaders ? min(1, frame.shape.rows) : 0
    let headers =
      if headerRowCount == 1 {
        columnNames.map { frame[row: 0][$0] as? String ?? "" }
      } else {
        preservingRawHeaders ? [] : columnNames
      }
    var records: [CSVRecord] = []
    records.reserveCapacity(frame.shape.rows - headerRowCount)
    for rowIndex in headerRowCount..<frame.shape.rows {
      try checkCancellation()
      records.append(
        CSVRecord(
          row: rowIndex + 2 - headerRowCount,
          fields: .dense(columnNames.map { frame[row: rowIndex][$0] as? String ?? "" })))
    }
    return CSVDocument(headers: headers, records: records)
  }

  private nonisolated static func readDataFrame(
    _ data: Data,
    types: [String: CSVType] = [:],
    hasHeaderRow: Bool = true
  ) throws -> DataFrame {
    do {
      return try DataFrame(
        csvData: data,
        types: types,
        options: CSVReadingOptions(
          hasHeaderRow: hasHeaderRow,
          nilEncodings: [""],
          ignoresEmptyLines: true,
          usesQuoting: true,
          usesEscaping: false,
          delimiter: ","))
    } catch let error as CSVReadingError {
      throw CSVRecordReaderError.invalidCSV(
        row: max(error.row + 1, 1),
        column: error.column.map { $0 + 1 },
        reason: reason(for: error))
    } catch {
      throw CSVRecordReaderError.invalidCSV(
        row: 1, column: nil, reason: .unknown)
    }
  }

  private nonisolated static func reason(
    for error: CSVReadingError
  ) -> CSVRecordReaderError.Reason {
    switch error {
    case .badEncoding:
      .badEncoding

    case .unsupportedEncoding:
      .unsupportedEncoding

    case .misplacedQuote:
      .misplacedQuote

    case .wrongNumberOfColumns(_, let columns, let expected):
      .wrongNumberOfColumns(expected: expected, actual: columns)

    case .failedToParse:
      .failedToParse

    case .missingColumn:
      .missingColumn

    case .outOfBounds:
      .outOfBounds

    default:
      .unknown
    }
  }

  private nonisolated static func stripUTF8BOM(from data: Data) -> Data {
    let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
    guard data.starts(with: bom) else { return data }
    return Data(data.dropFirst(bom.count))
  }
}
