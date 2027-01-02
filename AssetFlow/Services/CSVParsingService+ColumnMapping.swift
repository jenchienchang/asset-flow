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

// MARK: - Column Mapping

extension CSVParsingService {

  /// Extracts header names from CSV data.
  nonisolated static func extractHeaders(from data: Data) -> [String] {
    (try? CSVRecordReader.read(data).headers) ?? []
  }

  /// Extracts data rows (excluding header) as raw string arrays.
  ///
  /// Pass `nil` for `count` to extract every data row.
  nonisolated static func extractSampleRows(from data: Data, count: Int? = 3) -> [[String]] {
    guard let document = try? CSVRecordReader.read(data) else { return [] }
    let records =
      count.map { Array(document.records.prefix($0)) }
      ?? document.records
    return records.compactMap(\.fields.denseValues)
  }

  /// Attempts case-insensitive auto-detection of column mapping.
  ///
  /// Returns `.matched` if all required columns for the schema are found.
  /// Returns `.needsUserMapping` with a partial map of whatever was matched
  /// if any required column is missing.
  nonisolated static func autoDetectMapping(
    headers: [String],
    schema: CSVColumnSchema
  ) -> CSVAutoDetectResult {
    let normalized = headers.map {
      $0.trimmingCharacters(in: .whitespaces).lowercased()
    }

    var columnMap: [CanonicalColumn: Int] = [:]

    for column in schema.allColumns {
      if let index = normalized.firstIndex(of: column.rawValue.lowercased()) {
        columnMap[column] = index
      }
    }

    let allRequiredFound = schema.requiredColumns.allSatisfy { columnMap[$0] != nil }

    if allRequiredFound {
      return .matched(
        CSVColumnMapping(
          schema: schema, columnMap: columnMap, rawHeaders: headers))
    } else {
      return .needsUserMapping(rawHeaders: headers, partialMap: columnMap)
    }
  }

  /// Parses asset CSV using a user-provided column mapping.
  ///
  /// Builds `AssetCSVHeaders` from the mapping and delegates to the
  /// existing row-parsing pipeline. The first line of data is skipped
  /// (assumed to be the original CSV header).
  nonisolated static func parseAssetCSV(
    data: Data,
    mapping: CSVColumnMapping,
    importPlatform: String?
  ) -> CSVParseResult<AssetCSVRow> {
    let document: CSVDocument
    do {
      document = try CSVRecordReader.read(
        data, preservingRawHeaders: mapping.schema.usesPlatformColumnForFiltering)
    } catch let error as CSVRecordReaderError {
      return CSVParseResult(
        rows: [], errors: [csvError(from: error)], warnings: [])
    } catch {
      return CSVParseResult(
        rows: [],
        errors: [
          CSVError(
            row: 1, column: nil,
            message: localizedImportMessage("Unable to read CSV data."))
        ],
        warnings: [])
    }

    guard !document.headers.isEmpty else { return emptyFileResult() }
    switch mappedAssetHeaders(mapping: mapping, document: document) {
    case .failure(let error):
      return CSVParseResult(rows: [], errors: [error], warnings: [])

    case .success(let headers):
      guard !document.records.isEmpty else { return noDataRowsResult(warnings: []) }
      return parseAssetDataRows(
        records: document.records, headers: headers, importPlatform: importPlatform)
    }
  }

  nonisolated static func parseAssetCSVAsync(
    data: Data,
    mapping: CSVColumnMapping,
    importPlatform: String?
  ) async throws -> CSVParseResult<AssetCSVRow> {
    let document: CSVDocument
    do {
      document = try await CSVRecordReader.readCancellable(
        data, preservingRawHeaders: mapping.schema.usesPlatformColumnForFiltering)
    } catch let error as CSVRecordReaderError {
      return CSVParseResult(
        rows: [], errors: [csvError(from: error)], warnings: [])
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return CSVParseResult(
        rows: [],
        errors: [
          CSVError(
            row: 1, column: nil,
            message: localizedImportMessage("Unable to read CSV data."))
        ],
        warnings: [])
    }

    return try await parseAssetCSVAsync(
      document: document, mapping: mapping, importPlatform: importPlatform)
  }

  nonisolated static func parseAssetCSVAsync(
    document: CSVDocument,
    mapping: CSVColumnMapping,
    importPlatform: String?
  ) async throws -> CSVParseResult<AssetCSVRow> {
    guard !document.headers.isEmpty else { return emptyFileResult() }
    switch mappedAssetHeaders(mapping: mapping, document: document) {
    case .failure(let error):
      return CSVParseResult(rows: [], errors: [error], warnings: [])

    case .success(let headers):
      guard !document.records.isEmpty else { return noDataRowsResult(warnings: []) }
      return try await parseAssetDataRowsAsync(
        records: document.records, headers: headers, importPlatform: importPlatform)
    }
  }

