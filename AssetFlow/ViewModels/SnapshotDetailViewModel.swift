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

/// Data for category allocation display.
nonisolated struct CategoryAllocationData: Sendable, Equatable {
  let categoryName: String
  let value: Decimal
  let percentage: Decimal
}

/// ViewModel for the Snapshot detail screen.
///
/// Manages asset add/edit/remove, cash flow add/edit/remove,
/// and category allocation summary.
@Observable
@MainActor
class SnapshotDetailViewModel {
  @ObservationIgnored private let refresh = ObservedRefresh()

  let snapshot: Snapshot
  private let modelContext: ModelContext
  private let fetcher: any ModelFetching
  private let settingsService: SettingsService

  /// Direct asset values in this snapshot.
  var assetValues: [SnapshotAssetValue] = []

  /// Cash flow operations in this snapshot.
  var cashFlowOperations: [CashFlowOperation] = []

  /// Exchange rate data for currency conversion.
  var exchangeRate: ExchangeRate?

  private(set) var loadedDisplayCurrency: String

  /// Whether exchange rates are currently being fetched.
  var isFetchingRates = false

  /// Error message from exchange rate fetch.
  var ratesFetchError: String?

  init(
    snapshot: Snapshot,
    modelContext: ModelContext,
    settingsService: SettingsService? = nil,
    fetcher: (any ModelFetching)? = nil
  ) {
    self.snapshot = snapshot
    self.modelContext = modelContext
    let settings = settingsService ?? .shared
    self.settingsService = settings
    self.loadedDisplayCurrency = settings.mainCurrency
    self.fetcher = fetcher ?? ModelContextFetcher(modelContext: modelContext)
  }

  // MARK: - Computed Properties

  /// Display currency for this snapshot.
  private var displayCurrency: String {
    settingsService.mainCurrency
  }

  /// Total portfolio value when every required exchange rate is available.
  /// The value is zero while conversion is incomplete; the view must use
  /// `conversionStatus` and `nativeCurrencyTotals` to render that state.
  var totalValue: Decimal = 0

  /// Asset totals grouped by their original currency when conversion is incomplete.
  var nativeCurrencyTotals: [(code: String, value: Decimal)] = []

  /// Net cash flow when every required exchange rate is available.
  var netCashFlow: Decimal = 0

  /// Cash-flow totals grouped by their original currency when conversion is incomplete.
  var nativeCashFlowTotals: [(code: String, value: Decimal)] = []

  /// Combined conversion status for asset and cash-flow values in this snapshot.
  var conversionStatus: CurrencyConversionStatus = .notNeeded

  /// Conversion status for asset totals.
  var totalConversionStatus: CurrencyConversionStatus = .notNeeded

  /// Conversion status for cash-flow totals.
  var cashFlowConversionStatus: CurrencyConversionStatus = .notNeeded

  /// Asset values sorted by platform (alphabetical), then asset name (alphabetical).
  var sortedAssetValues: [SnapshotAssetValue] = []

  private var convertedAssetValues: [ObjectIdentifier: Decimal] = [:]

  /// Cash flow operations sorted by description for stable display order.
  var sortedCashFlowOperations: [CashFlowOperation] = []

  /// Category allocation summary for this snapshot, with currency conversion.
  var categoryAllocations: [CategoryAllocationData] = []

  /// Exchange rates filtered to only currencies used in this snapshot.
  ///
  /// Returns `(code, rate)` pairs where `rate` is the inverse rate (1 foreign = X base),
  /// sorted alphabetically by currency code.
  var usedCurrencyRates: [(code: String, rate: Decimal)] = []

  /// All foreign currencies used by this snapshot, including currencies whose
  /// rates are currently unavailable.
  var usedCurrencyCodes: [String] = []

  func convertedValue(for assetValue: SnapshotAssetValue) -> Decimal? {
    convertedAssetValues[ObjectIdentifier(assetValue)]
  }

  /// Coalesces source-observation and query notifications before refreshing.
  func requestRefresh() {
    refresh.request { [weak self] in self?.loadData() }
  }

