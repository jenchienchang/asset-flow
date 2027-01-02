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
import SwiftData
import Testing

@testable import AssetFlow

@Suite("Bulk Entry XLSX Import Tests")
@MainActor
struct BulkEntryXLSXImportTests {
  @Test("Maps XLSX asset columns with blank shared-string cells and platform filtering")
  func importsMappedAssets() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let draft = BulkEntryViewModel(modelContext: container.mainContext, date: Date())
    let url = try fixture("bulk-assets")

    await draft.loadCSVFileForMapping(from: url, forPlatform: "Broker")

    #expect(draft.showColumnMappingSheet)
    #expect(
      draft.pendingSampleRows.first == .sparse([0: "Fund, \"A\"", 2: "123.45", 3: "Broker"]))
    let mapping = CSVColumnMapping(
      schema: .assetWithoutPlatform, columnMap: [.assetName: 0, .marketValue: 2],
      rawHeaders: draft.pendingRawHeaders)
    let result = await draft.confirmColumnMapping(mapping, remember: true)
    #expect(result?.newCount == 1)
    #expect(draft.rows.map(\.assetName) == ["Fund, \"A\""])
    #expect(draft.rows.first?.newValue == Decimal(string: "123.45"))
  }

  @Test("Imports a cached formula result from a cash flow worksheet")
  func importsCashFlowWithCachedFormula() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let draft = BulkEntryViewModel(modelContext: container.mainContext, date: Date())

    await draft.loadCashFlowCSVFileForMapping(from: try fixture("bulk-cash-flows"))

    #expect(draft.cashFlowRows.map(\.cashFlowDescription) == ["Withdrawal"])
    #expect(draft.cashFlowRows.first?.amount == Decimal(string: "-12.5"))
  }

  @Test("A formula with a saved empty string leaves an unused column blank")
  func importsWorkbookWithEmptyStringFormula() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let draft = BulkEntryViewModel(modelContext: container.mainContext, date: Date())

    await draft.loadCashFlowCSVFileForMapping(from: try fixture("bulk-empty-string-formula"))

    #expect(draft.cashFlowRows.map(\.cashFlowDescription) == ["Withdrawal"])
    #expect(draft.cashFlowRows.first?.amount == Decimal(string: "-12.5"))
  }

  @Test("Decodes Excel text escapes in shared, inline, and cached formula strings")
  func decodesEscapedText() throws {
    let document = try XLSXWorksheetReader.read(
      Data(contentsOf: fixture("bulk-escaped-text")))

    #expect(
      document.records.first?.fields
        == .sparse([0: "Fund _x0041_", 1: "Line\rBreak", 2: "Result\rText"]))
  }

  @Test("Rows store only populated cells, even when intervening headers are present")
  func worksheetRowsStaySparse() throws {
    let document = try XLSXWorksheetReader.read(
      Data(contentsOf: fixture("bulk-cash-flows")))

    #expect(document.records.first?.fields == .sparse([0: "Withdrawal", 2: "-12.5"]))
  }

  @Test(
    "Invalid workbooks leave draft cash flows intact",
    arguments: [
      ("bulk-multiple-sheets", XLSXWorksheetReader.ReadError.requiresOneWorksheet),
      ("bulk-missing-formula-value", XLSXWorksheetReader.ReadError.invalidCell("C4")),
      ("bulk-invalid-reference", XLSXWorksheetReader.ReadError.invalidCell("XFE2")),
      ("bulk-invalid-shared-string", XLSXWorksheetReader.ReadError.invalidCell("B3")),
    ])
  func invalidWorkbookPreservesDraft(
    name: String, expectedError: XLSXWorksheetReader.ReadError
  ) async throws {
    let container = TestDataManager.createInMemoryContainer()
    let draft = BulkEntryViewModel(modelContext: container.mainContext, date: Date())
    await draft.loadCashFlowCSVForMapping(data: Data("Description,Amount\nExisting,10\n".utf8))
    let previous = draft.cashFlowRows

    await draft.loadCashFlowCSVFileForMapping(from: try fixture(name))

    #expect(draft.cashFlowRows == previous)
    #expect(draft.lastImportFeedback == .failure(expectedError.localizedDescription))
  }

  @Test("A Boolean cell cannot replace a cash-flow amount")
  func booleanCashFlowPreservesDraft() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let draft = BulkEntryViewModel(modelContext: container.mainContext, date: Date())
    await draft.loadCashFlowCSVForMapping(data: Data("Description,Amount\nExisting,10\n".utf8))
    let previous = draft.cashFlowRows

    await draft.loadCashFlowCSVFileForMapping(from: try fixture("bulk-boolean-cash-flow"))

    #expect(draft.cashFlowRows == previous)
    #expect(draft.lastImportFeedback?.severity == .error)
  }

  @Test("A cached Boolean formula cannot become an asset value")
  func booleanAssetFormulaIsRejected() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let draft = BulkEntryViewModel(modelContext: container.mainContext, date: Date())

    await draft.loadCSVFileForMapping(
      from: try fixture("bulk-boolean-asset-formula"), forPlatform: "Broker")

    #expect(draft.rows.isEmpty)
    #expect(draft.lastImportFeedback?.severity == .error)
  }

  @Test("Inline rich strings survive decoding and a blank trailing header can be mapped")
  func richStringsAndBlankTrailingHeader() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let draft = BulkEntryViewModel(modelContext: container.mainContext, date: Date())

    await draft.loadCashFlowCSVFileForMapping(from: try fixture("bulk-rich-sparse-headers"))

    #expect(draft.showCashFlowColumnMappingSheet)
    #expect(draft.pendingCashFlowRawHeaders == ["Description", ""])
    #expect(draft.pendingCashFlowSampleRows == [.sparse([0: "Cash deposit", 1: "25"])])
    let mapping = CSVColumnMapping(
      schema: .cashFlow, columnMap: [.description: 0, .amount: 1],
      rawHeaders: draft.pendingCashFlowRawHeaders)
    _ = await draft.confirmCashFlowColumnMapping(mapping)
    #expect(draft.cashFlowRows.map(\.cashFlowDescription) == ["Cash deposit"])
    #expect(draft.cashFlowRows.first?.amount == 25)
  }

  @Test("Duplicate Platform diagnostics use the worksheet header row before and after mapping")
  func duplicatePlatformDiagnosticUsesWorksheetRow() async throws {
    let document = try XLSXWorksheetReader.read(
      Data(contentsOf: fixture("bulk-duplicate-platform")))
    let source = SpreadsheetImportSource.worksheet(document)
    let mapping = CSVColumnMapping(
      schema: .assetWithoutPlatform, columnMap: [.assetName: 0, .marketValue: 1],
      rawHeaders: document.headers)
    let results = [
      try await CSVImportPreparationService.prepare(source: source, schema: .assetWithoutPlatform),
      try await CSVImportPreparationService.prepare(source: source, mapping: mapping),
    ]
    for preparation in results {
      guard case .parsedAsset(_, let result, _) = preparation else {
        Issue.record("Expected a duplicate Platform header error")
        continue
      }
      #expect(result.errors.map(\.row) == [5])
      #expect(
        result.errors.first?.message
          == String(
            localized: "Keep only one Platform column in row \(5), then try again.", table: "Import"
          ))
    }
  }

  @Test(
    "Typed and formatted Excel dates cannot become monetary values",
    arguments: ["bulk-typed-date", "bulk-styled-date", "bulk-custom-styled-date"])
  func dateAmountPreservesDraft(name: String) async throws {
    let container = TestDataManager.createInMemoryContainer()
    let draft = BulkEntryViewModel(modelContext: container.mainContext, date: Date())
    await draft.loadCashFlowCSVForMapping(data: Data("Description,Amount\nExisting,10\n".utf8))
    let previous = draft.cashFlowRows

    let url = try fixture(name)
    await draft.loadCashFlowCSVFileForMapping(from: url)

    #expect(draft.cashFlowRows == previous)
    let message = String(
      localized: "A date or time in row \(2) cannot be used as a monetary value.", table: "Import")
    #expect(draft.lastImportFeedback?.message.contains(message) == true)

    await draft.loadCSVFileForMapping(from: url, forPlatform: "Broker")
    #expect(draft.showColumnMappingSheet)
    let mapping = CSVColumnMapping(
      schema: .assetWithoutPlatform, columnMap: [.assetName: 0, .marketValue: 1],
      rawHeaders: draft.pendingRawHeaders)
    let result = await draft.confirmColumnMapping(mapping)
    #expect(result?.errors == [message])
    #expect(draft.rows.isEmpty)
  }

  @Test("Active date sections reject system and era-year dates while scientific amounts import")
  func validatesActiveNumberFormatSection() async throws {
    let data = try Data(contentsOf: fixture("bulk-format-sections"))
    let document = try XLSXWorksheetReader.read(data)
    let preparation = try await CSVImportPreparationService.prepare(
      source: .worksheet(document), schema: .cashFlow)
    guard case .parsedCashFlow(_, let result) = preparation else {
      Issue.record("Expected canonical cash-flow headers")
      return
    }

    let expectedDateRows = document.records.filter { $0.fields[0].hasPrefix("Date ") }
    let expectedAmounts = document.records.filter { $0.fields[0].hasPrefix("Amount ") }
    #expect(result.errors.map(\.row) == expectedDateRows.map(\.row))
    #expect(result.rows.map(\.rowNumber) == expectedAmounts.map { Optional($0.row) })
    #expect(
      result.rows.map(\.amount) == expectedAmounts.compactMap { Decimal(string: $0.fields[1]) })
  }

  @Test("A far-right populated column is mappable without previewing the intervening blank columns")
  func farRightColumnMapsThroughCompactPreview() async throws {
    let container = TestDataManager.createInMemoryContainer()
    let draft = BulkEntryViewModel(modelContext: container.mainContext, date: Date())

    await draft.loadCashFlowCSVFileForMapping(from: try fixture("bulk-far-right-column"))

    #expect(draft.showCashFlowColumnMappingSheet)
    #expect(draft.pendingCashFlowRawHeaders == ["Description", ""])
    #expect(draft.pendingCashFlowSampleRows == [.sparse([0: "Deposit", 1: "125"])])
    #expect(draft.pendingCashFlowPreviewColumnWidths.count == 2)
    #expect(draft.pendingCashFlowWorksheetColumns == [1, 16_384])
    let labels = ColumnMappingSheet.pickerAccessibilityLabels(
      headers: draft.pendingCashFlowRawHeaders,
      worksheetColumns: draft.pendingCashFlowWorksheetColumns)
    #expect(labels.last == String(localized: "Column \(16_384)", table: "Import"))
    let mapping = CSVColumnMapping(
      schema: .cashFlow, columnMap: [.description: 0, .amount: 1],
      rawHeaders: draft.pendingCashFlowRawHeaders)
    _ = await draft.confirmCashFlowColumnMapping(mapping)
    #expect(draft.cashFlowRows.first?.amount == 125)
  }

  @Test("The shared monetary parser rejects partially numeric text")
  func monetaryParserRequiresFullInput() {
    for text in ["2026-12-26", "125 trailing", "1e", "3.25.50"] {
      #expect(CSVParsingService.parseDecimalValue(text) == nil)
    }
    #expect(CSVParsingService.parseDecimalValue(" -$1,250.50 ") == Decimal(string: "-1250.50"))
    #expect(CSVParsingService.parseDecimalValue("+1.25e2") == 125)
  }

  private func fixture(_ name: String) throws -> URL {
    try #require(Bundle(for: TestDataManager.self).url(forResource: name, withExtension: "xlsx"))
  }
}
