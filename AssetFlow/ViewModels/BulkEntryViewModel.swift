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
import SwiftData

private struct AssetCSVApplyResult {
  var matchedCount = 0
  var newCount = 0
  var currencyMismatches: [String] = []
  var unrecognizedCurrencies: [String] = []
  var currencyChanges: [String] = []
}

@Observable
@MainActor
final class BulkEntryViewModel {

  var snapshotDate: Date
  private(set) var rows: [BulkEntryRow]
  private(set) var cashFlowRows: [BulkEntryCashFlowRow] = []
  private(set) var toolbarStats = BulkEntryToolbarStats()
  var savedSnapshot: Snapshot?
  private(set) var isSourceDataStale = false
  var pendingFocusRowID: UUID?
  var pendingCashFlowFocusRowID: UUID?

  // MARK: - Cash Flow Column Mapping State

  var showCashFlowColumnMappingSheet: Bool = false
  var pendingCashFlowRawHeaders: [String] = []
  var pendingCashFlowSampleRows: [SpreadsheetFields] = []
  /// Widths prepared before presenting the cash-flow mapping sheet.
  var pendingCashFlowPreviewColumnWidths: [CGFloat] = []
  var pendingCashFlowPartialMapping: [CanonicalColumn: Int] = [:]
  private var pendingCashFlowImportSource: SpreadsheetImportSource?
  var pendingCashFlowWorksheetColumns: [Int]? { pendingCashFlowImportSource?.worksheetColumns }
  var lastImportFeedback: CSVImportFeedback?

  private let modelContext: ModelContext
  private let fetcher: any ModelFetching
  private let authentication: AuthenticationService
  private let prepareCSV: @Sendable (Data, CSVColumnSchema) async throws -> CSVImportPreparation
  var loadState: DataLoadState = .idle
  var isCSVImporting = false

  // MARK: - Structural Caches (observation-ignored)

  @ObservationIgnored private var _platformGrouping:
    [(scope: BulkEntryPlatform, rowIndices: [Int])] = []
  @ObservationIgnored private var _rowIDToIndex: [UUID: Int] = [:]
  @ObservationIgnored private var _cashFlowRowIDToIndex: [UUID: Int] = [:]
  @ObservationIgnored private var _explicitCurrencyRowIDs: Set<UUID> = []

  // MARK: - Pending Commit Buffers (observation-ignored)

  /// Local text field values written on every keystroke.  The parent section's
  /// `onChange(of: focusedRowID)` calls `flushRowCommit` / `flushCashFlowCommit`
  /// to push pending values into `rows` / `cashFlowRows` in a single mutation.
  @ObservationIgnored private var _pendingValues: [UUID: String] = [:]
  @ObservationIgnored private var _pendingNames: [UUID: String] = [:]
  @ObservationIgnored private var _pendingCashFlowAmounts: [UUID: String] = [:]
  @ObservationIgnored private var _pendingCashFlowDescriptions: [UUID: String] = [:]

  var platformGroups: [BulkEntryPlatformGroup] {
    _platformGrouping.map { group in
      BulkEntryPlatformGroup(scope: group.scope, rows: group.rowIndices.map { rows[$0] })
    }
  }

  @ObservationIgnored private var knownPlatforms: [Platform] = []
  @ObservationIgnored private var draftPlatformsByName: [String: BulkEntryPlatform] = [:]

  /// Resolves user-entered text at the boundary without creating model records.
  private func platformInput(named name: String) -> BulkEntryPlatform {
    let key = name.normalizedForIdentity
    guard !key.isEmpty else { return .unassigned }
    if let existing = knownPlatforms.first(where: { $0.normalizedName == key }) {
      return .persisted(existing)
    }
    if let draft = draftPlatformsByName[key] { return draft }
    let draft = BulkEntryPlatform.draft(name: name)
    draftPlatformsByName[key] = draft
    return draft
  }

  var cashFlowCount: Int {
    cashFlowRows.filter(\.isIncluded).count
  }

  var includedCashFlowNetByCurrency: [(currency: String, total: Decimal)] {
    var totals: [String: Decimal] = [:]
    for row in cashFlowRows where row.isIncluded {
      guard let amount = row.amount else { continue }
      totals[row.currency, default: 0] += amount
    }
    return totals.sorted { $0.key < $1.key }.map { (currency: $0.key, total: $0.value) }
  }

  // MARK: - Column Mapping State

  var showColumnMappingSheet: Bool = false
  var pendingRawHeaders: [String] = []
  var pendingSampleRows: [SpreadsheetFields] = []
  /// Widths prepared before presenting the asset mapping sheet.
  var pendingPreviewColumnWidths: [CGFloat] = []
  var pendingPartialMapping: [CanonicalColumn: Int] = [:]
  private var pendingAssetImportSource: SpreadsheetImportSource?
  var pendingAssetWorksheetColumns: [Int]? { pendingAssetImportSource?.worksheetColumns }
  var pendingCSVPlatform: BulkEntryPlatform = .unassigned
  private(set) var pendingRememberMapping = false
  private var assetMappingDrafts:
    [BulkEntryPlatform.ID: (platform: BulkEntryPlatform, choice: CSVAssetMappingDraft)] = [:]

  var canRememberPendingMapping: Bool {
    pendingCSVPlatform != .unassigned
      && CSVColumnMapping.hasUniqueNonblankHeaders(
        CSVColumnMapping.normalizedHeaders(pendingRawHeaders))
  }

  var pendingCSVReplacesValues: Bool {
    rows.contains { $0.platformScope.id == pendingCSVPlatform.id && $0.source == .csv }
  }

  var pendingCSVHasSavedMapping: Bool {
    pendingCSVPlatform.savedAssetCSVMapping != nil
  }

  var hasUnsavedChanges: Bool {
    rows.contains { !$0.newValueText.isEmpty }
      || rows.contains { !$0.isIncluded }
      || rows.contains { $0.source == .manualNew }
      || !cashFlowRows.isEmpty
      || assetMappingDrafts.values.contains { $0.choice.rememberedMapping != nil }
  }

  func markSourceDataStale() {
    isSourceDataStale = true
  }