  // MARK: - Load Data

  /// Loads (or reloads) asset values and cash flow operations for the snapshot.
  ///
  /// Uses `ObservedRefresh` to track source reads and publish derived results. Any `@Observable`/`@Model`
  /// property change automatically triggers a reload.
  func loadData() {
    refresh.perform {
      performLoadData()
    } reload: { [weak self] in
      self?.loadData()
    }
  }

  private func performLoadData() {
    let displayCurrency = self.displayCurrency
    refresh.publish { self.loadedDisplayCurrency = displayCurrency }
    let loadedAssetValues = snapshot.assetValues ?? []
    refresh.publish { self.assetValues = loadedAssetValues }
    let loadedCashFlowOperations = snapshot.cashFlowOperations ?? []
    refresh.publish { self.cashFlowOperations = loadedCashFlowOperations }
    let loadedExchangeRate = snapshot.exchangeRate
    refresh.publish { self.exchangeRate = loadedExchangeRate }

    let assetConversion = CurrencyConversionService.assetValueConversion(
      for: loadedAssetValues, displayCurrency: displayCurrency, exchangeRate: loadedExchangeRate,
      snapshotDate: snapshot.date)
    let totalReport = assetConversion.report
    refresh.publish { self.convertedAssetValues = assetConversion.convertedValues }
    let cashFlowReport = CurrencyConversionService.netCashFlowReport(
      for: snapshot,
      displayCurrency: displayCurrency,
      exchangeRate: loadedExchangeRate
    )
    let loadedTotalValue = totalReport.convertedTotal ?? 0
    refresh.publish { self.totalValue = loadedTotalValue }
    let loadedTotalConversionStatus = totalReport.status
    refresh.publish { self.totalConversionStatus = loadedTotalConversionStatus }
    let loadedNativeCurrencyTotals = totalReport.nativeTotals
      .sorted { $0.key < $1.key }
      .map { (code: $0.key, value: $0.value) }
    refresh.publish { self.nativeCurrencyTotals = loadedNativeCurrencyTotals }
    let loadedNetCashFlow = cashFlowReport.convertedTotal ?? 0
    refresh.publish { self.netCashFlow = loadedNetCashFlow }
    let loadedCashFlowConversionStatus = cashFlowReport.status
    refresh.publish { self.cashFlowConversionStatus = loadedCashFlowConversionStatus }
    let loadedNativeCashFlowTotals = cashFlowReport.nativeTotals
      .sorted { $0.key < $1.key }
      .map { (code: $0.key, value: $0.value) }
    refresh.publish { self.nativeCashFlowTotals = loadedNativeCashFlowTotals }
    let loadedConversionStatus = CurrencyConversionStatus.merged([
      totalReport.status,
      cashFlowReport.status,
    ])
    refresh.publish { self.conversionStatus = loadedConversionStatus }

    computeSortedAssetValues(loadedAssetValues)
    computeSortedCashFlowOperations(loadedCashFlowOperations)
    computeCategoryAllocations(for: loadedAssetValues, conversion: assetConversion)
    let usedCodes = Set(totalReport.nativeTotals.keys).union(cashFlowReport.nativeTotals.keys)
      .subtracting([displayCurrency.lowercased()])
    computeUsedCurrencyRates(for: usedCodes.sorted(), exchangeRate: loadedExchangeRate)
  }

  private func computeSortedAssetValues(_ values: [SnapshotAssetValue]) {
    let loadedSortedAssetValues = values.compactMap { value in
      value.asset.map { (value: value, platform: $0.platform, name: $0.name) }
    }
    .sorted { lhs, rhs in
      if lhs.platform != rhs.platform {
        return lhs.platform.localizedCaseInsensitiveCompare(rhs.platform) == .orderedAscending
      }
      return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }
    .map(\.value)
    refresh.publish { self.sortedAssetValues = loadedSortedAssetValues }
  }

