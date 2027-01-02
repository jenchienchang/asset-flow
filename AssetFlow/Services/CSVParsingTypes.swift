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

/// A parsed row from an asset CSV import.
struct AssetCSVRow: Sendable {
  let assetName: String
  let marketValue: Decimal
  let platform: String
  let currency: String
  let rowNumber: Int?

  nonisolated init(
    assetName: String,
    marketValue: Decimal,
    platform: String,
    currency: String = "",
    rowNumber: Int? = nil
  ) {
    self.assetName = assetName
    self.marketValue = marketValue
    self.platform = platform
    self.currency = currency
    self.rowNumber = rowNumber
  }
}

/// A parsed row from a cash flow CSV import.
struct CashFlowCSVRow: Sendable {
  let description: String
  let amount: Decimal
  let currency: String
  let rowNumber: Int?

  nonisolated init(
    description: String,
    amount: Decimal,
    currency: String = "",
    rowNumber: Int? = nil
  ) {
    self.description = description
    self.amount = amount
    self.currency = currency
    self.rowNumber = rowNumber
  }
}

/// A CSV parsing error with row and column context.
struct CSVError: Error, Equatable, Sendable {
  let row: Int
  let column: String?
  let message: String
}

/// A CSV parsing warning with row and column context.
struct CSVWarning: Equatable, Sendable {
  let row: Int
  let column: String?
  let message: String
}

/// Result of parsing a CSV file.
struct CSVParseResult<T: Sendable>: Sendable {
  let rows: [T]
  let parsingErrors: [CSVError]
  let warnings: [CSVWarning]
  let duplicateErrors: [CSVError]

  nonisolated init(
    rows: [T],
    errors: [CSVError],
    warnings: [CSVWarning],
    duplicateErrors: [CSVError] = []
  ) {
    self.rows = rows
    self.parsingErrors = errors
    self.warnings = warnings
    self.duplicateErrors = duplicateErrors
  }

  /// All errors found while parsing or validating the raw CSV rows.
  var errors: [CSVError] { parsingErrors + duplicateErrors }

  var hasErrors: Bool { !errors.isEmpty }
  var isValid: Bool { errors.isEmpty }
}

enum SpreadsheetImportSource: Sendable {
  case csv(Data)
  case worksheet(CSVDocument)

  var worksheetColumns: [Int]? {
    guard case .worksheet(let document) = self else { return nil }
    return document.worksheetColumns
  }

  var csvData: Data? {
    guard case .csv(let data) = self else { return nil }
    return data
  }
}

/// Background result for the first phase of a spreadsheet import.
enum CSVImportPreparation: Sendable {
  case parsedAsset(
    source: SpreadsheetImportSource, result: CSVParseResult<AssetCSVRow>,
    usedSavedMapping: Bool = false)
  case parsedCashFlow(source: SpreadsheetImportSource, result: CSVParseResult<CashFlowCSVRow>)
  /// `sampleRows` contains all parsed data rows for the mapping preview.
  case needsMapping(
    source: SpreadsheetImportSource,
    schema: CSVColumnSchema,
    rawHeaders: [String],
    sampleRows: [SpreadsheetFields],
    partialMapping: [CanonicalColumn: Int])
}

/// Validated header indices for asset CSV parsing.
struct AssetCSVHeaders: Sendable {
  let nameIndex: Int
  let valueIndex: Int
  let platformIndex: Int?
  let currencyIndex: Int?
  let warnings: [CSVWarning]
}

/// Validated header indices for cash flow CSV parsing.
struct CashFlowCSVHeaders: Sendable {
  let descIndex: Int
  let amountIndex: Int
  let currencyIndex: Int?
  let warnings: [CSVWarning]
}

/// Error wrapper for header validation, containing all missing column errors.
struct CSVHeaderValidationError: Error, Sendable {
  let errors: [CSVError]
}

/// Result of parsing a single CSV data row.
enum RowParseResult<T: Sendable>: Sendable {
  case row(T, [CSVWarning])
  case error(CSVError)
}

// MARK: - Column Mapping

/// Canonical column identifiers for CSV mapping.
///
/// Used to map arbitrary CSV column headers to the columns expected
/// by `CSVParsingService`. Raw values are the canonical header names.
enum CanonicalColumn: String, CaseIterable, Identifiable, Sendable {
  case assetName = "Asset Name"
  case marketValue = "Market Value"
  case platform = "Platform"
  case currency = "Currency"
  case description = "Description"
  case amount = "Amount"

  var id: String { rawValue }
}

/// Defines the required and optional columns for a CSV schema.
enum CSVColumnSchema: CaseIterable, Sendable {
  case asset
  case assetWithoutPlatform
  case cashFlow

  nonisolated var usesPlatformColumnForFiltering: Bool {
    if case .assetWithoutPlatform = self { true } else { false }
  }

  nonisolated func platformFilterColumn(in headers: [String]) -> Int? {
    guard usesPlatformColumnForFiltering else { return nil }
    return try? CSVParsingService.bulkAssetPlatformColumn(in: headers).get()
  }