  init(
    modelContext: ModelContext,
    date: Date,
    fetcher: (any ModelFetching)? = nil,
    authentication: AuthenticationService = .shared,
    prepareCSV: @escaping @Sendable (Data, CSVColumnSchema) async throws -> CSVImportPreparation = {
      data, schema in
      try await CSVImportPreparationService.prepare(data: data, schema: schema)
    }
  ) {
    self.modelContext = modelContext
    self.fetcher = fetcher ?? ModelContextFetcher(modelContext: modelContext)
    self.authentication = authentication
    self.prepareCSV = prepareCSV
    self.snapshotDate = Calendar.current.startOfDay(for: date)
    self.rows = []
    do {
      try loadRowsFromLatestSnapshot()
      loadState = .loaded
    } catch {
      loadState = .failed(error.localizedDescription)
    }
    rebuildStructuralCaches()
    recomputeToolbarStats()
  }

  // MARK: - Pending Buffer Setters (called from row views on every keystroke)

  func retryLoad() {
    loadState = .loading
    do {
      try loadRowsFromLatestSnapshot()
      rebuildStructuralCaches()
      recomputeToolbarStats()
      loadState = .loaded
    } catch {
      loadState = .failed(error.localizedDescription)
    }
  }

  func setPendingValue(_ rowID: UUID, to value: String) {
    _pendingValues[rowID] = value
  }

  func setPendingName(_ rowID: UUID, to name: String) {
    _pendingNames[rowID] = name
  }

  func setPendingCashFlowAmount(_ rowID: UUID, to amount: String) {
    _pendingCashFlowAmounts[rowID] = amount
  }

  func setPendingCashFlowDescription(_ rowID: UUID, to description: String) {
    _pendingCashFlowDescriptions[rowID] = description
  }

  /// Flushes any pending local values for the given asset row into `rows`.
  /// Called by the parent section's `onChange(of: focusedRowID)` when focus
  /// leaves a row.
  func flushRowCommit(for rowID: UUID) {
    if let value = _pendingValues[rowID] {
      updateRowValue(rowID, to: value)
    }
    if let name = _pendingNames[rowID] {
      updateRowAssetName(rowID, to: name)
    }
  }

  /// Flushes any pending local values for the given cash flow row.
  func flushCashFlowCommit(for rowID: UUID) {
    if let amount = _pendingCashFlowAmounts[rowID] {
      updateCashFlowAmount(rowID, to: amount)
    }
    if let description = _pendingCashFlowDescriptions[rowID] {
      updateCashFlowDescription(rowID, to: description)
    }
  }

  // MARK: - Centralized Row Mutations

  func updateRowValue(_ rowID: UUID, to newValueText: String) {
    _pendingValues.removeValue(forKey: rowID)
    guard let index = _rowIDToIndex[rowID],
      rows[index].newValueText != newValueText
    else { return }
    let old = rows[index]
    rows[index].newValueText = newValueText
    applyAssetRowDelta(old: old, new: rows[index])
  }

  func fillWithPreviousValue(_ rowID: UUID) {
    guard let index = _rowIDToIndex[rowID],
      let previousValue = rows[index].previousValue
    else { return }
    updateRowValue(rowID, to: "\(previousValue)")
  }

  func updateRowAssetName(_ rowID: UUID, to name: String) {
    _pendingNames.removeValue(forKey: rowID)
    guard let index = _rowIDToIndex[rowID],
      rows[index].assetName != name
    else { return }
    let old = rows[index]
    rows[index].assetName = name
    applyAssetRowDelta(old: old, new: rows[index])
  }

  func updateRowCurrency(_ rowID: UUID, to currency: String) {
    guard let index = _rowIDToIndex[rowID] else { return }
    let resolvedCurrency = CurrencyService.shared.currency(for: currency)?.code ?? ""
    if rows[index].isNewAsset {
      if resolvedCurrency.isEmpty {
        _explicitCurrencyRowIDs.remove(rowID)
      } else {
        _explicitCurrencyRowIDs.insert(rowID)
      }
    }
    guard rows[index].currency != resolvedCurrency else { return }
    let old = rows[index]
    rows[index].currency = resolvedCurrency
    applyAssetRowDelta(old: old, new: rows[index])
  }

  func updateRowCategoryName(_ rowID: UUID, to name: String?) {
    guard let index = _rowIDToIndex[rowID],
      rows[index].categoryName != name
    else { return }
    rows[index].categoryName = name
  }

  // MARK: - Centralized Cash Flow Mutations

  func updateCashFlowDescription(_ rowID: UUID, to description: String) {
    _pendingCashFlowDescriptions.removeValue(forKey: rowID)
    guard let index = _cashFlowRowIDToIndex[rowID],
      cashFlowRows[index].cashFlowDescription != description
    else { return }
    let old = cashFlowRows[index]
    cashFlowRows[index].cashFlowDescription = description
    applyCashFlowRowDelta(old: old, new: cashFlowRows[index])
  }

  func updateCashFlowAmount(_ rowID: UUID, to amountText: String) {
    _pendingCashFlowAmounts.removeValue(forKey: rowID)
    guard let index = _cashFlowRowIDToIndex[rowID],
      cashFlowRows[index].amountText != amountText
    else { return }
    let old = cashFlowRows[index]
    cashFlowRows[index].amountText = amountText
    applyCashFlowRowDelta(old: old, new: cashFlowRows[index])
  }

  /// Currency does not affect any toolbar stat contribution — no delta update needed.
  func updateCashFlowCurrency(_ rowID: UUID, to currency: String) {
    guard let index = _cashFlowRowIDToIndex[rowID],
      cashFlowRows[index].currency != currency
    else { return }
    cashFlowRows[index].currency = currency
  }

  /// Returns the ID of the next included row in visual (platform-grouped) order
  /// after the row with the given ID, or `nil` if already at the last included row.
  func nextFocusRowID(after currentRowID: UUID) -> UUID? {
    var found = false
    for group in _platformGrouping {
      for index in group.rowIndices where rows[index].isIncluded {
        if found { return rows[index].id }
        if rows[index].id == currentRowID { found = true }
      }
    }
    return nil
  }

  func advanceFocus(from currentRowID: UUID) {
    pendingFocusRowID = nextFocusRowID(after: currentRowID)
  }

  func nextCashFlowFocusRowID(after currentRowID: UUID) -> UUID? {
    var found = false
    for row in cashFlowRows where row.isIncluded {
      if found { return row.id }
      if row.id == currentRowID { found = true }
    }
    return nil
  }

  func advanceCashFlowFocus(from currentRowID: UUID) {
    pendingCashFlowFocusRowID = nextCashFlowFocusRowID(after: currentRowID)
  }