  private func computeSortedCashFlowOperations(_ operations: [CashFlowOperation]) {
    let loadedSortedCashFlowOperations = operations.sorted {
      $0.cashFlowDescription < $1.cashFlowDescription
    }
    refresh.publish { self.sortedCashFlowOperations = loadedSortedCashFlowOperations }
  }

  private func computeCategoryAllocations(
    for assetValues: [SnapshotAssetValue],
    conversion: CurrencyConversionService.AssetValueConversion
  ) {
    guard
      let total = conversion.report.convertedTotal, total > 0,
      let catValues = CurrencyConversionService.categoryValues(
        for: assetValues, conversion: conversion)
    else {
      let loadedCategoryAllocations: [CategoryAllocationData] = []
      refresh.publish { self.categoryAllocations = loadedCategoryAllocations }
      return
    }

    let loadedCategoryAllocations: [CategoryAllocationData] =
      catValues.map { name, value in
        let displayName = name.isEmpty ? "Uncategorized" : name
        return CategoryAllocationData(
          categoryName: displayName,
          value: value,
          percentage: CalculationService.categoryAllocation(
            categoryValue: value, totalValue: total)
        )
      }.sorted { $0.value > $1.value }
    refresh.publish { self.categoryAllocations = loadedCategoryAllocations }
  }

  private func computeUsedCurrencyRates(for codes: [String], exchangeRate: ExchangeRate?) {
    refresh.publish { self.usedCurrencyCodes = codes }
    guard !codes.isEmpty, let exchangeRate else {
      let loadedUsedCurrencyRates: [(code: String, rate: Decimal)] = []
      refresh.publish { self.usedCurrencyRates = loadedUsedCurrencyRates }
      return
    }
    let rates = exchangeRate.rates

    let loadedUsedCurrencyRates: [(code: String, rate: Decimal)] =
      codes.compactMap { code in
        if let rate = rates[code], rate.isFinite, rate > 0 {
          return (code: code, rate: Decimal(1) / rate)
        }
        return nil
      }
    refresh.publish { self.usedCurrencyRates = loadedUsedCurrencyRates }
  }

  /// Fetches exchange rates if not already attached to this snapshot.
  func fetchExchangeRatesIfNeeded() async {
    guard !isFetchingRates else { return }

    guard
      !CurrencyConversionService.status(
        for: snapshot,
        displayCurrency: displayCurrency,
        exchangeRate: snapshot.exchangeRate
      ).isComplete
    else { return }

    isFetchingRates = true
    ratesFetchError = nil
    defer { isFetchingRates = false }

    let result = await ExchangeRateService().fetchMissingRates(
      snapshots: [snapshot], displayCurrency: displayCurrency, modelContext: modelContext
    ).first

    switch result?.status {
    case .fetched:
      loadData()

    case .failed(let message):
      ratesFetchError = message

    case .cancelled:
      break

    case .cached, .notNeeded, .none:
      break
    }
  }

  // MARK: - Add Asset: Existing

  /// Adds an existing asset to this snapshot with the given market value.
  ///
  /// - Throws: `SnapshotError.assetAlreadyInSnapshot` if the asset is already in this snapshot.
  func addExistingAsset(_ asset: Asset, marketValue: Decimal) throws {
    // Check if asset already exists in this snapshot
    let existingValues = snapshot.assetValues ?? []
    if existingValues.contains(where: { $0.asset?.id == asset.id }) {
      throw SnapshotError.assetAlreadyInSnapshot(asset.name)
    }

    let sav = SnapshotAssetValue(marketValue: marketValue)
    sav.snapshot = snapshot
    sav.asset = asset
    modelContext.insert(sav)
  }

  // MARK: - Add Asset: New