  nonisolated var requiredColumns: [CanonicalColumn] {
    switch self {
    case .asset, .assetWithoutPlatform: [.assetName, .marketValue]
    case .cashFlow: [.description, .amount]
    }
  }

  nonisolated var optionalColumns: [CanonicalColumn] {
    switch self {
    case .asset: [.platform, .currency]
    case .assetWithoutPlatform: [.currency]
    case .cashFlow: [.currency]
    }
  }

  nonisolated var allColumns: [CanonicalColumn] {
    requiredColumns + optionalColumns
  }
}

/// A confirmed mapping from canonical columns to CSV column indices.
struct CSVColumnMapping: Sendable {
  let schema: CSVColumnSchema
  let columnMap: [CanonicalColumn: Int]
  let rawHeaders: [String]

  nonisolated func index(for column: CanonicalColumn) -> Int? {
    columnMap[column]
  }

  nonisolated var assignsPlatformFilterColumn: Bool {
    schema.platformFilterColumn(in: rawHeaders).map { columnMap.values.contains($0) } ?? false
  }

  nonisolated func remapped(to headers: [String]) -> Self? {
    let original = Self.normalizedHeaders(rawHeaders)
    let incoming = Self.normalizedHeaders(headers)
    guard Self.hasUniqueNonblankHeaders(original), Self.hasUniqueNonblankHeaders(incoming),
      Set(original) == Set(incoming),
      schema.requiredColumns.allSatisfy({ columnMap[$0] != nil }),
      Set(columnMap.values).count == columnMap.count,
      columnMap.allSatisfy({
        schema.allColumns.contains($0.key) && original.indices.contains($0.value)
      })
    else { return nil }

    let newIndices = Dictionary(uniqueKeysWithValues: zip(incoming, incoming.indices))
    let assignments = columnMap.compactMapValues { newIndices[original[$0]] }
    return Self(schema: schema, columnMap: assignments, rawHeaders: headers)
  }

  nonisolated static func normalizedHeaders(_ headers: [String]) -> [String] {
    headers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
  }

  nonisolated static func hasUniqueNonblankHeaders(_ headers: [String]) -> Bool {
    !headers.isEmpty && !headers.contains("") && Set(headers).count == headers.count
  }

  nonisolated func encodeSavedAssetMapping() throws -> Data {
    guard case .assetWithoutPlatform = schema, remapped(to: rawHeaders) != nil,
      !assignsPlatformFilterColumn
    else {
      throw PlatformError.invalidCSVMapping
    }
    let assignments = Dictionary(
      uniqueKeysWithValues: columnMap.map { ($0.key.rawValue, $0.value) })
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(SavedAssetCSVMapping(headers: rawHeaders, assignments: assignments))
  }

  nonisolated static func decodeSavedAssetMapping(_ data: Data) throws -> Self {
    let saved = try JSONDecoder().decode(SavedAssetCSVMapping.self, from: data)
    let assignments = try saved.assignments.map { name, index in
      guard let field = CanonicalColumn(rawValue: name) else {
        throw PlatformError.invalidCSVMapping
      }
      return (field, index)
    }
    let mapping = Self(
      schema: .assetWithoutPlatform, columnMap: Dictionary(uniqueKeysWithValues: assignments),
      rawHeaders: saved.headers)
    guard mapping.remapped(to: saved.headers) != nil else { throw PlatformError.invalidCSVMapping }
    return mapping
  }
}

private nonisolated struct SavedAssetCSVMapping: Codable {
  let headers: [String]
  let assignments: [String: Int]
}

/// The import choices for one named platform in the current snapshot draft.
struct CSVAssetMappingDraft: Sendable {
  private(set) var rememberedMapping: CSVColumnMapping?
  private var uncheckedLayouts: Set<[String]> = []

  mutating func recordImport(_ mapping: CSVColumnMapping, remember: Bool) {
    let layout = CSVColumnMapping.normalizedHeaders(mapping.rawHeaders).sorted()
    if remember && mapping.schema == .assetWithoutPlatform
      && mapping.remapped(to: mapping.rawHeaders) != nil && !mapping.assignsPlatformFilterColumn
    {
      rememberedMapping = mapping
      uncheckedLayouts.remove(layout)
    } else {
      rememberedMapping = nil
      uncheckedLayouts.insert(layout)
    }
  }

  nonisolated func hasUncheckedLayout(_ normalizedHeaders: [String]) -> Bool {
    uncheckedLayouts.contains(normalizedHeaders.sorted())
  }
}

struct BulkAssetCSVImportOptions: Sendable {
  let draft: CSVAssetMappingDraft
  let savedMapping: CSVColumnMapping?
  let forceMappingReview: Bool
}

/// Result of attempting auto-detection of column mapping.
enum CSVAutoDetectResult: Sendable {
  /// All required (and any matching optional) columns found.
  case matched(CSVColumnMapping)
  /// At least one required column could not be matched. User must map manually.
  case needsUserMapping(rawHeaders: [String], partialMap: [CanonicalColumn: Int])
}