  func toggleInclude(rowID: UUID) {
    guard let index = _rowIDToIndex[rowID] else { return }
    let old = rows[index]
    rows[index].isIncluded.toggle()
    applyAssetRowDelta(old: old, new: rows[index])
  }

  @discardableResult
  func addManualRow(forPlatform name: String) -> UUID {
    addManualRow(forPlatform: platformInput(named: name))
  }

  @discardableResult
  func addManualRow(forPlatform platform: BulkEntryPlatform) -> UUID {
    let row = BulkEntryRow(
      id: UUID(),
      asset: nil,
      assetName: "",
      platformScope: platform,
      currency: "",
      previousValue: nil,
      newValueText: "",
      isIncluded: true,
      source: .manualNew,
      categoryName: nil
    )
    rows.append(row)
    rebuildStructuralCaches()
    addAssetRowToStats(row)
    return row.id
  }

  @discardableResult
  func addPlatform(name: String) -> UUID? {
    guard !name.normalizedForIdentity.isEmpty else { return nil }
    let scope = platformInput(named: name)
    guard !rows.contains(where: { $0.platformScope.id == scope.id }) else { return nil }
    return addManualRow(forPlatform: scope)
  }

  func removeManualRow(rowID: UUID) {
    if let row = rows.first(where: { $0.id == rowID && $0.source == .manualNew }) {
      removeAssetRowFromStats(row)
    }
    _pendingValues.removeValue(forKey: rowID)
    _pendingNames.removeValue(forKey: rowID)
    _explicitCurrencyRowIDs.remove(rowID)
    rows.removeAll { $0.id == rowID && $0.source == .manualNew }
    rebuildStructuralCaches()
  }

  // MARK: - Cash Flow Row Management

  @discardableResult
  func addManualCashFlowRow() -> UUID {
    let row = BulkEntryCashFlowRow(
      id: UUID(), cashFlowDescription: "", amountText: "",
      currency: SettingsService.shared.mainCurrency,
      isIncluded: true, source: .manualNew)
    cashFlowRows.append(row)
    rebuildStructuralCaches()
    addCashFlowRowToStats(row)
    pendingCashFlowFocusRowID = row.id
    return row.id
  }

  func removeCashFlowRow(rowID: UUID) {
    if let row = cashFlowRows.first(where: { $0.id == rowID && $0.source == .manualNew }) {
      removeCashFlowRowFromStats(row)
    }
    _pendingCashFlowAmounts.removeValue(forKey: rowID)
    _pendingCashFlowDescriptions.removeValue(forKey: rowID)
    cashFlowRows.removeAll { $0.id == rowID && $0.source == .manualNew }
    rebuildStructuralCaches()
  }

  func toggleCashFlowInclude(rowID: UUID) {
    guard let index = _cashFlowRowIDToIndex[rowID] else { return }
    let old = cashFlowRows[index]
    cashFlowRows[index].isIncluded.toggle()
    applyCashFlowRowDelta(old: old, new: cashFlowRows[index])
  }

  // MARK: - Cash Flow CSV Import

  func loadCashFlowCSVFileForMapping(from url: URL) async {
    isCSVImporting = true
    defer { isCSVImporting = false }
    do {
      let source = try await BulkEntryFileReader.read(from: url)
      try Task.checkCancellation()
      await loadCashFlowForMapping(source: source)
    } catch is CancellationError {
      return
    } catch {
      guard (try? await authentication.waitForCSVAccess()) != nil else { return }
      reportImportFailure(Self.fileLoadErrorMessage(error))
    }
  }

  @discardableResult
  func importCashFlowCSV(data: Data) async -> CashFlowCSVImportResult {
    do {
      let preparation = try await prepareCSV(data, .cashFlow)
      guard case .parsedCashFlow(_, let parseResult) = preparation else {
        return failedCashFlowImport("Unable to prepare CSV data.")
      }
      try await authentication.waitForCSVAccess()
      let result = importCashFlowCSVFromParsedRows(parseResult)
      lastImportFeedback = result.feedback
      return result
    } catch is CancellationError {
      return cancelledCashFlowImport()
    } catch {
      guard (try? await authentication.waitForCSVAccess()) != nil else {
        return cancelledCashFlowImport()
      }
      return failedCashFlowImport(error.localizedDescription)
    }
  }

  func loadCashFlowCSVForMapping(data: Data) async {
    await loadCashFlowForMapping(source: .csv(data))
  }

  private func loadCashFlowForMapping(source: SpreadsheetImportSource) async {
    lastImportFeedback = nil
    isCSVImporting = true
    defer { isCSVImporting = false }
    do {
      let preparation = try await CSVImportPreparationService.prepare(
        source: source, schema: .cashFlow)
      try Task.checkCancellation()
      switch preparation {
      case .parsedCashFlow(_, let result):
        try await authentication.waitForCSVAccess()
        let importResult = importCashFlowCSVFromParsedRows(result)
        lastImportFeedback = importResult.feedback

      case .needsMapping(
        let source, _, let rawHeaders, let sampleRows, let partialMapping):
        let previewWidths = try await ColumnMappingPreviewLayout.prepareColumnWidths(
          headers: rawHeaders, rows: sampleRows, schema: .cashFlow,
          initialMapping: partialMapping)
        try await authentication.waitForCSVAccess()
        pendingCashFlowImportSource = source
        pendingCashFlowRawHeaders = rawHeaders
        pendingCashFlowSampleRows = sampleRows
        pendingCashFlowPreviewColumnWidths = previewWidths
        pendingCashFlowPartialMapping = partialMapping
        showCashFlowColumnMappingSheet = true

      case .parsedAsset:
        break
      }
    } catch is CancellationError {
      return
    } catch {
      guard (try? await authentication.waitForCSVAccess()) != nil else { return }
      lastImportFeedback = .failure(error.localizedDescription)
    }
  }

  @discardableResult
  func confirmCashFlowColumnMapping(_ mapping: CSVColumnMapping) async
    -> CashFlowCSVImportResult?
  {
    guard let source = pendingCashFlowImportSource else { return nil }
    cancelCashFlowColumnMapping()
    isCSVImporting = true
    defer { isCSVImporting = false }
    do {
      let preparation = try await CSVImportPreparationService.prepare(
        source: source, mapping: mapping)
      try await authentication.waitForCSVAccess()
      guard case .parsedCashFlow(_, let parseResult) = preparation else {
        return nil
      }
      let result = importCashFlowCSVFromParsedRows(parseResult)
      lastImportFeedback = result.feedback
      return result
    } catch is CancellationError {
      return nil
    } catch {
      guard (try? await authentication.waitForCSVAccess()) != nil else { return nil }
      lastImportFeedback = .failure(error.localizedDescription)
      return nil
    }
  }