  /// Creates a new asset (or reuses an existing one) and adds it to this snapshot.
  ///
  /// - Throws: `SnapshotError.assetAlreadyInSnapshot` if the (name, platform) already exists
  ///   in this snapshot.
  func addNewAsset(
    name: String,
    platform: String,
    category: Category?,
    marketValue: Decimal,
    currency: String = ""
  ) throws {
    // Resolve the text input, then compare saved asset identity.
    let asset = try modelContext.findOrCreateAsset(name: name, platform: platform, fetcher: fetcher)
    if (snapshot.assetValues ?? []).contains(where: { $0.asset?.id == asset.id }) {
      throw SnapshotError.assetAlreadyInSnapshot(name)
    }

    // Assign currency if provided
    if !currency.isEmpty {
      asset.currency = currency
    }

    // Assign category if provided
    if let category = category {
      asset.category = category
    }

    // Create the SnapshotAssetValue
    let sav = SnapshotAssetValue(marketValue: marketValue)
    sav.snapshot = snapshot
    sav.asset = asset
    modelContext.insert(sav)
  }

  // MARK: - Edit Asset Value

  /// Updates the market value of a direct SnapshotAssetValue.
  func editAssetValue(_ sav: SnapshotAssetValue, newValue: Decimal) throws {
    sav.marketValue = newValue
  }

  // MARK: - Remove Asset

  /// Removes a SnapshotAssetValue from the snapshot. The Asset record is preserved.
  func removeAsset(_ sav: SnapshotAssetValue) {
    // Clear the inverse relationships immediately so readers update before autosave.
    sav.snapshot = nil
    sav.asset = nil
    modelContext.delete(sav)
  }

  // MARK: - Cash Flow Operations

  /// Adds a new cash flow operation to this snapshot.
  ///
  /// - Throws: `SnapshotError.duplicateCashFlowDescription` if the description already exists.
  func addCashFlow(description: String, amount: Decimal, currency: String = "") throws {
    let operations = snapshot.cashFlowOperations ?? []
    let normalizedDesc = description.trimmingCharacters(in: .whitespaces).lowercased()

    if operations.contains(where: {
      $0.cashFlowDescription.trimmingCharacters(in: .whitespaces).lowercased()
        == normalizedDesc
    }) {
      throw SnapshotError.duplicateCashFlowDescription(description)
    }

    let operation = CashFlowOperation(cashFlowDescription: description, amount: amount)
    operation.currency = currency
    operation.snapshot = snapshot
    modelContext.insert(operation)
  }

  /// Edits an existing cash flow operation.
  ///
  /// - Throws: `SnapshotError.duplicateCashFlowDescription` if the new description conflicts
  ///   with another operation in this snapshot.
  func editCashFlow(
    _ operation: CashFlowOperation,
    newDescription: String,
    newAmount: Decimal
  ) throws {
    let operations = snapshot.cashFlowOperations ?? []
    let normalizedNew = newDescription.trimmingCharacters(in: .whitespaces).lowercased()
    let normalizedOld =
      operation.cashFlowDescription.trimmingCharacters(in: .whitespaces).lowercased()

    // Only check for duplicates if the description actually changed
    if normalizedNew != normalizedOld {
      if operations.contains(where: {
        $0.id != operation.id
          && $0.cashFlowDescription.trimmingCharacters(in: .whitespaces).lowercased()
            == normalizedNew
      }) {
        throw SnapshotError.duplicateCashFlowDescription(newDescription)
      }
    }

    operation.cashFlowDescription = newDescription
    operation.amount = newAmount
  }

  /// Removes a cash flow operation from the snapshot.
  func removeCashFlow(_ operation: CashFlowOperation) {
    modelContext.delete(operation)
  }

  // MARK: - Delete Snapshot

  /// Deletes this snapshot from the model context.
  func deleteSnapshot() {
    modelContext.delete(snapshot)
  }

  /// Returns data for the delete confirmation dialog.
  func deleteConfirmationData() -> SnapshotConfirmationData {
    SnapshotConfirmationData(
      date: snapshot.date,
      assetCount: snapshot.assetValues?.count ?? 0,
      cashFlowCount: snapshot.cashFlowOperations?.count ?? 0
    )
  }

  // MARK: - Category Resolution

  /// Resolves a category by name, reusing an existing one (case-insensitive) or creating a new one.
  func resolveCategory(name: String) throws -> Category? {
    try modelContext.resolveCategory(name: name, fetcher: fetcher)
  }

}
