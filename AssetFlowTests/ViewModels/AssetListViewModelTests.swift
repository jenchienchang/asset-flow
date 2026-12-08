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
import Testing

@testable import AssetFlow

@Suite("AssetListViewModel Tests")
@MainActor
struct AssetListViewModelTests {

  // MARK: - Test Helpers

  @Test("Group rows stay visible while the two filters apply independently to standalone rows")
  func assetGroupFilters() {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let settings = SettingsService.createForTesting()
    let group = AssetGroupRecord(name: "Index")
    let empty = AssetGroupRecord(name: "Empty")
    let grouped = Asset(name: "Grouped")
    let ungrouped = Asset(name: "Ungrouped")
    let stale = Asset(name: "Stale")
    let snapshot = Snapshot(date: Date())
    context.insert(snapshot)
    context.insert(group)
    context.insert(empty)
    context.insert(grouped)
    context.insert(ungrouped)
    context.insert(stale)
    grouped.assign(to: group)
    for asset in [grouped, ungrouped] {
      let value = SnapshotAssetValue(marketValue: 1)
      context.insert(value)
      value.asset = asset
      value.snapshot = snapshot
    }
    let viewModel = AssetListViewModel(modelContext: context, settingsService: settings)
    #expect(!settings.hideGroupedAssets)
    for hideGrouped in [false, true] {
      for hideStale in [false, true] {
        settings.hideGroupedAssets = hideGrouped
        settings.hideStaleAssets = hideStale
        viewModel.loadAssets()
        #expect(viewModel.assetGroups.map(\.latest) == [.empty, .value(1)])
        #expect(viewModel.assetGroups.map(\.portfolioPercentage) == [nil, 50])
        var expected = Set([ungrouped.id])
        if !hideGrouped { expected.insert(grouped.id) }
        if !hideStale { expected.insert(stale.id) }
        #expect(Set(viewModel.groups.flatMap(\.assets).map(\.asset.id)) == expected)
      }
    }
    withExtendedLifetime(container) {}
  }

  @Test(
    "Deleting a group or its last holding updates membership before autosave",
    arguments: [true, false])
  func pendingGroupMembershipDeletion(deletingGroup: Bool) throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    context.autosaveEnabled = false
    let settings = SettingsService.createForTesting()
    settings.hideGroupedAssets = true
    settings.hideStaleAssets = false
    let group = AssetGroupRecord(name: "Index")
    let asset = Asset(name: "QQQ")
    let snapshot = Snapshot(date: Date())
    context.insert(group)
    context.insert(asset)
    context.insert(snapshot)
    asset.assign(to: group)
    try context.save()

    let viewModel = AssetListViewModel(modelContext: context, settingsService: settings)
    viewModel.loadAssets()
    #expect(allAssets(in: viewModel.groups).isEmpty)
    #expect(viewModel.assetGroups.first?.latest == .noHistory)