  func cancelCashFlowColumnMapping() {
    showCashFlowColumnMappingSheet = false
    pendingCashFlowImportSource = nil
    pendingCashFlowRawHeaders = []
    pendingCashFlowSampleRows = []
    pendingCashFlowPreviewColumnWidths = []
    pendingCashFlowPartialMapping = [:]
  }

  /// Stores a file-loading failure for the view to present to the user.
  private static func fileLoadErrorMessage(_ error: Error) -> String {
    if let worksheetError = error as? XLSXWorksheetReader.ReadError {
      return worksheetError.localizedDescription
    }
    return String(
      localized: "Could not open file. Choose a valid CSV or XLSX file.", table: "Import")
  }

  func reportImportFailure(_ message: String) {
    lastImportFeedback = .failure(message)
  }

  func saveSnapshot() throws -> Snapshot {
    guard !authentication.isLocked else { throw CancellationError() }
    guard !isSourceDataStale else {
      throw BulkEntryError.sourceDataChanged
    }

    let includedRows = rows.filter(\.isIncluded)
    guard !includedRows.isEmpty else {
      throw SnapshotError.noAssetsIncluded
    }

    if let row = includedRows.first(where: {
      $0.isNewAsset && CurrencyService.shared.currency(for: $0.currency) == nil
    }) {
      throw BulkEntryError.missingAssetCurrency(row.assetName)
    }

    // Guard against duplicate date (race condition: another snapshot may have
    // been created for this date while the user was editing values)
    let targetDate = snapshotDate
    var dateCheckDescriptor = FetchDescriptor<Snapshot>(
      predicate: #Predicate { $0.date == targetDate }
    )
    dateCheckDescriptor.fetchLimit = 1
    if try fetchModels(
      dateCheckDescriptor,
      from: fetcher,
      operation: "validate bulk snapshot date"
    ).first != nil {
      throw SnapshotError.dateAlreadyExists(snapshotDate)
    }

    let currentPlatforms = try fetchModels(
      FetchDescriptor<Platform>(), from: fetcher, operation: "prepare bulk platforms")
    let scopedRows = try validatedRowsForSave(includedRows, platforms: currentPlatforms)
    var mappingPlatforms = BulkEntryPlatformLookup(platforms: currentPlatforms)
    let optedInMappings = try assetMappingDrafts.values.compactMap {
      entry
        -> (BulkEntryPlatform, CSVColumnMapping)? in
      guard let mapping = entry.choice.rememberedMapping else { return nil }
      return (try mappingPlatforms.resolve(entry.platform), mapping)
    }

    // Validate cash flow description uniqueness before creating anything
    // (avoids expensive normalizedForIdentity on every keystroke during editing)
    let includedCashFlows = cashFlowRows.filter(\.isIncluded)
    var seenDescriptions = [String: String]()
    for cfRow in includedCashFlows {
      let key = cfRow.cashFlowDescription.normalizedForIdentity
      if let existing = seenDescriptions[key] {
        throw SnapshotError.duplicateCashFlowDescription(existing)
      }
      seenDescriptions[key] = cfRow.cashFlowDescription
    }

    let hasNewAssets = includedRows.contains { $0.asset == nil }
    let existingAssets: [Asset]
    if hasNewAssets {
      let assetDescriptor = FetchDescriptor<Asset>()
      existingAssets = try fetchModels(
        assetDescriptor,
        from: fetcher,
        operation: "prepare bulk asset entry")
    } else {
      existingAssets = []
    }
    var assetLookup = AssetResolutionLookup(assets: existingAssets, platforms: currentPlatforms)
    var platformLookup = PlatformResolutionLookup(platforms: currentPlatforms)

    let hasNewAssetCategories = includedRows.contains { row in
      guard row.asset == nil, let categoryName = row.categoryName else { return false }
      return !categoryName.trimmingCharacters(in: .whitespaces).isEmpty
    }
    var categoryLookup: CategoryResolutionLookup
    if hasNewAssetCategories {
      let categoryDescriptor = FetchDescriptor<Category>()
      let categories = try fetchModels(
        categoryDescriptor,
        from: fetcher,
        operation: "prepare bulk category entry")
      categoryLookup = CategoryResolutionLookup(categories: categories)
    } else {
      categoryLookup = CategoryResolutionLookup(categories: [])
    }

    let snapshot = Snapshot(date: snapshotDate)
    // Establish a rollback point for any edits that predate this draft.
    if modelContext.hasChanges { try modelContext.save() }
    do {
      try modelContext.transaction {
        modelContext.insert(snapshot)

        for (row, scope) in scopedRows {
          let asset: Asset
          if let existingAsset = row.asset {
            asset = existingAsset
          } else {
            let platform: Platform?
            switch scope {
            case .persisted(let existing): platform = existing
            case .unassigned: platform = nil

            case .draft(_, let name):
              platform = platformLookup.resolve(name: name, in: modelContext)
            }
            asset = assetLookup.resolve(name: row.assetName, platform: platform, in: modelContext)
            asset.currency = row.currency
            if let categoryName = row.categoryName?.trimmingCharacters(in: .whitespaces),
              !categoryName.isEmpty
            {
              asset.category = categoryLookup.resolve(name: categoryName, in: modelContext)
            }
          }

          let marketValue = row.newValue ?? Decimal(0)
          let sav = SnapshotAssetValue(marketValue: marketValue)
          sav.snapshot = snapshot
          sav.asset = asset
          modelContext.insert(sav)
        }

        for cfRow in includedCashFlows {
          let amount = cfRow.amount ?? Decimal(0)
          let operation = CashFlowOperation(
            cashFlowDescription: cfRow.cashFlowDescription, amount: amount)
          operation.currency = cfRow.currency
          operation.snapshot = snapshot
          modelContext.insert(operation)
        }

        for (scope, mapping) in optedInMappings {
          switch scope {
          case .persisted(let platform):
            try platform.setAssetCSVMapping(mapping)

          case .draft(_, let name):
            let platform = platformLookup.resolve(name: name, in: modelContext)
            try platform?.setAssetCSVMapping(mapping)

          case .unassigned:
            break
          }
        }
      }
    } catch {
      modelContext.rollback()
      throw error
    }

    savedSnapshot = snapshot
    return snapshot
  }

