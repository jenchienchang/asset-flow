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

/// Value history entry for an asset's recorded market value at a snapshot date.
struct AssetValueHistoryEntry: Identifiable {
  let id: PersistentIdentifier
  let date: Date
  let marketValue: Decimal
  let convertedMarketValue: Decimal?
  let snapshotAssetValue: SnapshotAssetValue
}

/// Values prepared for the converted asset chart after applying its time range.
struct AssetConvertedChartPoint: Identifiable {
  let id: PersistentIdentifier
  let date: Date
  let value: Decimal
  let segment: Int
}

struct AssetConvertedChartData {
  let points: [AssetConvertedChartPoint]
  let unavailableDates: [Date]

  init(history: [AssetValueHistoryEntry]) {
    var convertedPoints: [AssetConvertedChartPoint] = []
    var unavailableDates: [Date] = []
    var segment = 0
    for entry in history {
      guard let converted = entry.convertedMarketValue else {
        unavailableDates.append(entry.date)
        segment += 1
        continue
      }
      convertedPoints.append(
        AssetConvertedChartPoint(
          id: entry.id,
          date: entry.date,
          value: converted,
          segment: segment
        ))
    }
    points = convertedPoints
    self.unavailableDates = unavailableDates
  }
}

struct AssetPortfolioShareEntry: ChartFilterable {
  let date: Date
  let isRecorded: Bool
  let percentage: Decimal?

  var chartDate: Date { date }
}

struct AssetPortfolioShareChartData {
  struct Point: Identifiable {
    let date: Date
    let percentage: Decimal
    let segment: Int

    var id: Date { date }
  }

  let points: [Point]
  let unavailableDates: [Date]
  let unavailableRecordedDates: [Date]

  init(history: [AssetPortfolioShareEntry]) {
    var points: [Point] = []
    var unavailableDates: [Date] = []
    var unavailableRecordedDates: [Date] = []
    var segment = 0
    for entry in history {
      guard let percentage = entry.percentage else {
        unavailableDates.append(entry.date)
        if entry.isRecorded {
          unavailableRecordedDates.append(entry.date)
        }
        segment += 1
        continue
      }
      points.append(Point(date: entry.date, percentage: percentage, segment: segment))
    }
    self.points = points
    self.unavailableDates = unavailableDates
    self.unavailableRecordedDates = unavailableRecordedDates
  }
}

/// ViewModel for the Asset detail/edit screen.
///
/// Manages editing asset properties (name, platform, category),
/// loading value history from snapshots, and deletion with validation.
@Observable
@MainActor
final class AssetDetailViewModel {
  @ObservationIgnored private let refresh = ObservedRefresh()

  let asset: Asset
  private let modelContext: ModelContext
  private let fetcher: any ModelFetching
  private let settingsService: SettingsService

  var editedName: String
  @ObservationIgnored private var knownPlatforms: [Platform] = []
  private var platformSelection: PlatformSelection

  var editedPlatform: String {
    get { platformSelection.name }
    set { platformSelection = PlatformSelection(name: newValue, platforms: knownPlatforms) }
  }
  var editedCategory: Category?
  var editedCurrency: String
  var valueHistory: [AssetValueHistoryEntry] = []
  private(set) var portfolioShareHistory: [AssetPortfolioShareEntry] = []
  private(set) var portfolioShareLoadError: String?

  /// Value history in the order used by the detail table, newest snapshot first.
  var valueHistoryNewestFirst: [AssetValueHistoryEntry] {
    valueHistory.sorted { $0.date > $1.date }
  }

  /// Whether the asset uses a currency different from the global display currency.
  ///
  /// Stored (not computed) so it updates in the async `loadValueHistory()` cycle,
  /// preventing synchronous view structural changes during picker callbacks
  /// that would crash SwiftUI's AttributeGraph.
  private(set) var isDifferentCurrency = false