  private nonisolated static func mappedAssetHeaders(
    mapping: CSVColumnMapping, document: CSVDocument
  ) -> Result<AssetCSVHeaders, CSVError> {
    guard let nameIndex = mapping.columnMap[.assetName],
      let valueIndex = mapping.columnMap[.marketValue]
    else {
      return .failure(
        CSVError(
          row: 0, column: nil,
          message: localizedImportMessage("Mapping missing required columns.")))
    }
    let platformColumn =
      mapping.schema.usesPlatformColumnForFiltering
      ? bulkAssetPlatformColumn(in: document.headers, headerRow: document.headerRow)
      : .success(mapping.index(for: .platform))
    return platformColumn.flatMap { index in
      if mapping.schema.usesPlatformColumnForFiltering,
        let index, mapping.columnMap.values.contains(index)
      {
        return .failure(
          CSVError(
            row: document.headerRow, column: CanonicalColumn.platform.rawValue,
            message: localizedImportMessage(
              "The Platform column is used to filter rows. Select a different column for the asset field."
            )))
      }
      return .success(
        AssetCSVHeaders(
          nameIndex: nameIndex, valueIndex: valueIndex, platformIndex: index,
          currencyIndex: mapping.columnMap[.currency], warnings: []))
    }
  }

  /// Bulk Entry uses the section as the destination and the CSV column to filter rows.
  nonisolated static func bulkAssetPlatformColumn(
    in headers: [String], headerRow: Int = 1
  ) -> Result<Int?, CSVError> {
    let matches = canonicalPlatformColumns(
      inNormalizedHeaders: CSVColumnMapping.normalizedHeaders(headers))
    guard matches.count < 2 else {
      let message =
        headerRow == 1
        ? localizedImportMessage("Keep only one Platform column in the file, then try again.")
        : localizedImportMessage(
          "Keep only one Platform column in row \(headerRow), then try again.")
      return .failure(
        CSVError(row: headerRow, column: CanonicalColumn.platform.rawValue, message: message))
    }
    return .success(matches.first)
  }

  nonisolated static func canonicalPlatformColumns(inNormalizedHeaders headers: [String]) -> [Int] {
    let platform = CanonicalColumn.platform.rawValue.lowercased()
    return headers.indices.filter { headers[$0] == platform }
  }

  /// Parses cash flow CSV using a user-provided column mapping.
  nonisolated static func parseCashFlowCSV(
    data: Data,
    mapping: CSVColumnMapping
  ) -> CSVParseResult<CashFlowCSVRow> {
    guard let descIndex = mapping.columnMap[.description],
      let amountIndex = mapping.columnMap[.amount]
    else {
      return CSVParseResult(
        rows: [],
        errors: [
          CSVError(
            row: 0, column: nil,
            message: localizedImportMessage("Mapping missing required columns."))
        ],
        warnings: [])
    }

    let document: CSVDocument
    do {
      document = try CSVRecordReader.read(data)
    } catch let error as CSVRecordReaderError {
      return CSVParseResult(
        rows: [], errors: [csvError(from: error)], warnings: [])
    } catch {
      return CSVParseResult(
        rows: [],
        errors: [
          CSVError(
            row: 1, column: nil,
            message: localizedImportMessage("Unable to read CSV data."))
        ],
        warnings: [])
    }

    guard !document.headers.isEmpty else { return emptyFileResult() }
    guard !document.records.isEmpty else { return noDataRowsResult(warnings: []) }

    let headers = CashFlowCSVHeaders(
      descIndex: descIndex,
      amountIndex: amountIndex,
      currencyIndex: mapping.columnMap[.currency],
      warnings: [])

    return parseCashFlowDataRows(
      records: document.records, headers: headers)
  }

  nonisolated static func parseCashFlowCSVAsync(
    data: Data,
    mapping: CSVColumnMapping
  ) async throws -> CSVParseResult<CashFlowCSVRow> {
    guard mapping.columnMap[.description] != nil, mapping.columnMap[.amount] != nil else {
      return missingCashFlowMappingResult()
    }

    let document: CSVDocument
    do {
      document = try await CSVRecordReader.readCancellable(data)
    } catch let error as CSVRecordReaderError {
      return CSVParseResult(
        rows: [], errors: [csvError(from: error)], warnings: [])
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return CSVParseResult(
        rows: [],
        errors: [
          CSVError(
            row: 1, column: nil,
            message: localizedImportMessage("Unable to read CSV data."))
        ],
        warnings: [])
    }

    return try await parseCashFlowCSVAsync(document: document, mapping: mapping)
  }

  nonisolated static func parseCashFlowCSVAsync(
    document: CSVDocument,
    mapping: CSVColumnMapping
  ) async throws -> CSVParseResult<CashFlowCSVRow> {
    guard let descIndex = mapping.columnMap[.description],
      let amountIndex = mapping.columnMap[.amount]
    else {
      return missingCashFlowMappingResult()
    }

    guard !document.headers.isEmpty else { return emptyFileResult() }
    guard !document.records.isEmpty else {
      return noDataRowsResult(warnings: [])
    }

    let headers = CashFlowCSVHeaders(
      descIndex: descIndex,
      amountIndex: amountIndex,
      currencyIndex: mapping.columnMap[.currency],
      warnings: [])
    return try await parseCashFlowDataRowsAsync(
      records: document.records, headers: headers)
  }

  private nonisolated static func missingCashFlowMappingResult() -> CSVParseResult<CashFlowCSVRow> {
    CSVParseResult(
      rows: [],
      errors: [
        CSVError(
          row: 0, column: nil,
          message: localizedImportMessage("Mapping missing required columns."))
      ],
      warnings: [])
  }
}