  private func validatedRowsForSave(
    _ includedRows: [BulkEntryRow], platforms: [Platform]
  ) throws -> [(row: BulkEntryRow, scope: BulkEntryPlatform)] {
    var lookup = BulkEntryPlatformLookup(platforms: platforms)
    let scopedRows = try includedRows.map { row in
      let scope = try lookup.resolve(row.platformScope)
      if let existing = row.asset, existing.platformRecord?.id != scope.platformID {
        throw BulkEntryError.sourceDataChanged
      }
      return (row: row, scope: scope)
    }
    for (_, entries) in Dictionary(grouping: scopedRows, by: { $0.scope.id }) {
      var seenNames: Set<String> = []
      for entry in entries {
        let key = entry.row.assetName.normalizedForIdentity
        guard !key.isEmpty else { continue }
        if !seenNames.insert(key).inserted {
          throw SnapshotError.duplicateAssetName(entry.row.assetName, entry.scope.name)
        }
      }
    }

    return scopedRows
  }

  @discardableResult
  func importCSV(data: Data, forPlatform name: String) async -> CSVImportResult {
    await importCSV(data: data, forPlatform: platformInput(named: name))
  }

  @discardableResult
  func importCSV(data: Data, forPlatform platform: BulkEntryPlatform) async -> CSVImportResult {
    do {
      let preparation = try await prepareCSV(data, .assetWithoutPlatform)
      guard case .parsedAsset(_, let parseResult, _) = preparation else {
        return failedAssetImport("Unable to prepare CSV data.")
      }
      try await authentication.waitForCSVAccess()
      let importResult = importCSVFromParsedRows(parseResult, forPlatform: platform)
      lastImportFeedback = importResult.feedback
      return importResult
    } catch is CancellationError {
      return cancelledAssetImport()
    } catch {
      guard (try? await authentication.waitForCSVAccess()) != nil else {
        return cancelledAssetImport()
      }
      return failedAssetImport(error.localizedDescription)
    }
  }

  // MARK: - Column Mapping

  func loadCSVFileForMapping(from url: URL, forPlatform name: String) async {
    await loadCSVFileForMapping(from: url, forPlatform: platformInput(named: name))
  }

  func loadCSVFileForMapping(
    from url: URL, forPlatform platform: BulkEntryPlatform, forceMappingReview: Bool = false
  ) async {
    isCSVImporting = true
    defer { isCSVImporting = false }
    do {
      let source = try await BulkEntryFileReader.read(from: url)
      try Task.checkCancellation()
      await loadAssetsForMapping(
        source: source, forPlatform: platform, forceMappingReview: forceMappingReview)
    } catch is CancellationError {
      return
    } catch {
      guard (try? await authentication.waitForCSVAccess()) != nil else { return }
      reportImportFailure(Self.fileLoadErrorMessage(error))
    }
  }

  /// Loads CSV data with auto-detection and presents any draft mapping for review.
  func loadCSVForMapping(data: Data, forPlatform name: String) async {
    await loadCSVForMapping(data: data, forPlatform: platformInput(named: name))
  }

  func loadCSVForMapping(
    data: Data, forPlatform platform: BulkEntryPlatform, forceMappingReview: Bool = false
  ) async {
    await loadAssetsForMapping(
      source: .csv(data), forPlatform: platform, forceMappingReview: forceMappingReview)
  }

  private func loadAssetsForMapping(
    source: SpreadsheetImportSource, forPlatform platform: BulkEntryPlatform,
    forceMappingReview: Bool
  ) async {
    lastImportFeedback = nil
    isCSVImporting = true
    defer { isCSVImporting = false }
    do {
      let mappingDraft = assetMappingDrafts[platform.id]?.choice ?? .init()
      let options: BulkAssetCSVImportOptions? =
        platform == .unassigned
        ? nil
        : .init(
          draft: mappingDraft, savedMapping: platform.savedAssetCSVMapping,
          forceMappingReview: forceMappingReview)
      let preparation = try await CSVImportPreparationService.prepare(
        source: source, schema: .assetWithoutPlatform, bulkAssetOptions: options)
      try Task.checkCancellation()
      switch preparation {
      case .parsedAsset(_, let result, let usedSavedMapping):
        try await authentication.waitForCSVAccess()
        let importResult = importCSVFromParsedRows(result, forPlatform: platform)
        lastImportFeedback = importResult.feedback(usedSavedMapping: usedSavedMapping)

      case .needsMapping(
        let source, _, let rawHeaders, let sampleRows, let partialMapping):
        let previewWidths = try await ColumnMappingPreviewLayout.prepareColumnWidths(
          headers: rawHeaders, rows: sampleRows, schema: .assetWithoutPlatform,
          initialMapping: partialMapping)
        try await authentication.waitForCSVAccess()
        pendingAssetImportSource = source
        pendingCSVPlatform = platform
        pendingRawHeaders = rawHeaders
        pendingSampleRows = sampleRows
        pendingPreviewColumnWidths = previewWidths
        pendingPartialMapping = partialMapping
        pendingRememberMapping = mappingDraft.rememberedMapping?.remapped(to: rawHeaders) != nil
        showColumnMappingSheet = true

      case .parsedCashFlow:
        break
      }
    } catch is CancellationError {
      return
    } catch {
      guard (try? await authentication.waitForCSVAccess()) != nil else { return }
      lastImportFeedback = .failure(error.localizedDescription)
    }
  }

  /// Confirms a user-provided column mapping and imports the pending CSV data.
  @discardableResult
  func confirmColumnMapping(_ mapping: CSVColumnMapping, remember: Bool = false) async
    -> CSVImportResult?
  {
    guard let source = pendingAssetImportSource else { return nil }
    let platform = pendingCSVPlatform
    let bulkMapping = CSVColumnMapping(
      schema: .assetWithoutPlatform, columnMap: mapping.columnMap, rawHeaders: pendingRawHeaders)
    cancelColumnMapping()
    isCSVImporting = true
    defer { isCSVImporting = false }
    do {
      let preparation = try await CSVImportPreparationService.prepare(
        source: source, mapping: bulkMapping)
      try await authentication.waitForCSVAccess()
      guard case .parsedAsset(_, let parseResult, _) = preparation else {
        return nil
      }
      let result = importCSVFromParsedRows(parseResult, forPlatform: platform)
      lastImportFeedback = result.feedback
      if !result.hasErrors && platform != .unassigned {
        assetMappingDrafts[platform.id, default: (platform, .init())].choice.recordImport(
          bulkMapping, remember: remember)
      }

      return result
    } catch is CancellationError {
      return nil
    } catch {
      guard (try? await authentication.waitForCSVAccess()) != nil else { return nil }
      lastImportFeedback = .failure(error.localizedDescription)
      return nil
    }
  }