  init(
    asset: Asset,
    modelContext: ModelContext,
    fetcher: (any ModelFetching)? = nil,
    settingsService: SettingsService? = nil
  ) {
    self.asset = asset
    self.modelContext = modelContext
    self.fetcher = fetcher ?? ModelContextFetcher(modelContext: modelContext)
    self.settingsService = settingsService ?? .shared
    self.editedName = asset.name
    self.platformSelection = asset.platformRecord.map(PlatformSelection.existing) ?? .none
    self.knownPlatforms = asset.platformRecord.map { [$0] } ?? []
    self.editedCategory = asset.category
    let displayCurrency = self.settingsService.mainCurrency
    self.editedCurrency = asset.currency.isEmpty ? displayCurrency : asset.currency
    self.isDifferentCurrency = self.editedCurrency.lowercased() != displayCurrency.lowercased()
  }

  // MARK: - Computed Properties

  /// Whether the asset can be deleted (has no snapshot values).
  var canDelete: Bool {
    (asset.snapshotAssetValues?.count ?? 0) == 0
  }

  /// Explanatory text for why the asset cannot be deleted, or nil if deletion is allowed.
  var deleteExplanation: String? {
    guard !canDelete else { return nil }
    return AssetError.cannotDelete(snapshotCount: snapshotCount).errorDescription
  }

  /// Number of distinct snapshots this asset appears in.
  var snapshotCount: Int {
    let savs = asset.snapshotAssetValues ?? []
    let snapshotIDs = Set(savs.compactMap { $0.snapshot?.id })
    return snapshotIDs.count
  }

  /// Coalesces source-observation and query notifications before refreshing.
  func requestRefresh() {
    refresh.request { [weak self] in self?.loadValueHistory() }
  }

  // MARK: - Value History

  /// Loads the value history from directly recorded snapshot asset values (no carry-forward).
  ///
  /// Uses `ObservedRefresh` to track source reads and publish derived results. Any `@Observable`/`@Model`
  /// property change automatically triggers a reload.
  func loadValueHistory() {
    refresh.perform {
      performLoadValueHistory()
    } reload: { [weak self] in
      self?.loadValueHistory()
    }
  }

  private func performLoadValueHistory() {
    let savs = asset.snapshotAssetValues ?? []
    let displayCurrency = settingsService.mainCurrency
    let assetCurrency = asset.currency.isEmpty ? displayCurrency : asset.currency
    let needsConversion = assetCurrency.lowercased() != displayCurrency.lowercased()

    let history: [AssetValueHistoryEntry] = savs.compactMap { sav in
      guard let snapshotDate = sav.snapshot?.date else { return nil }
      let converted: Decimal?
      if needsConversion,
        CurrencyConversionService.canConvert(
          from: assetCurrency,
          to: displayCurrency,
          using: sav.snapshot?.exchangeRate,
          forSnapshotDate: snapshotDate
        )
      {
        converted = CurrencyConversionService.convert(
          value: sav.marketValue,
          from: assetCurrency,
          to: displayCurrency,
          using: sav.snapshot?.exchangeRate,
          forSnapshotDate: snapshotDate
        )
      } else if needsConversion {
        converted = nil
      } else {
        converted = nil
      }
      return AssetValueHistoryEntry(
        id: sav.persistentModelID,
        date: snapshotDate,
        marketValue: sav.marketValue,
        convertedMarketValue: converted,
        snapshotAssetValue: sav
      )
    }
    .sorted { $0.date < $1.date }
    var portfolioShareHistory: [AssetPortfolioShareEntry] = []
    var portfolioShareLoadError: String?
    if !history.isEmpty {
      do {
        portfolioShareHistory = try loadPortfolioShares(displayCurrency: displayCurrency)
      } catch {
        portfolioShareLoadError = error.localizedDescription
      }
    }
    refresh.publish {
      self.isDifferentCurrency = needsConversion
      self.valueHistory = history
      self.portfolioShareHistory = portfolioShareHistory
      self.portfolioShareLoadError = portfolioShareLoadError
    }
  }