    if deletingGroup {
      context.delete(group)
      viewModel.loadAssets()
      #expect(viewModel.assetGroups.isEmpty)
      #expect(allAssets(in: viewModel.groups).map { $0.asset.id } == [asset.id])
    } else {
      try viewModel.deleteAsset(asset)
      viewModel.loadAssets()
      #expect(viewModel.assetGroups.first?.latest == .empty)
      #expect(
        AssetGroupValuation.latest(of: group, in: snapshot, displayCurrency: settings.mainCurrency)
          == .empty)
    }
    withExtendedLifetime(container) {}
  }

  @Test("Deleting the newest snapshots updates the group row before autosave")
  func groupUsesNewestSurvivingSnapshot() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    context.autosaveEnabled = false
    let group = AssetGroupRecord(name: "Index")
    let asset = Asset(name: "QQQ")
    context.insert(group)
    context.insert(asset)
    asset.assign(to: group)

    let oldest = Snapshot(date: Date(timeIntervalSince1970: 86_400))
    let middle = Snapshot(date: oldest.date.addingTimeInterval(86_400))
    let newest = Snapshot(date: middle.date.addingTimeInterval(86_400))
    let cutoff = newest.date.addingTimeInterval(86_400)
    for (snapshot, amount) in [(oldest, Decimal(25)), (middle, 50), (newest, 75)] {
      context.insert(snapshot)
      let balance = SnapshotAssetValue(marketValue: amount)
      context.insert(balance)
      balance.snapshot = snapshot
      balance.asset = asset
    }
    try context.save()

    let viewModel = makeViewModel(context: context)
    viewModel.loadAssets()
    #expect(viewModel.assetGroups.first?.latest == .value(75))

    SnapshotDetailViewModel(snapshot: newest, modelContext: context).deleteSnapshot()
    viewModel.loadAssets()
    #expect(viewModel.assetGroups.first?.latest == .value(50))

    SnapshotDetailViewModel(snapshot: middle, modelContext: context).deleteSnapshot()
    viewModel.loadAssets()
    #expect(viewModel.assetGroups.first?.latest == .value(25))
    #expect(
      try SnapshotSummaryService.fetchLatestSnapshot(before: cutoff, modelContext: context)?.id
        == oldest.id)
    try context.save()
    #expect(viewModel.assetGroups.first?.latest == .value(25))
    withExtendedLifetime(container) {}
  }

  @Test("A group shows its category only when all members share an assigned category")
  func assetGroupSharedCategory() {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let stocks = Category(name: "Stocks")
    let bonds = Category(name: "Bonds")
    let group = AssetGroupRecord(name: "Index")
    let first = Asset(name: "First")
    let second = Asset(name: "Second")
    context.insert(stocks)
    context.insert(bonds)
    context.insert(group)
    context.insert(first)
    context.insert(second)

    let viewModel = makeViewModel(context: context)
    viewModel.loadAssets()
    #expect(viewModel.assetGroups.first?.categoryName == nil)

    first.assign(to: group)
    second.assign(to: group)
    first.category = stocks
    second.category = stocks
    viewModel.loadAssets()
    #expect(viewModel.assetGroups.first?.categoryName == "Stocks")

    second.category = bonds
    viewModel.loadAssets()
    #expect(viewModel.assetGroups.first?.categoryName == nil)

    second.category = nil
    viewModel.loadAssets()
    #expect(viewModel.assetGroups.first?.categoryName == nil)
    withExtendedLifetime(container) {}
  }

  private func makeDate(year: Int, month: Int, day: Int) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    return Calendar.current.date(from: components)!
  }

  @discardableResult
  private func createAssetWithValue(
    name: String,
    platform: String,
    marketValue: Decimal,
    snapshot: Snapshot,
    context: ModelContext
  ) -> (Asset, SnapshotAssetValue) {
    let asset = Asset(name: name, platform: TestDataManager.platform(named: platform, in: context))
    context.insert(asset)
    let sav = SnapshotAssetValue(marketValue: marketValue)
    sav.snapshot = snapshot
    sav.asset = asset
    context.insert(sav)
    return (asset, sav)
  }

  private func allAssets(in groups: [AssetGroup]) -> [AssetRowData] {
    groups.flatMap { $0.assets }
  }

  /// Builds a view model with an isolated `SettingsService`. Defaults to
  /// `hideStaleAssets = false` so legacy tests focused on grouping/listing
  /// see every asset regardless of snapshot membership.
  private func makeViewModel(
    context: ModelContext,
    hideStaleAssets: Bool = false
  ) -> AssetListViewModel {
    let settings = SettingsService.createForTesting()
    settings.hideStaleAssets = hideStaleAssets
    return AssetListViewModel(modelContext: context, settingsService: settings)
  }

  // MARK: - Listing

  @Test("Lists all assets across groups")
  func listsAllAssets() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let assetA = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    let assetB = Asset(
      name: "BTC", platform: TestDataManager.platform(named: "Binance", in: context))
    let assetC = Asset(
      name: "ETH", platform: TestDataManager.platform(named: "Binance", in: context))
    context.insert(assetA)
    context.insert(assetB)
    context.insert(assetC)

    let viewModel = makeViewModel(context: context)
    viewModel.loadAssets()

    let totalAssets = allAssets(in: viewModel.groups)
    #expect(totalAssets.count == 3)
  }

  // MARK: - Platform Grouping

  @Test("Groups assets by platform with alphabetical sort")
  func groupsByPlatformWithAlphabeticalSort() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let assetA = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    let assetB = Asset(
      name: "BTC", platform: TestDataManager.platform(named: "Binance", in: context))
    let assetC = Asset(
      name: "ETH", platform: TestDataManager.platform(named: "Binance", in: context))
    context.insert(assetA)
    context.insert(assetB)
    context.insert(assetC)

    let viewModel = makeViewModel(context: context)
    viewModel.groupingMode = .byPlatform
    viewModel.loadAssets()

    #expect(viewModel.groups.count == 2)
    #expect(viewModel.groups[0].name == "Binance")
    #expect(viewModel.groups[1].name == "Firstrade")

    // Assets within Binance group sorted alphabetically
    let binanceAssets = viewModel.groups[0].assets
    #expect(binanceAssets.count == 2)
    #expect(binanceAssets[0].asset.name == "BTC")
    #expect(binanceAssets[1].asset.name == "ETH")
  }

  // MARK: - Category Grouping

  @Test("Groups assets by category with alphabetical sort")
  func groupsByCategoryWithAlphabeticalSort() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let bonds = Category(name: "Bonds")
    let equities = Category(name: "Equities")
    context.insert(bonds)
    context.insert(equities)

    let assetA = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    assetA.category = equities
    let assetB = Asset(
      name: "Treasury", platform: TestDataManager.platform(named: "Vanguard", in: context))
    assetB.category = bonds
    context.insert(assetA)
    context.insert(assetB)

    let viewModel = makeViewModel(context: context)
    viewModel.groupingMode = .byCategory
    viewModel.loadAssets()

    #expect(viewModel.groups.count == 2)
    #expect(viewModel.groups[0].name == "Bonds")
    #expect(viewModel.groups[1].name == "Equities")
  }

  // MARK: - No Platform Group

  @Test("Assets without platform appear in (No Platform) group positioned last")
  func assetsWithoutPlatformInNoPlatformGroup() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let assetA = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    let assetB = Asset(name: "Gold", platform: TestDataManager.platform(named: "", in: context))
    context.insert(assetA)
    context.insert(assetB)

    let viewModel = makeViewModel(context: context)
    viewModel.groupingMode = .byPlatform
    viewModel.loadAssets()

    #expect(viewModel.groups.count == 2)
    // "(No Platform)" should be last
    #expect(viewModel.groups[0].name == "Firstrade")
    #expect(viewModel.groups[1].name == String(localized: "(No Platform)", table: "Asset"))
    #expect(viewModel.groups[1].assets.count == 1)
    #expect(viewModel.groups[1].assets[0].asset.name == "Gold")
  }

  // MARK: - Uncategorized Group

  @Test("Assets without category appear in (Uncategorized) group positioned last")
  func assetsWithoutCategoryInUncategorizedGroup() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let equities = Category(name: "Equities")
    context.insert(equities)

    let assetA = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    assetA.category = equities
    let assetB = Asset(name: "Gold", platform: TestDataManager.platform(named: "", in: context))
    // assetB has no category
    context.insert(assetA)
    context.insert(assetB)

    let viewModel = makeViewModel(context: context)
    viewModel.groupingMode = .byCategory
    viewModel.loadAssets()

    #expect(viewModel.groups.count == 2)
    #expect(viewModel.groups[0].name == "Equities")
    #expect(viewModel.groups[1].name == String(localized: "(Uncategorized)", table: "Asset"))
    #expect(viewModel.groups[1].assets.count == 1)
    #expect(viewModel.groups[1].assets[0].asset.name == "Gold")
  }

  // MARK: - Latest Value

  @Test("Latest value computed from stored values in latest snapshot")
  func latestValueComputedFromStoredValuesInLatestSnapshot() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let snap1 = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap1)
    let asset = Asset(
      name: "AAPL", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)
    let sav1 = SnapshotAssetValue(marketValue: 10000)
    sav1.snapshot = snap1
    sav1.asset = asset
    context.insert(sav1)

    let snap2 = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snap2)
    let sav2 = SnapshotAssetValue(marketValue: 15000)
    sav2.snapshot = snap2
    sav2.asset = asset
    context.insert(sav2)

    let viewModel = makeViewModel(context: context)
    viewModel.loadAssets()

    let rows = allAssets(in: viewModel.groups)
    #expect(rows.count == 1)
    #expect(rows[0].latestValue == Decimal(15000))
    #expect(rows[0].portfolioPercentage == 100)
  }

  @Test("Latest value is nil when asset has no snapshot values")
  func latestValueNilWhenAssetHasNoSnapshotValues() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(name: "NewAsset", platform: TestDataManager.platform(named: "", in: context))
    context.insert(asset)

    let viewModel = makeViewModel(context: context)
    viewModel.loadAssets()

    let rows = allAssets(in: viewModel.groups)
    #expect(rows.count == 1)
    #expect(rows[0].latestValue == nil)
  }

  // MARK: - Portfolio Share

  @Test("Compact portfolio shares use English suffixes and preserve the sign")
  func compactPortfolioShareUsesEnglishNotation() {
    let positive = AssetPortfolioSharePresentation(percentage: 123_456)
    let negative = AssetPortfolioSharePresentation(percentage: -9_876_543)

    #expect(positive.compact == "123K%")
    #expect(negative.compact == "-9.88M%")
    #expect(negative.full == Decimal(-9_876_543).formattedPercentage())
  }

  @Test("Scientific notation remains short for extreme portfolio shares")
  func scientificPortfolioShareHandlesExtremeMagnitudes() throws {
    let percentage = try #require(Decimal(string: "-1.234567E120"))
    let share = AssetPortfolioSharePresentation(percentage: percentage)

    #expect(share.scientific(significantDigits: 1...3) == "-1.23E120%")
    #expect(share.scientific(significantDigits: 1...1) == "-1E120%")
  }

  @Test("Portfolio share uses latest snapshot rates and the full total across groups")
  func portfolioShareUsesFullConvertedTotal() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let snapshot = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snapshot)
    let rate = ExchangeRate(
      baseCurrency: "usd", ratesJSON: Data(#"{"twd":32}"#.utf8), fetchDate: snapshot.date)
    context.insert(rate)
    snapshot.exchangeRate = rate

    let (foreign, _) = createAssetWithValue(
      name: "Fund", platform: "Broker", marketValue: 8000, snapshot: snapshot, context: context)
    foreign.currency = "twd"
    let (domestic, _) = createAssetWithValue(
      name: "Cash", platform: "Bank", marketValue: 750, snapshot: snapshot, context: context)
    domestic.category = Category(name: "Cash")
    let (zero, _) = createAssetWithValue(
      name: "Empty", platform: "Broker", marketValue: 0, snapshot: snapshot, context: context)

    let previous = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(previous)
    let (stale, _) = createAssetWithValue(
      name: "Closed", platform: "Broker", marketValue: 4000, snapshot: previous, context: context)

    let group = AssetGroupRecord(name: "Foreign holdings")
    context.insert(group)
    foreign.assign(to: group)
    zero.assign(to: group)

    let settings = SettingsService.createForTesting()
    settings.mainCurrency = "usd"
    settings.hideStaleAssets = false
    let viewModel = AssetListViewModel(modelContext: context, settingsService: settings)
    viewModel.loadAssets()

    let rows = allAssets(in: viewModel.groups)
    let foreignRow = try #require(rows.first { $0.asset.id == foreign.id })
    let staleRow = try #require(rows.first { $0.asset.id == stale.id })
    #expect(foreignRow.latestValue == 8000)
    #expect(foreignRow.portfolioPercentage == 25)
    #expect(rows.first { $0.asset.id == domestic.id }?.portfolioPercentage == 75)
    #expect(rows.first { $0.asset.id == zero.id }?.portfolioPercentage == 0)
    #expect(staleRow.portfolioPercentage == nil)

    let groupRow = try #require(viewModel.assetGroups.first)
    #expect(groupRow.latest == .value(250))
    #expect(groupRow.portfolioPercentage == 25)

    settings.hideStaleAssets = true
    viewModel.groupingMode = .byCategory
    viewModel.loadAssets()

    let regroupedRows = allAssets(in: viewModel.groups)
    #expect(regroupedRows.count == 3)
    #expect(regroupedRows.first { $0.asset.id == foreign.id }?.portfolioPercentage == 25)
    #expect(regroupedRows.first { $0.asset.id == domestic.id }?.portfolioPercentage == 75)
    #expect(regroupedRows.first { $0.asset.id == zero.id }?.portfolioPercentage == 0)
  }

  @Test("A missing asset exchange rate makes all shares unavailable while amounts remain visible")
  func missingRateLeavesNativeAmountsAvailable() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let snapshot = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snapshot)
    let (foreign, _) = createAssetWithValue(
      name: "Foreign", platform: "Bank", marketValue: 1000, snapshot: snapshot, context: context)
    foreign.currency = "twd"
    let (domestic, _) = createAssetWithValue(
      name: "Domestic", platform: "Bank", marketValue: 500, snapshot: snapshot, context: context)
    let group = AssetGroupRecord(name: "Domestic holdings")
    context.insert(group)
    domestic.assign(to: group)

    let settings = SettingsService.createForTesting()
    settings.mainCurrency = "usd"
    let viewModel = AssetListViewModel(modelContext: context, settingsService: settings)
    viewModel.loadAssets()

    let rows = allAssets(in: viewModel.groups)
    #expect(rows.compactMap(\.latestValue) == [500, 1000])
    #expect(rows.allSatisfy { $0.portfolioPercentage == nil })
    let groupRow = try #require(viewModel.assetGroups.first)
    #expect(groupRow.latest == .value(500))
    #expect(groupRow.portfolioPercentage == nil)
  }

  @Test("Portfolio shares are unavailable for a nonpositive total", arguments: [0, -100])
  func nonpositiveTotalLeavesShareUnavailable(total: Int) {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext
    let snapshot = Snapshot(date: makeDate(year: 2025, month: 2, day: 1))
    context.insert(snapshot)
    createAssetWithValue(
      name: "Cash", platform: "Bank", marketValue: 100, snapshot: snapshot, context: context)
    createAssetWithValue(
      name: "Debt", platform: "Bank", marketValue: Decimal(total) - 100, snapshot: snapshot,
      context: context)

    let viewModel = makeViewModel(context: context)
    viewModel.loadAssets()

    let rows = allAssets(in: viewModel.groups)
    #expect(rows.count == 2)
    #expect(rows.allSatisfy { $0.portfolioPercentage == nil })
  }

  // MARK: - Deletion

  @Test("Delete succeeds when asset has no snapshot values")
  func deleteSucceedsWhenNoSnapshotValues() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(name: "Deletable", platform: TestDataManager.platform(named: "", in: context))
    context.insert(asset)

    let viewModel = makeViewModel(context: context)
    try viewModel.deleteAsset(asset)

    let descriptor = FetchDescriptor<Asset>()
    let remaining = try context.fetch(descriptor)
    #expect(remaining.isEmpty)
  }

  @Test("Delete blocked when snapshot values exist")
  func deleteBlockedWhenSnapshotValuesExist() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let snap = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap)
    let (asset, _) = createAssetWithValue(
      name: "AAPL", platform: "Firstrade", marketValue: 15000,
      snapshot: snap, context: context)

    let viewModel = makeViewModel(context: context)

    #expect(throws: AssetError.self) {
      try viewModel.deleteAsset(asset)
    }
  }

  @Test("Delete blocked message includes snapshot count")
  func deleteBlockedMessageIncludesSnapshotCount() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "Multi", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    // Create 3 snapshots with values for this asset
    for month in 1...3 {
      let snap = Snapshot(date: makeDate(year: 2025, month: month, day: 1))
      context.insert(snap)
      let sav = SnapshotAssetValue(marketValue: Decimal(month * 1000))
      sav.snapshot = snap
      sav.asset = asset
      context.insert(sav)
    }

    let viewModel = makeViewModel(context: context)

    do {
      try viewModel.deleteAsset(asset)
      Issue.record("Expected AssetError.cannotDelete to be thrown")
    } catch let error as AssetError {
      #expect(error == .cannotDelete(snapshotCount: 3))
    }
  }

  @Test("Delete counts distinct snapshots, not SAV records")
  func deleteCountsDistinctSnapshotsNotSAVRecords() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let asset = Asset(
      name: "Multi", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(asset)

    // Create 1 snapshot with 2 SAVs for the same asset
    // (simulating e.g. two value entries in the same snapshot)
    let snap = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap)

    let sav1 = SnapshotAssetValue(marketValue: 1000)
    sav1.snapshot = snap
    sav1.asset = asset
    context.insert(sav1)

    let sav2 = SnapshotAssetValue(marketValue: 2000)
    sav2.snapshot = snap
    sav2.asset = asset
    context.insert(sav2)

    let viewModel = makeViewModel(context: context)

    do {
      try viewModel.deleteAsset(asset)
      Issue.record("Expected AssetError.cannotDelete to be thrown")
    } catch let error as AssetError {
      // Should count 1 distinct snapshot, not 2 SAV records
      #expect(error == .cannotDelete(snapshotCount: 1))
    }
  }

  // MARK: - Empty State

  @Test("Empty state when no assets exist")
  func emptyStateWhenNoAssets() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let viewModel = makeViewModel(context: context)
    viewModel.loadAssets()

    #expect(viewModel.groups.isEmpty)
  }

  // MARK: - Hide Stale Assets Filter

  @Test("Filter hides assets missing from the latest snapshot when enabled")
  func loadAssets_filtersStaleAssets_whenHideEnabled() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let snap = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap)
    let (active, _) = createAssetWithValue(
      name: "AAPL", platform: "Firstrade", marketValue: 1000,
      snapshot: snap, context: context)
    let stale = Asset(
      name: "OLD", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(stale)

    let settings = SettingsService.createForTesting()
    settings.hideStaleAssets = true
    let viewModel = AssetListViewModel(modelContext: context, settingsService: settings)
    viewModel.loadAssets()

    let visible = allAssets(in: viewModel.groups)
    #expect(visible.count == 1)
    #expect(visible.first?.asset.id == active.id)
    #expect(viewModel.hasHiddenStaleAssets == true)
  }

  @Test("Filter shows all assets when disabled")
  func loadAssets_includesStaleAssets_whenHideDisabled() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let snap = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap)
    createAssetWithValue(
      name: "AAPL", platform: "Firstrade", marketValue: 1000,
      snapshot: snap, context: context)
    let stale = Asset(
      name: "OLD", platform: TestDataManager.platform(named: "Firstrade", in: context))
    context.insert(stale)

    let settings = SettingsService.createForTesting()
    settings.hideStaleAssets = false
    let viewModel = AssetListViewModel(modelContext: context, settingsService: settings)
    viewModel.loadAssets()

    let visible = allAssets(in: viewModel.groups)
    #expect(visible.count == 2)
    #expect(viewModel.hasHiddenStaleAssets == false)
  }

  @Test("hasHiddenStaleAssets stays false when no asset is stale even with filter on")
  func loadAssets_hasHiddenStaleAssetsFalseWhenNoStale() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let snap = Snapshot(date: makeDate(year: 2025, month: 1, day: 1))
    context.insert(snap)
    createAssetWithValue(
      name: "AAPL", platform: "Firstrade", marketValue: 1000,
      snapshot: snap, context: context)
    createAssetWithValue(
      name: "BTC", platform: "Binance", marketValue: 2000,
      snapshot: snap, context: context)

    let settings = SettingsService.createForTesting()
    settings.hideStaleAssets = true
    let viewModel = AssetListViewModel(modelContext: context, settingsService: settings)
    viewModel.loadAssets()

    #expect(allAssets(in: viewModel.groups).count == 2)
    #expect(viewModel.hasHiddenStaleAssets == false)
  }

  @Test("Groups empty and hasHiddenStaleAssets true when every asset is stale and filter on")
  func loadAssets_emptyVisibleGroupsWhenAllStaleAndHidden() throws {
    let container = TestDataManager.createInMemoryContainer()
    let context = container.mainContext

    let staleA = Asset(
      name: "OLD-A", platform: TestDataManager.platform(named: "Firstrade", in: context))
    let staleB = Asset(
      name: "OLD-B", platform: TestDataManager.platform(named: "Binance", in: context))
    context.insert(staleA)
    context.insert(staleB)

    let settings = SettingsService.createForTesting()
    settings.hideStaleAssets = true
    let viewModel = AssetListViewModel(modelContext: context, settingsService: settings)
    viewModel.loadAssets()

    #expect(viewModel.groups.isEmpty)
    #expect(viewModel.hasHiddenStaleAssets == true)
  }
}