  func cancelColumnMapping() {
    showColumnMappingSheet = false
    pendingAssetImportSource = nil
    pendingCSVPlatform = .unassigned
    pendingRawHeaders = []
    pendingSampleRows = []
    pendingPreviewColumnWidths = []
    pendingPartialMapping = [:]
    pendingRememberMapping = false
  }

  /// Imports already-parsed CSV rows into the bulk entry rows.
  private func failedAssetImport(_ message: String) -> CSVImportResult {
    let result = CSVImportResult(
      matchedCount: 0,
      newCount: 0,
      errors: [message],
      parserWarnings: [],
      platformMismatches: [],
      currencyMismatches: [],
      unrecognizedCurrencies: [],
      currencyChanges: [])
    lastImportFeedback = result.feedback
    return result
  }

  private func failedCashFlowImport(_ message: String) -> CashFlowCSVImportResult {
    let result = CashFlowCSVImportResult(
      matchedCount: 0,
      newCount: 0,
      errors: [message],
      parserWarnings: [])
    lastImportFeedback = result.feedback
    return result
  }

  private func cancelledAssetImport() -> CSVImportResult {
    CSVImportResult(
      matchedCount: 0,
      newCount: 0,
      errors: [],
      parserWarnings: [],
      platformMismatches: [],
      currencyMismatches: [],
      unrecognizedCurrencies: [],
      currencyChanges: [])
  }

  private func cancelledCashFlowImport() -> CashFlowCSVImportResult {
    CashFlowCSVImportResult(
      matchedCount: 0,
      newCount: 0,
      errors: [],
      parserWarnings: [])
  }

  /// Imports already-parsed CSV rows into the bulk entry rows.
  private func importCSVFromParsedRows(
    _ parseResult: CSVParseResult<AssetCSVRow>,
    forPlatform platform: BulkEntryPlatform
  ) -> CSVImportResult {
    let parserWarnings = parseResult.warnings.map(\.message)
    let resolved = CSVParsingService.resolveAssetRowsForPlatform(
      rows: parseResult.rows, platform: platform.name)
    let duplicateErrors = CSVParsingService.detectAssetDuplicates(rows: resolved.rows)
    let errors = (parseResult.parsingErrors + duplicateErrors).map(\.message)

    // Any parser or effective duplicate error rejects the replacement before
    // existing CSV values are changed or rows are applied.
    guard errors.isEmpty else {
      return CSVImportResult(
        matchedCount: 0,
        newCount: 0,
        errors: errors,
        parserWarnings: parserWarnings,
        platformMismatches: resolved.mismatches,
        currencyMismatches: [],
        unrecognizedCurrencies: [],
        currencyChanges: [])
    }

    let previousUserCurrencies = selectedCurrenciesForCSVAssets(on: platform)
    clearCSVAssetRows(for: platform)
    let applied = applyCSVAssetRows(
      resolved.rows, forPlatform: platform,
      previousUserCurrencies: previousUserCurrencies)

    rebuildStructuralCaches()
    recomputeToolbarStats()
    return CSVImportResult(
      matchedCount: applied.matchedCount,
      newCount: applied.newCount,
      errors: errors,
      parserWarnings: parserWarnings,
      platformMismatches: resolved.mismatches,
      currencyMismatches: applied.currencyMismatches,
      unrecognizedCurrencies: applied.unrecognizedCurrencies,
      currencyChanges: applied.currencyChanges
    )
  }

  private func selectedCurrenciesForCSVAssets(on platform: BulkEntryPlatform) -> [String: String] {
    // Replacement changes row IDs. Keep only currencies chosen by the user,
    // matched by normalized name within the selected platform.
    var choices: [String: String] = [:]
    for row in rows
    where row.platformScope.id == platform.id && row.source == .csv && row.asset == nil
      && _explicitCurrencyRowIDs.contains(row.id)
    {
      choices[row.assetName.normalizedForIdentity] = row.currency
    }
    return choices
  }

  private func clearCSVAssetRows(for platform: BulkEntryPlatform) {
    for index in rows.indices
    where rows[index].platformScope.id == platform.id && rows[index].source == .csv {
      if rows[index].asset != nil {
        rows[index].newValueText = ""
        rows[index].source = .manual
      }
    }
    rows.removeAll { $0.platformScope.id == platform.id && $0.source == .csv && $0.asset == nil }
    _explicitCurrencyRowIDs.formIntersection(Set(rows.map(\.id)))
  }

  private func applyCSVAssetRows(
    _ csvRows: [AssetCSVRow], forPlatform platform: BulkEntryPlatform,
    previousUserCurrencies: [String: String]
  ) -> AssetCSVApplyResult {
    var supportedCurrencies: [String: String] = [:]
    for currency in CurrencyService.shared.currencies {
      supportedCurrencies[currency.code.uppercased()] = currency.code
    }

    var nameIndex: [String: Int] = [:]
    for (index, row) in rows.enumerated() where row.platformScope.id == platform.id {
      nameIndex[row.assetName.normalizedForIdentity] = index
    }

    var result = AssetCSVApplyResult()
    for csvRow in csvRows {
      let normalizedName = csvRow.assetName.normalizedForIdentity
      let knownCurrency = supportedCurrencies[csvRow.currency.uppercased()]
      let previousChoice = previousUserCurrencies[normalizedName].flatMap {
        supportedCurrencies[$0.uppercased()]
      }
      if let index = nameIndex[normalizedName] {
        if applyCSVAssetRow(
          csvRow, at: index, knownCurrency: knownCurrency,
          previousChoice: previousChoice, result: &result)
        {
          result.matchedCount += 1
        } else {
          result.currencyMismatches.append(csvRow.assetName)
        }
      } else {
        appendCSVAssetRow(
          csvRow, platform: platform, knownCurrency: knownCurrency,
          previousChoice: previousChoice, result: &result)
        nameIndex[normalizedName] = rows.count - 1
        result.newCount += 1
      }
    }
    return result
  }