  private func loadPortfolioShares(displayCurrency: String) throws -> [AssetPortfolioShareEntry] {
    let snapshots = try fetchModels(
      FetchDescriptor<Snapshot>(sortBy: [SortDescriptor(\.date)]),
      from: fetcher, operation: "load asset portfolio shares")
    let assetID = asset.id
    return snapshots.map { snapshot in
      guard let value = snapshot.assetValues?.first(where: { $0.asset?.id == assetID }) else {
        return AssetPortfolioShareEntry(date: snapshot.date, isRecorded: false, percentage: nil)
      }
      let total = CurrencyConversionService.totalValue(
        for: snapshot, displayCurrency: displayCurrency, exchangeRate: snapshot.exchangeRate)
      let share = CurrencyConversionService.portfolioShare(
        for: value, in: snapshot, displayCurrency: displayCurrency, convertedTotal: total)
      return AssetPortfolioShareEntry(date: snapshot.date, isRecorded: true, percentage: share)
    }
  }

  // MARK: - Edit Asset Value

  /// Updates the market value of a snapshot asset value and refreshes the value history.
  func editAssetValue(_ sav: SnapshotAssetValue, newValue: Decimal) {
    sav.marketValue = newValue
    loadValueHistory()
  }

  // MARK: - Queries

  /// Returns visible platform names and refreshes existing selections by UUID.
  func existingPlatforms() throws -> [String] {
    let platforms = try fetchModels(
      FetchDescriptor<Platform>(), from: fetcher, operation: "load existing platforms")
    knownPlatforms = platforms
    platformSelection = platformSelection.refreshed(with: platforms)
    return platforms.filter { !($0.assets ?? []).isEmpty }.map(\.name).sorted()
  }

  /// Returns all existing categories sorted by display order, then by name.
  func existingCategories() throws -> [Category] {
    let descriptor = FetchDescriptor<Category>(
      sortBy: [SortDescriptor(\.displayOrder), SortDescriptor(\.name)])
    return try fetchModels(
      descriptor,
      from: fetcher,
      operation: "load existing categories")
  }

  /// Resolves a category by name, reusing existing (case-insensitive) or creating new.
  func resolveCategory(name: String) throws -> Category? {
    try modelContext.resolveCategory(name: name, fetcher: fetcher)
  }

  // MARK: - Save

  /// Validates and saves edited properties to the asset model.
  ///
  /// - Throws: `AssetError.duplicateIdentity` if the new (name, platform) conflicts
  ///   with another existing asset.
  func save() throws {
    let newNormalizedName = editedName.normalizedForIdentity

    // Check for conflicts with other assets (exclude self)
    let descriptor = FetchDescriptor<Asset>()
    let allAssets = try fetchModels(
      descriptor,
      from: fetcher,
      operation: "validate asset")

    var inputLookup = PlatformResolutionLookup(platforms: [])
    let selectedPlatform: Platform?
    let isNewPlatform: Bool
    switch platformSelection {
    case .none:
      selectedPlatform = nil
      isNewPlatform = false

    case .existing(let selected):
      selectedPlatform = selected
      isNewPlatform = false

    case .newName(let name):
      let platforms = try fetchModels(
        FetchDescriptor<Platform>(), from: fetcher, operation: "resolve edited platform")
      inputLookup = PlatformResolutionLookup(platforms: platforms)
      selectedPlatform = inputLookup.platform(named: name)
      isNewPlatform = selectedPlatform == nil
    }
    let hasConflict =
      !isNewPlatform
      && allAssets.contains { other in
        other.id != asset.id && other.normalizedName == newNormalizedName
          && other.platformRecord?.id == selectedPlatform?.id
      }
    if hasConflict {
      throw AssetError.duplicateIdentity(name: editedName, platform: editedPlatform)
    }
    let platform =
      isNewPlatform
      ? inputLookup.resolve(name: editedPlatform, in: modelContext) : selectedPlatform

    // Apply changes to the asset model (retroactive update)
    asset.updateIdentity(name: editedName, platform: platform)
    platformSelection = platform.map(PlatformSelection.existing) ?? .none
    asset.category = editedCategory
    asset.currency = editedCurrency
  }

  // MARK: - Delete

  /// Deletes the asset from the model context.
  /// Only call when `canDelete` is true.
  func deleteAsset() {
    modelContext.delete(asset)
  }
}