  private func applyCSVAssetRow(
    _ csvRow: AssetCSVRow, at index: Int, knownCurrency: String?,
    previousChoice: String?, result: inout AssetCSVApplyResult
  ) -> Bool {
    if rows[index].asset != nil {
      guard
        csvRow.currency.isEmpty
          || csvRow.currency.uppercased() == rows[index].currency.uppercased()
      else { return false }
    } else {
      let rowID = rows[index].id
      let currentChoice =
        _explicitCurrencyRowIDs.contains(rowID)
        ? CurrencyService.shared.currency(for: rows[index].currency)?.code : previousChoice
      if let knownCurrency {
        if let currentChoice, currentChoice != knownCurrency {
          result.currencyChanges.append(
            currencyChangeWarning(
              for: csvRow.assetName, from: currentChoice, to: knownCurrency))
          _explicitCurrencyRowIDs.remove(rowID)
        }
        rows[index].currency = knownCurrency
      } else {
        rows[index].currency = currentChoice ?? ""
        if currentChoice != nil {
          _explicitCurrencyRowIDs.insert(rowID)
        } else {
          _explicitCurrencyRowIDs.remove(rowID)
        }
      }
      if knownCurrency == nil && !csvRow.currency.isEmpty {
        result.unrecognizedCurrencies.append(unrecognizedCurrencyWarning(for: csvRow))
      }
    }
    rows[index].newValueText = "\(csvRow.marketValue)"
    rows[index].source = .csv
    return true
  }

  private func appendCSVAssetRow(
    _ csvRow: AssetCSVRow, platform: BulkEntryPlatform, knownCurrency: String?,
    previousChoice: String?, result: inout AssetCSVApplyResult
  ) {
    if let previousChoice, let knownCurrency, previousChoice != knownCurrency {
      result.currencyChanges.append(
        currencyChangeWarning(
          for: csvRow.assetName, from: previousChoice, to: knownCurrency))
    }
    if knownCurrency == nil && !csvRow.currency.isEmpty {
      result.unrecognizedCurrencies.append(unrecognizedCurrencyWarning(for: csvRow))
    }
    let currency = knownCurrency ?? previousChoice ?? ""
    let newRow = BulkEntryRow(
      id: UUID(),
      asset: nil,
      assetName: csvRow.assetName,
      platformScope: platform,
      currency: currency,
      previousValue: nil,
      newValueText: "\(csvRow.marketValue)",
      isIncluded: true,
      source: .csv,
      categoryName: nil
    )
    rows.append(newRow)
    if previousChoice == currency && !currency.isEmpty {
      _explicitCurrencyRowIDs.insert(newRow.id)
    }
  }

  private func unrecognizedCurrencyWarning(for row: AssetCSVRow) -> String {
    String(
      localized:
        "Unrecognized currency '\(row.currency)' for '\(row.assetName)'. Verify its currency before saving.",
      table: "Snapshot")
  }

  private func currencyChangeWarning(
    for name: String, from oldCode: String, to newCode: String
  ) -> String {
    String(
      localized:
        "Currency for '\(name)' changed from '\(oldCode)' to '\(newCode)' in this file.",
      table: "Snapshot")
  }

  // MARK: - Private

  private func importCashFlowCSVFromParsedRows(
    _ parseResult: CSVParseResult<CashFlowCSVRow>
  ) -> CashFlowCSVImportResult {
    let errors = parseResult.errors.map(\.message)
    let parserWarnings = parseResult.warnings.map(\.message)

    // Any parser error rejects the replacement before existing CSV rows are
    // changed, so a mixed-validity file cannot partially update the import.
    guard !parseResult.hasErrors else {
      return CashFlowCSVImportResult(
        matchedCount: 0, newCount: 0,
        errors: errors, parserWarnings: parserWarnings)
    }

    // Clear previous CSV cash flow rows: revert CSV-sourced to manual, remove empty ones
    for index in cashFlowRows.indices where cashFlowRows[index].source == .csv {
      cashFlowRows[index].amountText = ""
      cashFlowRows[index].source = .manualNew
    }
    cashFlowRows.removeAll {
      $0.source == .manualNew && $0.cashFlowDescription.trimmingCharacters(in: .whitespaces).isEmpty
        && $0.amountText.isEmpty
    }

    let mainCurrency = SettingsService.shared.mainCurrency

    // Pre-build lookup: normalizedDescription → row index.
    // Avoids O(m×c) repeated normalization inside the CSV row loop.
    var descIndex: [String: Int] = [:]
    for (idx, row) in cashFlowRows.enumerated() {
      descIndex[row.cashFlowDescription.normalizedForIdentity] = idx
    }

    var matchedCount = 0
    var newCount = 0

    for csvRow in parseResult.rows {
      let normalizedDesc = csvRow.description.normalizedForIdentity
      if let index = descIndex[normalizedDesc] {
        cashFlowRows[index].amountText = "\(csvRow.amount)"
        cashFlowRows[index].source = .csv
        if !csvRow.currency.isEmpty {
          cashFlowRows[index].currency = csvRow.currency
        }
        matchedCount += 1
      } else {
        let newRow = BulkEntryCashFlowRow(
          id: UUID(), cashFlowDescription: csvRow.description,
          amountText: "\(csvRow.amount)",
          currency: csvRow.currency.isEmpty ? mainCurrency : csvRow.currency,
          isIncluded: true, source: .csv)
        descIndex[normalizedDesc] = cashFlowRows.count
        cashFlowRows.append(newRow)
        newCount += 1
      }
    }

    rebuildStructuralCaches()
    recomputeToolbarStats()
    return CashFlowCSVImportResult(
      matchedCount: matchedCount, newCount: newCount,
      errors: errors, parserWarnings: parserWarnings)
  }

  private func loadRowsFromLatestSnapshot() throws {
    knownPlatforms = try fetchModels(
      FetchDescriptor<Platform>(), from: fetcher, operation: "load bulk platforms")
    let targetDate = snapshotDate
    guard
      let latestBefore = try SnapshotSummaryService.fetchLatestSnapshot(
        before: targetDate,
        using: fetcher),
      let assetValues = latestBefore.assetValues
    else { return }

    rows =
      assetValues.compactMap { sav in
        guard let asset = sav.asset else { return nil }
        // Intentionally uses asset.id (not UUID()) for stable identity across
        // SwiftUI re-renders. Collision with CSV-imported rows (which use UUID())
        // cannot occur because importCSV() matches by normalizedName within the
        // platform group before deciding match vs. new row.
        return BulkEntryRow(
          id: asset.id,
          asset: asset,
          assetName: asset.name,
          platformScope: asset.platformRecord.map(BulkEntryPlatform.persisted) ?? .unassigned,
          currency: asset.currency,
          previousValue: sav.marketValue,
          newValueText: "",
          isIncluded: true,
          source: .manual,
          categoryName: nil
        )
      }.sorted { ($0.platform, $0.assetName) < ($1.platform, $1.assetName) }
  }

  // MARK: - Structural Caches Maintenance

  private func rebuildStructuralCaches() {
    let grouped = Dictionary(grouping: rows.indices, by: { rows[$0].platformScope.id })
    _platformGrouping = grouped.values.map { indices in
      (scope: rows[indices[0]].platformScope, rowIndices: indices)
    }.sorted { $0.scope.name < $1.scope.name }
    _rowIDToIndex = Dictionary(
      uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
    _cashFlowRowIDToIndex = Dictionary(
      uniqueKeysWithValues: cashFlowRows.enumerated().map { ($1.id, $0) })
  }

  // MARK: - Toolbar Stats Maintenance

  private func recomputeToolbarStats() {
    var stats = BulkEntryToolbarStats()
    for row in rows {
      if row.isIncluded {
        stats.includedCount += 1
        if row.isUpdated { stats.updatedCount += 1 }
        if row.isPending { stats.pendingCount += 1 }
        if row.hasZeroValueError { stats.zeroValueCount += 1 }
        if row.hasEmptyName { stats.invalidNewRowCount += 1 }
        if row.hasMissingCurrency { stats.missingAssetCurrencyCount += 1 }
        if row.hasValidationError { stats.validationErrorCount += 1 }
      } else {
        stats.excludedCount += 1
      }
    }
    for cfRow in cashFlowRows {
      if cfRow.hasEmptyAmount { stats.emptyCashFlowAmountCount += 1 }
      guard cfRow.isIncluded else { continue }
      if cfRow.hasValidationError { stats.cashFlowValidationErrorCount += 1 }
      if cfRow.hasEmptyDescription { stats.emptyCashFlowDescriptionCount += 1 }
    }
    toolbarStats = stats
  }

  private static func assetRowContribution(_ row: BulkEntryRow) -> BulkEntryToolbarStats {
    var c = BulkEntryToolbarStats()
    if row.isIncluded {
      c.includedCount = 1
      if row.isUpdated { c.updatedCount = 1 }
      if row.isPending { c.pendingCount = 1 }
      if row.hasZeroValueError { c.zeroValueCount = 1 }
      if row.hasEmptyName { c.invalidNewRowCount = 1 }
      if row.hasMissingCurrency { c.missingAssetCurrencyCount = 1 }
      if row.hasValidationError { c.validationErrorCount = 1 }
    } else {
      c.excludedCount = 1
    }
    return c
  }

  private static func cashFlowRowContribution(
    _ row: BulkEntryCashFlowRow
  ) -> BulkEntryToolbarStats {
    var c = BulkEntryToolbarStats()
    if row.hasEmptyAmount { c.emptyCashFlowAmountCount = 1 }
    guard row.isIncluded else { return c }
    if row.hasValidationError { c.cashFlowValidationErrorCount = 1 }
    if row.hasEmptyDescription { c.emptyCashFlowDescriptionCount = 1 }
    return c
  }

  private func applyAssetRowDelta(old: BulkEntryRow, new: BulkEntryRow) {
    applyStatsDelta(
      oldContribution: Self.assetRowContribution(old),
      newContribution: Self.assetRowContribution(new))
  }

  private func applyCashFlowRowDelta(
    old: BulkEntryCashFlowRow, new: BulkEntryCashFlowRow
  ) {
    applyStatsDelta(
      oldContribution: Self.cashFlowRowContribution(old),
      newContribution: Self.cashFlowRowContribution(new))
  }

  private func applyStatsDelta(
    oldContribution oldC: BulkEntryToolbarStats,
    newContribution newC: BulkEntryToolbarStats
  ) {
    var stats = toolbarStats
    stats.updatedCount += newC.updatedCount - oldC.updatedCount
    stats.pendingCount += newC.pendingCount - oldC.pendingCount
    stats.excludedCount += newC.excludedCount - oldC.excludedCount
    stats.includedCount += newC.includedCount - oldC.includedCount
    stats.zeroValueCount += newC.zeroValueCount - oldC.zeroValueCount
    stats.invalidNewRowCount += newC.invalidNewRowCount - oldC.invalidNewRowCount
    stats.missingAssetCurrencyCount +=
      newC.missingAssetCurrencyCount - oldC.missingAssetCurrencyCount
    stats.validationErrorCount += newC.validationErrorCount - oldC.validationErrorCount
    stats.emptyCashFlowAmountCount +=
      newC.emptyCashFlowAmountCount - oldC.emptyCashFlowAmountCount
    stats.emptyCashFlowDescriptionCount +=
      newC.emptyCashFlowDescriptionCount - oldC.emptyCashFlowDescriptionCount
    stats.cashFlowValidationErrorCount +=
      newC.cashFlowValidationErrorCount - oldC.cashFlowValidationErrorCount
    if stats != toolbarStats { toolbarStats = stats }
  }

  private func addAssetRowToStats(_ row: BulkEntryRow) {
    applyStatsDelta(
      oldContribution: BulkEntryToolbarStats(),
      newContribution: Self.assetRowContribution(row))
  }

  private func removeAssetRowFromStats(_ row: BulkEntryRow) {
    applyStatsDelta(
      oldContribution: Self.assetRowContribution(row),
      newContribution: BulkEntryToolbarStats())
  }

  private func addCashFlowRowToStats(_ row: BulkEntryCashFlowRow) {
    applyStatsDelta(
      oldContribution: BulkEntryToolbarStats(),
      newContribution: Self.cashFlowRowContribution(row))
  }

  private func removeCashFlowRowFromStats(_ row: BulkEntryCashFlowRow) {
    applyStatsDelta(
      oldContribution: Self.cashFlowRowContribution(row),
      newContribution: BulkEntryToolbarStats())
  }
}
